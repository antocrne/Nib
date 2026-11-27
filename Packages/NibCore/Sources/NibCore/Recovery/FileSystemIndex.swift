import Foundation

/// Fichier décrit par une entrée de répertoire, présente ou supprimée.
struct FileRecord: Sendable, Equatable {
    /// Chemin dans le volume (`DCIM/100CANON/IMG_0001.JPG`).
    var path: String
    var size: Int64
    /// Position du premier cluster sur le support.
    var offset: Int64
    var isDeleted: Bool
    /// Le premier cluster n'appartient à aucun fichier présent : les données n'ont pas été
    /// réattribuées (elles peuvent tout de même avoir été écrasées puis libérées à nouveau).
    var isStartFree: Bool
    var modified: Date?
    var created: Date?
    var volumeIndex: Int

    var fileExtension: String { (path as NSString).pathExtension.lowercased() }
}

/// Volume FAT ou exFAT reconnu sur le support.
struct IndexedVolume: Sendable, Equatable {
    var kind: String
    var label: String
    var offset: Int64
}

/// Noms, dossiers et dates des fichiers, lus dans les répertoires FAT et exFAT du support.
///
/// Quand un fichier est supprimé, FAT et exFAT ne font que marquer son entrée de répertoire
/// comme libre : le nom, la taille, la date et le premier cluster restent lisibles tant que
/// l'entrée n'est pas réutilisée. Le contenu d'un dossier supprimé reste lui aussi lisible.
/// L'index associe ainsi chaque position du support au fichier qui y commençait.
struct FileSystemIndex: Sendable {
    var volumes: [IndexedVolume] = []
    var records: [FileRecord] = []
    private var byOffset: [Int64: [Int]] = [:]

    static func build(_ r: MediumReader) -> FileSystemIndex {
        var index = FileSystemIndex()
        for offset in volumeOffsets(r) {
            let volumeIndex = index.volumes.count
            // Le nom du volume est dans la racine : il n'est connu qu'après la lecture des répertoires.
            if var volume = FATVolume(r, base: offset) {
                let records = volume.records(volumeIndex: volumeIndex)
                index.volumes.append(IndexedVolume(kind: volume.kindName, label: volume.label, offset: offset))
                index.add(records)
            } else if var volume = ExFATVolume(r, base: offset) {
                let records = volume.records(volumeIndex: volumeIndex)
                index.volumes.append(IndexedVolume(kind: "exFAT", label: volume.label, offset: offset))
                index.add(records)
            }
        }
        return index
    }

    private mutating func add(_ newRecords: [FileRecord]) {
        for record in newRecords {
            byOffset[record.offset, default: []].append(records.count)
            records.append(record)
        }
    }

    /// Fichier qui commençait là où un fichier a été reconnu, s'il est du même type.
    /// Un fichier présent l'emporte : c'est à lui qu'appartiennent ces données aujourd'hui.
    func record(matching carved: CarvedFile) -> FileRecord? {
        let candidates = (byOffset[carved.offset] ?? []).map { records[$0] }.filter { record in
            guard record.size >= carved.length else { return false }
            if let signature = FileSignature(forExtension: record.fileExtension) {
                return signature == carved.signature
            }
            // Extension inconnue (THM, LRV…) : on ne retient que des tailles presque identiques.
            return record.size - carved.length < 64 << 10
        }
        return candidates.first { !$0.isDeleted }
            ?? candidates.min { abs($0.size - carved.length) < abs($1.size - carved.length) }
    }

    /// Positions des volumes : le support lui-même, ou les partitions d'une table MBR ou GPT.
    static func volumeOffsets(_ r: MediumReader) -> [Int64] {
        if FATVolume(r, base: 0) != nil || ExFATVolume(r, base: 0) != nil { return [0] }
        guard r.matches([0x55, 0xAA], at: 510) else { return [] }
        let sector = Int64(r.medium.sectorSize)
        var offsets: [Int64] = []
        for slot in 0..<4 {
            let entry = Int64(446 + 16 * slot)
            guard let type = r.byte(at: entry + 4), type != 0,
                  let start = r.uint32(at: entry + 8, bigEndian: false), start > 0
            else { continue }
            if type == 0xEE {
                offsets += gptOffsets(r, sector: sector)
            } else if ![0x05, 0x0F, 0x85].contains(type) {
                offsets.append(Int64(start) * sector)
            }
        }
        return offsets.filter { $0 < r.size }
    }

