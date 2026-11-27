import Foundation

/// Nombre maximal de clusters lus pour un répertoire (un répertoire FAT fait au plus 2 Mo).
private let maxDirectoryBytes: Int64 = 2 << 20
private let maxDepth = 32

// MARK: - FAT12, FAT16, FAT32

/// Volume FAT : secteur de démarrage, table d'allocation et répertoires.
///
/// À la suppression, le premier octet du nom court devient E5 et les entrées de nom long
/// sont marquées de même ; leur contenu (nom long, somme de contrôle) reste intact, ce qui
/// permet de retrouver le nom complet et, par la somme de contrôle, la première lettre du nom court.
struct FATVolume {
    let r: MediumReader
    let base: Int64
    let clusterSize: Int64
    let fatOffset: Int64
    let dataOffset: Int64
    let clusterCount: UInt32
    let bits: Int
    /// Répertoire racine de taille fixe (FAT12/16), ou premier cluster de la racine (FAT32).
    let fixedRoot: (offset: Int64, size: Int64)?
    let rootCluster: UInt32
    private(set) var label = ""

    var kindName: String { "FAT\(bits)" }

    init?(_ r: MediumReader, base: Int64) {
        guard r.matches([0x55, 0xAA], at: base + 510),
              let jump = r.byte(at: base), jump == 0xEB || jump == 0xE9,
              let bytesPerSector = r.uint16(at: base + 11, bigEndian: false), [512, 1024, 2048, 4096].contains(bytesPerSector),
              let sectorsPerCluster = r.byte(at: base + 13), sectorsPerCluster > 0, sectorsPerCluster & (sectorsPerCluster - 1) == 0,
              let reserved = r.uint16(at: base + 14, bigEndian: false), reserved > 0,
              let fatCount = r.byte(at: base + 16), (1...2).contains(fatCount),
              let rootEntries = r.uint16(at: base + 17, bigEndian: false),
              let total16 = r.uint16(at: base + 19, bigEndian: false),
              let fatSize16 = r.uint16(at: base + 22, bigEndian: false),
              let total32 = r.uint32(at: base + 32, bigEndian: false),
              let fatSize32 = r.uint32(at: base + 36, bigEndian: false),
              let root32 = r.uint32(at: base + 44, bigEndian: false)
        else { return nil }
        let sector = Int64(bytesPerSector)
        let fatSectors = fatSize16 != 0 ? Int64(fatSize16) : Int64(fatSize32)
        let totalSectors = total16 != 0 ? Int64(total16) : Int64(total32)
        let rootSectors = (Int64(rootEntries) * 32 + sector - 1) / sector
        let dataSector = Int64(reserved) + Int64(fatCount) * fatSectors + rootSectors
        guard fatSectors > 0, totalSectors > dataSector else { return nil }
        let clusters = (totalSectors - dataSector) / Int64(sectorsPerCluster)

        self.r = r
        self.base = base
        clusterSize = sector * Int64(sectorsPerCluster)
        fatOffset = base + Int64(reserved) * sector
        dataOffset = base + dataSector * sector
        clusterCount = UInt32(clamping: clusters)
        bits = clusters < 4085 ? 12 : clusters < 65525 ? 16 : 32
        if bits == 32 {
            guard rootEntries == 0, root32 >= 2 else { return nil }
            fixedRoot = nil
            rootCluster = root32
        } else {
            guard rootEntries > 0 else { return nil }
            fixedRoot = (base + (Int64(reserved) + Int64(fatCount) * fatSectors) * sector, rootSectors * sector)
            rootCluster = 0
        }
    }

    private func isValidCluster(_ cluster: UInt32) -> Bool {
        cluster >= 2 && cluster < clusterCount + 2
    }

    private func clusterOffset(_ cluster: UInt32) -> Int64 {
        dataOffset + Int64(cluster - 2) * clusterSize
    }

    /// Valeur de la table d'allocation pour `cluster` (0 : libre).
    private func fatEntry(_ cluster: UInt32) -> UInt32? {
        switch bits {
        case 32: return r.uint32(at: fatOffset + Int64(cluster) * 4, bigEndian: false).map { $0 & 0x0FFF_FFFF }
        case 16: return r.uint16(at: fatOffset + Int64(cluster) * 2, bigEndian: false).map(UInt32.init)
        default:
            guard let pair = r.uint16(at: fatOffset + Int64(cluster) * 3 / 2, bigEndian: false) else { return nil }
            return UInt32(cluster & 1 == 0 ? pair & 0x0FFF : pair >> 4)
        }
    }

