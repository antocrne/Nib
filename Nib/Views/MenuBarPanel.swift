import AppKit
import FinderSync
import SwiftUI
import NibCore

/// Icône de la barre des menus : le symbole de Nib, le pourcentage pendant une copie,
/// et un point quand un collage attend une décision.
///
/// Elle existe pendant toute la vie de l'app, même sans fenêtre : c'est donc elle qui applique
/// l'apparence et qui sait rouvrir la fenêtre principale.
struct MenuBarLabel: View {
    @Environment(Engine.self) private var engine
    @Environment(PasteCenter.self) private var pastes
    @Environment(WindowOpener.self) private var opener
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .default

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: pastes.needsAttention ? Self.attentionIcon : Self.icon)
            if let progress = engine.overallProgress {
                Text(verbatim: Format.percent(progress))
                    .monospacedDigit()
            }
        }
        .onAppear { opener.open = { openWindow(id: "main") } }
        .onChange(of: appearance, initial: true) { appearance.apply() }
    }

    private static let size = NSSize(width: 18, height: 18)

    private static let icon: NSImage = {
        let image = NSImage(named: "MenuBarIcon")?.copy() as? NSImage ?? NSImage()
        image.size = size
        image.isTemplate = true
        return image
    }()

    private static let attentionIcon: NSImage = {
        let image = NSImage(size: size, flipped: false) { rect in
            icon.draw(in: rect)
            let dot = NSRect(x: rect.maxX - 7, y: rect.maxY - 7, width: 7, height: 7)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// Panneau de la barre des menus : collages en attente, copies en cours, copies terminées.
struct MenuBarPanel: View {
    @Environment(Engine.self) private var engine
    @Environment(PasteCenter.self) private var pastes
    @Environment(WindowOpener.self) private var opener
    @Environment(\.openSettings) private var openSettings
    @State private var clipboard: [URL] = []
    @State private var extensionEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(12)
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            footer
        }
        .frame(width: 360)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .font(TypeScale.body)
        .tint(Theme.accent)
        .onAppear(perform: refresh)
        // Le panneau survit à sa fermeture : `onAppear` ne suffit pas à chaque ouverture.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
    }

    private func refresh() {
        clipboard = FinderClipboard.sources
        extensionEnabled = FIFinderSyncController.isExtensionEnabled
    }

    private var header: some View {
        HStack(spacing: 7) {
            NibMark(size: 14)
            Text(verbatim: "Nib").font(TypeScale.bodyEmphasis)
            Spacer()
            Text(verbatim: statusLine)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
        }
        .padding(12)
    }

    private var statusLine: String {
        let active = engine.activeEntries
        guard !active.isEmpty else { return String(localized: "Aucune copie en cours") }
        var parts = [active.count == 1 ? String(localized: "1 copie") : String(localized: "\(active.count) copies")]
        let rate = active.filter { $0.state == .running || $0.state == .verifying }
            .map(\.progress.bytesPerSecond).reduce(0, +)
        if rate > 0 { parts.append(Format.rate(rate)) }
        if let progress = engine.overallProgress {
            parts.append(Format.percent(progress))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var content: some View {
        if !extensionEnabled {
            VStack(alignment: .leading, spacing: 8) {
                Label("Activer « Copier avec Nib » dans le Finder", systemImage: "puzzlepiece.extension")
                    .font(TypeScale.bodyEmphasis)
                Text("Ajoute Copier et Coller avec Nib au clic droit du Finder.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Ouvrir les réglages des extensions") { FIFinderSyncController.showExtensionManagementInterface() }
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 10, radius: 12)
        }

        ForEach(pastes.pastes) { paste in
            PasteRow(paste: paste)
        }
        ForEach(engine.activeEntries) { entry in
            JobRow(entry: entry)
        }
        ForEach(engine.recent, id: \.summary.id) { report in
            FinishedRow(report: report)
        }

        if pastes.pastes.isEmpty && engine.activeEntries.isEmpty && engine.recent.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Theme.secondary)
                Text("Dans le Finder : clic droit sur des fichiers, Copier avec Nib, puis clic droit sur la destination, Coller avec Nib.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }

        if !clipboard.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(Theme.accent)
                Text(verbatim: clipboard.count == 1
                     ? String(localized: "Prêt à coller : « \(clipboard[0].lastPathComponent) »")
                     : String(localized: "Prêt à coller : \(clipboard.count) éléments"))
                    .font(TypeScale.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                IconButton(systemName: "xmark", help: "Oublier ces éléments") {
                    FinderClipboard.clear()
                    refresh()
                }
            }
            .padding(.leading, 4)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button("Ouvrir Nib") { opener.show() }
                .buttonStyle(.glass)
            Spacer()
            IconButton(systemName: "gearshape", help: "Réglages") {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
                openSettings()
            }
            IconButton(systemName: "power", help: "Quitter Nib") { NSApp.terminate(nil) }
        }
        .padding(10)
    }
}

/// Collage en cours d'analyse ou en attente d'une décision.
private struct PasteRow: View {
    @Environment(PasteCenter.self) private var pastes
    let paste: FinderPaste

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: paste.name)
                    .font(TypeScale.bodyEmphasis)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: details)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if case .needsDecision = paste.state {
                Button("Décider") { pastes.review(paste) }
                    .buttonStyle(.compactPrimary)
            }
            IconButton(systemName: "xmark", help: paste.state == .analyzing ? "Annuler" : "Retirer") {
                pastes.dismiss(paste)
            }
        }
        .card(padding: 10, radius: 12)
    }

    @ViewBuilder
    private var icon: some View {
        switch paste.state {
        case .analyzing:
            ProgressView().controlSize(.mini)
        case .needsDecision:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
        case .nothingToCopy:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .glow(Theme.success, radius: 4)
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(Theme.danger)
                .glow(Theme.danger, radius: 4)
        }
    }

    private var details: String {
        switch paste.state {
        case .analyzing:
            guard let progress = paste.progress else { return String(localized: "Analyse… rien n’est écrit.") }
            let items = progress.scannedSource + progress.scannedDestination
            return String(localized: "Analyse… \(Format.count(items)) éléments parcourus")
        case .needsDecision(let reason): return reason
        case .nothingToCopy(let message): return message
        case .failed(let message): return message
        }
    }
}

