import Foundation
import Darwin
import Testing
@testable import NibCore

private func makeEngine(_ sandbox: Sandbox, _ analysis: AnalysisResult, _ plan: CopyPlan,
                        configuration: EngineConfiguration = testConfiguration(),
                        events: @escaping @Sendable (JobEvent) -> Void = { _ in }) throws -> CopyEngine {
    try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                          store: sandbox.store, configuration: configuration, events: events)
}

/// Exécute la tâche ; si elle ne finit pas à temps, l'annule et le signale au lieu de bloquer les tests.
private func runWithTimeout(_ job: CopyEngine, seconds: TimeInterval = 20) async -> JobReport {
    let finished = Locked(false)
    let run = Task { () -> JobReport in
        let report = await job.run()
        finished.withLock { $0 = true }
        return report
    }
    let inTime = await waitUntil(timeout: seconds) { finished.current }
    if !inTime { job.cancel() }
    let report = await run.value
    #expect(inTime, "la tâche ne s'est pas terminée : état \(job.state)")
    return report
}

@Suite("Non-régression : intégrité", .serialized)
struct IntegrityRegressionTests {
    @Test("La vérification relit le support, pas le cache, même pour un petit fichier",
          arguments: ["HFS+", "APFS", "ExFAT"])
    func verificationReadsTheMedium(fileSystem: String) throws {
        guard let image = DiskImage(fileSystem: fileSystem) else { return }
        defer { image.detach() }
        let marker = Data("NIB-CORRUPTION-TEST-MARKER-0123456789".utf8)
        var content = Data()
        while content.count < 1_048_576 { content.append(marker) }
        let path = image.mountPoint.appendingPathComponent("petit.bin").path

        // Écrit comme FileCopier pour un fichier de moins de 16 Mo : avec cache, puis fsync.
        let fd = open(path, O_WRONLY | O_CREAT, 0o644)
        #expect(content.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == content.count)
        #expect(fsync(fd) == 0)
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)
        let intact = try FileHasher.fullHash(path: path, algorithm: .xxh64)

