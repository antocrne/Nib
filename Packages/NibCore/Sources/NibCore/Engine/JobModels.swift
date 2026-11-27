import Foundation

/// État d'une tâche de copie.
public enum JobState: String, Codable, Sendable {
    case queued
    case running
    case paused
    /// Un volume a disparu : la tâche reprendra seule quand il reviendra.
    case waitingForVolume
    case verifying
    case completed
    case completedWithErrors
    case cancelled
    case failed
    /// Trouvée inachevée au lancement de l'app (plantage, redémarrage…).
    case interrupted

    public var isFinal: Bool {
        [.completed, .completedWithErrors, .cancelled, .failed].contains(self)
    }

    /// La tâche sollicite ses disques (pour l'ordonnancement de la file). Une tâche en pause
    /// ou en attente d'un volume ne bloque pas celles qui partagent ses autres disques.
    public var occupiesDevices: Bool {
        [.running, .verifying].contains(self)
    }
}

/// Description persistée d'une tâche : tout ce qu'il faut pour la reprendre après un redémarrage.
public struct JobDescriptor: Codable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    public let sources: [VolumeAnchor]
    public let destination: VolumeAnchor
    public let options: CopyOptions
    public var priority: Int
    /// Volumes touchés : deux tâches qui n'en partagent aucun peuvent tourner en parallèle.
    public let deviceIDs: [String]
    public let profile: IOProfile
    public let cloneableRoots: [Bool]
    /// Sources dont seul le contenu est copié (`nil` dans les tâches créées avant cette option).
    public let contentsRoots: [Bool]?
    public let destinationVolumeID: String
    public let destinationMedia: MediaKind
    public let destinationVolumeName: String
    public let summary: PlanSummary

    /// Préfixe court utilisé dans le nom des fichiers temporaires.
    var shortID: String { Self.shortID(for: id) }

    static func shortID(for id: UUID) -> String { String(id.uuidString.prefix(8)).lowercased() }

    /// Dossier à partir duquel les chemins relatifs d'une source sont résolus.
    func sourceBase(_ index: Int, url: URL) -> String {
        contentsRoots?[index] == true ? url.path : url.deletingLastPathComponent().path
    }

    public static func make(analysis: AnalysisResult, plan: CopyPlan, name: String? = nil, priority: Int = 0) -> JobDescriptor {
        let request = analysis.request
        let defaultName = request.sources.count == 1
            ? request.sources[0].lastPathComponent
            : L10n.tr("\(String(request.sources.count)) items")
        return JobDescriptor(
            id: UUID(),
            name: name ?? "\(defaultName) → \(analysis.destinationVolume.name)",
            createdAt: Date(),
            sources: request.sources.map(VolumeAnchor.init(url:)),
            destination: VolumeAnchor(url: request.destination),
            options: request.options,
            priority: priority,
            deviceIDs: Array(Set(analysis.sourceVolumes.map(\.identifier) + [analysis.destinationVolume.identifier])),
            profile: analysis.ioProfile,
            cloneableRoots: analysis.cloneableRoots,
            contentsRoots: analysis.contentsRoots,
            destinationVolumeID: analysis.destinationVolume.identifier,
            destinationMedia: analysis.destinationVolume.mediaKind,
            destinationVolumeName: analysis.destinationVolume.name,
            summary: plan.summary
        )
    }
}

/// Enregistrement persistant de l'état d'une tâche (`job.json`).
public struct JobRecord: Codable, Sendable {
    public var descriptor: JobDescriptor
    public var state: JobState
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Temps passé à copier ou vérifier (hors pauses et attentes de volume).
    public var activeDuration: TimeInterval = 0
    public var message: String?
}

/// Événements émis par le moteur vers la file d'attente / l'interface.
public enum JobEvent: Sendable {
    case state(id: UUID, state: JobState, message: String?)
    case progress(id: UUID, progress: JobProgress)
}

/// Réglages internes du moteur (valeurs par défaut adaptées à la production ; les tests les raccourcissent).
public struct EngineConfiguration: Sendable {
    /// Délai de base entre deux passes de nouvelles tentatives (doublé à chaque passe, plafonné à 30 s).
    public var retryBaseDelay: TimeInterval = 2
    /// Intervalle de détection du retour d'un volume.
    public var volumePollInterval: TimeInterval = 2
    /// Fréquence des événements de progression.
    public var progressInterval: TimeInterval = 0.25
    /// Points d'injection pour les tests (simulation de plantage, corruption…).
    var testHooks = EngineTestHooks()

    public init() {}
}

/// Points d'injection réservés aux tests.
struct EngineTestHooks: Sendable {
    /// Simule un plantage brutal après ce nombre d'octets copiés (aucun nettoyage, journal non vidé).
    var crashAfterBytes: Int64?
    /// Appelé avant la phase de vérification.
    var beforeVerification: (@Sendable () -> Void)?
    /// Appelé après chaque bloc copié (octets cumulés de la session).
    var onBytes: (@Sendable (Int64) -> Void)?
    /// N'utilise pas le bookmark : un dossier déplacé simule alors un volume débranché.
    var ignoreBookmarks = false
}
