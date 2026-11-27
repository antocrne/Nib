import Foundation
import Darwin
@testable import NibCore

/// Arborescence temporaire isolée : `<tmp>/src/Data` (source) et `<tmp>/dst` (destination).
final class Sandbox: @unchecked Sendable {
    let root: URL
    let sourceParent: URL
    let source: URL
    let destination: URL
    let state: URL

    init(sourceName: String = "Data") throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NibTests-\(UUID().uuidString)", isDirectory: true)
        sourceParent = root.appendingPathComponent("src", isDirectory: true)
        source = sourceParent.appendingPathComponent(sourceName, isDirectory: true)
        destination = root.appendingPathComponent("dst", isDirectory: true)
        state = root.appendingPathComponent("state", isDirectory: true)
        for url in [source, destination, state] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    deinit {
        // Déverrouille tout avant suppression (tests de fichiers verrouillés).
        if let enumerator = FileManager.default.enumerator(atPath: root.path) {
            while let relative = enumerator.nextObject() as? String {
                _ = lchflags(root.appendingPathComponent(relative).path, 0)
            }
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// Chemin dans la destination, sous le dossier copié (`dst/Data/...`).
    func copied(_ relative: String) -> URL {
        destination.appendingPathComponent(source.lastPathComponent).appendingPathComponent(relative)
    }

    @discardableResult
    func write(_ relative: String, in base: URL? = nil, data: Data, modified: Date? = nil) throws -> URL {
        let url = (base ?? source).appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    /// Écrit dans `dst/Data/...` (le dossier qui recevra la copie).
    @discardableResult
    func writeDestination(_ relative: String, data: Data, modified: Date? = nil) throws -> URL {
        try write(relative, in: destination.appendingPathComponent(source.lastPathComponent), data: data, modified: modified)
    }

    func partialFiles() -> [String] {
        let enumerator = FileManager.default.enumerator(atPath: destination.path)
        var result: [String] = []
        while let path = enumerator?.nextObject() as? String {
            if ExclusionRules.isInternalTemporary((path as NSString).lastPathComponent) { result.append(path) }
        }
        return result
    }

    var store: JobStore { JobStore(baseURL: state.appendingPathComponent("Jobs")) }
}

func randomData(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
    return data
}

func date(_ string: String) -> Date {
    ISO8601DateFormatter().date(from: string)!
}

func inode(_ url: URL) -> UInt64? {
    (try? FileStat.lstat(url.path))?.inode
}

/// Image disque montée pour la durée d'un test : un vrai système de fichiers, et un support
/// dont on peut modifier les octets derrière le dos du système.
final class DiskImage: @unchecked Sendable {
    let file: URL
    let mountPoint: URL
    private let directory: URL

    /// `nil` si `hdiutil` n'est pas disponible : le test concerné est alors sans objet.
    init?(fileSystem: String) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("NibImage-\(UUID().uuidString)", isDirectory: true)
        file = directory.appendingPathComponent("volume.dmg")
        mountPoint = directory.appendingPathComponent("mnt", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        } catch { return nil }
        let name = fileSystem.contains("FAT") ? "NIBTEST" : "NibTest"
        guard Self.hdiutil(["create", "-size", "128m", "-fs", fileSystem, "-volname", name, "-ov", file.path]),
              Self.hdiutil(["attach", file.path, "-nobrowse", "-mountpoint", mountPoint.path])
        else {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    /// Démonte le volume en gardant l'image, pour la lire ensuite comme un disque brut.
    func unmount() -> Bool {
        Self.hdiutil(["detach", mountPoint.path])
    }

    func detach() {
        _ = Self.hdiutil(["detach", mountPoint.path, "-force"])
        try? FileManager.default.removeItem(at: directory)
    }

    /// Écrase des octets du fichier repéré par `marker`, directement dans l'image.
    /// Attend que les données y soient parvenues.
    func corrupt(marker: Data, offsetAfterMarker: Int, byteCount: Int) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let image = try? Data(contentsOf: file, options: .alwaysMapped),
               let range = image.range(of: marker),
               let handle = try? FileHandle(forUpdating: file) {
                defer { try? handle.close() }
                try? handle.seek(toOffset: UInt64(range.lowerBound + offsetAfterMarker))
                handle.write(Data(repeating: 0xFF, count: byteCount))
                return true
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    private static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// Analyse + plan avec les options données.
/// Par défaut en mode « dossier » (`dst/Data/...`) ; `folderContents: true` pour le mode « contenu » (`dst/...`).
func analyze(_ sandbox: Sandbox, options: CopyOptions = CopyOptions(), folderContents: Bool = false,
             decisions: ConflictDecisions? = nil) async throws -> (AnalysisResult, CopyPlan) {
    var options = options
    options.copyFolderContents = folderContents
    let result = try await Analyzer().analyze(
        AnalysisRequest(sources: [sandbox.source], destination: sandbox.destination, options: options))
    return (result, PlanBuilder.build(result, decisions: decisions))
}

/// Réglages rapides pour les tests.
func testConfiguration(_ configure: (inout EngineConfiguration) -> Void = { _ in }) -> EngineConfiguration {
    var configuration = EngineConfiguration()
    configuration.retryBaseDelay = 0.05
    configuration.volumePollInterval = 0.1
    configuration.progressInterval = 0.05
    configure(&configuration)
    return configuration
}

/// Analyse, crée la tâche et l'exécute.
func copy(_ sandbox: Sandbox, options: CopyOptions = CopyOptions(), folderContents: Bool = false,
          configuration: EngineConfiguration = testConfiguration()) async throws -> (JobReport, CopyEngine) {
    let (analysis, plan) = try await analyze(sandbox, options: options, folderContents: folderContents)
    let engine = try CopyEngine.create(descriptor: .make(analysis: analysis, plan: plan), plan: plan,
                                       store: sandbox.store, configuration: configuration)
    return (await engine.run(), engine)
}

extension AnalysisResult {
    func item(_ relativePath: String) -> AnalyzedItem? {
        items.first { $0.source.relativePath == relativePath }
    }
}

extension CopyPlan {
    func item(_ sourcePath: String) -> PlanItem? {
        items.first { $0.sourcePath == sourcePath }
    }
}

/// Attend qu'une condition devienne vraie (avec délai maximal).
func waitUntil(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}
