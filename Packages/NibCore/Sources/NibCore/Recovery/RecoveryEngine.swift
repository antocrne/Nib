import Foundation
import Darwin

/// Erreurs de la récupération.
public enum RecoveryError: Error, Sendable, Equatable {
    case cannotOpen(POSIXFailure)
    case authorizationDenied
    case readFailed(POSIXFailure)
    case writeFailed(POSIXFailure)
    /// Écrire sur le support analysé écraserait les fichiers qu'on cherche à retrouver.
    case destinationOnSource
    case destinationFull

    public var message: String {
        switch self {
        case .cannotOpen(let failure), .readFailed(let failure), .writeFailed(let failure):
            failure.description
        case .authorizationDenied:
            L10n.tr("Reading the disk requires an administrator's authorization.")
        case .destinationOnSource:
            L10n.tr("Choose a destination on another disk: writing to the disk being analyzed would overwrite the files you are trying to recover.")
        case .destinationFull:
            L10n.tr("The destination is full. The files found so far have been kept.")
        }
    }
}


/// Ce qu'on cherche et où l'on écrit ce qu'on trouve.
public struct RecoveryRequest: Sendable {
    /// Dossier où les fichiers retrouvés sont écrits : à leur chemin d'origine quand leur nom
    /// est connu, sinon rangés par type (`Fichiers sans nom/JPG/`…).
    public var destination: URL
    public var categories: Set<RecoveryCategory>
    /// Recopier aussi les fichiers encore présents dans le système de fichiers. Sans effet quand
    /// le système de fichiers est illisible (disque reformaté, autre format) : tout est alors recopié.
    public var includeExistingFiles: Bool

    public init(destination: URL, categories: Set<RecoveryCategory> = Set(RecoveryCategory.allCases),
                includeExistingFiles: Bool = false) {
        self.destination = destination
        self.categories = categories
        self.includeExistingFiles = includeExistingFiles
    }
}

/// Avancement d'une analyse.
public struct RecoveryProgress: Sendable, Equatable {
    public var scannedBytes: Int64
    public var totalBytes: Int64
    public var filesFound: Int
    public var recoveredBytes: Int64

    public var fraction: Double { totalBytes > 0 ? Double(scannedBytes) / Double(totalBytes) : 0 }
}

/// Fichier retrouvé et écrit dans la destination.
public struct RecoveredFile: Sendable, Codable, Equatable, Identifiable {
    /// Chemin relatif à la destination (`DCIM/100CANON/IMG_0001.JPG` ou `Fichiers sans nom/JPG/f0000123.jpg`).
    public var relativePath: String
    public var fileExtension: String
    public var category: RecoveryCategory
    /// Chemin d'origine dans le volume, quand l'entrée de répertoire a été retrouvée.
    public var originalPath: String?
    public var modified: Date?
    /// Position sur le support, en octets.
    public var offset: Int64
    public var length: Int64
    /// Le contenu a été reconnu (sa structure est cohérente). Un fichier d'un type inconnu,
    /// retrouvé par son seul nom, a pu être écrasé après sa suppression.
    public var isVerified: Bool

    public var id: String { relativePath }
}

/// Bilan d'une analyse.
public struct RecoveryReport: Sendable, Codable, Equatable {
    public var sourcePath: String
    public var destination: URL
    public var files: [RecoveredFile]
    /// Systèmes de fichiers lus pour retrouver les noms (« FAT32 « NIKON » »).
    public var fileSystems: [String]
    /// Fichiers encore présents sur le disque, reconnus mais pas recopiés.
    public var skippedExistingFiles: Int
    /// Fichiers supprimés dont le nom a été retrouvé mais dont le contenu est écrasé ou fragmenté.
    public var unrecoverableDeletedFiles: Int
    public var scannedBytes: Int64
    public var totalBytes: Int64
    /// Octets que le support n'a pas pu lire (secteurs défectueux), remplacés par des zéros.
    public var unreadableBytes: Int64
    public var duration: TimeInterval
    public var wasCancelled: Bool
    /// L'analyse s'est arrêtée parce que la destination était pleine.
    public var destinationFilledUp: Bool

    public var recoveredBytes: Int64 { files.reduce(0) { $0 + $1.length } }
}

