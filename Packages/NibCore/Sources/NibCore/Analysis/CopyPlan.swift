import Foundation

/// Action décidée pour un élément.
public enum PlanAction: String, Codable, Sendable {
    case createDirectory
    /// Nouveau fichier : le renommage final échoue si un fichier est apparu entre-temps (jamais d'écrasement implicite).
    case copy
    /// Remplacement explicitement choisi par l'utilisateur.
    case replace
    case skip
}

/// Raison d'un élément ignoré, pour le rapport.
public enum SkipReason: String, Codable, Sendable {
    case identical
    case conflictSkipped
    case olderThanDestination
    case presentElsewhere
    case blocked
}

/// Élément du plan de copie. Le plan est figé à la mise en file d'attente et persisté :
/// c'est la référence pour reprendre après une interruption.
public struct PlanItem: Codable, Sendable, Identifiable, Hashable {
    public var id: Int
    public var kind: EntryKind
    public var rootIndex: Int
    public var sourcePath: String
    public var destinationPath: String
    public var size: Int64
    public var modificationDate: Date
    public var inode: UInt64
    public var action: PlanAction
    public var skipReason: SkipReason?
    /// Précision pour le rapport (chemin du doublon, problème bloquant…).
    public var detail: String?

    public var isTransfer: Bool { action == .copy || action == .replace }
}

/// Totaux du plan, affichés dans le rapport avant copie.
public struct PlanSummary: Codable, Sendable, Equatable {
    public var filesToCopy = 0
    public var bytesToCopy: Int64 = 0
    public var filesToReplace = 0
    public var bytesToReplace: Int64 = 0
    public var directoriesToCreate = 0
    public var identicalFiles = 0
    public var identicalBytes: Int64 = 0
    public var conflictsSkipped = 0
    public var olderSkipped = 0
    public var presentElsewhereSkipped = 0
    public var blocked = 0
    public var requiredSpace: Int64 = 0
    public var availableSpace: Int64 = 0
    public var estimatedDuration: TimeInterval = 0
    public var usesCloning = false
    /// Éléments écartés par les règles d'exclusion. Facultatif : les tâches enregistrées avant ce champ
    /// doivent rester lisibles.
    public var excludedItems: Int?

    public var transferFiles: Int { filesToCopy + filesToReplace }
    public var transferBytes: Int64 { bytesToCopy + bytesToReplace }
}

/// Plan de copie complet.
public struct CopyPlan: Codable, Sendable {
    public var items: [PlanItem]
    public var summary: PlanSummary
    /// Problèmes globaux, dont l'espace insuffisant.
    public var globalIssues: [Issue]
    /// Problèmes du parcours : ces éléments ne sont pas dans le plan, le rapport final doit les citer.
    public var scanIssues: [Issue] = []

    public var canStart: Bool {
        !globalIssues.contains { $0.severity == .blocking } && (summary.transferFiles + summary.directoriesToCreate) > 0
    }
}

/// Décisions de l'utilisateur sur les conflits : une règle pour tout le lot,
/// éventuellement surchargée fichier par fichier.
public struct ConflictDecisions: Codable, Sendable, Equatable {
    public var defaultPolicy: ConflictPolicy
    /// Clé : chemin relatif source.
    public var overrides: [String: ConflictPolicy]

    public init(defaultPolicy: ConflictPolicy = .skip, overrides: [String: ConflictPolicy] = [:]) {
        self.defaultPolicy = defaultPolicy
        self.overrides = overrides
    }

    public func policy(for sourcePath: String) -> ConflictPolicy {
        overrides[sourcePath] ?? defaultPolicy
    }
}
