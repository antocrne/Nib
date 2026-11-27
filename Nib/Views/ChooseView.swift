import AppKit
import SwiftUI
import NibCore

/// Étape 1 : ce qu'on copie, puis où. L'analyse démarre seule dès que les deux sont choisis.
struct ChooseView: View {
    @Environment(CopyFlow.self) private var flow
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "À copier")
                if flow.sources.isEmpty {
                    DropZone(isTargeted: isTargeted) {
                        Panels.chooseSources { flow.addSources($0) }
                    }
                } else {
                    SourceRow()
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                flow.addSources(urls)
                return true
            } isTargeted: { isTargeted = $0 }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionLabel(title: "Vers")
                    Spacer()
                    Text("+ ou ⌘-clic : copier aussi vers un autre disque")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 4)
                }
                PresetBar()
                DestinationList()
            }

            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Options")
                VerifyOptionRow()
            }
        }
    }
}

/// Vérification après la copie : activée par défaut, désactivable pour aller plus vite.
struct VerifyOptionRow: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        @Bindable var flow = flow
        HStack(alignment: .center, spacing: 12) {
            IconTile(systemName: flow.verifies ? "checkmark.shield" : "shield.slash", highlighted: flow.verifies)
            VStack(alignment: .leading, spacing: 2) {
                Text("Vérifier après la copie")
                    .font(TypeScale.bodyEmphasis)
                Text(flow.verifies
                     ? "Chaque fichier est relu sur la destination et comparé à l’original. Plus sûr, mais plus long."
                     : "Plus rapide, mais rien ne garantit que les fichiers copiés sont identiques aux originaux.")
                    .font(TypeScale.caption)
                    .foregroundStyle(flow.verifies ? Theme.secondary : Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Vérifier après la copie", isOn: $flow.verifies)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .card(padding: 12)
        .animation(Theme.quick, value: flow.verifies)
    }
}

/// Zone de dépôt, cliquable pour choisir sur le disque.
private struct DropZone: View {
    let isTargeted: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("Déposer des fichiers ou des dossiers")
                    .font(TypeScale.headline)
                HStack(spacing: 3) {
                    Text("ou")
                        .foregroundStyle(Theme.secondary)
                    Text("les choisir sur le disque…")
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.accent)
                }
                .font(TypeScale.caption)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isTargeted ? Theme.accentTint : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isTargeted ? Theme.accent : Theme.dash,
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(Theme.quick, value: isTargeted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Choisir les fichiers ou dossiers à copier"))
    }
}

/// Source choisie, avec de quoi la retirer.
private struct SourceRow: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemName: flow.sourceSymbol, highlighted: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: flow.sourceName)
                    .font(TypeScale.bodyEmphasis)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: flow.sourceDetail)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retirer") { flow.removeSources() }
                .buttonStyle(.textAction)
        }
        .card(padding: 12)
    }
}

// MARK: - Préréglages

/// Préréglages (destinations habituelles et options) et création d'un nouveau.
private struct PresetBar: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(Preferences.self) private var preferences
    @State private var isCreating = false

    var body: some View {
        if !preferences.presets.isEmpty || !flow.destinations.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(preferences.presets) { preset in
                        Chip(title: preset.name, systemName: "bookmark", isActive: flow.preset?.id == preset.id) {
                            flow.apply(preset)
                        }
                    }
                    if !flow.destinations.isEmpty {
                        Chip(title: String(localized: "Enregistrer comme préréglage…"), systemName: "plus", isActive: false) {
                            isCreating = true
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .sheet(isPresented: $isCreating) {
                PresetEditor()
            }
        }
    }
}

private struct Chip: View {
    let title: String
    let systemName: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(isActive ? Theme.accent : Theme.card))
                .overlay(Capsule().strokeBorder(isActive ? .clear : Theme.cardBorder))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Création d'un préréglage à partir des destinations choisies.
