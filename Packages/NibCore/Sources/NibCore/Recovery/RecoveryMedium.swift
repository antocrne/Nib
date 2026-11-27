import Foundation
import Darwin

/// Support analysé par la récupération : disque brut (`/dev/rdiskN`) ou image disque.
///
/// Un disque brut n'accepte que des lectures alignées sur ses secteurs : `read` les exige,
/// et `MediumReader` aligne pour les lectures quelconques. Un secteur illisible (EIO) est
/// remplacé par des zéros et compté, sans arrêter l'analyse.
public final class RecoveryMedium: @unchecked Sendable {
    public let path: String
    public let size: Int64
    public let sectorSize: Int
    private let fd: Int32
    private let unreadable = Locked<Int64>(0)

    /// Ouvre une image disque (`.dmg` brut, `.img`, `.iso`…) en lecture seule.
    public convenience init(imageAt url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw RecoveryError.cannotOpen(POSIXFailure.current("open", url.path)) }
        try self.init(descriptor: fd, path: url.path)
    }

    /// Prend possession de `descriptor` (fermé avec le support).
    init(descriptor: Int32, path: String) throws {
        fd = descriptor
        self.path = path
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let failure = POSIXFailure.current("fstat", path)
            close(fd)
            throw RecoveryError.cannotOpen(failure)
        }
        let type = st.st_mode & S_IFMT
        if type == S_IFCHR || type == S_IFBLK {
            var blockSize: UInt32 = 0
            var blockCount: UInt64 = 0
            guard ioctl(fd, DiskIOCTL.getBlockSize, &blockSize) == 0,
                  ioctl(fd, DiskIOCTL.getBlockCount, &blockCount) == 0, blockSize > 0
            else {
                let failure = POSIXFailure.current("ioctl", path)
                close(fd)
                throw RecoveryError.cannotOpen(failure)
            }
            sectorSize = Int(blockSize)
            size = Int64(blockCount) * Int64(blockSize)
        } else {
            sectorSize = 512
            size = Int64(st.st_size)
        }
        // Lecture séquentielle de bout en bout : inutile de garder les pages en cache.
        _ = fcntl(fd, F_NOCACHE, 1)
    }

    deinit { close(fd) }

    /// Octets remplacés par des zéros parce que le support ne pouvait pas les lire.
    public var unreadableBytes: Int64 { unreadable.current }

    /// Lit `buffer.count` octets à `offset` (tous deux multiples de `sectorSize`, sauf en fin de support).
    /// Renvoie le nombre d'octets lus (moins en fin de support). Une zone illisible est relue
    /// secteur par secteur, et chaque secteur perdu vaut des zéros.
    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let wanted = Int(min(Int64(buffer.count), max(0, size - offset)))
        guard wanted > 0, let base = buffer.baseAddress else { return 0 }
        if try readFully(base, count: wanted, at: offset) { return wanted }

        var done = 0
        while done < wanted {
            let count = min(sectorSize, wanted - done)
            if try !readFully(base + done, count: count, at: offset + Int64(done)) {
                memset(base + done, 0, count)
                unreadable.withLock { $0 += Int64(count) }
            }
            done += count
        }
        return wanted
    }

    /// `false` si le support signale une erreur de lecture (secteur défectueux).
    private func readFully(_ base: UnsafeMutableRawPointer, count: Int, at offset: Int64) throws -> Bool {
        var done = 0
        while done < count {
            let n = pread(fd, base + done, count - done, offset + Int64(done))
            if n > 0 { done += n; continue }
            if n == 0 { memset(base + done, 0, count - done); return true }
            if errno == EINTR { continue }
            if errno == EIO || errno == ENXIO { return false }
            throw RecoveryError.readFailed(POSIXFailure.current("pread", path))
        }
        return true
    }
}

/// Requêtes `ioctl` de `<sys/disk.h>`, que Swift n'importe pas (macros `_IOR`).
private enum DiskIOCTL {
    /// `_IOR('d', 24, uint32_t)`
    static let getBlockSize: UInt = 0x4004_6418
    /// `_IOR('d', 25, uint64_t)`
    static let getBlockCount: UInt = 0x4008_6419
}

