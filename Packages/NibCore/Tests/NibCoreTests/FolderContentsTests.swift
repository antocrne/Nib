import Foundation
import Testing
@testable import NibCore

@Suite("Dossier déposé : comparaison et copie de son contenu", .serialized)
struct FolderContentsTests {
    let past = date("2022-05-06T07:08:09Z")

    @Test("Le contenu du dossier est comparé à tout le contenu de la destination")
    func comparesContents() async throws {
        let sandbox = try Sandbox(sourceName: "Photos")
        let a = randomData(5_000), b = randomData(300_000), c = randomData(7_000)
        try sandbox.write("a.jpg", data: a, modified: past)
        try sandbox.write("b.jpg", data: b)
        try sandbox.write("2024/c.jpg", data: c, modified: past)
        try sandbox.write("nouveau.jpg", data: randomData(1_000))
        // Destination : contenu directement à la racine, pas dans un sous-dossier « Photos ».
        try sandbox.write("a.jpg", in: sandbox.destination, data: a, modified: past)
        try sandbox.write("2024/c.jpg", in: sandbox.destination, data: c, modified: past)
        try sandbox.write("Archives/b-renomme.jpg", in: sandbox.destination, data: b)

        let (analysis, plan) = try await analyze(sandbox, folderContents: true)
        #expect(analysis.contentsRoots == [true])
        #expect(analysis.item("Photos") == nil, "le dossier déposé lui-même n'est pas un élément")
        #expect(analysis.item("a.jpg")?.classification == .identical(.metadata))
        #expect(analysis.item("2024")?.classification == .directory(exists: true))
        #expect(analysis.item("2024/c.jpg")?.classification == .identical(.metadata))
        #expect(analysis.item("b.jpg")?.classification == .presentElsewhere(destinationPath: "Archives/b-renomme.jpg"))
        #expect(analysis.item("nouveau.jpg")?.classification == .new)
        #expect(plan.summary.identicalFiles == 2)
        #expect(analysis.globalIssues.isEmpty)
    }

    @Test("La copie va directement dans la destination, sans sous-dossier, et reprend après plantage")
    func copiesIntoDestinationRoot() async throws {
        let sandbox = try Sandbox(sourceName: "Photos")
        let big = randomData(24_000_000)
        try sandbox.write("rushes/clip.mov", data: big)
        for i in 0..<10 { try sandbox.write("img/\(i).jpg", data: randomData(5_000)) }

        var options = CopyOptions()
        options.useCloning = false
        options.copyFolderContents = true
        let request = AnalysisRequest(sources: [sandbox.source], destination: sandbox.destination, options: options)
        let analysis = try await Analyzer().analyze(request)
        let plan = PlanBuilder.build(analysis)
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan)

        let crashing = try CopyEngine.create(descriptor: descriptor, plan: plan, store: sandbox.store,
                                             configuration: testConfiguration { $0.testHooks.crashAfterBytes = 8_000_000 })
        #expect(await crashing.run().summary.finalState == .interrupted)
        let resumed = try CopyEngine.load(id: descriptor.id, store: sandbox.store, configuration: testConfiguration())
        let report = await resumed.run()

        #expect(report.summary.finalState == .completed)
        #expect(try Data(contentsOf: sandbox.destination.appendingPathComponent("rushes/clip.mov")) == big)
        #expect(FileManager.default.fileExists(atPath: sandbox.destination.appendingPathComponent("img/9.jpg").path))
        #expect(!FileManager.default.fileExists(atPath: sandbox.destination.appendingPathComponent("Photos").path))
        #expect(sandbox.partialFiles().isEmpty)

        // Une nouvelle analyse ne trouve plus rien à copier.
        let (_, again) = try await analyze(sandbox, folderContents: true)
        #expect(again.summary.transferFiles == 0)
    }

    @Test("Copier le contenu d'un dossier dans son dossier parent est permis")
    func contentsIntoParent() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.txt", data: randomData(10))
        var options = CopyOptions()
        options.copyFolderContents = true
        let result = try await Analyzer().analyze(
            AnalysisRequest(sources: [sandbox.source], destination: sandbox.sourceParent, options: options))
        #expect(!result.globalIssues.contains { $0.kind == .destinationInsideSource })

        options.copyFolderContents = false // en mode dossier, ce serait copier le dossier sur lui-même
        let folderMode = try await Analyzer().analyze(
            AnalysisRequest(sources: [sandbox.source], destination: sandbox.sourceParent, options: options))
        #expect(folderMode.globalIssues.contains { $0.kind == .destinationInsideSource })
    }

    @Test("Un fichier déposé seul garde son nom, quel que soit le mode")
    func singleFile() async throws {
        let sandbox = try Sandbox()
        let file = try sandbox.write("seul.txt", data: randomData(10))
        var options = CopyOptions()
        options.copyFolderContents = true
        let result = try await Analyzer().analyze(
            AnalysisRequest(sources: [file], destination: sandbox.destination, options: options))
        #expect(result.contentsRoots == [false])
        #expect(result.item("seul.txt")?.classification == .new)
    }
}
