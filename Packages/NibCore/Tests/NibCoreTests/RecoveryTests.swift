import Foundation
import Testing
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import NibCore

@Suite("Récupération de fichiers supprimés")
struct RecoveryTests {
    @Test("Chaque format est retrouvé à l'octet près au milieu de données aléatoires")
    func carvesEveryFormat() async throws {
        let sandbox = try Sandbox()
        let samples = try RecoverySamples.all()
        var image = Data()
        var expected: [(Int64, Data, String)] = []
        for (data, fileExtension) in samples {
            image.append(randomData(512 * Int.random(in: 1...40)))
            // Faux en-tête JPEG sans structure : ne doit ni produire de fichier, ni masquer le suivant.
            image.append(Data([0xFF, 0xD8, 0xFF, 0xE0]) + randomData(508))
            expected.append((Int64(image.count), data, fileExtension))
            image.append(data)
            image.append(randomData((512 - image.count % 512) % 512))
        }
        image.append(randomData(4096))
        let imageURL = try sandbox.write("card.img", data: image)

        let report = try await RecoveryEngine.run(medium: RecoveryMedium(imageAt: imageURL),
                                                  request: RecoveryRequest(destination: sandbox.destination))

        #expect(report.files.count == samples.count)
        #expect(report.scannedBytes == Int64(image.count))
        for (offset, data, fileExtension) in expected {
            let file = try #require(report.files.first { $0.offset == offset }, "\(fileExtension) introuvable")
            #expect(file.fileExtension == fileExtension)
            #expect(try Data(contentsOf: sandbox.destination.appendingPathComponent(file.relativePath)) == data,
                    "\(fileExtension) différent de l'original")
        }
    }

    @Test("Seules les familles demandées sont écrites")
    func filtersCategories() async throws {
        let sandbox = try Sandbox()
        let jpeg = try RecoverySamples.image(.jpeg)
        let wav = RecoverySamples.wav()
        let imageURL = try sandbox.write("card.img", data: randomData(1024) + jpeg + randomData(512 - jpeg.count % 512)
                                                        + randomData(1024) + wav + randomData(2048))
        let report = try await RecoveryEngine.run(
            medium: RecoveryMedium(imageAt: imageURL),
            request: RecoveryRequest(destination: sandbox.destination, categories: [.audio]))
        #expect(report.files.map(\.fileExtension) == ["wav"])
    }

    @Test("Un fichier tronqué n'est pas retenu")
    func ignoresTruncatedFile() async throws {
        let sandbox = try Sandbox()
        let jpeg = try RecoverySamples.image(.jpeg)
        let png = try RecoverySamples.image(.png)
        // Le JPEG est coupé avant sa fin (FFD9) et suivi de zéros ; le PNG est coupé avant IEND.
        let imageURL = try sandbox.write("card.img", data: jpeg.prefix(jpeg.count / 2) + Data(count: 8192)
                                                        + png.prefix(png.count - 20))
        let report = try await RecoveryEngine.run(medium: RecoveryMedium(imageAt: imageURL),
                                                  request: RecoveryRequest(destination: sandbox.destination))
        #expect(report.files.isEmpty)
    }

    @Test("Fichiers supprimés retrouvés avec leur nom, leur dossier et leur date",
          arguments: ["MS-DOS FAT32", "ExFAT"])
    func recoversNamesOfDeletedFiles(fileSystem: String) async throws {
        guard let disk = DiskImage(fileSystem: fileSystem) else { return }
        defer { disk.detach() }
        let sandbox = try Sandbox()
        let mount = disk.mountPoint
        let photo = try RecoverySamples.image(.jpeg, width: 640, height: 480)
        let kept = try RecoverySamples.image(.jpeg)
        let movie = RecoverySamples.movie(payload: 3_000_000)
        let notes = Data("Liste des prises\n".utf8)
        let taken = date("2024-06-15T10:30:00Z")
        // Nom court 8.3 (sa première lettre est effacée à la suppression), dossier supprimé
        // en entier avec un nom long, fichier d'un type que les signatures ne connaissent pas.
        try photo.write(to: mount.appendingPathComponent("DCIM/100TEST/IMG_0001.JPG").creatingParent())
        try FileManager.default.setAttributes([.modificationDate: taken],
                                              ofItemAtPath: mount.appendingPathComponent("DCIM/100TEST/IMG_0001.JPG").path)
        try kept.write(to: mount.appendingPathComponent("DCIM/100TEST/IMG_0002.JPG"))
        try movie.write(to: mount.appendingPathComponent("Projet été/Un long nom de fichier.mov").creatingParent())
        try notes.write(to: mount.appendingPathComponent("notes.txt"))
        for path in ["DCIM/100TEST/IMG_0001.JPG", "Projet été", "notes.txt"] {
            try FileManager.default.removeItem(at: mount.appendingPathComponent(path))
        }
        #expect(disk.unmount())

        let report = try await RecoveryEngine.run(medium: RecoveryMedium(imageAt: disk.file),
                                                  request: RecoveryRequest(destination: sandbox.destination))
        let byPath = Dictionary(report.files.map { ($0.relativePath, $0) }, uniquingKeysWith: { a, _ in a })
        func content(_ path: String) -> Data? { try? Data(contentsOf: sandbox.destination.appendingPathComponent(path)) }

        #expect(content("DCIM/100TEST/IMG_0001.JPG") == photo, "noms trouvés : \(byPath.keys.sorted())")
        #expect(content("Projet été/Un long nom de fichier.mov") == movie)
        #expect(content("notes.txt") == notes)
        #expect(byPath["notes.txt"]?.isVerified == false)
        #expect(byPath["DCIM/100TEST/IMG_0001.JPG"]?.isVerified == true)
        // La photo encore présente n'est pas recopiée.
        #expect(!report.files.contains { $0.relativePath.hasSuffix("IMG_0002.JPG") })
        #expect(report.skippedExistingFiles == 1)
        #expect(!report.files.contains { $0.relativePath.contains("._") })
        #expect(report.fileSystems.count == 1)

        let modified = try FileManager.default.attributesOfItem(
            atPath: sandbox.destination.appendingPathComponent("DCIM/100TEST/IMG_0001.JPG").path)[.modificationDate] as? Date
        #expect(abs((modified ?? .distantPast).timeIntervalSince(taken)) <= 2)
    }

    @Test("Les fichiers encore présents sont recopiés sur demande, sous leur nom")
    func includesExistingFiles() async throws {
        guard let disk = DiskImage(fileSystem: "MS-DOS FAT32") else { return }
        defer { disk.detach() }
        let sandbox = try Sandbox()
        let photo = try RecoverySamples.image(.jpeg)
        try photo.write(to: disk.mountPoint.appendingPathComponent("DCIM/Photo de vacances.jpg").creatingParent())
        #expect(disk.unmount())

        let report = try await RecoveryEngine.run(
            medium: RecoveryMedium(imageAt: disk.file),
            request: RecoveryRequest(destination: sandbox.destination, includeExistingFiles: true))
        #expect(report.skippedExistingFiles == 0)
        #expect(try Data(contentsOf: sandbox.destination.appendingPathComponent("DCIM/Photo de vacances.jpg")) == photo)
    }

    @Test("Une destination sur le disque analysé est refusée")
    func refusesDestinationOnSameDisk() throws {
        guard let disk = DiskImage(fileSystem: "MS-DOS FAT32") else { return }
        defer { disk.detach() }
        var fs = statfs()
        #expect(statfs(disk.mountPoint.path, &fs) == 0)
        let bsdName = String(stringFromCTuple(fs.f_mntfromname).dropFirst("/dev/".count))
        let listed = try #require(RecoverableDisk.list().first { $0.bsdName == bsdName })
        #expect(listed.mountPoint.map { String(cString: realpath($0, nil)) } == String(cString: realpath(disk.mountPoint.path, nil)))

        #expect(throws: RecoveryError.destinationOnSource) { try listed.checkDestination(disk.mountPoint) }
        // Le disque entier qui contient la partition est refusé lui aussi.
        let whole = RecoverableDisk(bsdName: bsdName.replacingOccurrences(of: #"s\d+$"#, with: "", options: .regularExpression),
                                    name: "", size: 0, isWholeDisk: true, isInternal: false, isDiskImage: true)
        #expect(throws: RecoveryError.destinationOnSource) { try whole.checkDestination(disk.mountPoint) }
        try listed.checkDestination(FileManager.default.temporaryDirectory)
    }
}