    /// Contenu d'un répertoire présent, en suivant sa chaîne de clusters.
    private func liveDirectory(_ start: UInt32) -> [UInt8] {
        var bytes: [UInt8] = []
        var cluster = start
        var visited: Set<UInt32> = []
        while isValidCluster(cluster), !visited.contains(cluster), Int64(bytes.count) < maxDirectoryBytes,
              let data = r.bytes(at: clusterOffset(cluster), count: Int(clusterSize)) {
            visited.insert(cluster)
            bytes += data
            guard let next = fatEntry(cluster) else { break }
            cluster = next
        }
        return bytes
    }

    /// Contenu d'un répertoire supprimé : sa chaîne a été effacée, on lit les clusters qui suivent
    /// jusqu'à l'entrée de fin (00).
    private func deletedDirectory(_ start: UInt32) -> [UInt8] {
        var bytes: [UInt8] = []
        var cluster = start
        while isValidCluster(cluster), Int64(bytes.count) < maxDirectoryBytes,
              let data = r.bytes(at: clusterOffset(cluster), count: Int(clusterSize)) {
            bytes += data
            if stride(from: 0, to: data.count, by: 32).contains(where: { data[$0] == 0 }) { break }
            cluster += 1
        }
        // Un sous-répertoire FAT commence toujours par les entrées « . » et « .. ».
        guard bytes.count >= 64, bytes[0..<2].elementsEqual([0x2E, 0x20]), bytes[32..<34].elementsEqual([0x2E, 0x2E])
        else { return [] }
        return bytes
    }

    mutating func records(volumeIndex: Int) -> [FileRecord] {
        let rootBytes = fixedRoot.flatMap { r.bytes(at: $0.offset, count: Int($0.size)) } ?? liveDirectory(rootCluster)
        var records: [FileRecord] = []
        var visited: Set<UInt32> = [rootCluster]
        var pending: [(bytes: [UInt8], path: String, deleted: Bool, depth: Int)] = [(rootBytes, "", false, 0)]
        while let directory = pending.popLast() {
            for entry in entries(directory.bytes, isRoot: directory.path.isEmpty) {
                let path = directory.path.isEmpty ? entry.name : directory.path + "/" + entry.name
                let deleted = entry.deleted || directory.deleted
                if entry.isDirectory {
                    guard directory.depth < maxDepth, isValidCluster(entry.cluster), !visited.contains(entry.cluster) else { continue }
                    visited.insert(entry.cluster)
                    let bytes = entry.deleted ? deletedDirectory(entry.cluster) : liveDirectory(entry.cluster)
                    pending.append((bytes, path, deleted, directory.depth + 1))
                } else if isValidCluster(entry.cluster), entry.size > 0 {
                    records.append(FileRecord(
                        path: path, size: entry.size, offset: clusterOffset(entry.cluster), isDeleted: deleted,
                        isStartFree: deleted && fatEntry(entry.cluster) == 0,
                        modified: entry.modified, created: entry.created, volumeIndex: volumeIndex))
                }
            }
        }
        return records
    }

    private struct Entry {
        var name: String
        var deleted: Bool
        var isDirectory: Bool
        var cluster: UInt32
        var size: Int64
        var modified: Date?
        var created: Date?
        /// Nom court dont la première lettre a été effacée par la suppression.
        var lostFirstLetter: Bool
    }

