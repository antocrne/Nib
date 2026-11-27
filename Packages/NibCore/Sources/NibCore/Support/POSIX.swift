import Foundation
import Darwin

/// Constantes absentes ou mal importées par Swift.
enum FileFlags {
    /// `SF_DATALESS` (sys/stat.h) : fichier iCloud/File Provider dont le contenu n'est pas sur le disque.
    static let dataless: UInt32 = 0x4000_0000
    static let userImmutable = UInt32(UF_IMMUTABLE)
    static let systemImmutable = UInt32(SF_IMMUTABLE)
    static let userAppend = UInt32(UF_APPEND)
    static let systemAppend = UInt32(SF_APPEND)
    static let hidden = UInt32(UF_HIDDEN)
    static let noDump = UInt32(UF_NODUMP)
    /// Drapeaux qu'on reporte nous-mêmes sur une copie dont on a écrit les données.
    static let preservedOnDataCopy: UInt32 = hidden | noDump
    static let anyImmutable: UInt32 = userImmutable | systemImmutable | userAppend | systemAppend
}

/// Erreur POSIX : code errno, opération et chemin concernés.
public struct POSIXFailure: Error, Sendable, Equatable, CustomStringConvertible {
    public let code: Int32
    public let operation: String
    public let path: String

    public init(code: Int32, operation: String, path: String) {
        self.code = code
        self.operation = operation
        self.path = path
    }

    /// Construit l'erreur à partir de `errno`.
    static func current(_ operation: String, _ path: String) -> POSIXFailure {
        POSIXFailure(code: errno, operation: operation, path: path)
    }

    public var description: String {
        L10n.tr("\(operation) “\(path)”: \(String(cString: strerror(code))) (errno \(String(code)))")
    }

    /// Erreurs qui méritent une nouvelle tentative (réseau instable, disque occupé…).
    public var isTransient: Bool {
        [EIO, ETIMEDOUT, EAGAIN, EBUSY, EINTR, ENETDOWN, ENETUNREACH, ENETRESET, ECONNABORTED,
         ECONNRESET, EHOSTDOWN, EHOSTUNREACH, ENXIO, ENODEV, ESTALE, EDEADLK].contains(code)
    }

    /// Destination pleine : on met la tâche en pause plutôt que d'échouer fichier par fichier.
    public var isOutOfSpace: Bool { code == ENOSPC || code == EDQUOT }
}

/// Instantané `lstat` utile au moteur.
struct FileStat: Sendable {
    let size: Int64
    let mode: mode_t
    let flags: UInt32
    let inode: UInt64
    let device: Int32
    let modification: timespec
    let access: timespec
    let creation: timespec

    init(_ st: stat) {
        size = Int64(st.st_size)
        mode = st.st_mode
        flags = st.st_flags
        inode = UInt64(st.st_ino)
        device = st.st_dev
        modification = st.st_mtimespec
        access = st.st_atimespec
        creation = st.st_birthtimespec
    }

    static func lstat(_ path: String) throws -> FileStat {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { throw POSIXFailure.current("lstat", path) }
        return FileStat(st)
    }

    static func fstat(_ fd: Int32, path: String) throws -> FileStat {
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else { throw POSIXFailure.current("fstat", path) }
        return FileStat(st)
    }

    var fileType: mode_t { mode & S_IFMT }
    var isRegularFile: Bool { fileType == S_IFREG }
    var isDirectory: Bool { fileType == S_IFDIR }
    var isSymlink: Bool { fileType == S_IFLNK }
    var isDataless: Bool { flags & FileFlags.dataless != 0 }
    var isLocked: Bool { flags & FileFlags.anyImmutable != 0 }
    var modificationDate: Date { modification.date }
    var creationDate: Date { creation.date }

    /// Même taille et même date de modification à la nanoseconde près.
    func sameContentSignature(as other: FileStat) -> Bool {
        size == other.size
            && modification.tv_sec == other.modification.tv_sec
            && modification.tv_nsec == other.modification.tv_nsec
    }
}

extension timespec {
    var date: Date {
        Date(timeIntervalSince1970: TimeInterval(tv_sec) + TimeInterval(tv_nsec) / 1_000_000_000)
    }
}

/// Convertit un tableau C de taille fixe (ex. `f_mntonname`) en `String`.
func stringFromCTuple<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let chars = raw.bindMemory(to: CChar.self)
        guard let base = chars.baseAddress else { return "" }
        let length = chars.firstIndex(of: 0) ?? chars.count
        return String(decoding: UnsafeRawBufferPointer(start: base, count: length), as: UTF8.self)
    }
}

/// `readlink` sans suivre le lien.
func readSymlink(_ path: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let length = readlink(path, &buffer, buffer.count - 1)
    guard length >= 0 else { throw POSIXFailure.current("readlink", path) }
    return String(decoding: buffer[0..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// Supprime un fichier en ignorant les erreurs (utilisé pour les fichiers temporaires).
func unlinkQuietly(_ path: String) {
    _ = Darwin.unlink(path)
}
