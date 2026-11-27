import Foundation
import CryptoKit

/// Algorithme d'empreinte utilisé pour la vérification et le manifeste.
public enum HashAlgorithm: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Rapide, idéal pour la vérification d'intégrité (défaut).
    case xxh64
    /// Cryptographique, plus lent : utile si le manifeste doit servir de preuve.
    case sha256

    public var id: String { rawValue }

    /// Extension du manifeste, compatible `xxhsum -c` / `shasum -a 256 -c`.
    public var manifestExtension: String {
        switch self {
        case .xxh64: "xxh64"
        case .sha256: "sha256"
        }
    }

    public var displayName: String {
        switch self {
        case .xxh64: "xxHash64"
        case .sha256: "SHA-256"
        }
    }
}

/// Hacheur incrémental unifié (XXH64 ou SHA-256).
struct ContentHasher {
    private enum Storage {
        case xxh(XXH64)
        case sha(SHA256)
    }

    private var storage: Storage

    init(_ algorithm: HashAlgorithm) {
        switch algorithm {
        case .xxh64: storage = .xxh(XXH64())
        case .sha256: storage = .sha(SHA256())
        }
    }

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        switch storage {
        case .xxh(var h):
            h.update(bytes)
            storage = .xxh(h)
        case .sha(var h):
            h.update(bufferPointer: bytes)
            storage = .sha(h)
        }
    }

    func finalizeHex() -> String {
        switch storage {
        case .xxh(let h):
            return XXH64.hex(h.digest())
        case .sha(let h):
            return h.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }
}