        guard image.corrupt(marker: marker, offsetAfterMarker: 4_096, byteCount: 65_536) else {
            Issue.record("données introuvables dans l'image \(fileSystem)")
            return
        }
        let reread = try FileHasher.fullHash(path: path, algorithm: .xxh64, forceNoCache: true)
        #expect(reread != intact, "la corruption du support n'a pas été vue (\(fileSystem))")
    }

    @Test("Une recopie interrompue par une perte de volume est menée à son terme")
    func repairSurvivesVolumeLoss() async throws {
        let sandbox = try Sandbox()
        let data = randomData(8_000_000)
        try sandbox.write("precieux.raw", data: data)
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 16_000_000
        let target = sandbox.copied("precieux.raw")
        let destination = sandbox.destination
        let away = sandbox.root.appendingPathComponent("dst-away")
        let moved = Locked(false), corrupted = Locked(false)
        let configuration = testConfiguration {
            $0.testHooks.ignoreBookmarks = true
            $0.testHooks.beforeVerification = {
                corrupted.withLock { $0 = true }
                guard let handle = try? FileHandle(forUpdating: target) else { return }
                try? handle.seek(toOffset: 1_000)
                handle.write(Data([data[1_000] ^ 0xFF]))
                try? handle.close()
            }
            $0.testHooks.onBytes = { total in
                guard total > 12_000_000, corrupted.current else { return }
                let isFirst = moved.withLock { value -> Bool in defer { value = true }; return !value }
                guard isFirst else { return }
                try? FileManager.default.moveItem(at: destination, to: away)
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    try? FileManager.default.moveItem(at: away, to: destination)
                }
            }
        }
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let report = await runWithTimeout(try makeEngine(sandbox, analysis, plan, configuration: configuration), seconds: 30)
        #expect(moved.current, "le scénario doit avoir débranché le volume pendant la recopie")
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.verifiedFiles == 1)
        #expect(try Data(contentsOf: target) == data)
    }

    @Test("Un fichier verrouillé dont la vérification échoue est réparé et reste verrouillé")
    func repairsLockedFile() async throws {
        let sandbox = try Sandbox()
        let data = randomData(100_000)
        let source = try sandbox.write("verrou.bin", data: data)
        #expect(chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
        var options = CopyOptions()
        options.useCloning = false
        let target = sandbox.copied("verrou.bin")
        let configuration = testConfiguration {
            $0.testHooks.beforeVerification = {
                chflags(target.path, 0)
                if let handle = try? FileHandle(forUpdating: target) {
                    try? handle.seek(toOffset: 10)
                    handle.write(Data([data[10] ^ 0xFF]))
                    try? handle.close()
                }
                chflags(target.path, UInt32(UF_IMMUTABLE))
            }
        }
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let report = await makeEngineAndRun(sandbox, analysis, plan, configuration)
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.verifiedFiles == 1)
        #expect(try Data(contentsOf: target) == data)
        #expect((try FileStat.lstat(target.path)).flags & UInt32(UF_IMMUTABLE) != 0)
    }

    private func makeEngineAndRun(_ sandbox: Sandbox, _ analysis: AnalysisResult, _ plan: CopyPlan,
                                  _ configuration: EngineConfiguration) async -> JobReport {
        guard let job = try? makeEngine(sandbox, analysis, plan, configuration: configuration) else {
            Issue.record("création de la tâche impossible")
            return JobReport(summary: JobReportSummary(
                id: UUID(), name: "", isDryRun: false, finalState: .failed, startedAt: Date(), finishedAt: Date(),
                sources: [], destination: ""), items: [])
        }
        return await runWithTimeout(job)
    }

    @Test("Des éléments non copiés empêchent d'annoncer une réussite")
    func blockedItemsAreProblems() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("ok.txt", data: randomData(1_000))
        let hidden = try sandbox.write("secret/illisible.txt", data: randomData(1_000))
        let denied = try sandbox.write("refuse.txt", data: randomData(1_000))
        chmod(denied.path, 0)
        chmod(hidden.deletingLastPathComponent().path, 0)
        defer {
            chmod(hidden.deletingLastPathComponent().path, 0o755)
            chmod(denied.path, 0o644)
        }
        let (analysis, plan) = try await analyze(sandbox)
        #expect(analysis.item("Data/refuse.txt")?.issues.contains { $0.kind == .permissionDenied } == true)

        let report = await runWithTimeout(try makeEngine(sandbox, analysis, plan))
        #expect(report.summary.finalState == .completedWithErrors)
        #expect(report.summary.copiedFiles == 1)
        #expect(report.summary.blockedFiles == 2)
        #expect(report.summary.problemCount == 2)
        #expect(Set(report.failures.map(\.sourcePath)) == ["Data/secret", "Data/refuse.txt"])
    }

    @Test("Les problèmes du parcours figurent dans le rapport, même après une reprise")
    func scanIssuesReachTheReport() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("ok.txt", data: randomData(1_000))
        let (analysis, analyzedPlan) = try await analyze(sandbox)
        var plan = analyzedPlan
        plan.scanIssues = [
            Issue(kind: .unreadable, severity: .blocking, path: "Data/perdu", detail: "I/O error"),
            Issue(kind: .unsupportedFileType, severity: .blocking, path: "Data/socket"),
            Issue(kind: .permissionDenied, severity: .warning, path: "Data/cote-destination"),
        ]
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan)
        _ = try CopyEngine.create(descriptor: descriptor, plan: plan, store: sandbox.store, configuration: testConfiguration())
        let report = await runWithTimeout(try CopyEngine.load(id: descriptor.id, store: sandbox.store, configuration: testConfiguration()))

        #expect(report.summary.finalState == .completedWithErrors)
        #expect(report.summary.blockedFiles == 1)
        #expect(report.failures.map(\.sourcePath) == ["Data/perdu"])
        // Une socket n'est pas copiable, mais ce n'est pas un échec : elle est simplement citée.
        #expect(report.items.contains { $0.sourcePath == "Data/socket" && $0.skipReason == nil })
    }

    @Test("Les fichiers exclus par les règles sont signalés")
    func exclusionsAreReported() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("garde.txt", data: randomData(10))
        try sandbox.write("notes.swp", data: randomData(10))
        try sandbox.write("~$rapport.docx", data: randomData(10))
        let (analysis, plan) = try await analyze(sandbox)
        #expect(analysis.excludedItems == 2)
        #expect(plan.summary.excludedItems == 2)
        #expect(plan.canStart)
        let issue = try #require(plan.globalIssues.first { $0.kind == .excludedByRules })
        #expect(issue.severity == .info)
        #expect(issue.detail?.contains("notes.swp") == true)

        let report = await runWithTimeout(try makeEngine(sandbox, analysis, plan))
        #expect(report.summary.finalState == .completed, "une exclusion n'est pas un échec")
        #expect(report.summary.excludedItems == 2)
    }
}

