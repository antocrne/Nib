import SwiftUI
import NibCore

/// Trajet de la copie : source → destination(s).
struct RouteCard: View {
    @Environment(CopyFlow.self) private var flow
    var canModify = true

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                IconTile(systemName: flow.sourceSymbol, highlighted: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: flow.sourceName)
                        .font(TypeScale.bodyEmphasis)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: flow.sourceDetail)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .foregroundStyle(Theme.secondary)

            HStack(spacing: 10) {
                IconTile(systemName: flow.isMultiple ? "externaldrive.badge.plus" : (flow.destination?.symbolName ?? "externaldrive"))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: flow.destinationsName)
                        .font(TypeScale.bodyEmphasis)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: flow.destinationsDetail)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if canModify {
                Button("Modifier") { flow.modify() }
                    .buttonStyle(.textAction)
            }
        }
        .card(padding: 12)
    }
}

/// Analyse en cours : rien n'est écrit.
struct AnalyzingCard: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Analyse en cours…").font(TypeScale.headline)
            } icon: {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
            }
            Text(verbatim: progressLine)
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
            ProgressView()
                .progressViewStyle(.linear)
                .tint(Theme.accent)
            Text("Nib lit seulement : rien n’est écrit pendant l’analyse.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20, radius: 16)
    }

    private var progressLine: String {
        let name = flow.isMultiple ? String(localized: "les \(flow.targets.count) destinations") : flow.destinationsName
        guard let progress = flow.analysisProgress else {
            return String(localized: "Comparaison avec \(name)…")
        }
        switch progress.phase {
        case .scanning:
            let items = progress.scannedSource + progress.scannedDestination
            return String(localized: "Parcours de la source et de \(name) · \(Format.count(items)) éléments")
        case .comparing, .searchingMoved:
            if progress.filesToHash > 0 {
                return String(localized: "Comparaison du contenu · \(Format.count(progress.hashedFiles)) fichiers sur \(Format.count(progress.filesToHash))")
            }
            return String(localized: "Comparaison avec \(name)…")
        case .checking:
            return String(localized: "Vérification de l’espace et des noms…")
        }
    }
}

/// Rien à décider : le verdict et un seul bouton.
struct ReadyCard: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(verbatim: flow.isMultiple
                     ? String(localized: "Prêt à copier vers \(flow.targets.count) destinations")
                     : String(localized: "Prêt à copier"))
                    .font(TypeScale.headline)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            .foregroundStyle(Theme.accent)

            if flow.isMultiple {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(flow.targets) { target in
                        if let digest = target.digest {
                            TargetSummary(destination: target.destination, digest: digest)
                        }
                    }
                }
                InfoLine(systemName: "arrow.down.to.line",
                         text: flow.verifies
                            ? String(localized: "Les destinations sont copiées l’une après l’autre, chacune vérifiée.")
                            : String(localized: "Les destinations sont copiées l’une après l’autre, sans vérification."))
            } else if let digest = flow.digest {
                let summary = digest.plan.summary
                Text(verbatim: "\(Format.files(summary.transferFiles)) · \(Format.bytes(summary.transferBytes))")
                    .font(TypeScale.title)
                    .monospacedDigit()
                VStack(alignment: .leading, spacing: 6) {
                    InfoLine(systemName: "clock",
                             text: flow.verifies
                                ? String(localized: "≈ \(Format.duration(summary.estimatedDuration)), vérification comprise")
                                : String(localized: "≈ \(Format.duration(summary.estimatedDuration)), sans vérification"))
                    InfoLine(systemName: "equal.circle", text: Self.identicalLine(summary.identicalFiles))
                    if let destination = flow.destination {
                        InfoLine(systemName: "externaldrive",
                                 text: String(localized: "Il restera \(Format.bytes(max(0, summary.availableSpace - summary.requiredSpace))) libres sur \(destination.name)"))
                    }
                    if summary.usesCloning {
                        InfoLine(systemName: "bolt",
                                 text: String(localized: "Même disque : copie instantanée, sans espace supplémentaire"))
                    }
                    if digest.renamedCount > 0 {
                        InfoLine(systemName: "textformat",
                                 text: String(localized: "\(Format.files(digest.renamedCount)) renommés pour être acceptés par le disque"))
                    }
                }
            }
            OptionsLines()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 20, radius: 16, fill: Theme.accentTint, stroke: Theme.accentLine)
    }

    static func identicalLine(_ count: Int) -> String {
        switch count {
        case 0: String(localized: "Aucun de ces fichiers n’est déjà sur ce disque")
        case 1: String(localized: "1 fichier déjà présent et identique sera ignoré")
        default: String(localized: "\(Format.count(count)) fichiers déjà présents et identiques seront ignorés")
        }
    }
}

