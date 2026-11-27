import Foundation
import Testing
@testable import NibCore

@Suite("Plan, conflits et règles des systèmes de fichiers")
struct PlanAndRulesTests {
    @Test("Conflit « garder les deux » : nom unique à la Finder")
    func keepBoth() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("rapport.pdf", data: randomData(100))
        try sandbox.writeDestination("rapport.pdf", data: randomData(200))
        try sandbox.writeDestination("rapport 2.pdf", data: randomData(300))

        let (analysis, _) = try await analyze(sandbox)
        let plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: .keepBoth))
        let item = try #require(plan.item("Data/rapport.pdf"))
        #expect(item.action == .copy)
        #expect(item.destinationPath == "Data/rapport 3.pdf")
    }

    @Test("Conflit « garder le plus récent » et règle fichier par fichier")
    func keepNewerAndOverrides() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("new.txt", data: randomData(10), modified: date("2024-01-01T00:00:00Z"))
        try sandbox.writeDestination("new.txt", data: randomData(20), modified: date("2020-01-01T00:00:00Z"))
        try sandbox.write("old.txt", data: randomData(10), modified: date("2020-01-01T00:00:00Z"))
        try sandbox.writeDestination("old.txt", data: randomData(20), modified: date("2024-01-01T00:00:00Z"))

        let (analysis, _) = try await analyze(sandbox)
        let plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: .keepNewer))
        #expect(plan.item("Data/new.txt")?.action == .replace)
        #expect(plan.item("Data/old.txt")?.skipReason == .olderThanDestination)

        let overridden = PlanBuilder.build(analysis, decisions: ConflictDecisions(
            defaultPolicy: .skip, overrides: ["Data/old.txt": .replace]))
        #expect(overridden.item("Data/new.txt")?.skipReason == .conflictSkipped)
        #expect(overridden.item("Data/old.txt")?.action == .replace)
        #expect(overridden.summary.filesToReplace == 1)
    }

    @Test("Espace insuffisant : problème bloquant global")
    func insufficientSpace() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("big.bin", data: randomData(2_000_000))
        let (analysis, _) = try await analyze(sandbox)
        var volume = analysis.destinationVolume
        volume.availableCapacity = 1_000_000
        let starved = AnalysisResult(
            request: analysis.request, sourceVolumes: analysis.sourceVolumes, destinationVolume: volume,
            items: analysis.items, globalIssues: analysis.globalIssues, scanIssues: analysis.scanIssues,
            ioProfile: analysis.ioProfile, cloneableRoots: [false], contentsRoots: analysis.contentsRoots,
            throughput: analysis.throughput,
            duration: 0, destinationKeys: analysis.destinationKeys)
        let plan = PlanBuilder.build(starved)
        #expect(plan.globalIssues.first?.kind == .insufficientSpace)
        #expect(!plan.canStart)
    }

    @Test("La destination à l'intérieur de la source est refusée")
    func destinationInsideSource() async throws {
        let sandbox = try Sandbox()
        try sandbox.write("a.txt", data: randomData(10))
        let inner = sandbox.source.appendingPathComponent("backup")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let result = try await Analyzer().analyze(AnalysisRequest(sources: [sandbox.source], destination: inner))
        #expect(result.globalIssues.contains { $0.kind == .destinationInsideSource })
    }

    @Test("exFAT / FAT : caractères interdits, noms réservés, limite de 4 Go")
    func fileSystemRules() {
        let problems = FileSystemRules.validate(name: "Q1: bilan?.xlsx", family: .exfat)
        #expect(problems.first?.kind == .invalidCharacters)
        #expect(problems.first?.severity == .blocking)
        #expect(problems.first?.suggestedName == "Q1_ bilan_.xlsx")
        // Aucun problème sur APFS.
        #expect(FileSystemRules.validate(name: "Q1: bilan?.xlsx", family: .apfs).isEmpty)
        // SMB : avertissement seulement (macOS remappe ces caractères).
        #expect(FileSystemRules.validate(name: "a:b", family: .smb).first?.severity == .warning)
        #expect(FileSystemRules.validate(name: "CON.txt", family: .exfat).contains { $0.kind == .reservedName })
        #expect(FileSystemRules.validate(name: "notes. ", family: .fat).contains { $0.kind == .trailingSpaceOrDot })
        #expect(FileSystemRules.validate(name: String(repeating: "é", count: 200), family: .apfs).contains { $0.kind == .nameTooLong })
        #expect(FileSystemRules.exceedsMaxFileSize(5_000_000_000, family: .fat))
        #expect(!FileSystemRules.exceedsMaxFileSize(5_000_000_000, family: .exfat))
    }

    @Test("Renommage automatique d'un dossier : son contenu suit")
    func renamedDirectoryChildrenFollow() {
        let renamed = ["Data/Q1: bilan": "Data/Q1_ bilan"]
        #expect(PlanBuilder.rewrite("Data/Q1: bilan/x/y.txt", with: renamed) == "Data/Q1_ bilan/x/y.txt")
        #expect(PlanBuilder.rewrite("Data/autre/y.txt", with: renamed) == "Data/autre/y.txt")
    }

    @Test("Règles d'exclusion")
    func exclusions() {
        let rules = ExclusionRules(patterns: ExclusionRules.defaultPatterns + ["node_modules/", "Projet/build/*", "*.tmp"])
        #expect(rules.isExcluded(name: ".DS_Store", relativePath: "Data/.DS_Store", isDirectory: false))
        #expect(rules.isExcluded(name: "._photo.jpg", relativePath: "Data/._photo.jpg", isDirectory: false))
        #expect(rules.isExcluded(name: "node_modules", relativePath: "Data/node_modules", isDirectory: true))
        #expect(!rules.isExcluded(name: "node_modules", relativePath: "Data/node_modules", isDirectory: false))
        #expect(rules.isExcluded(name: "x.o", relativePath: "Projet/build/x.o", isDirectory: false))
        #expect(rules.isExcluded(name: "CACHE.TMP", relativePath: "Data/CACHE.TMP", isDirectory: false))
        #expect(!rules.isExcluded(name: "photo.jpg", relativePath: "Data/photo.jpg", isDirectory: false))
        // Fichiers temporaires internes : toujours exclus, même sans règle.
        #expect(ExclusionRules.none.isExcluded(name: ".smartcopy-ab12cd34-7.partial", relativePath: ".smartcopy-ab12cd34-7.partial", isDirectory: false))
        #expect(ExclusionRules.none.isExcluded(name: ".nib-ab12cd34-7.partial", relativePath: "x", isDirectory: false))
    }

    @Test("Les fichiers exclus n'apparaissent pas dans l'analyse")
    func excludedFilesAreIgnored() async throws {
        let sandbox = try Sandbox()
        try sandbox.write(".DS_Store", data: randomData(10))
        try sandbox.write("keep.txt", data: randomData(10))
        let (analysis, _) = try await analyze(sandbox)
        #expect(analysis.item("Data/.DS_Store") == nil)
        #expect(analysis.item("Data/keep.txt") != nil)
    }

    @Test("Export CSV : échappement et neutralisation des formules")
    func csvEscaping() {
        #expect(ReportExporter.escape("a,b") == "\"a,b\"")
        #expect(ReportExporter.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(ReportExporter.escape("=SUM(A1)") == "'=SUM(A1)")
    }

    @Test("Journal : une dernière ligne tronquée par un plantage est ignorée")
    func truncatedJournal() throws {
        let sandbox = try Sandbox()
        let url = sandbox.state.appendingPathComponent("journal.jsonl")
        let writer = try JournalWriter(url: url)
        writer.append(JournalEntry(i: 0, s: .done, h: "abc"))
        writer.append(JournalEntry(i: 1, s: .failed, e: "boom", t: true))
        writer.close()
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(Data("{\"i\":2,\"s\":\"do".utf8))
        try handle.close()

        let entries = JournalWriter.read(url: url)
        #expect(entries.count == 2)
        #expect(entries[0] == JournalEntry(i: 0, s: .done, h: "abc"))
        #expect(entries[1].t == true)
    }

    @Test("Options : décodage tolérant des réglages d'une ancienne version")
    func optionsBackwardCompatible() throws {
        let decoded = try JSONDecoder().decode(CopyOptions.self, from: Data(#"{"verifyAfterCopy": false}"#.utf8))
        #expect(decoded.verifyAfterCopy == false)
        #expect(decoded.hashAlgorithm == .xxh64)
        #expect(decoded.exclusions == .standard)
    }
}
