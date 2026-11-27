import SwiftUI
import NibCore

/// Historique des copies : liste avec recherche, bilan de chacune, et « Copier aussi vers… »
/// pour envoyer les mêmes fichiers sur un autre disque.
struct HistoryView: View {
    @Environment(Engine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Historique").font(TypeScale.headline)
                Spacer()
                TextField("Rechercher", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                Button("Fermer") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .frame(height: 56)
            Rectangle().fill(Theme.hairline).frame(height: 1)

            if engine.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Theme.secondary)
                    Text("Aucune copie pour l’instant")
                        .font(TypeScale.headline)
                    Text("Chaque copie terminée et son bilan sont gardés ici.")
                        .foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(filtered) { summary in
                                HistoryRow(summary: summary, isSelected: selection == summary.id) {
                                    selection = summary.id
                                }
                            }
                            if filtered.isEmpty {
                                Text("Aucun résultat.")
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.top, 20)
                            }
                        }
                        .padding(8)
                    }
                    .frame(width: 320)
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    Group {
                        if let summary = engine.history.first(where: { $0.id == selection }) {
                            HistoryDetail(summary: summary, close: { dismiss() })
                                .id(summary.id)
                        } else {
                            Text("Choisir une copie dans la liste.")
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 820, height: 540)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .font(TypeScale.body)
        .tint(Theme.accent)
        .onAppear {
            engine.reloadHistory()
            if selection == nil { selection = engine.history.first?.id }
        }
    }

    private var filtered: [JobReportSummary] {
        let terms = query.trimmingCharacters(in: .whitespaces)
        guard !terms.isEmpty else { return engine.history }
        return engine.history.filter { summary in
            ([summary.name, summary.destination] + summary.sources)
                .contains { $0.localizedStandardContains(terms) }
        }
    }
}

private struct HistoryRow: View {
    let summary: JobReportSummary
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 10) {
                StateIcon(state: summary.finalState)
                    .frame(width: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: summary.name)
                        .font(TypeScale.bodyEmphasis)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: "\(Format.dateTime(summary.finishedAt)) · \(Format.files(summary.copiedFiles)) · \(Format.bytes(summary.copiedBytes))")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Theme.accentTint : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Icône d'état d'une copie terminée.
struct StateIcon: View {
    let state: JobState

    var body: some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .glow(Theme.success, radius: 4)
        case .cancelled:
            Image(systemName: "xmark.circle")
                .foregroundStyle(Theme.secondary)
        default:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.danger)
                .glow(Theme.danger, radius: 4)
        }
    }
}

/// Bilan d'une copie passée.
private struct HistoryDetail: View {
    @Environment(Engine.self) private var engine
    @Environment(CopyFlow.self) private var flow
    let summary: JobReportSummary
    let close: () -> Void
    @State private var report: JobReport?

    private var sourceURLs: [URL] { summary.sources.map { URL(fileURLWithPath: $0) } }
    private var sourcesAvailable: Bool {
        !sourceURLs.isEmpty && sourceURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    StateIcon(state: summary.finalState)
                    Text(verbatim: title).font(TypeScale.headline)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: summary.name).font(TypeScale.bodyEmphasis)
                    Text(verbatim: Format.dateTime(summary.finishedAt))
                        .foregroundStyle(Theme.secondary)
                    Text(verbatim: "\(summary.sources.joined(separator: ", ")) → \(summary.destination)")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                if summary.finalState != .cancelled {
                    SegmentedProgress(copy: 1, verify: 1, isRunning: false,
                                      outcome: summary.finalState == .completed ? .success : .failure)
                }

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        HStack {
                            Text(verbatim: row.0)
                            Spacer()
                            Text(verbatim: row.1).fontWeight(.semibold).monospacedDigit().foregroundStyle(row.2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))

                if let manifest = summary.manifestPath {
                    ManifestRow(path: manifest)
                }

                if let failures = report?.failures, !failures.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("À vérifier").font(TypeScale.bodyEmphasis)
                        ForEach(failures.prefix(6)) { item in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: (item.sourcePath as NSString).lastPathComponent).lineLimit(1)
                                Text(verbatim: item.error ?? item.outcome.rawValue)
                                    .font(TypeScale.caption)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(2)
                            }
                        }
                        if failures.count > 6 {
                            Text(verbatim: String(localized: "et \(Format.count(failures.count - 6)) autres"))
                                .font(TypeScale.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 12, radius: 12, fill: Theme.dangerTint, stroke: Theme.dangerLine)
                }

                HStack(spacing: 8) {
                    Button("Copier aussi vers…") {
                        flow.copyAgain(sources: sourceURLs)
                        close()
                    }
                    .buttonStyle(.primary)
                    .disabled(!sourcesAvailable || !flow.canStartNewCopy)
                    .help(sourcesAvailable
                          ? Text("Envoyer les mêmes fichiers vers un autre disque")
                          : Text("La source n’est plus branchée"))
                    Button("Afficher dans le Finder") {
                        Reveal.copiedItems(sources: sourceURLs, destination: URL(fileURLWithPath: summary.destination))
                    }
                    .buttonStyle(.glass)
                    Spacer()
                    Button("Supprimer", role: .destructive) { engine.deleteFromHistory(summary.id) }
                        .buttonStyle(.textAction)
                }
                if !sourcesAvailable {
                    Text("La source n’est plus branchée : rebrancher la carte ou le disque pour en faire une autre copie.")
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .padding(20)
        }
        .task { report = await engine.report(for: summary.id) }
    }

    private var title: String {
        switch summary.finalState {
        case .completed: String(localized: "Terminée et vérifiée")
        case .cancelled: String(localized: "Annulée")
        case .failed: String(localized: "Échec")
        default: String(localized: "Terminée avec des fichiers non copiés")
        }
    }

    private var rows: [(String, String, Color)] {
        var rows: [(String, String, Color)] = [
            (String(localized: "Copiés"), Format.count(summary.copiedFiles), Theme.text),
            (String(localized: "Vérifiés"), Format.count(summary.verifiedFiles + summary.clonedFiles), Theme.text),
            (String(localized: "Ignorés (déjà présents ou conflits)"), Format.count(summary.skippedFiles), Theme.text),
        ]
        let problems = summary.problemCount
        rows.append(problems == 0
            ? (String(localized: "Problèmes"), String(localized: "Aucun"), Theme.success)
            : (String(localized: "Non copiés ou différents"), Format.count(problems), Theme.danger))
        rows.append((String(localized: "Durée"), Format.elapsed(summary.activeDuration), Theme.text))
        if summary.averageThroughput > 0, summary.clonedFiles == 0 {
            rows.append((String(localized: "Débit moyen"), Format.rate(summary.averageThroughput), Theme.text))
        }
        return rows
    }
}

/// Manifeste de contrôle déposé avec une copie : ce que c'est, et où le trouver.
struct ManifestRow: View {
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.rectangle")
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Manifeste de contrôle").font(TypeScale.bodyEmphasis)
                    Text(verbatim: (path as NSString).lastPathComponent)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Afficher") { Reveal.file(path) }
                    .buttonStyle(.glass)
            }
            Text("L’empreinte de chaque fichier, déposée avec la copie : elle permet de vérifier plus tard que rien n’a changé, même sans Nib.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12, radius: 12)
    }
}