/// Une destination parmi plusieurs : ce qui y sera copié.
private struct TargetSummary: View {
    let destination: Destination
    let digest: AnalysisDigest

    var body: some View {
        let summary = digest.plan.summary
        HStack(alignment: .top, spacing: 10) {
            IconTile(systemName: destination.symbolName)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: destination.name).font(TypeScale.bodyEmphasis)
                Text(verbatim: summary.transferFiles > 0
                     ? "\(Format.files(summary.transferFiles)) · \(Format.bytes(summary.transferBytes)) · ≈ \(Format.duration(summary.estimatedDuration))"
                     : String(localized: "Tout est déjà là"))
                    .monospacedDigit()
                Text(verbatim: ReadyCard.identicalLine(summary.identicalFiles))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }
}

/// Options qui s'appliquent à la copie : préréglage, manifeste, éjection.
private struct OptionsLines: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        if flow.preset != nil || flow.writesManifest || flow.ejectsWhenDone {
            VStack(alignment: .leading, spacing: 6) {
                if let preset = flow.preset {
                    InfoLine(systemName: "bookmark", text: String(localized: "Préréglage « \(preset.name) »"))
                }
                if flow.writesManifest {
                    InfoLine(systemName: "list.bullet.rectangle",
                             text: flow.hashAlgorithm == .sha256
                                ? String(localized: "Un manifeste de contrôle (SHA-256) sera déposé avec la copie, pour pouvoir la revérifier plus tard")
                                : String(localized: "Un manifeste de contrôle (xxHash) sera déposé avec la copie, pour pouvoir la revérifier plus tard"))
                }
                if flow.ejectsWhenDone {
                    InfoLine(systemName: "eject", text: flow.verifies
                             ? String(localized: "Les disques seront éjectés quand tout sera copié et vérifié")
                             : String(localized: "Les disques seront éjectés quand tout sera copié"))
                }
            }
        }
    }
}

