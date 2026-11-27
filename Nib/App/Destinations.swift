import AppKit
import Observation
import NibCore

/// Une destination possible : un disque branché, un volume réseau ou un dossier choisi.
struct Destination: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        case externalSSD, externalDisk, network, folder
    }

    let url: URL
    let name: String
    let kind: Kind
    /// « APFS », « exFAT », « SMB »…
    let fileSystem: String?
    let total: Int64?
    let available: Int64?
    /// Racine du volume qui contient la destination (pour l'éjecter).
    let volumeURL: URL?
    let volumeName: String?
    let isEjectable: Bool

    var id: URL { url }

    var symbolName: String {
        switch kind {
        case .externalSSD, .externalDisk: "externaldrive"
        case .network: "server.rack"
        case .folder: "folder"
        }
    }

    private var kindLabel: String {
        switch kind {
        case .externalSSD: String(localized: "SSD externe")
        case .externalDisk: String(localized: "Disque externe")
        case .network: String(localized: "Réseau")
        case .folder: volumeName.map { String(localized: "Dossier sur \($0)") } ?? String(localized: "Dossier")
        }
    }

    /// « SSD externe · APFS · 2 To »
    var detail: String {
        [kindLabel, fileSystem, total.map(Format.bytes)].compactMap { $0 }.joined(separator: " · ")
    }

    /// « 1,4 To libres »
    var freeLabel: String? {
        available.map { String(localized: "\(Format.bytes($0)) libres") }
    }

    var usedFraction: Double? {
        guard let total, let available, total > 0 else { return nil }
        return min(max(1 - Double(available) / Double(total), 0), 1)
    }

    /// Libellé court pour la carte du trajet : « 1,4 To libres · SSD externe ».
    var routeDetail: String {
        [freeLabel, kindLabel].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Construction

    private static let volumeKeys: Set<URLResourceKey> = [
        .volumeNameKey, .volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey, .volumeIsBrowsableKey,
        .volumeIsRootFileSystemKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeURLKey,
    ]

    /// Disques externes et volumes réseau branchés, où l'on peut écrire. Le disque interne n'est pas
    /// listé : on y copie avec « Autre dossier… ».
    static func mountedVolumes() -> [Destination] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(volumeKeys),
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url -> Destination? in
            guard let values = try? url.resourceValues(forKeys: volumeKeys) else { return nil }
            if values.volumeIsRootFileSystem == true || values.volumeIsBrowsable == false
                || values.volumeIsReadOnly == true { return nil }
            let isLocal = values.volumeIsLocal ?? true
            if isLocal && values.volumeIsInternal == true { return nil }
            let info = try? VolumeInfo.inspect(url)
            let kind: Kind = !isLocal || info?.mediaKind == .network ? .network
                : (info?.mediaKind == .ssd ? .externalSSD : .externalDisk)
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            return Destination(
                url: url, name: name, kind: kind,
                fileSystem: info.flatMap { fileSystemName($0.family) },
                total: values.volumeTotalCapacity.map(Int64.init),
                available: values.volumeAvailableCapacity.map(Int64.init),
                volumeURL: url, volumeName: name,
                isEjectable: !isLocal || values.volumeIsEjectable == true || values.volumeIsRemovable == true)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Un dossier choisi avec « Autre dossier… » (ou déposé sur la liste).
    static func folder(_ url: URL) -> Destination {
        let values = try? url.resourceValues(forKeys: volumeKeys)
        let volumeURL = values?.volume
        let volumeName = values?.volumeLocalizedName ?? values?.volumeName
        // Un dossier qui est lui-même la racine d'un volume est présenté comme ce volume.
        if let volumeURL, volumeURL.standardizedFileURL == url.standardizedFileURL,
           let volume = mountedVolumes().first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            return volume
        }
        let isLocal = values?.volumeIsLocal ?? true
        return Destination(
            url: url, name: url.lastPathComponent, kind: .folder, fileSystem: nil,
            total: values?.volumeTotalCapacity.map(Int64.init),
            available: values?.volumeAvailableCapacity.map(Int64.init),
            volumeURL: volumeURL, volumeName: volumeName,
            isEjectable: values?.volumeIsInternal != true
                && (!isLocal || values?.volumeIsEjectable == true || values?.volumeIsRemovable == true))
    }

    private static func fileSystemName(_ family: FileSystemFamily) -> String? {
        switch family {
        case .apfs: "APFS"
        case .hfs: String(localized: "Mac OS étendu")
        case .exfat: "exFAT"
        case .fat: "FAT32"
        case .smb: "SMB"
        case .afp: "AFP"
        case .nfs: "NFS"
        case .webdav: "WebDAV"
        case .ntfs: "NTFS"
        case .other: nil
        }
    }
}

/// Liste des disques branchés, tenue à jour quand un volume apparaît ou disparaît.
@MainActor
@Observable
final class VolumeList {
    private(set) var destinations: [Destination] = []

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    func refresh() {
        Task {
            destinations = await Task.detached(priority: .userInitiated) { Destination.mountedVolumes() }.value
        }
    }
}