/// Lecture à n'importe quelle position, par pages alignées gardées en cache.
/// Utilisé depuis un seul thread : celui de l'analyse.
final class MediumReader {
    static let pageSize = 1 << 20
    private static let maxPages = 32

    let medium: RecoveryMedium
    private var pages: [Int64: [UInt8]] = [:]
    private var order: [Int64] = []

    init(medium: RecoveryMedium) {
        self.medium = medium
    }

    var size: Int64 { medium.size }

    /// Page qui contient `offset` : son contenu et la position de son premier octet.
    func page(containing offset: Int64) throws -> (bytes: [UInt8], base: Int64)? {
        guard offset >= 0, offset < medium.size else { return nil }
        let base = offset - offset % Int64(Self.pageSize)
        if let bytes = pages[base] { return (bytes, base) }
        var bytes = [UInt8](repeating: 0, count: Self.pageSize)
        let count = try bytes.withUnsafeMutableBytes { try medium.read(at: base, into: $0) }
        if count < bytes.count { bytes.removeLast(bytes.count - count) }
        pages[base] = bytes
        order.append(base)
        if order.count > Self.maxPages { pages[order.removeFirst()] = nil }
        return (bytes, base)
    }

    func byte(at offset: Int64) -> UInt8? {
        guard let page = try? page(containing: offset) else { return nil }
        return page.bytes[Int(offset - page.base)]
    }

    /// `count` octets à `offset`, ou `nil` s'ils dépassent la fin du support.
    func bytes(at offset: Int64, count: Int) -> [UInt8]? {
        guard count >= 0, offset >= 0, offset + Int64(count) <= medium.size else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(count)
        var position = offset
        while result.count < count {
            guard let page = try? page(containing: position) else { return nil }
            let start = Int(position - page.base)
            let take = min(count - result.count, page.bytes.count - start)
            result.append(contentsOf: page.bytes[start..<start + take])
            position += Int64(take)
        }
        return result
    }

    func matches(_ pattern: [UInt8], at offset: Int64) -> Bool {
        bytes(at: offset, count: pattern.count) == pattern
    }

    func uint16(at offset: Int64, bigEndian: Bool) -> UInt16? {
        guard let b = bytes(at: offset, count: 2) else { return nil }
        return bigEndian ? UInt16(b[0]) << 8 | UInt16(b[1]) : UInt16(b[1]) << 8 | UInt16(b[0])
    }

    func uint32(at offset: Int64, bigEndian: Bool) -> UInt32? {
        guard let b = bytes(at: offset, count: 4) else { return nil }
        let value = b.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return bigEndian ? value : value.byteSwapped
    }

    func uint64(at offset: Int64, bigEndian: Bool) -> UInt64? {
        guard let b = bytes(at: offset, count: 8) else { return nil }
        let value = b.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return bigEndian ? value : value.byteSwapped
    }

    /// Parcourt les octets de `from` à `limit` (exclu) page par page ; `body` renvoie l'indice
    /// trouvé dans la tranche reçue, ou `nil` pour continuer. Renvoie la position absolue trouvée.
    func scan(from: Int64, limit: Int64, _ body: (ArraySlice<UInt8>) -> Int?) -> Int64? {
        var position = from
        let end = min(limit, medium.size)
        while position < end {
            guard let page = try? page(containing: position) else { return nil }
            let start = Int(position - page.base)
            let stop = min(page.bytes.count, start + Int(min(Int64(Int.max), end - position)))
            if let index = body(page.bytes[start..<stop]) { return page.base + Int64(index) }
            position = page.base + Int64(stop)
        }
        return nil
    }

    /// Première occurrence de `pattern` entre `from` et `limit`, y compris à cheval sur deux pages.
    func firstIndex(of pattern: [UInt8], from: Int64, limit: Int64) -> Int64? {
        guard let first = pattern.first else { return nil }
        var position = from
        while let candidate = scan(from: position, limit: limit, { $0.firstIndex(of: first) }) {
            if candidate + Int64(pattern.count) > limit { return nil }
            if matches(pattern, at: candidate) { return candidate }
            position = candidate + 1
        }
        return nil
    }
}
