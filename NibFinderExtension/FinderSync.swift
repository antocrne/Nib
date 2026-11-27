import AppKit
import FinderSync

/// Menu contextuel du Finder : « Copier avec Nib » et « Coller avec Nib ».
///
/// L'extension est sandboxée et n'ouvre aucun fichier : elle transmet seulement des chemins à
/// l'application, qui fait l'analyse et la copie (voir `FinderClipboard`).
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        watchVolumes()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(volumesDidChange), name: NSWorkspace.didMountNotification, object: nil)
        center.addObserver(self, selector: #selector(volumesDidChange), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    /// « / » ne couvre que le disque de démarrage : chaque volume monté doit être déclaré.
    private func watchVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        FIFinderSyncController.default().directoryURLs = Set(volumes + [URL(fileURLWithPath: "/")])
    }

    @objc private func volumesDidChange() {
        watchVolumes()
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let menu = NSMenu(title: "")
        if menuKind == .contextualMenuForItems || menuKind == .contextualMenuForSidebar {
            menu.addItem(withTitle: String(localized: "Copier avec Nib"), action: #selector(copyWithNib(_:)), keyEquivalent: "")
        }
        if menuKind != .toolbarItemMenu, let title = pasteTitle(for: FinderClipboard.sources) {
            menu.addItem(withTitle: title, action: #selector(pasteWithNib(_:)), keyEquivalent: "")
        }
        return menu
    }

    private func pasteTitle(for sources: [URL]) -> String? {
        switch sources.count {
        case 0: nil
        case 1: String(localized: "Coller « \(sources[0].lastPathComponent) » avec Nib")
        default: String(localized: "Coller \(sources.count) éléments avec Nib")
        }
    }

    @objc private func copyWithNib(_ sender: AnyObject?) {
        let controller = FIFinderSyncController.default()
        let urls = controller.selectedItemURLs() ?? []
        if !urls.isEmpty {
            FinderClipboard.setSources(urls)
        } else if let target = controller.targetedURL() {
            FinderClipboard.setSources([target])
        }
    }

    @objc private func pasteWithNib(_ sender: AnyObject?) {
        let controller = FIFinderSyncController.default()
        // Un seul dossier sélectionné reçoit les éléments ; sinon, ils vont dans le dossier affiché.
        let selection = controller.selectedItemURLs() ?? []
        let destination = selection.count == 1 && selection[0].hasDirectoryPath ? selection[0] : controller.targetedURL()
        guard let destination, let url = FinderClipboard.makePasteRequest(into: destination) else { return }

        // Nib.app/Contents/PlugIns/NibFinderExtension.appex : on vise l'application qui
        // contient l'extension, et pas une autre copie de Nib.
        let app = Bundle.main.bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
    }
}
