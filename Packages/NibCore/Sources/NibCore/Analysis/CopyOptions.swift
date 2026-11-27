import Foundation

/// Mode d'opération. La V1 ne propose que la copie.
/// V2 ajoutera `safeMove` (copie + vérification + suppression confirmée de la source),
/// V3 `mirror` (synchronisation à sens unique avec aperçu des suppressions).
/// Ces modes réutiliseront tels quels l'analyse, le plan, le moteur et la vérification ;
/// seules de nouvelles `PlanAction` (ex. `deleteSource`, `deleteDestination`) seront ajoutées.
public enum OperationMode: String, Codable, Sendable {
    case copy
}

/// Règle de résolution d'un conflit (même chemin, contenu différent).
public enum ConflictPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case skip
    case replace
    case keepBoth
    case keepNewer

    public var id: String { rawValue }
}

/// Que faire d'un fichier déjà présent dans la destination sous un autre nom ou emplacement.
public enum PresentElsewherePolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Copier quand même au bon emplacement (défaut : la destination reflète la source).
    case copyAnyway
    /// Ne pas copier : le contenu existe déjà dans la destination.
    case skip

    public var id: String { rawValue }
}

/// Niveau de durabilité des écritures.
public enum Durability: String, Codable, Sendable, CaseIterable {
    /// `fsync` avant le renommage : la copie survit à un plantage de l'app.
    case standard
    /// `F_FULLFSYNC` : survit aussi à une coupure de courant, mais plus lent sur disque dur.
    case full
}

/// Options d'une opération. Le décodage tolère les clés absentes, pour que des réglages
/// enregistrés par une ancienne version restent lisibles quand les versions suivantes ajoutent des options.
public struct CopyOptions: Codable, Sendable, Equatable {
    public var mode: OperationMode = .copy
    public var exclusions: ExclusionRules = .standard
    /// Dossier déposé : copier son *contenu* directement dans la destination (et le comparer au
    /// contenu de la destination), plutôt que le dossier lui-même (sémantique Finder).
    public var copyFolderContents = true

    // Analyse
    /// Hacher même quand taille et date sont identiques (plus lent, plus sûr).
    public var strictComparison = false
    /// Chercher les fichiers déjà présents ailleurs dans la destination.
    public var detectRenamedFiles = true
    public var presentElsewherePolicy: PresentElsewherePolicy = .copyAnyway
    /// Règle par défaut pour les conflits (modifiable dans le rapport, globalement ou fichier par fichier).
    public var conflictPolicy: ConflictPolicy = .skip
    /// Appliquer automatiquement les noms corrigés proposés (caractères interdits, etc.).
    public var applySuggestedNames = false

    // Copie
    public var useCloning = true
    public var durability: Durability = .standard
    public var lowPriorityIO = false
    /// Limite de débit en octets/s (`nil` : illimité).
    public var speedLimit: Int64? = nil
    public var preventSleep = true
    public var maxRetries = 3
    public var ejectWhenDone = false

    // Vérification
    public var verifyAfterCopy = true
    public var writeManifest = false
    public var hashAlgorithm: HashAlgorithm = .xxh64

    public init() {}

    /// Faut-il calculer l'empreinte de la source pendant la copie ?
    var needsSourceHash: Bool { verifyAfterCopy || writeManifest }

    // MARK: Codable tolérant

    private enum CodingKeys: String, CodingKey {
        case mode, exclusions, copyFolderContents, strictComparison, detectRenamedFiles, presentElsewherePolicy, conflictPolicy,
             applySuggestedNames, useCloning, durability, lowPriorityIO, speedLimit, preventSleep, maxRetries,
             ejectWhenDone, verifyAfterCopy, writeManifest, hashAlgorithm
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CopyOptions()
        mode = (try? c.decodeIfPresent(OperationMode.self, forKey: .mode)) ?? d.mode
        exclusions = (try? c.decodeIfPresent(ExclusionRules.self, forKey: .exclusions)) ?? d.exclusions
        copyFolderContents = (try? c.decodeIfPresent(Bool.self, forKey: .copyFolderContents)) ?? d.copyFolderContents
        strictComparison = (try? c.decodeIfPresent(Bool.self, forKey: .strictComparison)) ?? d.strictComparison
        detectRenamedFiles = (try? c.decodeIfPresent(Bool.self, forKey: .detectRenamedFiles)) ?? d.detectRenamedFiles
        presentElsewherePolicy = (try? c.decodeIfPresent(PresentElsewherePolicy.self, forKey: .presentElsewherePolicy)) ?? d.presentElsewherePolicy
        conflictPolicy = (try? c.decodeIfPresent(ConflictPolicy.self, forKey: .conflictPolicy)) ?? d.conflictPolicy
        applySuggestedNames = (try? c.decodeIfPresent(Bool.self, forKey: .applySuggestedNames)) ?? d.applySuggestedNames
        useCloning = (try? c.decodeIfPresent(Bool.self, forKey: .useCloning)) ?? d.useCloning
        durability = (try? c.decodeIfPresent(Durability.self, forKey: .durability)) ?? d.durability
        lowPriorityIO = (try? c.decodeIfPresent(Bool.self, forKey: .lowPriorityIO)) ?? d.lowPriorityIO
        speedLimit = (try? c.decodeIfPresent(Int64.self, forKey: .speedLimit)) ?? d.speedLimit
        preventSleep = (try? c.decodeIfPresent(Bool.self, forKey: .preventSleep)) ?? d.preventSleep
        maxRetries = (try? c.decodeIfPresent(Int.self, forKey: .maxRetries)) ?? d.maxRetries
        ejectWhenDone = (try? c.decodeIfPresent(Bool.self, forKey: .ejectWhenDone)) ?? d.ejectWhenDone
        verifyAfterCopy = (try? c.decodeIfPresent(Bool.self, forKey: .verifyAfterCopy)) ?? d.verifyAfterCopy
        writeManifest = (try? c.decodeIfPresent(Bool.self, forKey: .writeManifest)) ?? d.writeManifest
        hashAlgorithm = (try? c.decodeIfPresent(HashAlgorithm.self, forKey: .hashAlgorithm)) ?? d.hashAlgorithm
    }
}
