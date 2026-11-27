import Foundation
import Darwin

/// État d'un élément pendant l'exécution.
enum ItemStatus: String, Codable, Sendable {
    case pending
    /// Copié (ou dossier créé) et renommé à sa place définitive.
    case done
    case failed
    case verified
    case verificationFailed
}

/// Ligne du journal : dernier état connu d'un élément. Clés courtes, le journal peut
/// contenir des millions de lignes.
struct JournalEntry: Codable, Sendable, Equatable {
    /// Identifiant de l'élément dans le plan.
    var i: Int
    var s: ItemStatus
    /// Empreinte de la source calculée pendant la copie.
    var h: String?
    /// Nombre de tentatives.
    var a: Int?
    /// Message d'erreur.
    var e: String?
    /// Erreur transitoire (sera réessayée).
    var t: Bool?
    /// Copié par clonage APFS.
    var c: Bool?
    /// Avertissements (métadonnées partiellement conservées…).
    var w: [String]?
}

/// Journal en ajout seul (JSON Lines), vidé sur disque au plus toutes les secondes.
///
/// Pourquoi un journal en ajout seul plutôt qu'une base : chaque écriture est indépendante,
/// une ligne tronquée par un plantage est simplement ignorée à la relecture, et le format
/// reste lisible pour le diagnostic. Perdre la dernière seconde après un plantage
/// est sans danger : la reprise revérifie ces éléments (voir `CopyEngine.reconcile`).
final class JournalWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let fd: Int32
    private var buffer = Data()
    private var lastFlush = ProcessInfo.processInfo.systemUptime
    private var closed = false
    private let encoder = JSONEncoder()

    init(url: URL) throws {
        fd = open(url.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw POSIXFailure.current("open", url.path) }
        // Une ligne tronquée par un plantage : on la termine, sinon elle absorberait la suivante.
        var last: UInt8 = 0
        let size = lseek(fd, 0, SEEK_END)
        if size > 0, pread(fd, &last, 1, size - 1) == 1, last != 0x0A {
            buffer.append(0x0A)
        }
    }

    func append(_ entry: JournalEntry) {
        guard let line = try? encoder.encode(entry) else { return }
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        buffer.append(line)
        buffer.append(0x0A)
        let now = ProcessInfo.processInfo.systemUptime
        if buffer.count >= 256 * 1024 || now - lastFlush >= 1 {
            flushLocked(sync: true)
        }
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        flushLocked(sync: true)
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        flushLocked(sync: true)
        closed = true
        Darwin.close(fd)
    }

    /// Simule un plantage : les écritures en mémoire sont perdues (tests).
    func abandon() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        buffer.removeAll()
        closed = true
        Darwin.close(fd)
    }

    private func flushLocked(sync: Bool) {
        guard !buffer.isEmpty, !closed else { return }
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 { if errno == EINTR { continue }; break }
                offset += n
            }
        }
        buffer.removeAll(keepingCapacity: true)
        if sync { fsync(fd) }
        lastFlush = ProcessInfo.processInfo.systemUptime
    }

    deinit { close() }

    /// Relit un journal. Les lignes illisibles (dernière ligne tronquée) sont ignorées.
    static func read(url: URL) -> [JournalEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(JournalEntry.self, from: Data($0)) }
    }
}