    /// Entrées d'un répertoire, sans « . », « .. » ni les fichiers AppleDouble (`._*`),
    /// qui servent seulement à retrouver la première lettre des noms courts supprimés.
    private mutating func entries(_ bytes: [UInt8], isRoot: Bool) -> [Entry] {
        var entries: [Entry] = []
        var longName: [(checksum: UInt8, units: [UInt16])] = []
        for start in stride(from: 0, to: bytes.count - 31, by: 32) {
            let e = bytes[start..<start + 32]
            let first = e[start], attributes = e[start + 11]
            if first == 0 { break }
            if attributes & 0x3F == 0x0F {
                // Les morceaux du nom long précèdent l'entrée courte, du dernier au premier.
                let units = [1..<11, 14..<26, 28..<32].flatMap { range in
                    stride(from: range.lowerBound, to: range.upperBound, by: 2).map {
                        UInt16(e[start + $0]) | UInt16(e[start + $0 + 1]) << 8
                    }
                }
                longName.insert((e[start + 13], units), at: 0)
                continue
            }
            let parts = longName
            longName = []
            if attributes & 0x08 != 0 {
                if isRoot && first != 0xE5 { label = shortName(Array(e[start..<start + 11]), flags: 0).trimmingCharacters(in: .whitespaces) }
                continue
            }
            if first == 0x2E { continue }

            let deleted = first == 0xE5
            var raw = Array(e[start..<start + 11])
            if first == 0x05 { raw[0] = 0xE5 }
            var lostFirstLetter = false
            var name: String?
            if !parts.isEmpty, parts.allSatisfy({ $0.checksum == parts[0].checksum }) {
                if deleted {
                    // La somme de contrôle du nom court révèle sa première lettre, et confirme le nom long.
                    if let letter = (0x20...0xFF).map(UInt8.init).first(where: { checksum([$0] + raw[1...]) == parts[0].checksum }) {
                        raw[0] = letter
                        name = longNameString(parts)
                    }
                } else if checksum(raw) == parts[0].checksum {
                    name = longNameString(parts)
                }
            }
            if name == nil {
                lostFirstLetter = deleted
                if deleted { raw[0] = UInt8(ascii: "_") }
                name = shortName(raw, flags: e[start + 12])
            }
            guard let name, !name.isEmpty else { continue }

            let u16 = { (offset: Int) in UInt16(e[start + offset]) | UInt16(e[start + offset + 1]) << 8 }
            let high = bits == 32 ? UInt32(u16(20)) << 16 : 0
            entries.append(Entry(
                name: name, deleted: deleted, isDirectory: attributes & 0x10 != 0,
                cluster: high | UInt32(u16(26)),
                size: Int64(UInt32(u16(28)) | UInt32(u16(30)) << 16),
                modified: FATDate.decode(date: u16(24), time: u16(22), centiseconds: 0),
                created: FATDate.decode(date: u16(16), time: u16(14), centiseconds: e[start + 13]),
                lostFirstLetter: lostFirstLetter))
        }
        return restoreFirstLetters(entries)
    }

    /// Retrouve la première lettre d'un nom court supprimé : par son fichier AppleDouble
    /// (« ._IMG_0001.JPG », écrit par macOS), sinon par un voisin au nom semblable (« IMG_0002.JPG »).
    private func restoreFirstLetters(_ entries: [Entry]) -> [Entry] {
        let names = entries.map(\.name)
        return entries.compactMap { entry in
            if entry.name.hasPrefix("._") { return nil }
            guard entry.lostFirstLetter else { return entry }
            var restored = entry
            let tail = entry.name.dropFirst()
            if let double = names.first(where: { $0.hasPrefix("._") && $0.dropFirst(3).caseInsensitiveCompare(tail) == .orderedSame }) {
                restored.name = String(double.dropFirst(2))
            } else if tail.count >= 3,
                      let sibling = names.first(where: { $0 != entry.name && !$0.hasPrefix("_") && $0.dropFirst().hasPrefix(tail.prefix(3)) }),
                      let letter = sibling.first {
                restored.name = String(letter) + tail
            }
            return restored
        }
    }

    private func checksum(_ raw: [UInt8]) -> UInt8 {
        raw.reduce(UInt8(0)) { sum, byte in (sum >> 1 | sum << 7) &+ byte }
    }

    private func longNameString(_ parts: [(checksum: UInt8, units: [UInt16])]) -> String {
        let units = parts.flatMap(\.units).prefix { $0 != 0 && $0 != 0xFFFF }
        return String(decoding: Array(units), as: UTF16.self)
    }

    /// Nom 8.3, avec les drapeaux de minuscules posés par Windows et macOS.
    private func shortName(_ raw: [UInt8], flags: UInt8) -> String {
        func part(_ bytes: ArraySlice<UInt8>, lower: Bool) -> String {
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            return lower ? text.lowercased() : text
        }
        let name = part(raw[0..<8], lower: flags & 0x08 != 0)
        let ext = part(raw[8..<11], lower: flags & 0x10 != 0)
        return ext.isEmpty ? name : name + "." + ext
    }
}