@Suite("Non-régression : dossiers et sources", .serialized)
struct SourcesRegressionTests {
    @Test("Deux dossiers déposés qui contiennent le même sous-dossier fusionnent")
    func sharedSubfolderMerges() async throws {
        let sandbox = try Sandbox()
        let a = sandbox.root.appendingPathComponent("src/A"), b = sandbox.root.appendingPathComponent("src/B")
        try sandbox.write("Raw/a1.jpg", in: a, data: randomData(1_000))
        try sandbox.write("Raw/a2.jpg", in: a, data: randomData(1_000))
        try sandbox.write("Raw/Sous/b1.jpg", in: b, data: randomData(1_000))
        try sandbox.write("seul.txt", in: a, data: randomData(10))
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [a, b], destination: sandbox.destination))
        let plan = PlanBuilder.build(analysis)
        #expect(plan.summary.blocked == 0)
        #expect(plan.summary.filesToCopy == 4)

        let report = await runWithTimeout(try makeEngine(sandbox, analysis, plan))
        #expect(report.summary.finalState == .completed)
        for path in ["Raw/a1.jpg", "Raw/a2.jpg", "Raw/Sous/b1.jpg", "seul.txt"] {
            #expect(FileManager.default.fileExists(atPath: sandbox.destination.appendingPathComponent(path).path), "\(path)")
        }
    }

    @Test("Le même fichier dans deux dossiers déposés ne bloque que ce fichier")
    func sameFileNameOnlyBlocksThatFile() async throws {
        let sandbox = try Sandbox()
        let a = sandbox.root.appendingPathComponent("src/A"), b = sandbox.root.appendingPathComponent("src/B")
        try sandbox.write("Raw/commun.jpg", in: a, data: randomData(1_000))
        try sandbox.write("Raw/commun.jpg", in: b, data: randomData(1_000))
        try sandbox.write("Raw/autre.jpg", in: b, data: randomData(1_000))
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [a, b], destination: sandbox.destination))
        let plan = PlanBuilder.build(analysis)
        #expect(plan.summary.blocked == 1)
        #expect(plan.summary.filesToCopy == 2)
    }

    @Test("Une source déjà copiée puis déplacée n'arrête pas la tâche")
    func removedSourceAfterCopy() async throws {
        let sandbox = try Sandbox()
        let first = try sandbox.write("un.txt", data: randomData(1_000))
        let second = try sandbox.write("deux.txt", data: randomData(1_000))
        var options = CopyOptions()
        options.useCloning = false
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [first, second], destination: sandbox.destination, options: options))
        let plan = PlanBuilder.build(analysis)
        let states = Locked<[JobState]>([])
        let configuration = testConfiguration { $0.testHooks.beforeVerification = { unlink(second.path) } }
        let job = try makeEngine(sandbox, analysis, plan, configuration: configuration) { event in
            if case .state(_, let state, _) = event { states.withLock { $0.append(state) } }
        }
        let report = await runWithTimeout(job)
        #expect(!states.current.contains(.waitingForVolume))
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.verifiedFiles == 2)
    }

    @Test("Une source disparue avant sa copie échoue seule, sans bloquer le lot")
    func removedSourceBeforeCopy() async throws {
        let sandbox = try Sandbox()
        let first = try sandbox.write("un.txt", data: randomData(1_000))
        let second = try sandbox.write("deux.txt", data: randomData(1_000))
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [first, second], destination: sandbox.destination))
        let plan = PlanBuilder.build(analysis)
        unlink(second.path)
        let report = await runWithTimeout(try makeEngine(sandbox, analysis, plan))
        #expect(report.summary.finalState == .completedWithErrors)
        #expect(report.summary.failedFiles == 1)
        #expect(FileManager.default.fileExists(atPath: sandbox.destination.appendingPathComponent("un.txt").path))
    }

    @Test("Ancre : suit un renommage, distingue un élément disparu d'un volume absent")
    func anchorResolution() throws {
        let sandbox = try Sandbox()
        let folder = sandbox.root.appendingPathComponent("avant")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let anchor = VolumeAnchor(url: folder)
        #expect(anchor.isVolumeMounted())

        let renamed = sandbox.root.appendingPathComponent("apres")
        try FileManager.default.moveItem(at: folder, to: renamed)
        #expect(anchor.resolve()?.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)
        #expect(anchor.resolve(useBookmark: false) == nil)

        try FileManager.default.removeItem(at: renamed)
        #expect(anchor.resolve() == nil)
        #expect(anchor.isVolumeMounted(), "le volume reste monté : c'est l'élément qui a disparu")
    }

    @Test("Ancre : un élément envoyé à la corbeille n'est pas suivi")
    func anchorIgnoresTrash() throws {
        let sandbox = try Sandbox()
        let folder = sandbox.root.appendingPathComponent(".Trash/avant")
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = sandbox.root.appendingPathComponent("dossier")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
        let anchor = VolumeAnchor(url: original)
        try FileManager.default.moveItem(at: original, to: folder)
        #expect(anchor.resolve() == nil)
    }

    @Test("Destination renommée pendant la copie : la tâche la suit")
    func destinationRenamedDuringCopy() async throws {
        let sandbox = try Sandbox()
        for i in 0..<6 { try sandbox.write("f\(i).bin", data: randomData(2_000_000)) }
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let job = try makeEngine(sandbox, analysis, plan)
        let run = Task { await job.run() }
        #expect(await waitUntil { (try? FileStat.lstat(sandbox.copied("f0.bin").path)) != nil })
        let renamed = sandbox.root.appendingPathComponent("dst-renomme")
        try FileManager.default.moveItem(at: sandbox.destination, to: renamed)
        #expect(await waitUntil(timeout: 30) { job.state.isFinal })
        let report = await run.value
        #expect(report.summary.finalState == .completed)
        for i in 0..<6 {
            #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("Data/f\(i).bin").path))
        }
    }

    @Test("Destination supprimée : la tâche le dit, et ne la recrée pas")
    func destinationDeleted() async throws {
        let sandbox = try Sandbox()
        for i in 0..<6 { try sandbox.write("f\(i).bin", data: randomData(2_000_000)) }
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let messages = Locked<[String]>([])
        let job = try makeEngine(sandbox, analysis, plan) { event in
            if case .state(_, .waitingForVolume, let message?) = event { messages.withLock { $0.append(message) } }
        }
        let run = Task { await job.run() }
        #expect(await waitUntil { (try? FileStat.lstat(sandbox.copied("f0.bin").path)) != nil })
        try FileManager.default.removeItem(at: sandbox.destination)
        #expect(await waitUntil { job.state == .waitingForVolume })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!FileManager.default.fileExists(atPath: sandbox.destination.path), "la racine ne doit jamais être recréée")
        #expect(messages.current.contains { $0.contains("destination") || $0.contains("Destination") })
        job.cancel()
        _ = await run.value
    }

    @Test("Une destination qui est un lien symbolique désigne son dossier")
    func destinationSymlink() async throws {
        let sandbox = try Sandbox()
        let bytes = randomData(1_000)
        let modified = date("2020-02-03T04:05:06Z")
        try sandbox.write("a.txt", data: bytes, modified: modified)
        let real = sandbox.root.appendingPathComponent("vrai")
        try sandbox.write("a.txt", in: real, data: bytes, modified: modified)
        let link = sandbox.root.appendingPathComponent("raccourci")
        #expect(symlink(real.path, link.path) == 0)
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [sandbox.source], destination: link))
        let plan = PlanBuilder.build(analysis)
        #expect(plan.summary.identicalFiles == 1)
        #expect(plan.summary.filesToCopy == 0)
    }
}

