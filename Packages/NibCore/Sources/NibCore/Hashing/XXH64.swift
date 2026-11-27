import Foundation

/// Implémentation Swift pure de xxHash64 (XXH64), conforme à la spécification officielle
/// (https://github.com/Cyan4973/xxHash/blob/dev/doc/xxhash_spec.md).
///
/// Pourquoi XXH64 : non cryptographique mais excellent pour détecter une corruption,
/// et plusieurs Go/s en Swift optimisé, donc jamais le facteur limitant face à un disque.
/// Le résultat est compatible avec `xxhsum -H1` (représentation canonique big-endian).
public struct XXH64: Sendable {
    private static let prime1: UInt64 = 0x9E37_79B1_85EB_CA87
    private static let prime2: UInt64 = 0xC2B2_AE3D_27D4_EB4F
    private static let prime3: UInt64 = 0x1656_67B1_9E37_79F9
    private static let prime4: UInt64 = 0x85EB_CA77_C2B2_AE63
    private static let prime5: UInt64 = 0x27D4_EB2F_1656_67C5

    private let seed: UInt64
    private var v1: UInt64
    private var v2: UInt64
    private var v3: UInt64
    private var v4: UInt64
    private var totalLength: UInt64 = 0
    /// Octets en attente (moins d'une bande de 32 octets).
    private var pending = [UInt8](repeating: 0, count: 32)
    private var pendingCount = 0

    public init(seed: UInt64 = 0) {
        self.seed = seed
        v1 = seed &+ Self.prime1 &+ Self.prime2
        v2 = seed &+ Self.prime2
        v3 = seed
        v4 = seed &- Self.prime1
    }

    // MARK: - Primitives

    @inline(__always)
    private static func rotl(_ x: UInt64, _ r: UInt64) -> UInt64 { (x << r) | (x >> (64 - r)) }

    @inline(__always)
    private static func round(_ acc: UInt64, _ input: UInt64) -> UInt64 {
        rotl(acc &+ input &* prime2, 31) &* prime1
    }

    @inline(__always)
    private static func mergeRound(_ acc: UInt64, _ value: UInt64) -> UInt64 {
        (acc ^ round(0, value)) &* prime1 &+ prime4
    }

    @inline(__always)
    private static func read64(_ p: UnsafeRawPointer, _ offset: Int) -> UInt64 {
        UInt64(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }

    @inline(__always)
    private static func read32(_ p: UnsafeRawPointer, _ offset: Int) -> UInt32 {
        UInt32(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    // MARK: - API

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        let count = bytes.count
        totalLength &+= UInt64(count)

        // Pas encore une bande complète : on accumule.
        if pendingCount + count < 32 {
            let offset = pendingCount
            pending.withUnsafeMutableBytes { dst in
                dst.baseAddress!.advanced(by: offset).copyMemory(from: base, byteCount: count)
            }
            pendingCount += count
            return
        }

        var a = v1, b = v2, c = v3, d = v4
        var position = 0

        // Compléter la bande partielle.
        if pendingCount > 0 {
            let fill = 32 - pendingCount
            let offset = pendingCount
            let (l0, l1, l2, l3) = pending.withUnsafeMutableBytes { dst -> (UInt64, UInt64, UInt64, UInt64) in
                dst.baseAddress!.advanced(by: offset).copyMemory(from: base, byteCount: fill)
                let p = UnsafeRawPointer(dst.baseAddress!)
                return (Self.read64(p, 0), Self.read64(p, 8), Self.read64(p, 16), Self.read64(p, 24))
            }
            a = Self.round(a, l0); b = Self.round(b, l1); c = Self.round(c, l2); d = Self.round(d, l3)
            position = fill
            pendingCount = 0
        }

        // Bandes complètes directement depuis l'entrée (boucle chaude).
        while count - position >= 32 {
            let p = base + position
            a = Self.round(a, Self.read64(p, 0))
            b = Self.round(b, Self.read64(p, 8))
            c = Self.round(c, Self.read64(p, 16))
            d = Self.round(d, Self.read64(p, 24))
            position += 32
        }
        v1 = a; v2 = b; v3 = c; v4 = d

        // Reste.
        let rest = count - position
        if rest > 0 {
            pending.withUnsafeMutableBytes { dst in
                dst.baseAddress!.copyMemory(from: base + position, byteCount: rest)
            }
            pendingCount = rest
        }
    }

    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }

    public func digest() -> UInt64 {
        var h: UInt64
        if totalLength >= 32 {
            h = Self.rotl(v1, 1) &+ Self.rotl(v2, 7) &+ Self.rotl(v3, 12) &+ Self.rotl(v4, 18)
            h = Self.mergeRound(h, v1)
            h = Self.mergeRound(h, v2)
            h = Self.mergeRound(h, v3)
            h = Self.mergeRound(h, v4)
        } else {
            h = seed &+ Self.prime5
        }
        h &+= totalLength

        let remaining = pendingCount
        pending.withUnsafeBytes { raw in
            let p = raw.baseAddress!
            var offset = 0
            var rem = remaining
            while rem >= 8 {
                h ^= Self.round(0, Self.read64(p, offset))
                h = Self.rotl(h, 27) &* Self.prime1 &+ Self.prime4
                offset += 8; rem -= 8
            }
            if rem >= 4 {
                h ^= UInt64(Self.read32(p, offset)) &* Self.prime1
                h = Self.rotl(h, 23) &* Self.prime2 &+ Self.prime3
                offset += 4; rem -= 4
            }
            while rem > 0 {
                h ^= UInt64(raw[offset]) &* Self.prime5
                h = Self.rotl(h, 11) &* Self.prime1
                offset += 1; rem -= 1
            }
        }

        // Avalanche finale.
        h ^= h >> 33
        h &*= Self.prime2
        h ^= h >> 29
        h &*= Self.prime3
        h ^= h >> 32
        return h
    }

    /// Hachage en une passe.
    public static func hash(_ data: Data, seed: UInt64 = 0) -> UInt64 {
        var hasher = XXH64(seed: seed)
        hasher.update(data)
        return hasher.digest()
    }

    /// Représentation canonique (16 chiffres hexadécimaux), comme `xxhsum`.
    public static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}
