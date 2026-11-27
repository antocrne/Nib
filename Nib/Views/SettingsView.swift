import FinderSync
import SwiftUI
import NibCore

/// Réglages (⌘,). Chaque choix s'applique tout de suite.
struct SettingsView: View {
    @Environment(Preferences.self) private var preferences
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .default
    @State private var extensionEnabled = FIFinderSyncController.isExtensionEnabled
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var loginNeedsApproval = LaunchAtLogin.requiresApproval
    @State private var loginError: String?

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Picker("Apparence", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Automatique suit le réglage de macOS.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }

            Section("Général") {
                Toggle("Ouvrir Nib à l’ouverture de session", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }))
                Text("Nib démarre dans la barre des menus, sans ouvrir sa fenêtre.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                if loginNeedsApproval {
                    HStack {
                        Text("macOS attend une autorisation dans Réglages Système.")
                            .foregroundStyle(Theme.warning)
                        Spacer()
                        Button("Ouvrir Réglages Système") { LaunchAtLogin.openSystemSettings() }
                    }
                }
                if let loginError {
                    Text(verbatim: loginError).foregroundStyle(Theme.danger)
                }
            }

            Section("Copie") {
                Toggle("Déposer un manifeste de contrôle avec chaque copie", isOn: $preferences.writeManifest)
                ManifestExplanation()
                if preferences.writeManifest {
                    AlgorithmPicker(selection: $preferences.hashAlgorithm)
                    Text("Le manifeste est enregistré à la racine de la destination, à côté des fichiers copiés. Pour le vérifier sans Nib : `shasum -a 256 -c` ou `xxhsum -c` dans le Terminal, depuis ce dossier.")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Préréglages") {
                if preferences.presets.isEmpty {
                    Text("Aucun préréglage. Après avoir choisi une ou plusieurs destinations, « Enregistrer comme préréglage… » les garde, avec leurs options.")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(preferences.presets) { preset in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: preset.name).font(TypeScale.bodyEmphasis)
                            Text(verbatim: presetDetail(preset))
                                .font(TypeScale.caption)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Supprimer", role: .destructive) { preferences.deletePreset(preset) }
                    }
                }
            }

            Section("Finder") {
                HStack {
                    Label(extensionEnabled ? String(localized: "Copier et Coller avec Nib sont activés")
                                           : String(localized: "Copier et Coller avec Nib sont désactivés"),
                          systemImage: extensionEnabled ? "checkmark.circle.fill" : "puzzlepiece.extension")
                        .foregroundStyle(extensionEnabled ? Theme.success : Theme.warning)
                    Spacer()
                    Button("Ouvrir les réglages") { FIFinderSyncController.showExtensionManagementInterface() }
                }
                Text("Dans le Finder : clic droit sur des fichiers, Copier avec Nib, puis clic droit sur le dossier de destination, Coller avec Nib. Si rien ne demande de décision, la copie démarre seule et apparaît dans la barre des menus.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 620)
        .tint(Theme.accent)
        .onChange(of: appearance) { appearance.apply() }
        // L'extension et l'ouverture de session se règlent aussi dans Réglages Système.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func presetDetail(_ preset: Preset) -> String {
        var parts = [preset.destinations.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and))]
        if preset.writeManifest {
            parts.append(preset.hashAlgorithm == .sha256 ? String(localized: "manifeste SHA-256") : String(localized: "manifeste xxHash"))
        }
        if preset.ejectWhenDone { parts.append(String(localized: "éjection à la fin")) }
        return parts.joined(separator: " · ")
    }

    private func refresh() {
        extensionEnabled = FIFinderSyncController.isExtensionEnabled
        launchAtLogin = LaunchAtLogin.isEnabled
        loginNeedsApproval = LaunchAtLogin.requiresApproval
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            try LaunchAtLogin.setEnabled(enabled)
        } catch {
            loginError = error.localizedDescription
        }
        refresh()
    }
}