@Suite("Non-régression : reprise", .serialized)
struct ResumeRegressionTests {
    @Test("Reprise après plantage hors APFS : les fichiers complets ne deviennent pas des erreurs",
          arguments: ["ExFAT", "MS-DOS FAT32"])
    func resumeOnCoarseTimestamps(fileSystem: String) async throws {
        guard let image = DiskImage(fileSystem: fileSystem) else { return }
        defer { image.detach() }
        let sandbox = try Sandbox()
        let destination = image.mountPoint.appendingPathComponent("audit")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for i in 0..<5 { try sandbox.write("petit\(i).txt", data: randomData(1_000)) }
        try sandbox.write("gros.bin", data: randomData(32_000_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 64_000_000
        let analysis = try await Analyzer().analyze(AnalysisRequest(sources: [sandbox.source], destination: destination, options: options))
        let plan = PlanBuilder.build(analysis)
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan)
        let crashing = try CopyEngine.create(descriptor: descriptor, plan: plan, store: sandbox.store,
                                             configuration: testConfiguration { $0.testHooks.crashAfterBytes = 24_000_000 })
        _ = await crashing.run()
        let present = try FileManager.default.contentsOfDirectory(atPath: destination.path).filter { $0.hasPrefix("petit") }
        #expect(!present.isEmpty, "le scénario doit laisser des fichiers complets non journalisés")

        let report = await runWithTimeout(try CopyEngine.load(id: descriptor.id, store: sandbox.store, configuration: testConfiguration()), seconds: 60)
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.failedFiles == 0)
    }

