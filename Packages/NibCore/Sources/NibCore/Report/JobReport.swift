import Foundation

/// Résultat final d'un élément.
public enum ItemOutcome: String, Codable, Sendable, CaseIterable {
    case copied
    case replaced
    case created
    /// Copié puis vérifié par comparaison d'empreintes.
    case verified
    /// Clone APFS : les données sont partagées avec la source, identiques par construction.
    case cloned
    case skipped
    case failed
    case verificationFailed
    /// Non traité (tâche annulée).
    case notProcessed
    // Simulation
    case wouldCopy
    case wouldReplace
    case wouldCreate
}

/// Ligne du rapport final.
public struct ReportItem: Codable, Sendable, Identifiable, Hashable {
    public var id: Int
    public var sourcePath: String
    public var destinationPath: String
    public var size: Int64
    public var action: PlanAction
    public var outcome: ItemOutcome
    public var skipReason: SkipReason?
    public var hash: String?
    public var error: String?
    public var attempts: Int
    public var warnings: [String]?
}

/// Résumé d'une opération (affiché dans l'historique).
public struct JobReportSummary: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var isDryRun: Bool
    public var finalState: JobState
    public var startedAt: Date
    public var finishedAt: Date
    public var sources: [String]
    public var destination: String
    public var copiedFiles = 0
    public var copiedBytes: Int64 = 0
    public var createdDirectories = 0
    public var skippedFiles = 0
    public var failedFiles = 0
    public var verifiedFiles = 0
    public var verificationFailures = 0
    public var clonedFiles = 0
    /// Temps actif (hors pauses et attentes de volume).
    public var activeDuration: TimeInterval = 0
    public var hashAlgorithm: HashAlgorithm?
    public var manifestPath: String?
    // Facultatifs : les rapports enregistrés avant ces champs doivent rester lisibles.
    /// Éléments non copiés à cause d'un problème signalé par l'analyse (illisibles, noms interdits…).
    public var blockedFiles: Int?
    /// Éléments prévus mais jamais traités.
    public var notProcessedFiles: Int?
    /// Éléments écartés par les règles d'exclusion.
    public var excludedItems: Int?
    /// Copie réelle de cette session, hors clones et vérification : c'est la base du débit mémorisé.
    public var measuredCopyBytes: Int64?
    public var measuredCopyFiles: Int?
    public var measuredCopyDuration: TimeInterval?

    public var averageThroughput: Double {
        activeDuration > 0 ? Double(copiedBytes) / activeDuration : 0
    }

    /// Éléments qui devaient arriver dans la destination et n'y sont pas, ou pas intacts.
    /// Après une annulation, les éléments non traités sont attendus et ne comptent pas.
    public var problemCount: Int {
        failedFiles + verificationFailures + (blockedFiles ?? 0)
            + (finalState == .cancelled ? 0 : (notProcessedFiles ?? 0))
    }
}

/// Rapport complet.
public struct JobReport: Codable, Sendable {
    public var summary: JobReportSummary
    public var items: [ReportItem]

    /// Tout ce qui n'est pas arrivé intact dans la destination, y compris ce que l'analyse avait écarté.
    public var failures: [ReportItem] {
        let includesNotProcessed = summary.finalState != .cancelled
        return items.filter {
            $0.outcome == .failed || $0.outcome == .verificationFailed || $0.skipReason == .blocked
                || (includesNotProcessed && $0.outcome == .notProcessed)
        }
    }

    /// Rapport de simulation (dry run) : ce que ferait la copie, sans rien écrire.
    public static func simulation(analysis: AnalysisResult, plan: CopyPlan, name: String? = nil) -> JobReport {
        let now = Date()
        var summary = JobReportSummary(
            id: UUID(), name: name ?? analysis.request.sources.map(\.lastPathComponent).joined(separator: ", "),
            isDryRun: true, finalState: .completed, startedAt: now, finishedAt: now,
            sources: analysis.request.sources.map(\.path), destination: analysis.request.destination.path)
        let items = plan.items.map { item -> ReportItem in
            let outcome: ItemOutcome
            switch item.action {
            case .copy: outcome = .wouldCopy
            case .replace: outcome = .wouldReplace
            case .createDirectory: outcome = .wouldCreate
            case .skip: outcome = .skipped
            }
            return ReportItem(id: item.id, sourcePath: item.sourcePath, destinationPath: item.destinationPath,
                              size: item.size, action: item.action, outcome: outcome, skipReason: item.skipReason,
                              hash: nil, error: item.detail, attempts: 0, warnings: nil)
        }
        summary.copiedFiles = plan.summary.transferFiles
        summary.copiedBytes = plan.summary.transferBytes
        summary.createdDirectories = plan.summary.directoriesToCreate
        summary.skippedFiles = items.filter { $0.outcome == .skipped && $0.skipReason != .blocked }.count
        summary.blockedFiles = items.filter { $0.skipReason == .blocked }.count
        summary.excludedItems = plan.summary.excludedItems
        summary.activeDuration = plan.summary.estimatedDuration
        return JobReport(summary: summary, items: items)
    }
}
