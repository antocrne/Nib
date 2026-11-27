import FinderSync
import SwiftUI

/// Accueil au premier lancement, en trois étapes : ce que fait Nib, le Finder, l'ouverture de session.
struct OnboardingView: View {
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var extensionEnabled = FIFinderSyncController.isExtensionEnabled
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: finder
                default: login
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 36)
            .padding(.top, 32)
            .transition(.opacity)

            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<3) { index in
                        Circle()
                            .fill(index == step ? Theme.accent : Theme.track)
                            .frame(width: 6, height: 6)
                    }
                }
                Spacer()
                if step < 2 {
                    Button("Passer") { finish() }
                        .buttonStyle(.textAction)
                    Button("Continuer") { withAnimation(Theme.quick) { step += 1 } }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Commencer") { finish() }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .frame(height: 68)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
        .frame(width: 520, height: 420)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            extensionEnabled = FIFinderSyncController.isExtensionEnabled
            launchAtLogin = LaunchAtLogin.isEnabled
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            NibMark(size: 56)
            Text("Bienvenue dans Nib")
                .font(TypeScale.title)
            Text("Nib copie des fichiers vers des disques et des NAS, puis relit chaque fichier copié pour vérifier qu’il est identique à l’original.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                InfoLine(systemName: "magnifyingglass", text: String(localized: "Une analyse d’abord : rien n’est écrit avant de cliquer sur Copier."))
                InfoLine(systemName: "checkmark.shield", text: String(localized: "Une vérification ensuite : chaque fichier est relu sur la destination."))
                InfoLine(systemName: "arrow.clockwise", text: String(localized: "Un disque débranché ou un Mac éteint ? La copie reprend où elle en était."))
            }
            .padding(.top, 6)
        }
    }

    private var finder: some View {
        VStack(spacing: 14) {
            Image(systemName: "cursorarrow.click.2")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.accent)
            Text("Copier depuis le Finder")
                .font(TypeScale.title)
            Text("Clic droit sur des fichiers, « Copier avec Nib », puis clic droit sur le dossier de destination, « Coller avec Nib ». Si rien ne demande de décision, la copie démarre seule et se suit dans la barre des menus.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if extensionEnabled {
                Label("Activé", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.success)
                    .glow(Theme.success, radius: 4)
            } else {
                Button("Activer dans Réglages Système") { FIFinderSyncController.showExtensionManagementInterface() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                Text("Cocher « Nib » dans les extensions du Finder.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private var login: some View {
        VStack(spacing: 14) {
            Image(systemName: "menubar.rectangle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.accent)
            Text("Toujours prêt")
                .font(TypeScale.title)
            Text("Nib peut s’ouvrir à l’ouverture de session, discrètement, dans la barre des menus : un collage depuis le Finder démarre alors sans attendre.")
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Ouvrir Nib à l’ouverture de session", isOn: Binding(
                get: { launchAtLogin },
                set: { enabled in
                    try? LaunchAtLogin.setEnabled(enabled)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }))
                .toggleStyle(.switch)
                .fixedSize()
            Text("Modifiable à tout moment dans les Réglages de Nib (⌘,).")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
        }
    }

    private func finish() {
        preferences.onboardingDone = true
        dismiss()
    }
}
