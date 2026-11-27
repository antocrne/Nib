import SwiftUI
import NibCore

/// Copie puis vérification, sur une seule barre en deux segments.
/// Couleurs : copie blanche (noire en clair) puis verte une fois finie ; vérification orange pendant
/// qu'elle avance, verte si tout est arrivé intact. Le segment actif a un halo qui respire.
struct ProgressScreen: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        if flow.isMultiple {
            MultipleProgress()
        } else {
            SingleProgress()
        }
    }
}

/// Plusieurs destinations : l'avancement d'ensemble, puis chaque destination avec sa barre.
private struct MultipleProgress: View {
    @Environment(CopyFlow.self) private var flow
    @Environment(Engine.self) private var engine

    var body: some View {
        let rows = flow.targets.map { target in
            (target, target.jobID.flatMap { id in engine.entries.first { $0.id == id } })
        }
        let weights = rows.map { Double(max($0.0.digest?.plan.summary.transferBytes ?? 1, 1)) }
        let done = zip(rows, weights).map { row, weight in
            (row.0.report != nil ? 1 : ProgressInfo(entry: row.1).overall) * weight
        }.reduce(0, +)
        let overall = done / max(weights.reduce(0, +), 1)
        let running = rows.contains { $0.1?.state == .running || $0.1?.state == .verifying }

        VStack(alignment: .leading, spacing: 18) {
            RouteCard(canModify: false)

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: Format.percent(overall))
                    .font(TypeScale.display)
                    .foregroundStyle(running ? Theme.text : Theme.secondary)
                    .contentTransition(.numericText())
                Text(verbatim: remaining(rows))
                    .font(TypeScale.headline)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 8) {
                ForEach(rows, id: \.0.id) { target, entry in
                    TargetProgressRow(target: target, entry: entry)
                }
            }

            Text("Les destinations sont copiées l’une après l’autre. La copie continue dans la barre des menus si la fenêtre est fermée.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 4)
        }
    }

    /// Temps restant de la destination en cours, plus l'estimation de celles qui attendent.
    private func remaining(_ rows: [(CopyFlow.Target, QueueEntry?)]) -> String {
        if flow.isPaused { return String(localized: "En pause") }
        var seconds = 0.0
        for (target, entry) in rows where target.report == nil {
            if let entry, entry.state == .running || entry.state == .verifying {
                let p = entry.progress
                guard var left = p.estimatedRemaining else { return String(localized: "Calcul du temps restant…") }
                if entry.options.verifyAfterCopy, p.phase == .copying, p.bytesPerSecond > 0 {
                    left += Double(p.totalBytes) / p.bytesPerSecond
                }
                seconds += left
            } else {
                seconds += target.digest?.plan.summary.estimatedDuration ?? 0
            }
        }
        return seconds < 60
            ? String(localized: "Moins d’une minute")
            : String(localized: "≈ \(Format.duration(seconds)) restantes")
    }
}

private struct TargetProgressRow: View {
    let target: CopyFlow.Target
    let entry: QueueEntry?

    var body: some View {
        let info = ProgressInfo(entry: entry)
        let report = target.report
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                IconTile(systemName: target.destination.symbolName, highlighted: info.isRunning)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: target.destination.name).font(TypeScale.bodyEmphasis)
                    Text(verbatim: status(info: info, report: report))
                        .font(TypeScale.captionEmphasis)
                        .foregroundStyle(color(info: info, report: report))
                        .monospacedDigit()
                }
                Spacer()
                if report == nil, entry != nil {
                    Text(verbatim: info.percent)
                        .font(TypeScale.bodyEmphasis)
                        .monospacedDigit()
                        .foregroundStyle(info.isRunning ? Theme.text : Theme.secondary)
                }
            }
            if let report {
                SegmentedProgress(summary: report.summary, compact: true)
            } else {
                SegmentedProgress(copy: info.copyFill, verify: info.verifyFill, isRunning: info.isRunning, verifies: info.verifies, compact: true)
            }
        }
        .card(padding: 10, radius: 12)
    }

    private func status(info: ProgressInfo, report: JobReport?) -> String {
        if let report {
            switch report.summary.finalState {
            case .completed: return report.summary.wasVerified ? String(localized: "Terminée et vérifiée") : String(localized: "Terminée, sans vérification")
            case .cancelled: return String(localized: "Annulée")
            default: return String(localized: "Terminée avec des problèmes")
            }
        }
        guard entry != nil else { return target.digest?.plan.canStart == false ? String(localized: "Tout est déjà là") : String(localized: "En attente") }
        return info.isRunning ? "\(info.chipLabel) · \(info.remaining)" : info.chipLabel
    }

    private func color(info: ProgressInfo, report: JobReport?) -> Color {
        if let report {
            switch report.summary.finalState {
            case .completed: return Theme.success
            case .cancelled: return Theme.secondary
            default: return Theme.danger
            }
        }
        return info.tint
    }
}