// MARK: - exFAT

/// Volume exFAT. À la suppression, seul le bit « en usage » du type des entrées est effacé :
/// nom complet, taille, dates et premier cluster restent intacts, et la somme de contrôle
/// de l'ensemble d'entrées permet de vérifier qu'elles n'ont pas été réécrites.
struct ExFATVolume {
    let r: MediumReader
    let clusterSize: Int64
    let fatOffset: Int64
    let heapOffset: Int64
    let clusterCount: UInt32
    let rootCluster: UInt32
    private(set) var label = ""
    private var bitmap: (offset: Int64, length: Int64)?

    init?(_ r: MediumReader, base: Int64) {
        guard r.matches(Array("EXFAT   ".utf8), at: base + 3),
              let fatOffsetSectors = r.uint32(at: base + 80, bigEndian: false),
              let heapOffsetSectors = r.uint32(at: base + 88, bigEndian: false),
              let clusters = r.uint32(at: base + 92, bigEndian: false),
              let root = r.uint32(at: base + 96, bigEndian: false), root >= 2,
              let sectorShift = r.byte(at: base + 108), (9...12).contains(sectorShift),
              let clusterShift = r.byte(at: base + 109), Int(sectorShift) + Int(clusterShift) <= 25
        else { return nil }
        let sector = Int64(1) << sectorShift
        self.r = r
        clusterSize = sector << clusterShift
        fatOffset = base + Int64(fatOffsetSectors) * sector
        heapOffset = base + Int64(heapOffsetSectors) * sector
        clusterCount = clusters
        rootCluster = root
    }

    private func isValidCluster(_ cluster: UInt32) -> Bool {
        cluster >= 2 && cluster < clusterCount + 2
    }

    private func clusterOffset(_ cluster: UInt32) -> Int64 {
        heapOffset + Int64(cluster - 2) * clusterSize
    }

    /// Le cluster est-il libre dans la table d'allocation (bitmap) ?
    private func isFree(_ cluster: UInt32) -> Bool {
        guard let bitmap, isValidCluster(cluster) else { return false }
        let bit = Int64(cluster - 2)
        guard bit / 8 < bitmap.length, let byte = r.byte(at: bitmap.offset + bit / 8) else { return false }
        return byte & (1 << UInt8(bit % 8)) == 0
    }

    /// Contenu d'un répertoire : suite de clusters contigus, ou chaîne de la table FAT.
    private func directory(_ start: UInt32, length: Int64?, contiguous: Bool) -> [UInt8] {
        let limit = min(length ?? maxDirectoryBytes, maxDirectoryBytes)
        var bytes: [UInt8] = []
        var cluster = start
        var visited: Set<UInt32> = []
        while isValidCluster(cluster), !visited.contains(cluster), Int64(bytes.count) < limit,
              let data = r.bytes(at: clusterOffset(cluster), count: Int(clusterSize)) {
            visited.insert(cluster)
            bytes += data
            if contiguous {
                cluster += 1
            } else {
                guard let next = r.uint32(at: fatOffset + Int64(cluster) * 4, bigEndian: false) else { break }
                cluster = next
            }
        }
        return bytes
    }

    mutating func records(volumeIndex: Int) -> [FileRecord] {
        var records: [FileRecord] = []
        var visited: Set<UInt32> = [rootCluster]
        var pending: [(bytes: [UInt8], path: String, deleted: Bool, depth: Int)] = [
            (directory(rootCluster, length: nil, contiguous: false), "", false, 0),
        ]
        while let current = pending.popLast() {
            for entry in entries(current.bytes, isRoot: current.path.isEmpty) where !entry.name.hasPrefix("._") {
                let path = current.path.isEmpty ? entry.name : current.path + "/" + entry.name
                let deleted = entry.deleted || current.deleted
                if entry.isDirectory {
                    guard current.depth < maxDepth, isValidCluster(entry.cluster), !visited.contains(entry.cluster) else { continue }
                    visited.insert(entry.cluster)
                    // La chaîne FAT d'un dossier supprimé n'est plus fiable : on lit ses clusters à la suite.
                    let bytes = directory(entry.cluster, length: entry.size, contiguous: entry.contiguous || entry.deleted)
                    pending.append((bytes, path, deleted, current.depth + 1))
                } else if isValidCluster(entry.cluster), entry.size > 0 {
                    records.append(FileRecord(
                        path: path, size: entry.size, offset: clusterOffset(entry.cluster), isDeleted: deleted,
                        isStartFree: deleted && isFree(entry.cluster),
                        modified: entry.modified, created: entry.created, volumeIndex: volumeIndex))
                }
            }
        }
        return records
    }

