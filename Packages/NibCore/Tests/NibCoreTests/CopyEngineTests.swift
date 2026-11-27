import Foundation
import Darwin
import Testing
@testable import NibCore

@Suite("Moteur de copie", .serialized)
struct CopyEngineTests {
    @Test("Copie complète : contenu, dates, permissions, attributs étendus, liens, vérification")
    func copiesEverything() async throws {
        let sandbox = try Sandbox()
        let modified = date("2020-02-03T04:05:06Z")
        let a = try sandbox.write("a.txt", data: Data("bonjour".utf8), modified: modified)
        #expect(chmod(a.path, 0o640) == 0)
        let tag = Data("rouge".utf8)
        #expect(tag.withUnsafeBytes { setxattr(a.path, "com.nib.test", $0.baseAddress, tag.count, 0, 0) } == 0)
        let b = randomData(300_000)
        try sandbox.write("sub/b.bin", data: b)
        try sandbox.write("sub/deep/c.dat", data: randomData(20_000_000))
        try sandbox.write("vide.txt", data: Data())
        #expect(symlink("sub/b.bin", sandbox.source.appendingPathComponent("lien").path) == 0)

        var options = CopyOptions()
        options.useCloning = false // tester la copie de données, pas le clonage
        options.writeManifest = true
        let (report, _) = try await copy(sandbox, options: options)

        #expect(report.summary.finalState == .completed)
        #expect(report.summary.failedFiles == 0)
        #expect(report.summary.verifiedFiles == 4) // a, b, c, vide (le lien n'a pas de contenu à vérifier)
        #expect(sandbox.partialFiles().isEmpty)

        let copiedA = sandbox.copied("a.txt")
        #expect(try String(contentsOf: copiedA, encoding: .utf8) == "bonjour")
        let stat = try FileStat.lstat(copiedA.path)
        #expect(stat.modificationDate == (try FileStat.lstat(a.path)).modificationDate)
        #expect(stat.mode & 0o777 == 0o640)
        var buffer = [UInt8](repeating: 0, count: 32)
        let length = getxattr(copiedA.path, "com.nib.test", &buffer, buffer.count, 0, 0)
        #expect(length == tag.count)
        #expect(Data(buffer.prefix(max(0, length))) == tag)
        #expect(try Data(contentsOf: sandbox.copied("sub/b.bin")) == b)
        #expect(try readSymlink(sandbox.copied("lien").path) == "sub/b.bin")

        // Manifeste vérifiable avec xxhsum.
        let manifest = try #require(report.summary.manifestPath)
        let lines = try String(contentsOfFile: manifest, encoding: .utf8).split(separator: "\n")
        #expect(lines.contains("\(XXH64.hex(XXH64.hash(b)))  Data/sub/b.bin"))

        // Une nouvelle analyse ne trouve plus rien à copier.
        let (_, plan) = try await analyze(sandbox)
        #expect(plan.summary.transferFiles == 0)
    }

    @Test("Annulation : aucun fichier partiel, les fichiers terminés sont complets")
    func cleanCancel() async throws {
        let sandbox = try Sandbox()
        for i in 0..<5 { try sandbox.write("petit-\(i).txt", data: randomData(1_000)) }
        try sandbox.write("gros/film.mov", data: randomData(48_000_000))

        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 16_000_000 // ~3 s pour le gros fichier
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let engine = try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                                           store: sandbox.store, configuration: testConfiguration())
        let run = Task { await engine.run() }
        #expect(await waitUntil { (try? FileStat.lstat(sandbox.copied("petit-4.txt").path)) != nil })
        try await Task.sleep(nanoseconds: 500_000_000)
        engine.cancel()
        let report = await run.value

