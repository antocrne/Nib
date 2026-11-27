import Foundation
import Darwin

/// Nature d'une entrée du système de fichiers.
public enum EntryKind: String, Codable, Sendable {
    case file
    case directory
    case symlink
    /// Socket, FIFO, périphérique : non copiable, signalé dans le rapport.
    case other
}

/// Entrée découverte lors du parcours (source ou destination).
public struct FileEntry: Sendable, Codable, Hashable {
    /// Chemin relatif (séparateur « / », sans « / » initial), dans la forme Unicode d'origine.
    /// Pour une source, il commence par le nom de l'élément déposé (sémantique Finder).
    public var relativePath: String
    public var kind: EntryKind
    public var size: Int64
    public var modificationDate: Date
    public var creationDate: Date
    /// Numéro d'inode : sur disque dur, lire dans l'ordre des inodes limite les déplacements de tête.
    public var inode: UInt64
    /// `st_flags` (verrouillé, caché, dataless…).
    public var flags: UInt32
    public var permissions: UInt16

    public var name: String {
        relativePath.split(separator: "/").last.map(String.init) ?? relativePath
    }

    /// Fichier iCloud non téléchargé : le lire déclencherait un téléchargement.
    public var isDataless: Bool { flags & FileFlags.dataless != 0 }
    /// Fichier verrouillé dans Finder (uchg) ou par le système (schg).
    public var isLocked: Bool { flags & (FileFlags.userImmutable | FileFlags.systemImmutable) != 0 }

    init(relativePath: String, stat st: stat) {
        self.relativePath = relativePath
        switch st.st_mode & S_IFMT {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        size = kind == .directory ? 0 : Int64(st.st_size)
        modificationDate = st.st_mtimespec.date
        creationDate = st.st_birthtimespec.date
        inode = UInt64(st.st_ino)
        flags = st.st_flags
        permissions = UInt16(st.st_mode & 0o7777)
    }

    public init(
        relativePath: String, kind: EntryKind, size: Int64, modificationDate: Date,
        creationDate: Date? = nil, inode: UInt64 = 0, flags: UInt32 = 0, permissions: UInt16 = 0o644
    ) {
        self.relativePath = relativePath
        self.kind = kind
        self.size = size
        self.modificationDate = modificationDate
        self.creationDate = creationDate ?? modificationDate
        self.inode = inode
        self.flags = flags
        self.permissions = permissions
    }
}

/// Normalisation des chemins pour la comparaison source / destination.
///
/// - Unicode : tout est ramené en NFC. HFS+ stocke en NFD, APFS conserve la forme d'origine,
///   SMB dépend du serveur : comparer en NFC évite de prendre « café » (NFD) et « café » (NFC)
///   pour deux fichiers différents.
/// - Casse : si la destination est insensible à la casse (APFS par défaut, exFAT, SMB),
///   « Photo.JPG » et « photo.jpg » désignent le même fichier.
enum PathKey {
    static func make(_ relativePath: String, caseSensitive: Bool) -> String {
        let normalized = relativePath.precomposedStringWithCanonicalMapping
        return caseSensitive ? normalized : normalized.lowercased()
    }
}

/// Résout un chemin relatif source vers le chemin réel dans la destination,
/// en réutilisant la casse et la forme Unicode des dossiers / fichiers déjà présents.
/// Ex. : source « photos/2024/a.jpg », destination existante « Photos/2024 » (insensible à la casse)
/// → « Photos/2024/a.jpg ».
struct DestinationPathResolver {
    let caseSensitive: Bool
    /// Clé normalisée → chemin réel, pour toutes les entrées existantes de la destination.
    private(set) var actualByKey: [String: String]

    init(destinationEntries: [FileEntry], caseSensitive: Bool) {
        self.caseSensitive = caseSensitive
        var map: [String: String] = [:]
        map.reserveCapacity(destinationEntries.count)
        for entry in destinationEntries {
            map[PathKey.make(entry.relativePath, caseSensitive: caseSensitive)] = entry.relativePath
        }
        actualByKey = map
    }

    func resolve(_ sourceRelativePath: String) -> String {
        var resolved = ""
        for component in sourceRelativePath.split(separator: "/", omittingEmptySubsequences: true) {
            let candidate = resolved.isEmpty ? String(component) : resolved + "/" + component
            resolved = actualByKey[PathKey.make(candidate, caseSensitive: caseSensitive)] ?? candidate
        }
        return resolved
    }

    func key(_ path: String) -> String { PathKey.make(path, caseSensitive: caseSensitive) }
}