struct PresetEditor: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var writeManifest = false
    @State private var algorithm: HashAlgorithm = .xxh64
    @State private var ejectWhenDone = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nouveau préréglage")
                .font(TypeScale.headline)

            TextField("Nom (par exemple : Carte caméra)", text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 4) {
                Text("Destinations").font(TypeScale.captionEmphasis).foregroundStyle(Theme.secondary)
                ForEach(flow.destinations) { destination in
                    Label(destination.name, systemImage: destination.symbolName)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Déposer un manifeste de contrôle", isOn: $writeManifest)
                ManifestExplanation()
                if writeManifest {
                    AlgorithmPicker(selection: $algorithm)
                }
            }

            Toggle("Éjecter les disques quand tout est copié et vérifié", isOn: $ejectWhenDone)

            HStack {
                Spacer()
                Button("Annuler") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Enregistrer") {
                    let preset = Preset(name: name.trimmingCharacters(in: .whitespaces),
                                        destinations: flow.destinations.map { $0.url.standardizedFileURL.path },
                                        writeManifest: writeManifest, hashAlgorithm: algorithm,
                                        ejectWhenDone: ejectWhenDone)
                    preferences.addPreset(preset)
                    flow.apply(preset)
                    dismiss()
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .onAppear {
            writeManifest = preferences.writeManifest
            algorithm = preferences.hashAlgorithm
        }
    }
}

