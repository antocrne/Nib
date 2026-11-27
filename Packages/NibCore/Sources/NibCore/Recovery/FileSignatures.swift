import Foundation

/// Familles de fichiers que la récupération sait reconnaître ; l'utilisateur choisit lesquelles chercher.
public enum RecoveryCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case photos, rawPhotos, videos, audio, documents
    /// Fichiers de tout type, retrouvés par leur entrée de répertoire FAT ou exFAT (avec leur nom).
    case other
}

/// Fichier reconnu sur le support : sa position, sa longueur et son type.
struct CarvedFile: Sendable, Equatable {
    var offset: Int64
    var length: Int64
    var fileExtension: String
    var category: RecoveryCategory
    var signature: FileSignature
}

/// Reconnaissance d'un format par sa signature (« file carving »).
///
/// Un fichier supprimé n'a plus d'entrée dans le système de fichiers, mais ses données restent
/// sur le support tant qu'elles ne sont pas écrasées. Chaque format sait reconnaître son en-tête
/// au début d'un secteur, puis parcourt sa propre structure pour trouver où le fichier se termine.
/// Un fichier dont la structure est incohérente n'est pas retenu : mieux vaut rien qu'un faux fichier.
///
/// Limite : un fichier fragmenté (en plusieurs morceaux sur le disque) n'est retrouvé que si
/// ses morceaux se suivent. C'est le cas le plus courant sur les cartes mémoire d'appareils photo.
enum FileSignature: CaseIterable, Sendable {
    case jpeg, png, isoMedia, tiff, riff, zip, pdf

    /// Octets nécessaires pour reconnaître un en-tête.
    static let headerLength = 16

    var categories: Set<RecoveryCategory> {
        switch self {
        case .jpeg, .png: [.photos]
        case .isoMedia: [.photos, .rawPhotos, .videos, .audio]
        case .tiff: [.photos, .rawPhotos]
        case .riff: [.photos, .videos, .audio]
        case .zip, .pdf: [.documents]
        }
    }

    /// Taille maximale admise : au-delà, la structure est jugée incohérente.
    var maxLength: Int64 {
        switch self {
        case .jpeg, .png: 256 << 20
        case .tiff: 1 << 30
        case .isoMedia, .riff: 256 << 30
        case .zip, .pdf: 1 << 30
        }
    }