/// Récupération de fichiers supprimés.
///
/// 1. Les répertoires FAT et exFAT sont lus (`FileSystemIndex`) : noms, dossiers et dates des
///    fichiers supprimés, et position de leur premier cluster.
/// 2. Le support est lu d'un bout à l'autre, secteur par secteur, sans jamais y écrire. À chaque
///    début de secteur, on cherche un en-tête connu (`FileSignature`) ; si la structure du fichier
///    tient, il est recopié sous son nom d'origine s'il est connu, sinon sous un nom tiré de sa position.
///    Cette lecture retrouve aussi les fichiers d'un disque reformaté, dont les répertoires ont disparu.
/// 3. Les fichiers supprimés d'un type inconnu sont recopiés d'après leur entrée de répertoire,
///    si leur premier cluster n'a pas été réattribué.
public enum RecoveryEngine {
    public static func run(
        medium: RecoveryMedium,
        request: RecoveryRequest,
        control: JobControl = JobControl(),
        progress: @escaping @Sendable (RecoveryProgress) -> Void = { _ in }
    ) async throws -> RecoveryReport {
        try await runBlocking {
            let sleepAssertion = SleepAssertion(reason: "Nib : \(medium.path)")
            sleepAssertion.acquire()
            defer { sleepAssertion.release() }
            return try scan(medium: medium, request: request, control: control, progress: progress)
        }
    }

    static func scan(
        medium: RecoveryMedium,
        request: RecoveryRequest,
        control: JobControl,
        progress: @Sendable (RecoveryProgress) -> Void
    ) throws -> RecoveryReport {
        let started = Date()
        let reader = MediumReader(medium: medium)
        let index = FileSystemIndex.build(reader)
        let signatures = FileSignature.allCases.filter { !$0.categories.isDisjoint(with: request.categories) }
        let step = Int64(medium.sectorSize)
        var writer = RecoveryWriter(medium: medium, destination: request.destination, index: index)
        var matched: Set<Int64> = []
        var skippedExisting = 0
        var offset: Int64 = 0
        var lastReport = Date.distantPast
        var cancelled = false
        var destinationFull = false

        func report(force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(lastReport) > 0.2 else { return }
            lastReport = now
            progress(RecoveryProgress(scannedBytes: min(offset, medium.size), totalBytes: medium.size,
                                      filesFound: writer.files.count, recoveredBytes: writer.recoveredBytes))
        }

        do {
            scanning: while offset < medium.size {
                do { try control.checkpoint() } catch { cancelled = true; break }
                guard let page = try reader.page(containing: offset) else { break }
                var local = Int(offset - page.base)
                while local + FileSignature.headerLength <= page.bytes.count {
                    let header = page.bytes[local..<local + FileSignature.headerLength]
                    if let signature = FileSignature.matching(header), signatures.contains(signature),
                       let carved = signature.measure(reader, at: page.base + Int64(local)),
                       request.categories.contains(carved.category) {
                        let record = index.record(matching: carved)
                        var length = carved.length
                        if let record { matched.insert(record.offset) }
                        if let record, !record.isDeleted, !request.includeExistingFiles {
                            skippedExisting += 1
                        } else {
                            length = try writer.write(carved: carved, record: record)
                        }
                        // Reprend au secteur qui suit le fichier : ses données internes (miniatures…)
                        // ne sont pas des fichiers à part.
                        let end = carved.offset + length
                        offset = (end + step - 1) / step * step
                        report()
                        continue scanning
                    }
                    local += Int(step)
                }
                offset = page.base + Int64(page.bytes.count)
                report()
            }

            // Fichiers supprimés d'un type que les signatures ne reconnaissent pas : on se fie au répertoire.
            if !cancelled && request.categories.contains(.other) {
                for record in index.records where record.isDeleted && record.isStartFree && !matched.contains(record.offset)
                    && FileSignature(forExtension: record.fileExtension) == nil
                    && record.offset + record.size <= medium.size {
                    do { try control.checkpoint() } catch { cancelled = true; break }
                    try writer.write(record: record)
                    report()
                }
            }
        } catch RecoveryError.destinationFull {
            destinationFull = true
        }

        let unrecoverable = index.records.filter { record in
            guard record.isDeleted, !matched.contains(record.offset),
                  let signature = FileSignature(forExtension: record.fileExtension)
            else { return false }
            return !signature.categories.isDisjoint(with: request.categories)
        }.count

        report(force: true)
        return RecoveryReport(
            sourcePath: medium.path, destination: request.destination, files: writer.files,
            fileSystems: index.volumes.map { $0.label.isEmpty ? $0.kind : "\($0.kind) « \($0.label) »" },
            skippedExistingFiles: skippedExisting,
            unrecoverableDeletedFiles: cancelled || destinationFull ? 0 : unrecoverable,
            scannedBytes: min(offset, medium.size), totalBytes: medium.size,
            unreadableBytes: medium.unreadableBytes, duration: Date().timeIntervalSince(started),
            wasCancelled: cancelled, destinationFilledUp: destinationFull)
    }
}

/// Écriture des fichiers retrouvés dans la destination.
private struct RecoveryWriter {
    let medium: RecoveryMedium
    let destination: URL
    let index: FileSystemIndex
    var files: [RecoveredFile] = []
    var recoveredBytes: Int64 = 0
    private var usedPaths: Set<String> = []