    @Test("Reprise après plantage : un lien déjà en place n'est pas une erreur")
    func symlinkAfterCrash() async throws {
        let sandbox = try Sandbox()
        #expect(symlink("cible", sandbox.source.appendingPathComponent("lien").path) == 0)
        try sandbox.write("gros.bin", data: randomData(32_000_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 64_000_000
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan)
        let crashing = try CopyEngine.create(descriptor: descriptor, plan: plan, store: sandbox.store,
                                             configuration: testConfiguration { $0.testHooks.crashAfterBytes = 24_000_000 })
        _ = await crashing.run()
        #expect((try? readSymlink(sandbox.copied("lien").path)) == "cible")

        let report = await runWithTimeout(try CopyEngine.load(id: descriptor.id, store: sandbox.store, configuration: testConfiguration()))
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.failedFiles == 0)
    }

    @Test("Quitter pendant une copie : l'état est enregistré et la reprise ne perd rien")
    func quitThenResume() async throws {
        let sandbox = try Sandbox()
        for i in 0..<5 { try sandbox.write("petit\(i).txt", data: randomData(1_000)) }
        try sandbox.write("gros.bin", data: randomData(32_000_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000
        let history = HistoryStore(baseURL: sandbox.state.appendingPathComponent("History"))
        let queue = JobQueue(store: sandbox.store, history: history, configuration: testConfiguration())
        await queue.setObservers(onChange: { _ in }, onFinish: { _, _ in })
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let id = try await queue.enqueue(analysis: analysis, plan: plan)
        #expect(await waitUntil { (try? FileStat.lstat(sandbox.copied("petit4.txt").path)) != nil })

        await queue.prepareForTermination()
        let journal = JournalWriter.read(url: sandbox.store.journalURL(id))
        #expect(journal.filter { $0.s == .done }.count >= 5, "les fichiers terminés doivent être journalisés")
        #expect(try sandbox.store.loadRecord(id).state == .paused)

        // Second lancement : la progression déjà acquise s'affiche, la tâche se termine.
        let resumed = try CopyEngine.load(id: id, store: sandbox.store, configuration: testConfiguration())
        #expect(resumed.currentProgress().completedFiles >= 5)
        let report = await runWithTimeout(resumed, seconds: 30)
        #expect(report.summary.finalState == .completed)
        #expect(report.summary.failedFiles == 0)
        await queue.cancel(id) // libère le moteur de la première session, resté en pause
    }

    @Test("Une ligne tronquée du journal ne fait pas perdre la suivante")
    func journalAfterTruncatedLine() throws {
        let sandbox = try Sandbox()
        let url = sandbox.root.appendingPathComponent("journal.jsonl")
        try Data("{\"i\":0,\"s\":\"done\"}\n{\"i\":1,\"s\":\"do".utf8).write(to: url)
        let writer = try JournalWriter(url: url)
        writer.append(JournalEntry(i: 2, s: .done))
        writer.append(JournalEntry(i: 3, s: .done))
        writer.close()
        #expect(JournalWriter.read(url: url).map(\.i) == [0, 2, 3])
    }
}

@Suite("Non-régression : file d'attente et estimations", .serialized)
struct QueueRegressionTests {
    private func makeQueue(_ sandbox: Sandbox, throughput: ThroughputStore? = nil) -> JobQueue {
        JobQueue(store: sandbox.store, history: HistoryStore(baseURL: sandbox.state.appendingPathComponent("History")),
                 throughput: throughput, configuration: testConfiguration())
    }

    @Test("Une tâche en pause laisse passer la suivante sur le même disque")
    func pausedJobDoesNotBlock() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(32_000_000))
        let other = try Sandbox(sourceName: "Autre")
        try other.write("b.bin", data: randomData(1_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000
        let queue = makeQueue(sandbox)
        let finished = Locked<[UUID]>([])
        await queue.setObservers(onChange: { _ in }, onFinish: { report, _ in finished.withLock { $0.append(report.summary.id) } })
        let (first, firstPlan) = try await analyze(sandbox, options: options)
        let id = try await queue.enqueue(analysis: first, plan: firstPlan)
        let second = try await Analyzer().analyze(AnalysisRequest(sources: [other.source], destination: sandbox.destination))
        let secondID = try await queue.enqueue(analysis: second, plan: PlanBuilder.build(second))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(finished.current.isEmpty, "la seconde tâche attend tant que la première travaille")

        await queue.pause(id)
        #expect(await waitUntil { finished.current.contains(secondID) })
        await queue.cancel(id)
        #expect(await waitUntil { finished.current.contains(id) })
    }

    @Test("La priorité survit à un redémarrage")
    func priorityIsPersisted() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(32_000_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000
        let queue = makeQueue(sandbox)
        let done = Locked(false)
        await queue.setObservers(onChange: { _ in }, onFinish: { _, _ in done.withLock { $0 = true } })
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let id = try await queue.enqueue(analysis: analysis, plan: plan)
        await queue.setPriority(id, priority: 3)
        #expect(try sandbox.store.loadRecord(id).descriptor.priority == 3)
        await queue.cancel(id)
        #expect(await waitUntil { done.current })
    }

    @Test("Un clone n'est ni haché, ni compté dans le débit du volume")
    func cloneIsNotHashedNorMeasured() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("gros.bin", data: randomData(200_000_000))
        guard try VolumeInfo.inspect(sandbox.destination).supportsCloning else { return }
        let throughput = ThroughputStore(fileURL: sandbox.root.appendingPathComponent("throughput.json"))
        let queue = makeQueue(sandbox, throughput: throughput)
        let reports = Locked<[JobReport]>([])
        await queue.setObservers(onChange: { _ in }, onFinish: { report, _ in reports.withLock { $0.append(report) } })
        let (analysis, plan) = try await analyze(sandbox)
        try await queue.enqueue(analysis: analysis, plan: plan)
        #expect(await waitUntil { reports.current.count == 1 })
        let report = try #require(reports.current.first)
        #expect(report.summary.clonedFiles == 1)
        #expect(report.items.first { $0.size > 0 }?.hash == nil)
        #expect(report.summary.measuredCopyBytes == 0)
        #expect(!throughput.sample(for: analysis.destinationVolume).isMeasured)
    }

    @Test("Le manifeste contient aussi les clones")
    func manifestIncludesClones() async throws {
        let sandbox = try Sandbox()
        let data = randomData(100_000)
        try sandbox.write("clone.bin", data: data)
        guard try VolumeInfo.inspect(sandbox.destination).supportsCloning else { return }
        var options = CopyOptions()
        options.writeManifest = true
        let (report, _) = try await copy(sandbox, options: options)
        let manifest = try String(contentsOfFile: try #require(report.summary.manifestPath), encoding: .utf8)
        #expect(manifest.contains("\(XXH64.hex(XXH64.hash(data)))  Data/clone.bin"))
    }

    @Test("La durée estimée compte la vérification")
    func estimateIncludesVerification() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(1_000_000))
        var options = CopyOptions()
        options.useCloning = false
        let (_, withVerification) = try await analyze(sandbox, options: options)
        options.verifyAfterCopy = false
        let (_, withoutVerification) = try await analyze(sandbox, options: options)
        #expect(withVerification.summary.estimatedDuration > withoutVerification.summary.estimatedDuration)
    }

