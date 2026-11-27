import SwiftUI
import NibCore

/// Barre d'action : une phrase à gauche, un seul bouton principal à droite.
struct BottomBar: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        HStack(spacing: 12) {
            content
        }
        .padding(.horizontal, 24)
        .frame(height: 68)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.stage {
        case .choosing, .analyzing:
            Caption(text: waitingCaption)
            Spacer()
            Button("Copier") {}
                .buttonStyle(.primary)
                .disabled(true)

        case .ready:
            Caption(text: flow.otherEntries.isEmpty
                    ? String(localized: "Rien n’est écrit avant de cliquer sur Copier.")
                    : String(localized: "Si le disque est déjà occupé par une autre copie, celle-ci attendra son tour."))
            Spacer()
            Button("Copier") { flow.copy() }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(!flow.canCopy)

        case .decision:
            Caption(text: decisionCaption)
            Spacer()
            if flow.policy == .replace {
                Button("Remplacer et copier") { flow.copy() }
                    .buttonStyle(.destructivePrimary)
                    .disabled(!flow.canCopy)
            } else {
                Button("Copier") { flow.copy() }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!flow.canCopy)
            }

        case .blocked:
            Caption(text: String(localized: "Choisir une autre destination ou corriger le problème."))
            Spacer()
            Button("Analyser de nouveau") { flow.analyze() }
                .buttonStyle(.glass)
                .controlSize(.large)
            Button("Copier") {}
                .buttonStyle(.primary)
                .disabled(true)

        case .nothingToCopy:
            NewCopyButton()
            Spacer()
            Button("Afficher dans le Finder") { flow.showInFinder() }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)

        case .copying:
            if flow.confirmingCancel {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Annuler la copie ?").font(TypeScale.bodyEmphasis)
                    Caption(text: String(localized: "Les fichiers déjà copiés et complets sont conservés."))
                }
                Spacer()
                Button("Continuer la copie") { flow.confirmingCancel = false }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Button("Annuler la copie") { flow.cancelCopy() }
                    .buttonStyle(.destructivePrimary)
            } else {
                let info = ProgressInfo(entry: flow.entry)
                StatusChip(label: flow.isMultiple && info.isRunning
                               ? "\(info.chipLabel) · \(flow.entry?.destinationVolumeName ?? "")"
                               : info.chipLabel,
                           color: info.tint, isRunning: info.isRunning)
                Spacer()
                Button {
                    flow.newCopy()
                } label: {
                    Label("Préparer une autre copie", systemImage: "plus")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .help("Cette copie continue ; la suivante attendra son tour si elle vise le même disque.")
                Button {
                    flow.togglePause()
                } label: {
                    Label(flow.isPaused ? "Reprendre" : "Pause",
                          systemImage: flow.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                Button("Annuler") { flow.confirmingCancel = true }
                    .buttonStyle(.glass)
                    .controlSize(.large)
            }

        case .finished:
            NewCopyButton()
            Spacer()
            if flow.canEject || flow.ejected {
                Button {
                    flow.eject()
                } label: {
                    Label(flow.ejectLabel, systemImage: "eject")
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(flow.ejected)
            }
            Button("Afficher dans le Finder") { flow.showInFinder() }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(flow.ejected)

        case .cancelled:
            NewCopyButton()
            Spacer()
            Caption(text: String(localized: "Les fichiers déjà copiés seront ignorés."))
            Button("Relancer la copie") { flow.copyAgain() }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var waitingCaption: String {
        if flow.stage == .analyzing { return String(localized: "Rien n’est écrit pendant l’analyse.") }
        switch (flow.sources.isEmpty, flow.destinations.isEmpty) {
        case (true, true): return String(localized: "Choisir quoi copier, puis où.")
        case (false, true): return String(localized: "Choisir maintenant la destination.")
        case (true, false): return String(localized: "Choisir maintenant quoi copier.")
        case (false, false): return ""
        }
    }

    private var decisionCaption: String {
        if flow.isMultiple { return String(localized: "Copie vers \(flow.targets.count) destinations, l’une après l’autre") }
        guard let summary = flow.digest?.plan.summary else { return "" }
        return String(localized: "\(Format.files(summary.transferFiles)) · \(Format.bytes(summary.transferBytes)) seront copiés")
    }
}

private struct Caption: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.secondary)
            .lineLimit(2)
    }
}

private struct NewCopyButton: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        Button {
            flow.newCopy()
        } label: {
            Label("Nouvelle copie", systemImage: "plus")
        }
        .buttonStyle(.textAction)
    }
}
