import Foundation
import Darwin

/// Calcul d'empreintes de fichiers : partielle (début + milieu + fin) ou complète.
enum FileHasher {
    /// Taille de chacun des trois blocs du hash partiel.
    static let partialBlockSize = 64 * 1024
    /// Au-delà de cette taille, lecture sans cache (évite de polluer la mémoire
    /// et garantit qu'une vérification relit vraiment le support).
    static let noCacheThreshold: Int64 = 16 * 1024 * 1024

    /// Un hash partiel couvre tout le fichier si celui-ci tient dans les trois blocs.
    static func partialCoversWholeFile(size: Int64) -> Bool {
        size <= Int64(partialBlockSize * 3)
    }

    /// Empreinte XXH64 de la taille + 3 blocs (début, milieu, fin).
    /// Coût constant (≤ 192 Kio lus), quel que soit la taille du fichier.
    static func partialHash(path: String, size: Int64) throws -> String {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXFailure.current("open", path) }
        defer { close(fd) }

        var hasher = XXH64()
        withUnsafeBytes(of: size.littleEndian) { hasher.update($0) }

        let block = partialBlockSize
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 16)
        defer { buffer.deallocate() }

        let offsets: [Int64]
        if partialCoversWholeFile(size: size) {
            offsets = stride(from: 0, to: size, by: block).map { $0 }
        } else {
            offsets = [0, size / 2 - Int64(block / 2), size - Int64(block)]
        }

        for offset in offsets {
            let wanted = Int(min(Int64(block), size - offset))
            var got = 0
            while got < wanted {
                let n = pread(fd, buffer + got, wanted - got, off_t(offset) + off_t(got))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIXFailure.current("pread", path)
                }
                if n == 0 { break } // fichier raccourci entre-temps
                got += n
            }
            hasher.update(UnsafeRawBufferPointer(start: buffer, count: got))
        }
        return XXH64.hex(hasher.digest())
    }

    /// Empreinte complète en streaming.
    /// - Parameters:
    ///   - checkpoint: appelé entre deux blocs (pause / annulation).
    ///   - onBytes: progression.
    static func fullHash(
        path: String,
        algorithm: HashAlgorithm,
        bufferSize: Int = 1 << 20,
        forceNoCache: Bool = false,
        checkpoint: (() throws -> Void)? = nil,
        onBytes: ((Int) -> Void)? = nil
    ) throws -> String {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXFailure.current("open", path) }
        defer { close(fd) }

        let size = try FileStat.fstat(fd, path: path).size
        // `F_NOCACHE` n'évince pas les pages déjà présentes : sans ce nettoyage, relire un fichier
        // qu'on vient d'écrire renvoie la mémoire, pas le contenu réel du support.
        if forceNoCache { evictFromCache(fd: fd, size: size) }
        if forceNoCache || size >= noCacheThreshold {
            _ = fcntl(fd, F_NOCACHE, 1)
        }
        _ = fcntl(fd, F_RDAHEAD, 1)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }

        var hasher = ContentHasher(algorithm)
        while true {
            try checkpoint?()
            let n = read(fd, buffer, bufferSize)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXFailure.current("read", path)
            }
            if n == 0 { break }
            hasher.update(UnsafeRawBufferPointer(start: buffer, count: n))
            onBytes?(n)
        }
        return hasher.finalizeHex()
    }

    /// Retire le fichier du cache du système (`msync(MS_INVALIDATE)`), pour que la lecture suivante
    /// atteigne le support. Sans effet si le système de fichiers refuse le mappage.
    static func evictFromCache(fd: Int32, size: Int64) {
        guard size > 0, let length = Int(exactly: size),
              let mapping = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0),
              mapping != UnsafeMutableRawPointer(bitPattern: -1)
        else { return }
        _ = msync(mapping, length, MS_INVALIDATE)
        munmap(mapping, length)
    }
}

/// Cache des empreintes calculées pendant l'analyse, pour ne jamais hacher deux fois
/// le même fichier (un fichier destination peut être candidat pour plusieurs sources).
final class HashCache: @unchecked Sendable {
    private struct Key: Hashable {
        let path: String
        let size: Int64
        let modification: TimeInterval
    }

    private let partials = Locked<[Key: String]>([:])
    private let fulls = Locked<[Key: String]>([:])

    func partialHash(path: String, entry: FileEntry) throws -> String {
        let key = Key(path: path, size: entry.size, modification: entry.modificationDate.timeIntervalSince1970)
        if let cached = partials.withLock({ $0[key] }) { return cached }
        let value = try FileHasher.partialHash(path: path, size: entry.size)
        partials.withLock { $0[key] = value }
        return value
    }

    func fullHash(path: String, entry: FileEntry, checkpoint: (() throws -> Void)?) throws -> String {
        let key = Key(path: path, size: entry.size, modification: entry.modificationDate.timeIntervalSince1970)
        if let cached = fulls.withLock({ $0[key] }) { return cached }
        let value = try FileHasher.fullHash(path: path, algorithm: .xxh64, checkpoint: checkpoint)
        fulls.withLock { $0[key] = value }
        return value
    }
}