    @Test("Disque dur : un seul flux, y compris vers un autre disque")
    func hardDiskProfileIsSequential() {
        let profile = IOProfile.make(source: .hdd, destination: .ssd)
        #expect(profile.sequential)
        #expect(profile.smallFileConcurrency == 1)
        #expect(profile.largeFileConcurrency == 1)
    }

    @Test("Les temporaires orphelins sont nettoyés, ceux d'une tâche à reprendre conservés")
    func staleTemporaries() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("gros.bin", data: randomData(32_000_000))
        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 64_000_000

        // Une tâche interrompue, à reprendre : son fichier temporaire doit rester.
        let (firstAnalysis, firstPlan) = try await analyze(sandbox, options: options)
        let descriptor = JobDescriptor.make(analysis: firstAnalysis, plan: firstPlan)
        let crashing = try CopyEngine.create(descriptor: descriptor, plan: firstPlan, store: sandbox.store,
                                             configuration: testConfiguration { $0.testHooks.crashAfterBytes = 8_000_000 })
        _ = await crashing.run()
        let kept = try #require(sandbox.partialFiles().first)

        // Un orphelin, et un fichier de l'ancien nom de l'app.
        let folder = sandbox.destination.appendingPathComponent("Data")
        let orphan = folder.appendingPathComponent(".nib-deadbeef-1.partial")
        let legacy = folder.appendingPathComponent(".smartcopy-deadbeef-1.partial")
        try Data("orphelin".utf8).write(to: orphan)
        try Data("ancien".utf8).write(to: legacy)
        // Un fichier de l'utilisateur au nom proche n'est jamais touché.
        let userFile = folder.appendingPathComponent(".nib-notes.txt")
        try Data("à garder".utf8).write(to: userFile)

