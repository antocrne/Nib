import Foundation
import NibCore

/// Ce que l'analyse a trouvé, résumé pour l'interface. Calculé hors du fil principal :
/// à plusieurs centaines de milliers de fichiers, le plan prend près d'une seconde.
struct AnalysisDigest: Sendable {
    struct Conflict: Sendable, Identifiable {
        let id: Int
        let path: String
        let sourceSize: Int64
        let sourceDate: Date
        let destinationSize: Int64
        let destinationDate: Date
        let sourceIsNewer: Bool

        var name: String { (path as NSString).lastPathComponent }
    }

    /// Fichiers qui ne pourront pas être copiés, regroupés par cause.
    struct ProblemGroup: Sendable, Identifiable {
        let id: String
        let title: String
        let suggestion: String
        var count: Int
        var examples: [String]
    }

    let plan: CopyPlan
    let sourceFiles: Int
    let sourceBytes: Int64
    let conflictCount: Int
    /// Les premiers conflits, pour la liste « Voir les fichiers ».
    let conflicts: [Conflict]
    let problems: [ProblemGroup]
    /// Noms adaptés automatiquement au disque de destination (caractères interdits…).
    let renamedCount: Int
    let globalIssue: Issue?

    var problemCount: Int { problems.reduce(0) { $0 + $1.count } }

    /// Problèmes de nom qu'un renommage automatique corrige (comme `IssueKind.isFixableByRenaming`).
    private static let renamable: Set<IssueKind> = [.invalidCharacters, .reservedName, .trailingSpaceOrDot, .nameTooLong]

    init(analysis: AnalysisResult, policy: ConflictPolicy) {
        plan = PlanBuilder.build(analysis, decisions: ConflictDecisions(defaultPolicy: policy))

        var files = 0, bytes: Int64 = 0, conflictCount = 0, renamed = 0
        var conflicts: [Conflict] = []
        var groups: [String: ProblemGroup] = [:]
        var order: [String] = []

        func record(_ issue: Issue, path: String?) {
            let key = issue.kind.rawValue
            if groups[key] == nil {
                groups[key] = ProblemGroup(id: key, title: issue.title, suggestion: issue.suggestion, count: 0, examples: [])
                order.append(key)
            }
            groups[key]?.count += 1
            if let path, groups[key]!.examples.count < 3 { groups[key]?.examples.append(path) }
        }

        let renamesAutomatically = analysis.request.options.applySuggestedNames
        for item in analysis.items {
            if item.source.kind != .directory {
                files += 1
                bytes += item.source.size
            }
            if case .conflict(let details) = item.classification {
                conflictCount += 1
                if conflicts.count < 50 {
                    conflicts.append(Conflict(
                        id: item.id, path: item.source.relativePath,
                        sourceSize: item.source.size, sourceDate: item.source.modificationDate,
                        destinationSize: details.destinationSize, destinationDate: details.destinationModificationDate,
                        sourceIsNewer: details.sourceIsNewer))
                }
            }
            let blocking = item.issues.filter { $0.severity == .blocking }
            guard let first = blocking.first else { continue }
            if renamesAutomatically, blocking.allSatisfy({ Self.renamable.contains($0.kind) }),
               blocking.contains(where: { $0.suggestedName != nil }) {
                renamed += 1
            } else {
                record(first, path: item.source.relativePath)
            }
        }
        for issue in analysis.scanIssues where issue.severity >= .warning {
            record(issue, path: issue.path)
        }

        sourceFiles = files
        sourceBytes = bytes
        self.conflictCount = conflictCount
        self.conflicts = conflicts
        problems = order.compactMap { groups[$0] }
        renamedCount = renamed
        globalIssue = plan.globalIssues.first { $0.severity == .blocking }
    }
}
