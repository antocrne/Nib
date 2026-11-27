import Foundation

/// Stratégie d'I/O adaptée aux supports source et destination.
///
/// - SSD → SSD : beaucoup de parallélisme ; les petits fichiers coûtent surtout en latence
///   de métadonnées, qu'on masque en les traitant en parallèle.
/// - Disque dur : un seul flux, lu dans l'ordre des inodes. Le parallélisme ferait
///   aller et venir la tête de lecture et effondrerait le débit.
/// - Réseau : latence élevée par fichier, donc parallélisme modéré à élevé pour les petits
///   fichiers, et de gros tampons pour les gros fichiers.
public struct IOProfile: Codable, Sendable, Equatable {
    public var largeFileConcurrency: Int
    public var smallFileConcurrency: Int
    public var analysisConcurrency: Int
    public var bufferSize: Int
    /// Au-delà, un fichier passe dans la file des « gros fichiers ».
    public var largeFileThreshold: Int64
    /// Les petits fichiers sont traités par lots, pour limiter le coût d'ordonnancement.
    public var smallFileBatchSize: Int
    /// Un seul flux ordonné (disque dur impliqué).
    public var sequential: Bool

    public static func make(source: MediaKind, destination: MediaKind) -> IOProfile {
        let mb = 1024 * 1024
        if source == .hdd || destination == .hdd {
            return IOProfile(largeFileConcurrency: 1, smallFileConcurrency: 1,
                             analysisConcurrency: 1, bufferSize: 8 * mb, largeFileThreshold: 8 * Int64(mb),
                             smallFileBatchSize: 16, sequential: true)
        }
        if source == .network || destination == .network {
            return IOProfile(largeFileConcurrency: 2, smallFileConcurrency: 8,
                             analysisConcurrency: 4, bufferSize: 4 * mb, largeFileThreshold: 8 * Int64(mb),
                             smallFileBatchSize: 16, sequential: false)
        }
        if source == .ssd && destination == .ssd {
            return IOProfile(largeFileConcurrency: 4, smallFileConcurrency: 16,
                             analysisConcurrency: 8, bufferSize: 4 * mb, largeFileThreshold: 8 * Int64(mb),
                             smallFileBatchSize: 32, sequential: false)
        }
        // Support inconnu (image disque, clé USB, adaptateur qui masque le type) : prudent.
        return IOProfile(largeFileConcurrency: 2, smallFileConcurrency: 8,
                         analysisConcurrency: 4, bufferSize: 2 * mb, largeFileThreshold: 8 * Int64(mb),
                         smallFileBatchSize: 32, sequential: false)
    }
}
