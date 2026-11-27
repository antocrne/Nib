import SwiftUI
import NibCore

/// Bilan : la seule question qui compte, « tout est-il arrivé intact ? », puis le détail.
struct ResultScreen: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        if flow.isMultiple {
            MultipleResult()
        } else if let report = flow.report {
            let summary = report.summary
            let failures = report.failures
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    badge(summary)
                    Text(verbatim: title(summary))
                        .font(TypeScale.title)
                        .multilineTextAlignment(.center)
                    Text(verbatim: "\(Format.files(summary.copiedFiles)) · \(Format.bytes(summary.copiedBytes)) · \(Format.elapsed(summary.activeDuration))")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }

                // La barre de la copie, figée sur son résultat : verte si tout est arrivé intact.
                SegmentedProgress(summary: summary)
                    .frame(maxWidth: 440)

                VStack(spacing: 0) {
                    ForEach(Array(rows(summary).enumerated()), id: \.offset) { index, row in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        HStack {
                            Text(verbatim: row.label)
                            Spacer()
                            Text(verbatim: row.value)
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(row.color)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
                .frame(maxWidth: 440)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.cardBorder))

                if !failures.isEmpty {
                    FailureList(failures: failures)
                        .frame(maxWidth: 440)
                }

                if let manifest = summary.manifestPath {
                    ManifestRow(path: manifest)
                        .frame(maxWidth: 440)
                }

                if summary.verifiedFiles > 0, let name = flow.destination?.name {
                    Text(verbatim: String(localized: "Chaque fichier a été relu sur \(name) et comparé à l’original."))
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func badge(_ summary: JobReportSummary) -> some View {
        switch summary.finalState {
        case .completed:
            StatusBadge(systemName: "checkmark", color: Theme.success, tint: Theme.successTint, glowing: true)
        case .failed:
            StatusBadge(systemName: "xmark", color: Theme.danger, tint: Theme.dangerTint, glowing: true)
        default:
            StatusBadge(systemName: "exclamationmark", color: Theme.danger, tint: Theme.dangerTint, glowing: true)
        }
    }

    private func title(_ summary: JobReportSummary) -> String {
        switch summary.finalState {
        case .completed:
            return summary.verifiedFiles > 0 || summary.clonedFiles > 0
                ? String(localized: "Copie terminée et vérifiée")
                : String(localized: "Copie terminée")
        case .failed:
            return String(localized: "La copie a échoué")
        default:
            let count = summary.problemCount
            return count == 1
                ? String(localized: "Copie terminée, 1 fichier non copié")
                : String(localized: "Copie terminée, \(Format.count(count)) fichiers non copiés")
        }
    }

    private struct Row {
        let label: String
        let value: String
        var color: Color = Theme.text
    }

    private func rows(_ summary: JobReportSummary) -> [Row] {
        var rows: [Row] = []
        let verified = summary.verifiedFiles + summary.clonedFiles >= summary.copiedFiles && summary.copiedFiles > 0
        rows.append(Row(label: verified ? String(localized: "Copiés et vérifiés") : String(localized: "Copiés"),
                        value: Format.count(summary.copiedFiles)))
        if let plan = flow.digest?.plan.summary {
            rows.append(Row(label: String(localized: "Déjà présents, ignorés"), value: Format.count(plan.identicalFiles)))
            if plan.conflictsSkipped > 0 {
                rows.append(Row(label: String(localized: "Conflits ignorés"), value: Format.count(plan.conflictsSkipped)))
            }
            if plan.filesToReplace > 0 {
                rows.append(Row(label: String(localized: "Dont remplacés"), value: Format.count(plan.filesToReplace)))
            }
        } else if summary.skippedFiles > 0 {
            rows.append(Row(label: String(localized: "Ignorés"), value: Format.count(summary.skippedFiles)))
        }
        let problems = summary.problemCount
        rows.append(problems == 0
            ? Row(label: String(localized: "Problèmes"), value: String(localized: "Aucun"), color: Theme.success)
            : Row(label: String(localized: "Non copiés ou différents de l’original"), value: Format.count(problems), color: Theme.danger))
        return rows
    }
}

/// Les premiers fichiers en échec, avec la raison.
private struct FailureList: View {
    let failures: [ReportItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon")
                    .foregroundStyle(Theme.danger)
                    .glow(Theme.danger, radius: 6)
                Text("À vérifier")
                    .font(TypeScale.bodyEmphasis)
            }
            ForEach(failures.prefix(4)) { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: (item.sourcePath as NSString).lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: reason(item))
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                }
            }
            if failures.count > 4 {
                Text(verbatim: String(localized: "et \(Format.count(failures.count - 4)) autres"))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 14, fill: Theme.dangerTint, stroke: Theme.dangerLine)
    }

    private func reason(_ item: ReportItem) -> String {
        if let error = item.error { return error }
        switch item.outcome {
        case .verificationFailed: return String(localized: "La copie est différente de l’original.")
        case .notProcessed: return String(localized: "Pas traité.")
        default: return String(localized: "Pas copié.")
        }
    }
}

