import Foundation
import Darwin

/// Type de support physique, qui détermine la stratégie d'I/O.
public enum MediaKind: String, Codable, Sendable {
    case ssd
    case hdd
    case network
    case unknown
}

/// Famille de système de fichiers (règles de noms, limites, précision des dates).
public enum FileSystemFamily: String, Codable, Sendable {
    case apfs, hfs, exfat, fat, smb, afp, nfs, webdav, ntfs, other

    init(typeName: String) {
        switch typeName.lowercased() {
        case "apfs": self = .apfs
        case "hfs": self = .hfs
        case "exfat": self = .exfat
        case "msdos": self = .fat
        case "smbfs": self = .smb
        case "afpfs": self = .afp
        case "nfs": self = .nfs
        case "webdav": self = .webdav
        case let name where name.contains("ntfs"): self = .ntfs
        default: self = .other
        }
    }

    public var isNetwork: Bool { [.smb, .afp, .nfs, .webdav].contains(self) }

    /// Précision des dates de modification. Sert à comparer les dates sans faux conflit :
    /// FAT32 arrondit à 2 s, HFS+ et la plupart des montages réseau à la seconde.
    var timestampResolution: TimeInterval {
        switch self {
        case .apfs: 0.000_001
        case .fat: 2
        default: 1
        }
    }

    /// Taille de fichier maximale, si le système de fichiers en impose une.
    var maxFileSize: Int64? {
        self == .fat ? 4 * 1024 * 1024 * 1024 - 1 : nil
    }
}

/// Description d'un volume monté.
public struct VolumeInfo: Sendable, Codable, Equatable {
    public var mountPoint: String
    public var name: String
    public var uuid: String?
    public var fileSystemType: String
    public var family: FileSystemFamily
    public var isCaseSensitive: Bool
    public var isLocal: Bool
    public var isReadOnly: Bool
    public var isInternal: Bool
    public var supportsCloning: Bool
    public var availableCapacity: Int64
    public var blockSize: Int64
    public var deviceID: Int32
    public var mediaKind: MediaKind

    /// Identifiant stable : UUID du volume si disponible (survit à un remontage sous un autre nom).
    public var identifier: String { uuid ?? "\(fileSystemType):\(name):\(deviceID)" }

    /// Inspecte le volume qui contient `url`.
    public static func inspect(_ url: URL) throws -> VolumeInfo {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { throw POSIXFailure.current("statfs", url.path) }

        let mountPoint = stringFromCTuple(fs.f_mntonname)
        let mountedFrom = stringFromCTuple(fs.f_mntfromname)
        let typeName = stringFromCTuple(fs.f_fstypename)
        let family = FileSystemFamily(typeName: typeName)
        let isLocal = fs.f_flags & UInt32(MNT_LOCAL) != 0 && !family.isNetwork

        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeUUIDStringKey, .volumeSupportsCaseSensitiveNamesKey,
            .volumeSupportsFileCloningKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey,
        ]
        let values = try? URL(fileURLWithPath: mountPoint).resourceValues(forKeys: keys)

        // Sur le volume de démarrage, la capacité « importante » inclut l'espace purgeable.
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(values?.volumeAvailableCapacity ?? 0)
        let available = max(important, plain, Int64(fs.f_bavail) * Int64(fs.f_bsize))

        let media: MediaKind = isLocal
            ? MediaDetector.mediaKind(bsdDevice: mountedFrom)
            : .network

        var st = stat()
        let device = stat(url.path, &st) == 0 ? st.st_dev : Int32(bitPattern: UInt32(truncatingIfNeeded: fs.f_fsid.val.0))

        return VolumeInfo(
            mountPoint: mountPoint,
            name: values?.volumeName ?? (mountPoint as NSString).lastPathComponent,
            uuid: values?.volumeUUIDString,
            fileSystemType: typeName,
            family: family,
            isCaseSensitive: values?.volumeSupportsCaseSensitiveNames ?? false,
            isLocal: isLocal,
            isReadOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0,
            isInternal: values?.volumeIsInternal ?? false,
            supportsCloning: values?.volumeSupportsFileCloning ?? false,
            availableCapacity: available,
            blockSize: Int64(max(fs.f_bsize, 512)),
            deviceID: device,
            mediaKind: media
        )
    }
}

