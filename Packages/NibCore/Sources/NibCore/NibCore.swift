import Foundation
import Darwin

/// Point d'entrée du module : configuration du processus et emplacements par défaut.
///
/// Architecture du module :
/// - `FileSystem/` : volumes, parcours `fts`, règles de noms, exclusions.
/// - `Hashing/`    : XXH64 (Swift pur), SHA-256 (CryptoKit), empreintes partielles et complètes.
/// - `Analysis/`   : phase 1 (`Analyzer`) et phase 2 (`PlanBuilder` → `CopyPlan`).
/// - `Engine/`     : phases 3 et 4 (`CopyEngine`), copie atomique (`FileCopier`), contrôle, progression.
/// - `Persistence/`: état des tâches (plan figé + journal), historique.
/// - `Queue/`      : file d'attente multi-volumes (`JobQueue`).
/// - `Report/`     : rapports, export CSV/JSON, manifestes.
///
/// Aucune dépendance à AppKit ou SwiftUI : le module peut servir à une ligne de commande (V3).
public enum NibCore {
    /// À appeler une fois au lancement du processus (app ou ligne de commande).
    ///
    /// Interdit la matérialisation des fichiers « dataless » (iCloud Drive, File Provider) :
    /// une lecture échoue au lieu de déclencher un téléchargement. C'est la garantie système
    /// qu'aucun téléchargement n'a lieu sans accord explicite.
    public static func configureProcess() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    /// Emplacements par défaut des données de l'application.
    public struct Locations: Sendable {
        public var jobs: URL
        public var history: URL
        public var throughput: URL

        public static func standard(base: URL = JobStore.defaultApplicationSupport) -> Locations {
            Locations(jobs: base.appendingPathComponent("Jobs", isDirectory: true),
                      history: base.appendingPathComponent("History", isDirectory: true),
                      throughput: base.appendingPathComponent("throughput.json"))
        }
    }
}