/// Copie annulée : neutre, ce n'est pas une erreur.
struct CancelledScreen: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        VStack(spacing: 8) {
            StatusBadge(systemName: "xmark", color: Theme.secondary, tint: Theme.neutralTint)
            Text("Copie annulée")
                .font(TypeScale.title)
            Text(verbatim: line)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity)
    }

    private var line: String {
        let copied = flow.reports.reduce(0) { $0 + $1.summary.copiedFiles }
        let name = flow.isMultiple ? String(localized: "les destinations") : (flow.destination?.name ?? "")
        let kept = copied == 1
            ? String(localized: "1 fichier déjà copié et complet reste sur \(name).")
            : String(localized: "\(Format.count(copied)) fichiers déjà copiés et complets restent sur \(name).")
        return kept + " " + String(localized: "Les fichiers partiels ont été supprimés.")
    }
}

/// Plusieurs destinations : le verdict d'ensemble, puis le bilan de chacune.
private struct MultipleResult: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        let states = flow.reports.map(\.summary.finalState)
        let problems = flow.reports.reduce(0) { $0 + $1.summary.problemCount }
        let failures = flow.reports.flatMap(\.failures)
        let allCompleted = !states.isEmpty && states.allSatisfy { $0 == .completed }
        let allVerified = flow.reports.allSatisfy(\.summary.wasVerified)
        let hasProblems = states.contains { $0 == .completedWithErrors || $0 == .failed }
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                if allCompleted {
                    StatusBadge(systemName: "checkmark", color: Theme.success, tint: Theme.successTint, glowing: true)
                } else if hasProblems {
                    StatusBadge(systemName: "exclamationmark", color: Theme.danger, tint: Theme.dangerTint, glowing: true)
                } else {
                    StatusBadge(systemName: "xmark", color: Theme.secondary, tint: Theme.neutralTint)
                }
                Text(verbatim: title(allCompleted: allCompleted, verified: allVerified, hasProblems: hasProblems, problems: problems))
                    .font(TypeScale.title)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 8) {
                ForEach(flow.targets) { target in
                    if let report = target.report {
                        TargetResultRow(destination: target.destination, summary: report.summary)
                    } else {
                        NothingCopiedRow(destination: target.destination)
                    }
                }
            }
            .frame(maxWidth: 480)

            if !failures.isEmpty {
                FailureList(failures: failures)
                    .frame(maxWidth: 480)
            }

            if allCompleted && allVerified {
                Text("Chaque fichier a été relu sur chaque destination et comparé à l’original.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func title(allCompleted: Bool, verified: Bool, hasProblems: Bool, problems: Int) -> String {
        if allCompleted {
            return verified
                ? String(localized: "Copie terminée et vérifiée sur \(flow.targets.count) destinations")
                : String(localized: "Copie terminée sur \(flow.targets.count) destinations")
        }
        if hasProblems {
            return problems == 1
                ? String(localized: "Copie terminée, 1 fichier non copié")
                : String(localized: "Copie terminée, \(Format.count(problems)) fichiers non copiés")
        }
        return String(localized: "Copie annulée pour une partie des destinations")
    }
}

/// Destination où tout était déjà présent : rien n'y a été copié.
private struct NothingCopiedRow: View {
    let destination: Destination

    var body: some View {
        HStack(spacing: 10) {
            StateIcon(state: .completed)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: destination.name).font(TypeScale.bodyEmphasis)
                Text("Tout était déjà là, identique : rien à copier")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
        }
        .card(padding: 12, radius: 12)
    }
}

private struct TargetResultRow: View {
    let destination: Destination
    let summary: JobReportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                StateIcon(state: summary.finalState)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: destination.name).font(TypeScale.bodyEmphasis)
                    Text(verbatim: line)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }
                Spacer()
                if let manifest = summary.manifestPath {
                    Button {
                        Reveal.file(manifest)
                    } label: {
                        Label("Manifeste", systemImage: "list.bullet.rectangle")
                    }
                    .buttonStyle(.glass)
                    .help("Afficher le manifeste de contrôle : l’empreinte de chaque fichier, pour revérifier la copie plus tard")
                }
            }
            if summary.finalState != .cancelled {
                SegmentedProgress(summary: summary, compact: true)
            }
        }
        .card(padding: 12, radius: 12)
    }

    private var line: String {
        switch summary.finalState {
        case .cancelled:
            return String(localized: "Annulée · \(Format.files(summary.copiedFiles)) déjà copiés conservés")
        default:
            var parts = ["\(Format.files(summary.copiedFiles)) · \(Format.bytes(summary.copiedBytes))", Format.elapsed(summary.activeDuration)]
            if summary.problemCount > 0 { parts.append(String(localized: "\(Format.count(summary.problemCount)) non copiés")) }
            return parts.joined(separator: " · ")
        }
    }
}