/// Emplacement persistant d'une source ou destination : retrouvable même si le volume
/// est remonté ailleurs (ex. « /Volumes/Disque 1 » après un débranchement).
public struct VolumeAnchor: Sendable, Codable, Hashable {
    public var path: String
    public var volumeUUID: String?
    public var volumeName: String?
    public var mountPoint: String
    public var pathInVolume: String
    /// Bookmark Finder (survit aux renommages). Pas de security scope : l'app n'est pas sandboxée.
    public var bookmark: Data?
    /// Adresse de remontage d'un partage réseau, qui n'a en général pas d'UUID (`nil` pour un disque local
    /// et dans les tâches créées avant cette option).
    public var remountURL: String?

    public init(url: URL) {
        let path = url.standardizedFileURL.path
        self.path = path
        let volume = try? VolumeInfo.inspect(url)
        volumeUUID = volume?.uuid
        volumeName = volume?.name
        let mount = volume?.mountPoint ?? "/"
        mountPoint = mount
        if mount == "/" {
            pathInVolume = String(path.drop(while: { $0 == "/" }))
        } else if path.hasPrefix(mount) {
            pathInVolume = String(path.dropFirst(mount.count).drop(while: { $0 == "/" }))
        } else {
            pathInVolume = path
        }
        bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        if volumeUUID == nil {
            remountURL = (try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeURLForRemountingKey]))?
                .volumeURLForRemounting?.absoluteString
        }
    }

    public var url: URL { URL(fileURLWithPath: path) }

    /// Retrouve l'emplacement actuel, ou `nil` s'il est introuvable (voir `isVolumeMounted` pour en savoir la raison).
    /// - Parameter useBookmark: suivre aussi un élément renommé ou déplacé dans son volume.
    public func resolve(useBookmark: Bool = true) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            // Vérifie que c'est bien le même volume (un autre disque peut avoir pris le même nom).
            if let uuid = volumeUUID, let current = try? VolumeInfo.inspect(URL(fileURLWithPath: path)), current.uuid != uuid {
                // Le chemin existe mais sur un autre volume : on cherche ailleurs.
            } else {
                return URL(fileURLWithPath: path)
            }
        }
        for volume in mountedVolumes() {
            let candidate = pathInVolume.isEmpty ? volume : volume.appendingPathComponent(pathInVolume)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return useBookmark ? resolveBookmark() : nil
    }

    /// Le volume de cet emplacement est-il monté, même sous un autre nom ?
    /// S'il l'est et que `resolve()` échoue, c'est l'élément lui-même qui a disparu.
    public func isVolumeMounted() -> Bool {
        if isSameVolume(URL(fileURLWithPath: mountPoint)) { return true }
        return !mountedVolumes().isEmpty
    }

    private func mountedVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeURLForRemountingKey]
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
        return mounted.filter(isSameVolume)
    }

    private func isSameVolume(_ volume: URL) -> Bool {
        let values = try? volume.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLForRemountingKey])
        if let volumeUUID { return values?.volumeUUIDString == volumeUUID }
        if let remountURL { return values?.volumeURLForRemounting?.absoluteString == remountURL }
        var fs = statfs()
        return statfs(volume.path, &fs) == 0 && stringFromCTuple(fs.f_mntonname) == mountPoint && volume.path == mountPoint
    }

    /// Suit un élément renommé ou déplacé, sans quitter son volume ni aller le chercher dans la corbeille.
    private func resolveBookmark() -> URL? {
        guard let bookmark else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &isStale),
              !url.path.contains("/.Trash"),
              FileManager.default.fileExists(atPath: url.path),
              let volume = try? VolumeInfo.inspect(url), isSameVolume(URL(fileURLWithPath: volume.mountPoint))
        else { return nil }
        return url
    }
}