    init(medium: RecoveryMedium, destination: URL, index: FileSystemIndex) {
        self.medium = medium
        self.destination = destination
        self.index = index
    }

    /// Fichier reconnu par sa signature, sous son nom d'origine s'il est connu.
    /// Renvoie la longueur écrite : celle de l'entrée de répertoire, qui fait foi, quand elle existe.
    mutating func write(carved: CarvedFile, record: FileRecord?) throws -> Int64 {
        if let record, record.offset + record.size <= medium.size {
            try add(offset: carved.offset, length: record.size, relativePath: namedPath(record),
                    fileExtension: record.fileExtension.isEmpty ? carved.fileExtension : record.fileExtension,
                    category: carved.category, record: record, verified: true)
            return record.size
        }
        let folder = L10n.tr("Files Without Names")
        let sector = carved.offset / Int64(medium.sectorSize)
        let name = "f\(String(format: "%010lld", sector)).\(carved.fileExtension)"
        try add(offset: carved.offset, length: carved.length,
                relativePath: "\(folder)/\(carved.fileExtension.uppercased())/\(name)",
                fileExtension: carved.fileExtension, category: carved.category, record: nil, verified: true)
        return carved.length
    }

    /// Fichier d'un type inconnu, retrouvé par sa seule entrée de répertoire.
    mutating func write(record: FileRecord) throws {
        try add(offset: record.offset, length: record.size, relativePath: namedPath(record),
                fileExtension: record.fileExtension, category: .other, record: record, verified: false)
    }

    /// Chemin d'origine, précédé du nom du volume quand le support en a plusieurs.
    /// Un nom déjà pris (fichier supprimé puis recréé, puis supprimé) reçoit un numéro.
    private mutating func namedPath(_ record: FileRecord) -> String {
        var components = record.path.split(separator: "/").map { sanitize(String($0)) }
        if index.volumes.count > 1 {
            let volume = index.volumes[record.volumeIndex]
            components.insert(sanitize(volume.label.isEmpty ? "\(volume.kind) \(record.volumeIndex + 1)" : volume.label), at: 0)
        }
        let path = components.joined(separator: "/")
        var candidate = path
        var number = 2
        while usedPaths.contains(candidate.lowercased()) {
            let ext = (path as NSString).pathExtension
            let stem = (path as NSString).deletingPathExtension
            candidate = ext.isEmpty ? "\(stem) (\(number))" : "\(stem) (\(number)).\(ext)"
            number += 1
        }
        usedPaths.insert(candidate.lowercased())
        return candidate
    }

    private func sanitize(_ component: String) -> String {
        let cleaned = component.map { $0 == "/" || $0 == ":" || $0.asciiValue.map { $0 < 0x20 } == true ? "_" : $0 }
        let name = String(cleaned)
        return name.isEmpty || name == "." || name == ".." ? "_" : name
    }

    private mutating func add(offset: Int64, length: Int64, relativePath: String, fileExtension: String,
                              category: RecoveryCategory, record: FileRecord?, verified: Bool) throws {
        let url = destination.appendingPathComponent(relativePath)
        try copy(offset: offset, length: length, to: url)
        var attributes: [FileAttributeKey: Any] = [:]
        if let modified = record?.modified { attributes[.modificationDate] = modified }
        if let created = record?.created { attributes[.creationDate] = created }
        if !attributes.isEmpty { try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path) }
        files.append(RecoveredFile(relativePath: relativePath, fileExtension: fileExtension, category: category,
                                   originalPath: record?.path, modified: record?.modified,
                                   offset: offset, length: length, isVerified: verified))
        recoveredBytes += length
    }

    /// Recopie `length` octets du support à partir de `offset`.
    private func copy(offset: Int64, length: Int64, to url: URL) throws {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let out = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard out >= 0 else { throw RecoveryError.writeFailed(POSIXFailure.current("open", url.path)) }
        var completed = false
        defer {
            close(out)
            if !completed { unlinkQuietly(url.path) }
        }

        let chunk = 4 << 20
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 4096)
        defer { buffer.deallocate() }
        let sectorSize = Int64(medium.sectorSize)
        let end = offset + length
        var position = offset - offset % sectorSize
        while position < end {
            let count = try medium.read(at: position, into: buffer)
            guard count > 0, let base = buffer.baseAddress else { break }
            let skip = Int(max(0, offset - position))
            let take = max(0, Int(min(Int64(count), end - position)) - skip)
            var written = 0
            while written < take {
                let n = Darwin.write(out, base + skip + written, take - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == ENOSPC || errno == EDQUOT { throw RecoveryError.destinationFull }
                    throw RecoveryError.writeFailed(POSIXFailure.current("write", url.path))
                }
                written += n
            }
            position += Int64(count)
        }
        completed = true
    }
}
