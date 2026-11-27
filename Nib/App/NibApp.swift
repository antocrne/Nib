import AppKit
import SwiftUI

/// Nib : une fenêtre pour préparer une copie, la barre des menus pour suivre les copies,
/// et le Finder (« Copier / Coller avec Nib ») pour copier sans ouvrir la fenêtre.
@main
struct NibApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var app

    var body: some Scene {
        Window("Nib", id: "main") {
            RootView()
                .environment(app.flow)
                .environment(app.volumes)
                .environment(app.opener)
                .environment(app.preferences)
                .environment(app.engine)
                .accentRefresh()
                .frame(minWidth: 760, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 880, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nouvelle copie") {
                    app.flow.newCopy()
                    app.opener.show()
                }
                .keyboardShortcut("n")
                .disabled(!app.flow.canStartNewCopy)
            }
            CommandGroup(after: .sidebar) {
                Button("Historique") {
                    app.opener.show()
                    app.opener.showsHistory = true
                }
                .keyboardShortcut("y")
            }
        }

        MenuBarExtra {
            MenuBarPanel()
                .accentRefresh()
                .environment(app.engine)
                .environment(app.pastes)
                .environment(app.opener)
        } label: {
            MenuBarLabel()
                .environment(app.engine)
                .environment(app.pastes)
                .environment(app.opener)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .accentRefresh()
                .environment(app.preferences)
        }
    }
}

/// Ouvre la fenêtre principale, y compris quand Nib ne vit que dans la barre des menus.
@MainActor
@Observable
final class WindowOpener {
    /// Fourni par la barre des menus, qui existe pendant toute la vie de l'app.
    @ObservationIgnored var open: () -> Void = {}
    /// Lancement par un collage depuis le Finder ou à l'ouverture de session : la fenêtre ne doit pas s'ouvrir.
    @ObservationIgnored var startsInBackground = false
    /// Feuille de l'historique ouverte sur la fenêtre.
    var showsHistory = false

    func show() {
        startsInBackground = false
        NSApp.setActivationPolicy(.regular)
        open()
        NSApp.activate()
    }
}

/// Cycle de vie : Nib reste dans la barre des menus quand sa fenêtre est fermée, et n'a d'icône dans
/// le Dock que lorsqu'une fenêtre est ouverte. Quitter pendant une copie demande confirmation, puis
/// enregistre l'état pour que la copie reprenne au prochain lancement.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine: Engine
    let preferences = Preferences()
    let flow: CopyFlow
    let pastes: PasteCenter
    let volumes = VolumeList()
    let opener = WindowOpener()
    private var didFinishLaunching = false

    override init() {
        engine = Engine()
        flow = CopyFlow(engine: engine, preferences: preferences)
        pastes = PasteCenter(engine: engine, flow: flow, preferences: preferences)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Appearance.applyStored()
        // Ouverture de session : Nib démarre dans la barre des menus, sans fenêtre.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.eventID == kAEOpenApplication,
           event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            opener.startsInBackground = true
            NSApp.setActivationPolicy(.accessory)
        }
        // Reçu avant que la fenêtre s'ouvre : un collage depuis un Nib fermé reste ainsi sans fenêtre.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        pastes.showWindow = { [weak self] in self?.opener.show() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowsDidChange), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
        Task {
            await engine.start()
            flow.start()
        }
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        if !didFinishLaunching {
            opener.startsInBackground = true
            NSApp.setActivationPolicy(.accessory)
        }
        if let request = FinderClipboard.takePasteRequest(from: url) {
            Task {
                await engine.start()
                pastes.paste(sources: request.sources, into: request.destination)
            }
        }
        // macOS repasse l'application en mode normal à chaque URL reçue, même sans fenêtre.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.windowsDidChange()
        }
    }

    // MARK: Fenêtres et Dock

    private func isMainWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel)
    }

    @objc private func windowsDidChange() {
        let hasWindow = NSApp.windows.contains { isMainWindow($0) && $0.isVisible }
        NSApp.setActivationPolicy(hasWindow ? .regular : .accessory)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let hasOther = NSApp.windows.contains { $0 !== closing && isMainWindow($0) && $0.isVisible }
        if let closing, isMainWindow(closing), !hasOther {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !NSApp.windows.contains(where: { isMainWindow($0) && $0.isVisible }) { opener.show() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard engine.hasActiveCopy else { return .terminateNow }
        if !isSystemQuit {
            let alert = NSAlert()
            alert.messageText = String(localized: "Une copie est en cours")
            alert.informativeText = String(localized: "Quitter Nib l’arrête. Elle reprendra là où elle en était au prochain lancement.")
            alert.addButton(withTitle: String(localized: "Continuer la copie"))
            alert.addButton(withTitle: String(localized: "Quitter"))
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        Task {
            await engine.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// `keyAEQuitReason` n'est présent que lorsque le système demande de quitter (extinction, fin de session).
    private var isSystemQuit: Bool {
        NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(0x7768_793F)) != nil
    }
}