        let queue = makeQueue(sandbox)
        await queue.setObservers(onChange: { _ in }, onFinish: { _, _ in })
        try sandbox.write("petit.txt", data: randomData(10))
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let id = try await queue.enqueue(analysis: analysis, plan: plan)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: userFile.path))
        #expect(FileManager.default.fileExists(atPath: sandbox.destination.appendingPathComponent(kept).path))
        await queue.cancel(id)
    }
}

@Suite("Non-régression : noms et problèmes")
struct NamesRegressionTests {
    @Test("Un nom trop long et invalide est corrigé sur les deux points")
    func suggestedNameFixesEverything() throws {
        let name = "a:b" + String(repeating: "x", count: 300) + ".txt"
        let problems = FileSystemRules.validate(name: name, family: .exfat)
        let fixed = try #require(problems.compactMap(\.suggestedName).last)
        #expect(FileSystemRules.validate(name: fixed, family: .exfat).isEmpty)
    }

    @Test("« Garder les deux » ne propose pas le nom d'un autre élément de la copie")
    func keepBothAvoidsOtherItems() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("foo", data: Data("source foo".utf8))
        try sandbox.write("foo 2", data: Data("source foo 2".utf8))
        try sandbox.writeDestination("foo", data: Data("autre contenu".utf8))
        let (analysis, _) = try await analyze(sandbox)
        let plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: .keepBoth))
        let destinations = plan.items.filter(\.isTransfer).map(\.destinationPath)
        #expect(Set(destinations) == ["Data/foo 2", "Data/foo 3"])
    }

    @Test("Deux problèmes distincts ont des identifiants distincts")
    func issueIdentifiersAreDistinct() {
        let a = Issue(kind: .permissionDenied, severity: .warning, path: "x")
        let b = Issue(kind: .permissionDenied, severity: .blocking, path: "x")
        #expect(a.id != b.id)
    }

    @Test("Un rapport enregistré par une version précédente reste lisible")
    func oldReportsStayReadable() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"x","isDryRun":false,"finalState":"completed",
         "startedAt":"2024-01-01T00:00:00Z","finishedAt":"2024-01-01T00:00:01Z","sources":[],"destination":"",
         "copiedFiles":1,"copiedBytes":1,"createdDirectories":0,"skippedFiles":0,"failedFiles":0,
         "verifiedFiles":1,"verificationFailures":0,"clonedFiles":0,"activeDuration":1}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let summary = try decoder.decode(JobReportSummary.self, from: Data(json.utf8))
        #expect(summary.problemCount == 0)
        #expect(summary.blockedFiles == nil)
    }
}