/// Une seule destination : le grand pourcentage et la barre en deux segments.
private struct SingleProgress: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        let info = ProgressInfo(entry: flow.entry)
        VStack(alignment: .leading, spacing: 22) {
            RouteCard(canModify: false)

            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: info.percent)
                        .font(TypeScale.display)
                        .foregroundStyle(info.isRunning ? Theme.text : Theme.secondary)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.25), value: info.percent)
                    Text(verbatim: info.remaining)
                        .font(TypeScale.headline)
                }
                Spacer(minLength: 0)
                Text(verbatim: info.phaseLine)
                    .foregroundStyle(Theme.secondary)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
            .padding(.horizontal, 4)

            SegmentedProgress(copy: info.copyFill, verify: info.verifyFill, isRunning: info.isRunning, verifies: info.verifies)

            VStack(alignment: .leading, spacing: 4) {
                if let file = info.currentFile {
                    Text(verbatim: file)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text("La copie continue dans la barre des menus si la fenêtre est fermée.")
            }
            .font(TypeScale.caption)
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 4)

            if let message = flow.entry?.message {
                InfoLine(systemName: "externaldrive.badge.questionmark", text: message, color: Theme.warning)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Ce que montre une progression, calculé depuis l'état publié par le moteur.
struct ProgressInfo {
    /// Part de la barre réservée à la copie ; le reste est la vérification.
    static let copyShare = 0.6

    var copyFill = 0.0
    var verifyFill = 0.0
    var overall = 0.0
    var percent = "0 %"
    var remaining = ""
    var phaseLine = ""
    var currentFile: String?
    var isRunning = false
    var isVerifying = false
    var chipLabel = ""
    var isPaused = false
    /// La copie sera relue : sans vérification, la barre n'a qu'un segment.
    var verifies = true

    init(entry: QueueEntry?) {
        guard let entry else { return }
        let p = entry.progress
        verifies = entry.options.verifyAfterCopy
        let verifying = p.phase == .verifying || entry.state == .verifying
        isVerifying = verifying
        copyFill = verifying ? 1 : p.fraction
        verifyFill = verifying ? p.fraction : 0
        overall = verifies ? Self.copyShare * copyFill + (1 - Self.copyShare) * verifyFill : copyFill
        percent = Format.percent(overall)

        isPaused = entry.state == .paused || entry.state == .interrupted
        isRunning = entry.state == .running || entry.state == .verifying
        let total = Format.bytes(p.totalBytes)

        switch entry.state {
        case .paused, .interrupted:
            remaining = String(localized: "En pause")
            chipLabel = String(localized: "En pause")
        case .waitingForVolume:
            remaining = String(localized: "En attente du disque")
            chipLabel = String(localized: "En attente du disque")
        case .queued:
            remaining = String(localized: "En attente d’une autre copie")
            chipLabel = String(localized: "En attente")
        default:
            chipLabel = verifying ? String(localized: "Vérification en cours") : String(localized: "Copie en cours")
            if var seconds = p.estimatedRemaining {
                // Pendant la copie, la vérification relira tout : on l'ajoute, au même débit.
                if verifies, !verifying, p.bytesPerSecond > 0 { seconds += Double(p.totalBytes) / p.bytesPerSecond }
                remaining = seconds < 60
                    ? String(localized: "Moins d’une minute")
                    : String(localized: "≈ \(Format.duration(seconds)) restantes")
            } else {
                remaining = String(localized: "Calcul du temps restant…")
            }
        }

        let done = Format.bytes(p.completedBytes)
        var line = verifying
            ? String(localized: "Vérification · \(done) relus sur \(total)")
            : String(localized: "Copie · \(done) sur \(total)")
        if isRunning, p.bytesPerSecond > 0 { line += " · " + Format.rate(p.bytesPerSecond) }
        if p.failedFiles > 0 { line += " · " + String(localized: "\(p.failedFiles) erreurs") }
        phaseLine = line

        if let file = p.activeFiles.first?.name {
            currentFile = verifying ? String(localized: "Relecture : \(file)") : file
        }
    }

    /// Couleur de l'état en cours : blanc pour la copie, orange pour la vérification, gris en pause.
    var tint: Color {
        guard isRunning else { return Theme.secondary }
        return isVerifying ? Theme.warning : Theme.accent
    }
}

/// Barre en deux segments : copie, puis vérification.
struct SegmentedProgress: View {
    enum Outcome { case inProgress, success, failure }

    let copy: Double
    let verify: Double
    let isRunning: Bool
    /// Sans vérification, la copie occupe toute la barre.
    var verifies = true
    var outcome: Outcome = .inProgress
    /// Version de la barre des menus : plus fine, sans légende.
    var compact = false

    private var copyShare: Double { verifies ? ProgressInfo.copyShare : 1 }

    private var copyDone: Bool { copy >= 1 }

    private var copyColor: Color {
        if !verifies, outcome == .failure { return Theme.danger }
        if copyDone { return Theme.success }
        return isRunning ? Theme.accent : Theme.secondary
    }

    private var verifyColor: Color {
        switch outcome {
        case .success: Theme.success
        case .failure: Theme.danger
        case .inProgress: isRunning ? Theme.warning : Theme.secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let width = max(0, proxy.size.width - 4)
                HStack(spacing: 4) {
                    GlowingBar(fraction: copy, color: copyColor,
                               pulsing: isRunning && !copyDone, glowing: copyDone || isRunning)
                        .frame(width: verifies ? width * copyShare : proxy.size.width)
                    if verifies {
                        GlowingBar(fraction: verify, color: verifyColor,
                                   pulsing: isRunning && copyDone && outcome == .inProgress,
                                   glowing: outcome != .inProgress || (isRunning && copyDone))
                            .frame(width: width * (1 - copyShare))
                    }
                }
            }
            .frame(height: compact ? 5 : 8)

            if !compact {
                GeometryReader { proxy in
                    let width = max(0, proxy.size.width - 4)
                    HStack(spacing: 4) {
                        if verifies {
                            StepLabel(title: "Copie", done: copyDone, failed: false)
                                .frame(width: width * copyShare, alignment: .leading)
                            StepLabel(title: "Vérification", done: outcome == .success, failed: outcome == .failure)
                                .frame(width: width * (1 - copyShare), alignment: .leading)
                        } else {
                            StepLabel(title: "Copie", done: copyDone && outcome != .failure, failed: outcome == .failure)
                            Spacer(minLength: 8)
                            Text("Sans vérification")
                                .font(TypeScale.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .frame(height: 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progression"))
        .accessibilityValue(Text(verbatim: Format.percent(copyShare * copy + (1 - copyShare) * verify)))
    }
}

extension SegmentedProgress {
    /// La barre figée sur le résultat d'une copie terminée.
    init(summary: JobReportSummary, compact: Bool = false) {
        self.init(copy: 1, verify: 1, isRunning: false, verifies: summary.wasVerified,
                  outcome: summary.finalState == .completed ? .success : .failure, compact: compact)
    }
}

extension JobReportSummary {
    /// Les fichiers copiés ont été relus (les clones APFS n'ont pas besoin de l'être).
    var wasVerified: Bool {
        verifiedFiles + verificationFailures > 0 || copiedFiles <= clonedFiles
    }
}

private struct StepLabel: View {
    let title: LocalizedStringKey
    let done: Bool
    let failed: Bool

    var body: some View {
        HStack(spacing: 4) {
            if done || failed {
                Image(systemName: failed ? "xmark" : "checkmark")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(failed ? Theme.danger : Theme.success)
                    .glow(failed ? Theme.danger : Theme.success, radius: 4)
            }
            Text(title)
        }
        .font(TypeScale.caption)
        .foregroundStyle(Theme.secondary)
    }
}

/// Segment de barre, avec un halo à sa couleur : il respire pendant que le segment avance.
private struct GlowingBar: View {
    let fraction: Double
    let color: Color
    let pulsing: Bool
    let glowing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clamped: Double { fraction.isFinite ? min(max(fraction, 0), 1) : 0 }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                if clamped > 0 {
                    fill
                        .frame(width: max(proxy.size.height, proxy.size.width * clamped))
                        .animation(.linear(duration: 0.25), value: clamped)
                }
            }
        }
    }

    @ViewBuilder
    private var fill: some View {
        let capsule = Capsule().fill(color)
        if pulsing && !reduceMotion {
            capsule.phaseAnimator([false, true]) { content, bright in
                content.glow(color, radius: bright ? 9 : 5)
            } animation: { _ in .easeInOut(duration: 1.4) }
        } else {
            capsule.glow(color, radius: 5, active: glowing)
        }
    }
}

/// Pastille d'état pendant la copie.
struct StatusChip: View {
    let label: String
    let color: Color
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .glow(color, radius: 4, active: isRunning)
            Text(verbatim: label)
        }
        .font(TypeScale.captionEmphasis)
        .foregroundStyle(color)
    }
}