/// Des fichiers existent déjà avec un autre contenu : une seule question, pour tout le lot.
struct DecisionCard: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        let count = flow.conflictCount
        let place = flow.isMultiple ? String(localized: "la destination") : flow.destinationsName
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: count == 1
                         ? String(localized: "1 fichier existe déjà avec un contenu différent")
                         : String(localized: "\(Format.count(count)) fichiers existent déjà avec un contenu différent"))
                        .font(TypeScale.headline)
                    Text(verbatim: subtitle)
                        .foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(flow.showsConflictList ? "Masquer" : "Voir les fichiers") {
                    withAnimation(Theme.quick) { flow.showsConflictList.toggle() }
                }
                .buttonStyle(.textAction)
            }

            if flow.showsConflictList {
                ForEach(flow.targets) { target in
                    if let digest = target.digest, digest.conflictCount > 0 {
                        ConflictList(digest: digest, destinationName: target.destination.name)
                    }
                }
            }

            HStack(spacing: 8) {
                ChoiceCard(title: "Ignorer", detail: String(localized: "Garder les versions déjà sur \(place)"),
                           isSelected: flow.policy == .skip) { flow.policy = .skip }
                ChoiceCard(title: "Remplacer", detail: String(localized: "Écraser les versions déjà sur \(place)"),
                           isSelected: flow.policy == .replace) { flow.policy = .replace }
                ChoiceCard(title: "Garder les deux", detail: keepBothDetail,
                           isSelected: flow.policy == .keepBoth) { flow.policy = .keepBoth }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Que faire de ces fichiers ?"))

            if flow.policy == .replace {
                Text(verbatim: String(localized: "Irréversible : les versions déjà sur \(place) seront écrasées."))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.danger)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18, radius: 16, fill: Theme.warningTint, stroke: Theme.warningLine)
    }

    private var subtitle: String {
        guard flow.isMultiple else { return String(localized: "Même nom, contenu différent.") }
        let parts = flow.targets.compactMap { target -> String? in
            guard let count = target.digest?.conflictCount, count > 0 else { return nil }
            return String(localized: "\(target.destination.name) : \(Format.count(count))")
        }
        return String(localized: "Même nom, contenu différent (\(parts.joined(separator: ", "))). Un seul choix pour toutes les destinations.")
    }

    /// Exemple du nom donné à la copie : « IMG_0016 2.JPG ».
    private var keepBothDetail: String {
        guard let name = flow.targets.lazy.compactMap({ $0.digest?.conflicts.first?.name }).first else {
            return String(localized: "Copier sous un autre nom")
        }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return String(localized: "Copier sous « \(ext.isEmpty ? "\(base) 2" : "\(base) 2.\(ext)") »")
    }
}

private struct ConflictList: View {
    let digest: AnalysisDigest
    let destinationName: String

    var body: some View {
        VStack(spacing: 0) {
            row(name: Text("Fichier"), source: Text("Sur la source"), destination: Text(verbatim: String(localized: "Sur \(destinationName)")))
                .font(TypeScale.captionEmphasis)
                .foregroundStyle(Theme.secondary)
            ForEach(digest.conflicts.prefix(5)) { conflict in
                Rectangle().fill(Theme.hairline).frame(height: 1)
                row(name: Text(verbatim: conflict.name).fontWeight(.medium),
                    source: version(conflict.sourceSize, conflict.sourceDate, newer: conflict.sourceIsNewer),
                    destination: version(conflict.destinationSize, conflict.destinationDate, newer: !conflict.sourceIsNewer))
            }
            if digest.conflictCount > 5 {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text(verbatim: String(localized: "et \(Format.count(digest.conflictCount - 5)) autres"))
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.cardBorder))
    }

    private func row(name: Text, source: some View, destination: some View) -> some View {
        HStack(spacing: 12) {
            name.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            source.frame(maxWidth: .infinity, alignment: .leading)
            destination.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func version(_ size: Int64, _ date: Date, newer: Bool) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: "\(Format.bytes(size)) · \(Format.shortDate(date))")
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
            if newer {
                Text("plus récent")
                    .font(TypeScale.captionEmphasis)
                    .foregroundStyle(Theme.accent)
            }
        }
        .lineLimit(1)
    }
}

/// Choix pour tout le lot de conflits.
private struct ChoiceCard: View {
    let title: LocalizedStringKey
    let detail: String
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .strokeBorder(isSelected ? Theme.accent : Theme.dash, lineWidth: isSelected ? 4 : 1.5)
                    .background(Circle().fill(isSelected ? Theme.onAccent : .clear))
                    .frame(width: 14, height: 14)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(TypeScale.bodyEmphasis)
                    Text(verbatim: detail)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Theme.accentTint : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? Theme.accent : Theme.cardBorder, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Fichiers qui ne pourront pas être copiés, regroupés par cause.
struct ProblemsCard: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        if !flow.problems.isEmpty {
            ProblemsList(problems: flow.problems)
        }
    }
}

struct ProblemsList: View {
    let problems: [AnalysisDigest.ProblemGroup]