/// Copie en cours : barre en deux segments, temps restant, pause et annulation.
struct JobRow: View {
    @Environment(Engine.self) private var engine
    let entry: QueueEntry
    /// Afficher cette copie dans la fenêtre (absent dans la barre des menus).
    var show: (() -> Void)? = nil

    var body: some View {
        let info = ProgressInfo(entry: entry)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name)
                        .font(TypeScale.bodyEmphasis)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: "\(info.chipLabel) · \(info.percent)")
                        .font(TypeScale.captionEmphasis)
                        .foregroundStyle(info.tint)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
                if let show {
                    IconButton(systemName: "arrow.up.left.and.arrow.down.right", help: "Afficher dans la fenêtre", action: show)
                }
                IconButton(systemName: info.isPaused ? "play.fill" : "pause.fill",
                           help: info.isPaused ? "Reprendre" : "Pause") {
                    engine.togglePause(entry)
                }
                IconButton(systemName: "xmark", help: "Annuler") { confirmCancel() }
            }
            SegmentedProgress(copy: info.copyFill, verify: info.verifyFill, isRunning: info.isRunning, verifies: info.verifies, compact: true)
            Text(verbatim: [info.remaining, info.phaseLine].joined(separator: " · "))
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if let message = entry.message {
                Text(verbatim: message)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card(padding: 10, radius: 12)
    }

    /// Le panneau n'a pas de fenêtre où ouvrir une feuille : on demande dans une alerte.
    private func confirmCancel() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Annuler « \(entry.name) » ?")
        alert.informativeText = String(localized: "Les fichiers déjà copiés et complets sont conservés. Les fichiers partiels sont supprimés.")
        alert.addButton(withTitle: String(localized: "Annuler la copie"))
        alert.addButton(withTitle: String(localized: "Continuer"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { engine.cancel(entry.id) }
    }
}

/// Copie terminée : le résultat, et de quoi l'ouvrir dans le Finder.
private struct FinishedRow: View {
    @Environment(Engine.self) private var engine
    let report: JobReport

    var body: some View {
        let summary = report.summary
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                icon(summary.finalState).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: summary.name)
                        .font(TypeScale.bodyEmphasis)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: line(summary))
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if summary.finalState != .cancelled {
                    IconButton(systemName: "magnifyingglass", help: "Afficher dans le Finder") {
                        Reveal.copiedItems(sources: summary.sources.map { URL(fileURLWithPath: $0) },
                                           destination: URL(fileURLWithPath: summary.destination))
                    }
                }
                IconButton(systemName: "xmark", help: "Retirer de la liste") { engine.forget(summary.id) }
            }
            if summary.finalState != .cancelled {
                SegmentedProgress(summary: summary, compact: true)
            }
        }
        .card(padding: 10, radius: 12)
    }

    @ViewBuilder
    private func icon(_ state: JobState) -> some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .glow(Theme.success, radius: 4)
        case .cancelled:
            Image(systemName: "xmark.circle").foregroundStyle(Theme.secondary)
        default:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.danger)
                .glow(Theme.danger, radius: 4)
        }
    }

    private func line(_ summary: JobReportSummary) -> String {
        switch summary.finalState {
        case .completed:
            return summary.wasVerified
                ? String(localized: "Terminée et vérifiée · \(Format.files(summary.copiedFiles)) · \(Format.bytes(summary.copiedBytes))")
                : String(localized: "Terminée, sans vérification · \(Format.files(summary.copiedFiles)) · \(Format.bytes(summary.copiedBytes))")
        case .cancelled:
            return String(localized: "Annulée · \(Format.files(summary.copiedFiles)) déjà copiés conservés")
        case .failed:
            return String(localized: "La copie a échoué")
        default:
            return String(localized: "Terminée · \(Format.count(summary.problemCount)) non copiés · \(Format.files(summary.copiedFiles)) copiés")
        }
    }
}

/// Petit bouton à icône seule.
struct IconButton: View {
    let systemName: String
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering ? Theme.tile : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { isHovering = $0 }
    }
}