        #expect(report.summary.finalState == .cancelled)
        #expect(sandbox.partialFiles().isEmpty, "fichiers temporaires restants : \(sandbox.partialFiles())")
        #expect(!FileManager.default.fileExists(atPath: sandbox.copied("gros/film.mov").path))
        for i in 0..<5 {
            let copied = sandbox.copied("petit-\(i).txt")
            #expect(try Data(contentsOf: copied) == Data(contentsOf: sandbox.source.appendingPathComponent("petit-\(i).txt")))
        }
        #expect(report.items.contains { $0.sourcePath == "Data/gros/film.mov" && $0.outcome == .notProcessed })
    }

    @Test("Reprise après plantage : fichier partiel nettoyé, rien de recopié inutilement")
    func resumeAfterCrash() async throws {
        let sandbox = try Sandbox()
        for i in 0..<20 { try sandbox.write("docs/\(i).txt", data: randomData(10_000)) }
        let big = randomData(32_000_000)
        try sandbox.write("rushes/clip.mov", data: big)

        var options = CopyOptions()
        options.useCloning = false
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan)

        // Session 1 : « plantage » au milieu du gros fichier (aucun nettoyage, journal non vidé).
        let crashing = try CopyEngine.create(descriptor: descriptor, plan: plan, store: sandbox.store,
                                             configuration: testConfiguration { $0.testHooks.crashAfterBytes = 10_000_000 })
        let first = await crashing.run()
        #expect(first.summary.finalState == .interrupted)
        #expect(!sandbox.partialFiles().isEmpty, "le plantage doit laisser un fichier partiel")
        #expect(!FileManager.default.fileExists(atPath: sandbox.copied("rushes/clip.mov").path),
                "un fichier incomplet ne doit jamais apparaître sous son vrai nom")
        let inodesBefore = (0..<20).compactMap { i in inode(sandbox.copied("docs/\(i).txt")).map { (i, $0) } }

        // Session 2 : rechargement depuis le disque, comme après un redémarrage.
        let resumed = try CopyEngine.load(id: descriptor.id, store: sandbox.store, configuration: testConfiguration())
        let second = await resumed.run()
        #expect(second.summary.finalState == .completed)
        #expect(second.summary.verifiedFiles == 21)
        #expect(sandbox.partialFiles().isEmpty)
        #expect(try Data(contentsOf: sandbox.copied("rushes/clip.mov")) == big)
        for (i, before) in inodesBefore {
            #expect(inode(sandbox.copied("docs/\(i).txt")) == before, "docs/\(i).txt ne doit pas être recopié")
        }
    }

    @Test("Destination débranchée puis rebranchée : la copie attend puis reprend seule")
    func volumeDisconnection() async throws {
        let sandbox = try Sandbox()
        for i in 0..<10 { try sandbox.write("f\(i).bin", data: randomData(2_000_000)) }

        var options = CopyOptions()
        options.useCloning = false
        options.speedLimit = 8_000_000 // ~2,5 s au total
        let (analysis, plan) = try await analyze(sandbox, options: options)
        let states = Locked<[JobState]>([])
        // Sans bookmark : un dossier déplacé joue le rôle d'un volume débranché.
        let engine = try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                                           store: sandbox.store,
                                           configuration: testConfiguration { $0.testHooks.ignoreBookmarks = true }) { event in
            if case .state(_, let state, _) = event { states.withLock { $0.append(state) } }
        }
        let run = Task { await engine.run() }

        // « Débranchement » : la destination disparaît.
        #expect(await waitUntil { (try? FileStat.lstat(sandbox.copied("f1.bin").path)) != nil })
        let away = sandbox.root.appendingPathComponent("dst-away")
        try FileManager.default.moveItem(at: sandbox.destination, to: away)
        #expect(await waitUntil { states.current.contains(.waitingForVolume) })
        #expect(!FileManager.default.fileExists(atPath: sandbox.destination.path), "la racine ne doit pas être recréée")

        // « Rebranchement ».
        try FileManager.default.moveItem(at: away, to: sandbox.destination)
        let report = await run.value

        #expect(report.summary.finalState == .completed)
        #expect(report.summary.failedFiles == 0)
        #expect(sandbox.partialFiles().isEmpty)
        for i in 0..<10 {
            #expect(try Data(contentsOf: sandbox.copied("f\(i).bin"))
                    == Data(contentsOf: sandbox.source.appendingPathComponent("f\(i).bin")))
        }
    }

    @Test("Un fichier apparu dans la destination après l'analyse n'est jamais écrasé")
    func neverOverwritesUnexpectedFile() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.txt", data: Data("source".utf8))
        let (analysis, plan) = try await analyze(sandbox)
        #expect(plan.item("Data/a.txt")?.action == .copy)

        try sandbox.writeDestination("a.txt", data: Data("apparu entre-temps".utf8))
        let engine = try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                                           store: sandbox.store, configuration: testConfiguration())
        let report = await engine.run()

        #expect(report.summary.finalState == .completedWithErrors)
        #expect(report.items.first { $0.sourcePath == "Data/a.txt" }?.outcome == .failed)
        #expect(try String(contentsOf: sandbox.copied("a.txt"), encoding: .utf8) == "apparu entre-temps")
    }

    @Test("Vérification : une copie corrompue est détectée et recopiée")
    func verificationRepairsCorruption() async throws {
        let sandbox = try Sandbox()
        let data = randomData(500_000)
        try sandbox.write("precieux.raw", data: data)

        var options = CopyOptions()
        options.useCloning = false
        let target = sandbox.copied("precieux.raw")
        let configuration = testConfiguration {
            $0.testHooks.beforeVerification = {
                // Corruption silencieuse d'un octet, comme un support défaillant.
                guard let handle = try? FileHandle(forUpdating: target) else { return }
                try? handle.seek(toOffset: 1_000)
                handle.write(Data([data[1_000] ^ 0xFF]))
                try? handle.close()
            }
        }
        let (report, engine) = try await copy(sandbox, options: options, configuration: configuration)

        #expect(report.summary.finalState == .completed)
        #expect(report.summary.verifiedFiles == 1)
        #expect(try Data(contentsOf: target) == data)
        // Le journal prouve que la corruption a bien été détectée avant la recopie.
        let slot = try #require(engine.items.firstIndex { $0.sourcePath == "Data/precieux.raw" })
        let journal = JournalWriter.read(url: sandbox.store.journalURL(engine.id)).filter { $0.i == slot }
        #expect(journal.map(\.s) == [.done, .verificationFailed, .pending, .done, .verified])
    }

    @Test("Remplacement confirmé : l'ancienne version est remplacée atomiquement")
    func replaceConflict() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.txt", data: Data("nouvelle version".utf8))
        try sandbox.writeDestination("a.txt", data: Data("ancienne".utf8))
        let (analysis, _) = try await analyze(sandbox)
        let plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: .replace))
        let engine = try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                                           store: sandbox.store, configuration: testConfiguration())
        let report = await engine.run()
        #expect(report.summary.finalState == .completed)
        #expect(try String(contentsOf: sandbox.copied("a.txt"), encoding: .utf8) == "nouvelle version")
    }

    @Test("Clonage APFS quand source et destination sont sur le même volume")
    func cloning() async throws {
        let sandbox = try Sandbox()
        let data = randomData(5_000_000)
        try sandbox.write("clone-moi.bin", data: data)
        let (report, _) = try await copy(sandbox)
        let volume = try VolumeInfo.inspect(sandbox.destination)
        #expect(report.summary.finalState == .completed)
        #expect(try Data(contentsOf: sandbox.copied("clone-moi.bin")) == data)
        if volume.supportsCloning {
            #expect(report.summary.clonedFiles == 1)
        }
    }

    @Test("File d'attente : deux tâches sur le même disque s'exécutent l'une après l'autre")
    func queueRunsJobs() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.bin", data: randomData(100_000))
        let other = try Sandbox(sourceName: "Autre")
        try other.write("b.bin", data: randomData(100_000))

        let queue = JobQueue(store: sandbox.store, history: HistoryStore(baseURL: sandbox.state.appendingPathComponent("History")),
                             configuration: testConfiguration())
        let finished = Locked<[JobReport]>([])
        let maxRunning = Locked(0)
        await queue.setObservers(onChange: { entries in
            let running = entries.filter { $0.state == .running || $0.state == .verifying }.count
            maxRunning.withLock { $0 = max($0, running) }
        }, onFinish: { report, _ in finished.withLock { $0.append(report) } })

        let (a1, p1) = try await analyze(sandbox)
        let request = AnalysisRequest(sources: [other.source], destination: sandbox.destination)
        let a2 = try await Analyzer().analyze(request)
        try await queue.enqueue(analysis: a1, plan: p1)
        try await queue.enqueue(analysis: a2, plan: PlanBuilder.build(a2))

        #expect(await waitUntil { finished.current.count == 2 })
        #expect(finished.current.allSatisfy { $0.summary.finalState == .completed })
        #expect(maxRunning.current == 1)
    }
}
