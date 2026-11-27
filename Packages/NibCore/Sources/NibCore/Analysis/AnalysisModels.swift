import Foundation

/// Demande d'analyse : un ou plusieurs éléments à copier dans un dossier destination.
///
/// Pour un dossier déposé, deux sémantiques (option `copyFolderContents`) :
/// - contenu (défaut) : « Photos/a.jpg » va dans « Destination/a.jpg », et le contenu de « Photos »
///   est comparé à tout le contenu de « Destination » ;
/// - dossier (Finder) : « Photos » devient « Destination/Photos ».
public struct AnalysisRequest: Sendable, Codable {
    public var sources: [URL]
    public var destination: URL
    public var options: CopyOptions

    public init(sources: [URL], destination: URL, options: CopyOptions = CopyOptions()) {
        self.sources = sources.map(\.standardizedFileURL)
        // Une destination symlink désigne le dossier qu'elle vise ; `fts` ne l'ouvrirait pas.
        let standardized = destination.standardizedFileURL
        let isSymlink = (try? FileStat.lstat(standardized.path))?.isSymlink ?? false
        self.destination = isSymlink ? standardized.resolvingSymlinksInPath() : standardized
        self.options = options
    }
}

/// Étape de comparaison qui a permis de conclure (de la moins à la plus coûteuse).
public enum ComparisonStage: String, Codable, Sendable {
    /// Chemin + taille + date de modification.
    case metadata
    /// Empreinte de la taille + début + milieu + fin.
    case partialHash
    /// Empreinte de tout le contenu.
    case fullHash
}

/// Détails d'un conflit (même chemin, contenu différent).
public struct ConflictDetails: Sendable, Codable, Equatable {
    public var destinationSize: Int64
    public var destinationModificationDate: Date
    public var detectedBy: ComparisonStage
    /// La source est-elle plus récente que la destination ?
    public var sourceIsNewer: Bool
}

/// Classement d'un élément source.
public enum ItemClassification: Sendable, Equatable {
    /// Absent de la destination.
    case new
    /// Déjà présent et identique.
    case identical(ComparisonStage)
    /// Même chemin, contenu différent.
    case conflict(ConflictDetails)
    /// Contenu identique déjà présent ailleurs dans la destination (renommé ou déplacé).
    case presentElsewhere(destinationPath: String)
    /// Dossier (existe déjà ou non).
    case directory(exists: Bool)
}

/// Élément source analysé.
public struct AnalyzedItem: Sendable, Identifiable {
    public let id: Int
    public let source: FileEntry
    /// Index de la source déposée dont provient l'élément.
    public let rootIndex: Int
    /// Chemin relatif dans la destination (casse et forme Unicode de l'existant réutilisées).
    public var destinationPath: String
    public let existingDestination: FileEntry?
    public var classification: ItemClassification
    public var issues: [Issue]

    public var isBlocked: Bool { issues.contains { $0.severity == .blocking } }
}

/// Avancement de l'analyse, pour l'interface.
public struct AnalysisProgress: Sendable {
    public enum Phase: String, Sendable {
        case scanning, comparing, searchingMoved, checking
    }
    public var phase: Phase
    public var scannedSource: Int
    public var scannedDestination: Int
    public var hashedFiles: Int
    public var filesToHash: Int
}

/// Résultat complet de la phase 1 (aucune écriture n'a eu lieu).
public struct AnalysisResult: Sendable {
    public internal(set) var request: AnalysisRequest
    public let sourceVolumes: [VolumeInfo]
    public let destinationVolume: VolumeInfo
    public let items: [AnalyzedItem]
    public let globalIssues: [Issue]
    /// Problèmes rencontrés pendant le parcours (dossiers illisibles, etc.).
    public let scanIssues: [Issue]
    public let ioProfile: IOProfile
    /// Pour chaque source : clonage APFS possible (même volume) ?
    public let cloneableRoots: [Bool]
    /// Pour chaque source : dossier dont seul le contenu est copié ?
    public let contentsRoots: [Bool]
    public let throughput: ThroughputSample
    public let duration: TimeInterval
    /// Clés normalisées de toutes les entrées de la destination (pour nommer « garder les deux »).
    let destinationKeys: Set<String>
    /// Éléments source écartés par les règles d'exclusion, et quelques exemples.
    var excludedItems = 0
    var excludedSample: [String] = []
    /// Fichiers temporaires de Nib trouvés dans la destination, en chemins relatifs.
    var staleTemporaries: [String] = []
}

extension AnalysisResult {
    /// La même analyse, avec ou sans vérification après la copie.
    /// L'option ne change rien au parcours : seuls le plan (durée estimée) et la copie en dépendent.
    public func settingVerification(_ verify: Bool) -> AnalysisResult {
        var result = self
        result.request.options.verifyAfterCopy = verify
        return result
    }
}