/// Fichiers d'exemple valides, produits par les frameworks du système quand c'est possible.
enum RecoverySamples {
    static func all() throws -> [(Data, String)] {
        var samples: [(Data, String)] = [
            (try image(.jpeg), "jpg"),
            (try image(.png), "png"),
            (try image(.tiff), "tif"),
            (pdf(), "pdf"),
            (wav(), "wav"),
            (movie(payload: 200_000), "mov"),
            (try docx(), "docx"),
        ]
        if let heic = try? image(.heic) { samples.append((heic, "heic")) }
        return samples
    }

    /// Image aux pixels variés (une image unie se compresserait en quelques octets), avec miniature EXIF.
    static func image(_ type: UTType, width: Int = 320, height: Int = 240) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for _ in 0..<200 {
            context.setFillColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1)
            context.fill(CGRect(x: .random(in: 0..<Double(width)), y: .random(in: 0..<Double(height)),
                                width: .random(in: 2...60), height: .random(in: 2...60)))
        }
        let cgImage = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationEmbedThumbnail: true] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func pdf() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let consumer = CGDataConsumer(data: data)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for page in 0..<3 {
            context.beginPDFPage(nil)
            context.setFillColor(red: Double(page) / 3, green: 0.4, blue: 0.8, alpha: 1)
            context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    static func wav() -> Data {
        let samples = randomData(44_100)
        var data = Data("RIFF".utf8)
        data.append(littleEndian: UInt32(36 + samples.count))
        data.append(Data("WAVEfmt ".utf8))
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: UInt16(1)); data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt32(44_100)); data.append(littleEndian: UInt32(44_100))
        data.append(littleEndian: UInt16(1)); data.append(littleEndian: UInt16(8))
        data.append(Data("data".utf8))
        data.append(littleEndian: UInt32(samples.count))
        return data + samples
    }

    /// QuickTime tel qu'un appareil photo l'écrit : `ftyp`, `wide`, `mdat` (les images), puis `moov`.
    static func movie(payload: Int) -> Data {
        func box(_ type: String, _ body: Data) -> Data {
            var data = Data()
            data.append(bigEndian: UInt32(8 + body.count))
            return data + Data(type.utf8) + body
        }
        return box("ftyp", Data("qt  ".utf8) + Data([0, 0, 2, 0]) + Data("qt  ".utf8))
            + box("wide", Data())
            + box("mdat", randomData(payload))
            + box("moov", box("mvhd", randomData(100)) + box("trak", randomData(400)))
    }

    /// Document Word minimal, compressé par `zip`.
    static func docx() throws -> Data {
        let sandbox = try Sandbox()
        try sandbox.write("[Content_Types].xml", data: Data("<Types/>".utf8))
        try sandbox.write("word/document.xml", data: Data(String(repeating: "<w:p>Nib</w:p>", count: 500).utf8))
        let output = sandbox.root.appendingPathComponent("doc.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = sandbox.source
        process.arguments = ["-q", "-r", output.path, "."]
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: output)
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append<T: FixedWidthInteger>(bigEndian value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

private extension URL {
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