/// Ce qu'est un manifeste de contrôle, en une phrase.
struct ManifestExplanation: View {
    var body: some View {
        Text("Un petit fichier déposé avec la copie, qui contient l’empreinte de chaque fichier. Il permet de vérifier plus tard, même sans Nib, que rien n’a changé, ou de prouver à un destinataire que les fichiers sont identiques aux originaux.")
            .font(TypeScale.caption)
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Choix de l'empreinte du manifeste.
struct AlgorithmPicker: View {
    @Binding var selection: HashAlgorithm

    var body: some View {
        Picker("Empreinte", selection: $selection) {
            Text("xxHash (rapide)").tag(HashAlgorithm.xxh64)
            Text("SHA-256 (reconnu comme preuve, plus lent)").tag(HashAlgorithm.sha256)
        }
        .pickerStyle(.radioGroup)
    }
}

// MARK: - Destinations

/// Favoris, disques branchés, destinations récentes, puis « Autre dossier… ».
private struct DestinationList: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(VolumeList.self) private var volumes
    @Environment(Preferences.self) private var preferences
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            let items = self.items
            ForEach(items) { destination in
                DestinationRow(destination: destination,
                               isSelected: flow.isSelected(destination),
                               isFavorite: preferences.isFavorite(destination.url),
                               canAdd: !flow.destinations.isEmpty && !flow.isSelected(destination),
                               canRemove: flow.isMultiple && flow.isSelected(destination))
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            if volumes.destinations.isEmpty {
                Text("Aucun disque externe branché.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            OtherFolderRow {
                Panels.chooseFolder { url in
                    let destination = Destination.folder(url)
                    if NSEvent.modifierFlags.contains(.command) || !flow.destinations.isEmpty && flow.isMultiple {
                        flow.add(destination)
                    } else {
                        flow.choose(destination)
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(isTargeted ? Theme.accentTint : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(isTargeted ? Theme.accentLine : Theme.cardBorder))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // Un dossier déposé sur la liste devient la destination.
        .dropDestination(for: URL.self) { urls, _ in
            guard let folder = urls.first(where: { $0.hasDirectoryPath }) else { return false }
            flow.choose(Destination.folder(folder))
            return true
        } isTargeted: { isTargeted = $0 }
    }

    /// Favoris d'abord, puis les disques branchés, puis jusqu'à trois dossiers récents.
    private var items: [Destination] {
        var result: [Destination] = []
        var seen = Set<String>()
        let mounted = volumes.destinations
        func key(_ url: URL) -> String { url.standardizedFileURL.path }
        func add(_ destination: Destination) {
            if seen.insert(key(destination.url)).inserted { result.append(destination) }
        }
        func destination(for path: String) -> Destination? {
            guard !seen.contains(path), FileManager.default.fileExists(atPath: path) else { return nil }
            return mounted.first { key($0.url) == path } ?? Destination.folder(URL(fileURLWithPath: path))
        }

        for path in preferences.favorites { destination(for: path).map(add) }
        mounted.forEach(add)
        var recentFolders = 0
        for path in preferences.recents where recentFolders < 3 {
            if let recent = destination(for: path) {
                add(recent)
                recentFolders += 1
            }
        }
        flow.destinations.forEach(add)
        return result
    }
}

private struct DestinationRow: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(Preferences.self) private var preferences
    let destination: Destination
    let isSelected: Bool
    let isFavorite: Bool
    let canAdd: Bool
    let canRemove: Bool
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 12) {
                    IconTile(systemName: destination.symbolName, highlighted: isSelected)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(verbatim: destination.name)
                                .font(TypeScale.bodyEmphasis)
                                .lineLimit(1)
                            if isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        Text(verbatim: destination.detail)
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let free = destination.freeLabel {
                        VStack(alignment: .trailing, spacing: 5) {
                            Text(verbatim: free)
                                .font(TypeScale.caption)
                                .foregroundStyle(Theme.secondary)
                            if let used = destination.usedFraction {
                                CapacityBar(used: used)
                            }
                        }
                    }
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 2) {
                IconButton(systemName: "folder.badge.plus",
                           help: destination.kind == .folder ? "Choisir un dossier à l’intérieur" : "Choisir un dossier sur ce disque") {
                    Panels.chooseFolder(in: destination.url) { url in
                        flow.replace(destination, with: Destination.folder(url))
                    }
                }
                .opacity(isHovering || isSelected ? 1 : 0)
                IconButton(systemName: isFavorite ? "star.fill" : "star",
                           help: isFavorite ? "Retirer des favoris" : "Ajouter aux favoris") {
                    preferences.toggleFavorite(destination.url)
                }
                .opacity(isHovering || isFavorite ? 1 : 0)
                if canAdd {
                    IconButton(systemName: "plus", help: "Copier aussi vers cette destination") {
                        flow.add(destination)
                    }
                    .opacity(isHovering ? 1 : 0)
                } else if canRemove {
                    IconButton(systemName: "minus", help: "Ne plus copier vers cette destination") {
                        flow.remove(destination)
                    }
                    .opacity(isHovering ? 1 : 0)
                }
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 18)
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
        }
        .background(isSelected ? Theme.accentTint : (isHovering ? Theme.tile : .clear))
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Clic : cette destination seule. ⌘-clic : l'ajouter (ou la retirer) aux autres.
    private func select() {
        if NSEvent.modifierFlags.contains(.command) {
            if isSelected { flow.remove(destination) } else { flow.add(destination) }
        } else {
            flow.choose(destination)
        }
    }
}

private struct OtherFolderRow: View {
    let choose: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                IconTile(systemName: "folder.badge.plus")
                Text("Autre dossier…")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isHovering ? Theme.tile : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// Jauge d'occupation d'un disque.
private struct CapacityBar: View {
    let used: Double

    var body: some View {
        Capsule()
            .fill(Theme.track)
            .frame(width: 84, height: 4)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Theme.secondary)
                    .frame(width: max(4, 84 * used), height: 4)
            }
            .accessibilityHidden(true)
    }
}

/// Panneaux de choix, en feuille sur la fenêtre (et non modaux pour toute l'app).
@MainActor
enum Panels {
    static func chooseSources(_ completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = String(localized: "Choisir")
        present(panel) { completion(panel.urls) }
    }

    /// - Parameter directory: dossier où le panneau s'ouvre (un disque, pour y choisir un dossier).
    static func chooseFolder(in directory: URL? = nil, _ completion: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.directoryURL = directory
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Copier ici")
        present(panel) { if let url = panel.url { completion(url) } }
    }

    private static func present(_ panel: NSOpenPanel, onOK: @escaping () -> Void) {
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { onOK() }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }
}