    private struct Entry {
        var name: String
        var deleted: Bool
        var isDirectory: Bool
        var contiguous: Bool
        var cluster: UInt32
        var size: Int64
        var modified: Date?
        var created: Date?
    }

    private mutating func entries(_ bytes: [UInt8], isRoot: Bool) -> [Entry] {
        var entries: [Entry] = []
        var index = 0
        let count = bytes.count / 32
        while index < count {
            let start = index * 32
            let type = bytes[start]
            if type == 0 { break }
            switch type {
            case 0x83 where isRoot:
                let length = Int(min(bytes[start + 1], 11))
                label = String(decoding: utf16LittleEndian(bytes[start + 2..<start + 2 + length * 2]), as: UTF16.self)
            case 0x81 where isRoot:
                let first = UInt32(littleEndian: bytes, at: start + 20)
                let length = Int64(UInt64(littleEndian: bytes, at: start + 24))
                if isValidCluster(first) { bitmap = (clusterOffset(first), length) }
            case 0x85, 0x05:
                let secondaryCount = Int(bytes[start + 1])
                if let entry = fileEntry(bytes, at: index, secondaryCount: secondaryCount) {
                    entries.append(entry)
                    index += secondaryCount
                }
            default:
                break
            }
            index += 1
        }
        return entries
    }

    /// Ensemble « fichier, extension de flux, noms », vérifié par sa somme de contrôle
    /// (calculée avec le bit « en usage » remis, pour une entrée supprimée).
    private func fileEntry(_ bytes: [UInt8], at index: Int, secondaryCount: Int) -> Entry? {
        let start = index * 32
        let end = start + (secondaryCount + 1) * 32
        guard (2...18).contains(secondaryCount), end <= bytes.count else { return nil }
        let deleted = bytes[start] == 0x05
        var set = Array(bytes[start..<end])
        if deleted {
            for k in stride(from: 0, to: set.count, by: 32) { set[k] |= 0x80 }
        }
        guard set[32] == 0xC0, (2..<set.count / 32).allSatisfy({ set[$0 * 32] == 0xC1 }) else { return nil }
        var sum: UInt16 = 0
        for (i, byte) in set.enumerated() where i != 2 && i != 3 {
            sum = (sum >> 1 | sum << 15) &+ UInt16(byte)
        }
        guard sum == UInt16(set[2]) | UInt16(set[3]) << 8 else { return nil }

        let nameLength = Int(set[35])
        let units = (2..<set.count / 32).flatMap { k in
            utf16LittleEndian(set[k * 32 + 2..<k * 32 + 32]).prefix(15)
        }.prefix(nameLength)
        let name = String(decoding: Array(units), as: UTF16.self)
        guard !name.isEmpty else { return nil }

        let created = UInt32(littleEndian: set, at: 8)
        let modified = UInt32(littleEndian: set, at: 12)
        return Entry(
            name: name, deleted: deleted,
            isDirectory: set[4] & 0x10 != 0,
            contiguous: set[33] & 0x02 != 0,
            cluster: UInt32(littleEndian: set, at: 32 + 20),
            size: Int64(clamping: UInt64(littleEndian: set, at: 32 + 24)),
            modified: FATDate.decode(date: UInt16(modified >> 16), time: UInt16(modified & 0xFFFF),
                                     centiseconds: set[21], utcOffset: set[23]),
            created: FATDate.decode(date: UInt16(created >> 16), time: UInt16(created & 0xFFFF),
                                    centiseconds: set[20], utcOffset: set[22]))
    }
}

private extension FixedWidthInteger {
    init(littleEndian bytes: [UInt8], at offset: Int) {
        var value = Self.zero
        for i in (0..<MemoryLayout<Self>.size).reversed() {
            value = value << 8 | Self(bytes[offset + i])
        }
        self = value
    }
}