    private var count: Int { problems.reduce(0) { $0 + $1.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon")
                    .foregroundStyle(Theme.danger)
                    .glow(Theme.danger, radius: 6)
                Text(verbatim: count == 1
                     ? String(localized: "1 fichier ne pourra pas être copié")
                     : String(localized: "\(Format.count(count)) fichiers ne pourront pas être copiés"))
                    .font(TypeScale.bodyEmphasis)
            }
            ForEach(problems) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(Format.count(group.count)) · \(group.title)")
                    if !group.examples.isEmpty {
                        Text(verbatim: group.examples.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(verbatim: group.suggestion)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Le reste sera copié normalement.")
                .font(TypeScale.caption)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14, radius: 14, fill: Theme.dangerTint, stroke: Theme.dangerLine)
    }
}

/// Copie impossible : la cause, et ce qu'on peut y faire. Avec plusieurs destinations,
/// celle qui bloque peut être retirée, et la copie part vers les autres.
struct BlockedCard: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        let blocked = flow.targets.filter(\.isBlocked)
        if blocked.isEmpty {
            card(title: String(localized: "Aucun fichier ne peut être copié"), detail: nil, removable: nil)
            if !flow.problems.isEmpty { ProblemsList(problems: flow.problems) }
        } else {
            ForEach(blocked) { target in
                card(title: title(target), detail: detail(target),
                     removable: flow.isMultiple ? target.destination : nil)
            }
        }
    }

    private func card(title: String, detail: String?, removable: Destination?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(Theme.danger)
                .glow(Theme.danger, radius: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(TypeScale.headline)
                if let detail {
                    Text(verbatim: detail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let removable {
                Button("Retirer") { flow.remove(removable) }
                    .buttonStyle(.textAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 18, radius: 16, fill: Theme.dangerTint, stroke: Theme.dangerLine)
    }

    private func title(_ target: CopyFlow.Target) -> String {
        let prefix = flow.isMultiple ? String(localized: "\(target.destination.name) : ") : ""
        if target.error != nil { return prefix + String(localized: "L’analyse n’a pas pu aboutir") }
        return prefix + (target.digest?.globalIssue?.title ?? "")
    }

    private func detail(_ target: CopyFlow.Target) -> String? {
        if let error = target.error { return error }
        guard let issue = target.digest?.globalIssue else { return nil }
        return [issue.detail, issue.suggestion].compactMap { $0 }.joined(separator: "\n")
    }
}

/// Tout est déjà dans la destination.
struct NothingToCopyView: View {
    @Environment(CopyFlow.self) private var flow

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                StatusBadge(systemName: "checkmark", color: Theme.success, tint: Theme.successTint, glowing: true)
                Text(verbatim: flow.isMultiple
                     ? String(localized: "Tout est déjà sur les \(flow.targets.count) destinations")
                     : String(localized: "Tout est déjà sur \(flow.destinationsName)"))
                    .font(TypeScale.title)
                    .multilineTextAlignment(.center)
                Text(verbatim: line)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
            if !flow.problems.isEmpty {
                ProblemsList(problems: flow.problems)
                    .frame(maxWidth: 440)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var line: String {
        let identical = flow.digest?.plan.summary.identicalFiles ?? 0
        return identical == 1
            ? String(localized: "Le fichier est déjà présent et identique. Rien à copier.")
            : String(localized: "Les \(Format.count(identical)) fichiers sont déjà présents et identiques. Rien à copier.")
    }
}

/// Grand rond d'état (validé, problème, annulé), avec son halo.
struct StatusBadge: View {
    let systemName: String
    let color: Color
    let tint: Color
    var glowing = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 56, height: 56)
            .background(Circle().fill(tint))
            .overlay(Circle().strokeBorder(color.opacity(glowing ? 0.35 : 0), lineWidth: 1))
            .glow(color, radius: 14, active: glowing)
            .accessibilityHidden(true)
    }
}
