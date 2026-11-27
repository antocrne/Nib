import Foundation
import Testing
@testable import NibCore

@Suite("Hachage")
struct HashingTests {
    @Test("XXH64 : vecteurs de référence")
    func referenceVectors() {
        #expect(XXH64.hash(Data()) == 0xEF46_DB37_51D8_E999)
        #expect(XXH64.hash(Data("abc".utf8)) == 0x44BC_2CF5_AD77_0999)
        #expect(XXH64.hash(Data("Nobody inspects the spammish repetition".utf8)) == 0xFBCE_A83C_8A37_8BF1)
        #expect(XXH64.hex(0x44BC_2CF5_AD77_0999) == "44bc2cf5ad770999")
        #expect(XXH64.hex(0x1) == "0000000000000001")
    }

    @Test("XXH64 : le découpage en blocs ne change pas le résultat")
    func streamingMatchesOneShot() {
        let data = randomData(100_003)
        let expected = XXH64.hash(data)
        for chunk in [1, 7, 31, 32, 33, 4096, 65_537] {
            var hasher = XXH64()
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunk, data.count)
                hasher.update(data[offset..<end])
                offset = end
            }
            #expect(hasher.digest() == expected, "bloc de \(chunk) octets")
        }
    }

    @Test("Empreinte partielle : couvre tout le fichier s'il est petit, ignore le milieu sinon")
    func partialHash() throws {
        let sandbox = try Sandbox()
        let small = randomData(100_000)
        let a = try sandbox.write("a", data: small)
        var modified = small
        modified[50_000] ^= 0xFF
        let b = try sandbox.write("b", data: modified)
        // Petit fichier : l'empreinte partielle couvre tout, la différence est vue.
        #expect(try FileHasher.partialHash(path: a.path, size: 100_000) != FileHasher.partialHash(path: b.path, size: 100_000))

        let big = randomData(4_000_000)
        let c = try sandbox.write("c", data: big)
        var bigModified = big
        bigModified[1_000_000] ^= 0xFF // hors des trois blocs échantillonnés
        let d = try sandbox.write("d", data: bigModified)
        #expect(try FileHasher.partialHash(path: c.path, size: 4_000_000) == FileHasher.partialHash(path: d.path, size: 4_000_000))
        #expect(try FileHasher.fullHash(path: c.path, algorithm: .xxh64) != FileHasher.fullHash(path: d.path, algorithm: .xxh64))
    }

    @Test("SHA-256 via CryptoKit")
    func sha256() throws {
        let sandbox = try Sandbox()
        let url = try sandbox.write("abc", data: Data("abc".utf8))
        #expect(try FileHasher.fullHash(path: url.path, algorithm: .sha256)
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