    /// Format dont `header` (début d'un secteur) porte la signature.
    static func matching(_ h: ArraySlice<UInt8>) -> FileSignature? {
        let i = h.startIndex
        guard h.count >= headerLength else { return nil }
        switch h[i] {
        case 0xFF where h[i + 1] == 0xD8 && h[i + 2] == 0xFF && (0xC0...0xFE).contains(h[i + 3]):
            return .jpeg
        case 0x89 where h[i..<i + 8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]):
            return .png
        case 0x49 where h[i..<i + 4].elementsEqual([0x49, 0x49, 0x2A, 0x00]),
             0x4D where h[i..<i + 4].elementsEqual([0x4D, 0x4D, 0x00, 0x2A]):
            return .tiff
        case 0x52 where h[i..<i + 4].elementsEqual(Array("RIFF".utf8)):
            return .riff
        case 0x50 where h[i..<i + 4].elementsEqual([0x50, 0x4B, 0x03, 0x04]):
            return .zip
        case 0x25 where h[i..<i + 5].elementsEqual(Array("%PDF-".utf8)):
            return .pdf
        default:
            if h[i + 4..<i + 8].elementsEqual(Array("ftyp".utf8)), h[i] == 0, h[i + 1] == 0 { return .isoMedia }
            return nil
        }
    }

    /// Mesure le fichier qui commence à `offset`, ou `nil` si sa structure ne tient pas.
    func measure(_ r: MediumReader, at offset: Int64) -> CarvedFile? {
        switch self {
        case .jpeg: Self.measureJPEG(r, offset, maxLength)
        case .png: Self.measurePNG(r, offset, maxLength)
        case .isoMedia: Self.measureISOMedia(r, offset, maxLength)
        case .tiff: Self.measureTIFF(r, offset, maxLength)
        case .riff: Self.measureRIFF(r, offset, maxLength)
        case .zip: Self.measureZIP(r, offset, maxLength)
        case .pdf: Self.measurePDF(r, offset, maxLength)
        }
    }

    // MARK: JPEG

    /// Suit les segments jusqu'à la fin d'image (FFD9). Les données compressées qui suivent un début
    /// de balayage (FFDA) sont parcourues jusqu'au prochain marqueur ; la miniature EXIF est
    /// dans un segment APP1 et n'arrête donc pas le parcours.
    private static func measureJPEG(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        var position = offset + 2
        var sawFrame = false
        var sawScan = false
        while position - offset < max {
            guard r.byte(at: position) == 0xFF else { return nil }
            var markerPosition = position + 1
            guard var marker = r.byte(at: markerPosition) else { return nil }
            while marker == 0xFF {
                markerPosition += 1
                guard let next = r.byte(at: markerPosition) else { return nil }
                marker = next
            }
            position = markerPosition + 1
            switch marker {
            case 0xD9:
                return sawFrame && sawScan
                    ? CarvedFile(offset: offset, length: position - offset, fileExtension: "jpg", category: .photos, signature: .jpeg)
                    : nil
            case 0x00, 0xD8:
                return nil
            case 0x01, 0xD0...0xD7:
                continue
            default:
                guard let length = r.uint16(at: position, bigEndian: true), length >= 2 else { return nil }
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) { sawFrame = true }
                position += Int64(length)
                if marker == 0xDA {
                    sawScan = true
                    guard let next = nextMarker(r, from: position, limit: offset + max) else { return nil }
                    position = next
                }
            }
        }
        return nil
    }

    /// Position du FF qui ouvre le prochain marqueur après des données compressées
    /// (ni octet de bourrage FF00, ni marqueur de redémarrage FFD0 à FFD7).
    private static func nextMarker(_ r: MediumReader, from: Int64, limit: Int64) -> Int64? {
        var position = from
        while let candidate = r.scan(from: position, limit: limit, { $0.firstIndex(of: 0xFF) }) {
            guard let next = r.byte(at: candidate + 1) else { return nil }
            if next != 0x00 && !(0xD0...0xD7).contains(next) { return candidate }
            position = candidate + 2
        }
        return nil
    }

    // MARK: PNG

    /// Suit les blocs (longueur, type, données, CRC) jusqu'au bloc IEND.
    private static func measurePNG(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        var position = offset + 8
        var first = true
        while position - offset < max {
            guard let length = r.uint32(at: position, bigEndian: true), length < 0x8000_0000,
                  let type = r.bytes(at: position + 4, count: 4),
                  type.allSatisfy({ (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) })
            else { return nil }
            if first && type != Array("IHDR".utf8) { return nil }
            first = false
            position += 12 + Int64(length)
            if type == Array("IEND".utf8) {
                return position <= r.size
                    ? CarvedFile(offset: offset, length: position - offset, fileExtension: "png", category: .photos, signature: .png)
                    : nil
            }
        }
        return nil
    }

    // MARK: ISO Base Media (MP4, MOV, HEIC, CR3, M4A)

    /// Boîtes qu'on trouve au premier niveau d'un fichier ISO Base Media ou QuickTime.
    private static let topLevelBoxes: Set<String> = [
        "ftyp", "moov", "mdat", "free", "skip", "wide", "meta", "uuid", "pdin", "moof", "mfra",
        "styp", "sidx", "ssix", "prft", "pnot", "junk", "idat", "iinf", "emsg",
    ]

    /// Additionne les boîtes de premier niveau tant qu'elles sont reconnues.
    private static func measureISOMedia(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        guard let ftypSize = r.uint32(at: offset, bigEndian: true), (16...1024).contains(ftypSize),
              let brandBytes = r.bytes(at: offset + 8, count: 4)
        else { return nil }
        let brand = String(decoding: brandBytes, as: UTF8.self)
        var position = offset
        var seen: Set<String> = []
        while let size32 = r.uint32(at: position, bigEndian: true),
              let typeBytes = r.bytes(at: position + 4, count: 4) {
            let type = String(decoding: typeBytes, as: UTF8.self)
            guard topLevelBoxes.contains(type) else { break }
            var size = Int64(size32)
            if size32 == 1 {
                guard let large = r.uint64(at: position + 8, bigEndian: true), large < UInt64(Int64.max) else { return nil }
                size = Int64(large)
            }
            // Taille 0 : « jusqu'à la fin du fichier », inconnue ici.
            guard size >= 8 else { return nil }
            seen.insert(type)
            position += size
            guard position - offset <= max else { return nil }
        }
        guard position <= r.size, seen.contains("mdat") || seen.contains("idat"),
              seen.contains("moov") || seen.contains("meta") || seen.contains("moof")
        else { return nil }

        let (fileExtension, category): (String, RecoveryCategory) = switch brand {
        case "qt  ": ("mov", .videos)
        case "heic", "heix", "heim", "heis", "mif1", "msf1", "hevc": ("heic", .photos)
        case "avif", "avis": ("avif", .photos)
        case "crx ": ("cr3", .rawPhotos)
        case "M4A ", "M4B ": ("m4a", .audio)
        case let b where b.hasPrefix("3g"): ("3gp", .videos)
        default: ("mp4", .videos)
        }
        return CarvedFile(offset: offset, length: position - offset, fileExtension: fileExtension, category: category, signature: .isoMedia)
    }

    // MARK: TIFF (TIFF, DNG, CR2, NEF, ARW, PEF)

    /// Taille d'une valeur TIFF selon son type, `nil` pour un type inconnu.
    private static func tiffTypeSize(_ type: UInt16) -> Int64? {
        switch type {
        case 1, 2, 6, 7: 1
        case 3, 8: 2
        case 4, 9, 11, 13: 4
        case 5, 10, 12: 8
        default: nil
        }
    }

    /// Parcourt tous les répertoires d'image (IFD, sous-IFD, EXIF) ; la fin du fichier est la plus
    /// grande fin de donnée référencée (bandes, tuiles, aperçu JPEG, valeurs hors répertoire).
    private static func measureTIFF(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        let bigEndian = r.byte(at: offset) == 0x4D
        func u16(_ at: Int64) -> UInt16? { r.uint16(at: offset + at, bigEndian: bigEndian) }
        func u32(_ at: Int64) -> UInt32? { r.uint32(at: offset + at, bigEndian: bigEndian) }

        guard let first = u32(4), first >= 8, Int64(first) < max else { return nil }
        var end: Int64 = 8
        var pending: [Int64] = [Int64(first)]
        var visited: Set<Int64> = []
        var sawImageData = false
        var isDNG = false
        var make = ""

        while let ifd = pending.popLast() {
            guard !visited.contains(ifd), visited.count < 64, ifd + 2 < max else { continue }
            visited.insert(ifd)
            guard let count = u16(ifd), (1...1000).contains(count) else { return nil }
            let entriesEnd = ifd + 2 + Int64(count) * 12
            end = Swift.max(end, entriesEnd + 4)

            var offsets: [UInt16: [Int64]] = [:]
            for index in 0..<Int64(count) {
                let entry = ifd + 2 + index * 12
                guard let tag = u16(entry), let type = u16(entry + 2), let n = u32(entry + 4),
                      let unit = tiffTypeSize(type)
                else { return nil }
                let byteCount = Int64(n) * unit
                guard byteCount < max else { return nil }
                let valueAt = byteCount > 4 ? Int64(u32(entry + 8) ?? 0) : entry + 8
                if byteCount > 4 { end = Swift.max(end, valueAt + byteCount) }

                func values() -> [Int64] {
                    (0..<min(Int64(n), 100_000)).compactMap { k in
                        unit == 2 ? u16(valueAt + k * 2).map(Int64.init) : u32(valueAt + k * 4).map(Int64.init)
                    }
                }
                switch tag {
                case 273, 279, 324, 325, 513, 514:
                    guard unit == 2 || unit == 4 else { return nil }
                    offsets[tag] = values()
                case 330, 34665:
                    pending.append(contentsOf: values().filter { $0 >= 8 })
                case 50706:
                    isDNG = true
                case 271 where type == 2:
                    make = String(decoding: r.bytes(at: offset + valueAt, count: Int(min(n, 64))) ?? [], as: UTF8.self)
                default:
                    break
                }
            }
            // Données d'image : bandes, tuiles et aperçu JPEG (position + longueur).
            for (start, length) in [(273, 279), (324, 325), (513, 514)] as [(UInt16, UInt16)] {
                guard let starts = offsets[start], let lengths = offsets[length] else { continue }
                for (s, l) in Swift.zip(starts, lengths) where l > 0 {
                    sawImageData = true
                    end = Swift.max(end, s + l)
                }
            }
            if let next = u32(entriesEnd), next != 0 { pending.append(Int64(next)) }
        }
        guard sawImageData, end <= max, offset + end <= r.size else { return nil }

        let isCR2 = r.bytes(at: offset + 8, count: 2) == Array("CR".utf8)
        let (fileExtension, category): (String, RecoveryCategory) =
            if isDNG { ("dng", .rawPhotos) }
            else if isCR2 || make.hasPrefix("Canon") { ("cr2", .rawPhotos) }
            else if make.hasPrefix("NIKON") { ("nef", .rawPhotos) }
            else if make.hasPrefix("SONY") { ("arw", .rawPhotos) }
            else if make.hasPrefix("PENTAX") || make.hasPrefix("RICOH") { ("pef", .rawPhotos) }
            else { ("tif", .photos) }
        return CarvedFile(offset: offset, length: end, fileExtension: fileExtension, category: category, signature: .tiff)
    }

    // MARK: RIFF (WAV, AVI, WebP)

    private static func measureRIFF(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        guard let size = r.uint32(at: offset + 4, bigEndian: false), size >= 12,
              let form = r.bytes(at: offset + 8, count: 4)
        else { return nil }
        let (fileExtension, category): (String, RecoveryCategory)
        switch String(decoding: form, as: UTF8.self) {
        case "WAVE": (fileExtension, category) = ("wav", .audio)
        case "AVI ": (fileExtension, category) = ("avi", .videos)
        case "WEBP": (fileExtension, category) = ("webp", .photos)
        default: return nil
        }
        let length = 8 + Int64(size) + Int64(size & 1)
        guard length <= max, offset + length <= r.size else { return nil }
        return CarvedFile(offset: offset, length: length, fileExtension: fileExtension, category: category, signature: .riff)
    }

    // MARK: ZIP (DOCX, XLSX, PPTX, EPUB, ZIP)

    /// Cherche la fin du répertoire central (PK 05 06) dont la position concorde avec ce qu'elle annonce.
    private static func measureZIP(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        var position = offset + 30
        while let eocd = r.firstIndex(of: signature, from: position, limit: offset + max) {
            position = eocd + 4
            guard let directorySize = r.uint32(at: eocd + 12, bigEndian: false),
                  let directoryOffset = r.uint32(at: eocd + 16, bigEndian: false),
                  let commentLength = r.uint16(at: eocd + 20, bigEndian: false)
            else { return nil }
            let isZip64 = directoryOffset == 0xFFFF_FFFF
            guard isZip64 || Int64(directoryOffset) + Int64(directorySize) == eocd - offset else { continue }
            let end = eocd + 22 + Int64(commentLength)
            guard end <= r.size else { return nil }
            let names = isZip64 ? [] : zipNames(r, directory: offset + Int64(directoryOffset), end: eocd)
            let fileExtension =
                if names.contains(where: { $0.hasPrefix("word/") }) { "docx" }
                else if names.contains(where: { $0.hasPrefix("xl/") }) { "xlsx" }
                else if names.contains(where: { $0.hasPrefix("ppt/") }) { "pptx" }
                else if names.contains("META-INF/container.xml") { "epub" }
                else { "zip" }
            return CarvedFile(offset: offset, length: end - offset, fileExtension: fileExtension, category: .documents, signature: .zip)
        }
        return nil
    }

    private static func zipNames(_ r: MediumReader, directory: Int64, end: Int64) -> [String] {
        var names: [String] = []
        var position = directory
        while position < end, names.count < 10_000, r.matches([0x50, 0x4B, 0x01, 0x02], at: position),
              let nameLength = r.uint16(at: position + 28, bigEndian: false),
              let extraLength = r.uint16(at: position + 30, bigEndian: false),
              let commentLength = r.uint16(at: position + 32, bigEndian: false),
              let name = r.bytes(at: position + 46, count: Int(nameLength)) {
            names.append(String(decoding: name, as: UTF8.self))
            position += 46 + Int64(nameLength) + Int64(extraLength) + Int64(commentLength)
        }
        return names
    }

    // MARK: PDF

    /// Va jusqu'au marqueur %%EOF qui n'est pas suivi d'une mise à jour incrémentale
    /// (nouvel objet « n 0 obj » ou nouvelle table « xref »).
    private static func measurePDF(_ r: MediumReader, _ offset: Int64, _ max: Int64) -> CarvedFile? {
        let marker = Array("%%EOF".utf8)
        var position = offset + 5
        while let found = r.firstIndex(of: marker, from: position, limit: offset + max) {
            var end = found + Int64(marker.count)
            while let byte = r.byte(at: end), byte == 0x0D || byte == 0x0A { end += 1 }
            let following = String(decoding: r.bytes(at: end, count: Int(min(32, r.size - end))) ?? [], as: UTF8.self)
            let continues = following.hasPrefix("xref") || following.range(of: #"^\d+ \d+ obj"#, options: .regularExpression) != nil
            if !continues {
                return CarvedFile(offset: offset, length: end - offset, fileExtension: "pdf", category: .documents, signature: .pdf)
            }
            position = end
        }
        return nil
    }
}