    private static func gptOffsets(_ r: MediumReader, sector: Int64) -> [Int64] {
        guard r.matches(Array("EFI PART".utf8), at: sector),
              let entriesLBA = r.uint64(at: sector + 72, bigEndian: false),
              let count = r.uint32(at: sector + 80, bigEndian: false),
              let entrySize = r.uint32(at: sector + 84, bigEndian: false), entrySize >= 48
        else { return [] }
        var offsets: [Int64] = []
        for i in 0..<Int64(min(count, 128)) {
            let entry = Int64(entriesLBA) * sector + i * Int64(entrySize)
            guard let type = r.bytes(at: entry, count: 16), type.contains(where: { $0 != 0 }),
                  let first = r.uint64(at: entry + 32, bigEndian: false), first > 0
            else { continue }
            offsets.append(Int64(first) * sector)
        }
        return offsets
    }
}

extension FileSignature {
    /// Format qu'on reconnaîtrait pour un fichier portant cette extension.
    init?(forExtension fileExtension: String) {
        switch fileExtension {
        case "jpg", "jpeg", "jpe": self = .jpeg
        case "png": self = .png
        case "heic", "heif", "hif", "avif", "mov", "qt", "mp4", "m4v", "3gp", "3g2", "cr3", "m4a", "m4b": self = .isoMedia
        case "tif", "tiff", "dng", "cr2", "nef", "nrw", "arw", "srf", "sr2", "pef": self = .tiff
        case "wav", "avi", "webp": self = .riff
        case "zip", "docx", "xlsx", "pptx", "epub", "odt", "ods", "odp", "pages", "numbers", "key": self = .zip
        case "pdf": self = .pdf
        default: return nil
        }
    }
}

// MARK: - Dates FAT

enum FATDate {
    /// Date et heure DOS (heure locale, ou décalage UTC exFAT en quarts d'heure).
    static func decode(date: UInt16, time: UInt16, centiseconds: UInt8 = 0, utcOffset: UInt8 = 0) -> Date? {
        let day = Int(date & 0x1F), month = Int(date >> 5 & 0x0F)
        guard date != 0, (1...31).contains(day), (1...12).contains(month) else { return nil }
        var components = DateComponents()
        components.year = 1980 + Int(date >> 9)
        components.month = month
        components.day = day
        components.hour = Int(time >> 11)
        components.minute = Int(time >> 5 & 0x3F)
        components.second = Int(time & 0x1F) * 2 + Int(centiseconds) / 100
        components.nanosecond = Int(centiseconds) % 100 * 10_000_000
        if utcOffset & 0x80 != 0 {
            let quarters = Int(Int8(bitPattern: utcOffset << 1) >> 1)
            components.timeZone = TimeZone(secondsFromGMT: quarters * 15 * 60)
        } else {
            // Heure locale sans fuseau : comme macOS (msdosfs), on applique le décalage actuel,
            // sans l'heure d'été de la date du fichier. On retrouve ainsi la date qu'affichait le Finder.
            components.timeZone = TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT())
        }
        return Calendar(identifier: .gregorian).date(from: components)
    }
}

/// Lit du texte UTF-16 petit-boutiste jusqu'au premier caractère nul.
func utf16LittleEndian(_ bytes: ArraySlice<UInt8>) -> [UInt16] {
    var units: [UInt16] = []
    var i = bytes.startIndex
    while i + 1 < bytes.endIndex {
        let unit = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
        if unit == 0 { break }
        units.append(unit)
        i += 2
    }
    return units
}
