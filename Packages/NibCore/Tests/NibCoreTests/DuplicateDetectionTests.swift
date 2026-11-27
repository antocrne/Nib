import Foundation
import Testing
@testable import NibCore

@Suite("Détection des doublons")
struct DuplicateDetectionTests {
    let past = date("2021-03-04T10:00:00Z")
    let later = date("2023-06-07T12:00:00Z")

    @Test("Fichiers identiques : reconnus par les seules métadonnées, sans lecture")
    func identicalByMetadata() async throws {
        let sandbox = try Sandbox()
        let data = randomData(10_000)
        try sandbox.write("photo.jpg", data: data, modified: past)
        try sandbox.writeDestination("photo.jpg", data: data, modified: past)

        let (analysis, plan) = try await analyze(sandbox)
        #expect(analysis.item("Data/photo.jpg")?.classification == .identical(.metadata))
        #expect(plan.item("Data/photo.jpg")?.skipReason == .identical)
        #expect(plan.summary.transferFiles == 0)
    }

    @Test("Même taille, contenu différent : conflit détecté par le hash partiel")
    func sameSizeDifferentContent() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("doc.txt", data: randomData(50_000), modified: later)
        try sandbox.writeDestination("doc.txt", data: randomData(50_000), modified: past)

        let (analysis, _) = try await analyze(sandbox)
        guard case .conflict(let details)? = analysis.item("Data/doc.txt")?.classification else {
            Testing.Issue.record("conflit attendu"); return
        }
        #expect(details.detectedBy == .partialHash)
        #expect(details.sourceIsNewer)
    }

    @Test("Taille différente : conflit sans aucune lecture")
    func differentSize() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(1_000))
        try sandbox.writeDestination("a.bin", data: randomData(2_000))
        let (analysis, _) = try await analyze(sandbox)
        guard case .conflict(let details)? = analysis.item("Data/a.bin")?.classification else {
            Testing.Issue.record("conflit attendu"); return
        }
        #expect(details.detectedBy == .metadata)
    }

    @Test("Même date et même taille mais contenu différent : seul le mode strict le détecte")
    func strictComparison() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(8_192), modified: past)
        try sandbox.writeDestination("a.bin", data: randomData(8_192), modified: past)

        let (fast, _) = try await analyze(sandbox)
        #expect(fast.item("Data/a.bin")?.classification == .identical(.metadata))

        var options = CopyOptions()
        options.strictComparison = true
        let (strict, _) = try await analyze(sandbox, options: options)
        guard case .conflict(let details)? = strict.item("Data/a.bin")?.classification else {
            Testing.Issue.record("conflit attendu en mode strict"); return
        }
        #expect(details.detectedBy == .partialHash)
    }

    @Test("Gros fichiers : différence hors des blocs échantillonnés → hash complet")
    func largeFiles() async throws {
        let sandbox = try Sandbox()
        let content = randomData(6_000_000)
        var altered = content
        altered[1_500_000] ^= 0x01
        try sandbox.write("video.mov", data: content, modified: later)
        try sandbox.writeDestination("video.mov", data: altered, modified: past)
        // Même contenu, dates différentes (ex. copié par un outil qui ne conserve pas les dates).
        try sandbox.write("archive.zip", data: content, modified: later)
        try sandbox.writeDestination("archive.zip", data: content, modified: past)

        let (analysis, _) = try await analyze(sandbox)
        guard case .conflict(let details)? = analysis.item("Data/video.mov")?.classification else {
            Testing.Issue.record("conflit attendu"); return
        }
        #expect(details.detectedBy == .fullHash)
        #expect(analysis.item("Data/archive.zip")?.classification == .identical(.fullHash))
    }

    @Test("Fichier renommé ou déplacé dans la destination : même contenu retrouvé")
    func renamedFile() async throws {
        let sandbox = try Sandbox()
        let data = randomData(300_000)
        try sandbox.write("2024/IMG_0001.HEIC", data: data)
        try sandbox.writeDestination("Vacances/plage.heic", data: data)
        try sandbox.writeDestination("Vacances/autre.heic", data: randomData(300_000)) // même taille, autre contenu

        let (analysis, plan) = try await analyze(sandbox)
        #expect(analysis.item("Data/2024/IMG_0001.HEIC")?.classification == .presentElsewhere(destinationPath: "Data/Vacances/plage.heic"))
        // Par défaut : copié quand même à son emplacement.
        #expect(plan.item("Data/2024/IMG_0001.HEIC")?.action == .copy)

        let skipping = PlanBuilder.build(analysis, presentElsewherePolicy: .skip)
        #expect(skipping.item("Data/2024/IMG_0001.HEIC")?.skipReason == .presentElsewhere)
    }

    @Test("Fichier source verrouillé : signalé, copié, et la copie reste verrouillée")
    func lockedSource() async throws {
        let sandbox = try Sandbox()
        let data = randomData(20_000)
        let url = try sandbox.write("contrat.pdf", data: data)
        #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)

        let (analysis, plan) = try await analyze(sandbox)
        let issues = analysis.item("Data/contrat.pdf")?.issues ?? []
        #expect(issues.contains { $0.kind == .sourceLocked && $0.severity == .info })
        #expect(plan.item("Data/contrat.pdf")?.action == .copy)

        let (report, _) = try await copy(sandbox)
        #expect(report.summary.finalState == .completed)
        let copied = sandbox.copied("contrat.pdf")
        #expect(try Data(contentsOf: copied) == data)
        #expect(try FileStat.lstat(copied.path).flags & UInt32(UF_IMMUTABLE) != 0)
    }

    @Test("Fichier destination verrouillé : le remplacement est refusé dans le plan")
    func lockedDestination() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.txt", data: randomData(100))
        let target = try sandbox.writeDestination("a.txt", data: randomData(200))
        #expect(chflags(target.path, UInt32(UF_IMMUTABLE)) == 0)

        let (analysis, _) = try await analyze(sandbox)
        #expect(analysis.item("Data/a.txt")?.issues.contains { $0.kind == .destinationLocked } == true)
        let plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: .replace))
        #expect(plan.item("Data/a.txt")?.action == .skip)
        #expect(plan.item("Data/a.txt")?.skipReason == .blocked)
    }

    @Test("Fichier ouvert avec un verrou exclusif : signalé « en cours d'utilisation »")
    func fileInUse() async throws {
        let sandbox = try Sandbox()
        let url = try sandbox.write("base.sqlite", data: randomData(4_096))
        let fd = open(url.path, O_RDONLY | O_EXLOCK)
        #expect(fd >= 0)
        defer { close(fd) }
        let (analysis, _) = try await analyze(sandbox)
        #expect(analysis.item("Data/base.sqlite")?.issues.contains { $0.kind == .fileInUse } == true)
    }

    @Test("Unicode NFD / NFC et casse : même fichier sur une destination insensible")
    func unicodeAndCase() async throws {
        let sandbox = try Sandbox()
        let data = randomData(1_000)
        let nfd = "Cafe\u{0301}.txt"          // « Café » décomposé (HFS+)
        let nfc = "Caf\u{00E9}.txt"           // « Café » composé
        try sandbox.write(nfd, data: data, modified: past)
        try sandbox.writeDestination(nfc, data: data, modified: past)
        try sandbox.write("Photo.JPG", data: data, modified: past)
        try sandbox.writeDestination("photo.jpg", data: data, modified: past)

        let (analysis, _) = try await analyze(sandbox)
        guard !analysis.destinationVolume.isCaseSensitive else { return } // volume de test sensible : non applicable
        #expect(analysis.item("Data/" + nfd)?.classification == .identical(.metadata))
        let photo = analysis.item("Data/Photo.JPG")
        #expect(photo?.classification == .identical(.metadata))
        #expect(photo?.destinationPath == "Data/photo.jpg")
    }
}
