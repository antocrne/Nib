import Foundation

/// Débit observé (ou supposé) pour un volume.
public struct ThroughputSample: Codable, Sendable, Equatable {
    public var bytesPerSecond: Double
    /// Coût fixe par fichier (création, métadonnées, renommage).
    public var secondsPerFile: Double
    /// Vrai si la valeur vient d'une copie réelle vers ce volume.
    public var isMeasured: Bool

    public static func defaults(for media: MediaKind) -> ThroughputSample {
        let mb = 1_000_000.0
        switch media {
        case .ssd: return ThroughputSample(bytesPerSecond: 400 * mb, secondsPerFile: 0.000_5, isMeasured: false)
        case .hdd: return ThroughputSample(bytesPerSecond: 110 * mb, secondsPerFile: 0.008, isMeasured: false)
        case .network: return ThroughputSample(bytesPerSecond: 70 * mb, secondsPerFile: 0.015, isMeasured: false)
        case .unknown: return ThroughputSample(bytesPerSecond: 100 * mb, secondsPerFile: 0.003, isMeasured: false)
        }
    }

    /// Durée estimée pour copier `bytes` répartis sur `files` fichiers.
    public func estimate(bytes: Int64, files: Int) -> TimeInterval {
        guard bytesPerSecond > 0 else { return 0 }
        return Double(bytes) / bytesPerSecond + Double(files) * secondsPerFile
    }
}

/// Mémorise le débit mesuré par volume (identifié par son UUID), pour que l'estimation
/// du rapport avant copie repose sur des mesures réelles plutôt que sur des valeurs théoriques.
public final class ThroughputStore: @unchecked Sendable {
    private let fileURL: URL
    private let samples: Locked<[String: ThroughputSample]>

    public init(fileURL: URL) {
        self.fileURL = fileURL
        let loaded = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: ThroughputSample].self, from: $0) } ?? [:]
        samples = Locked(loaded)
    }

    public func sample(for volume: VolumeInfo) -> ThroughputSample {
        samples.withLock { $0[volume.identifier] } ?? .defaults(for: volume.mediaKind)
    }

    /// Enregistre une mesure (moyenne mobile pour lisser les variations).
    public func record(volumeID: String, media: MediaKind, bytes: Int64, files: Int, duration: TimeInterval) {
        guard duration > 1 else { return }
        samples.withLock { all in
            var sample = all[volumeID] ?? .defaults(for: media)
            let averageFileSize = files > 0 ? Double(bytes) / Double(files) : 0
            if bytes > 100_000_000 && averageFileSize > 1_000_000 {
                let measured = Double(bytes) / duration
                sample.bytesPerSecond = sample.isMeasured ? 0.5 * sample.bytesPerSecond + 0.5 * measured : measured
                sample.isMeasured = true
            } else if files > 200 && averageFileSize < 256_000 {
                let perFile = max(0, duration - Double(bytes) / sample.bytesPerSecond) / Double(files)
                sample.secondsPerFile = sample.isMeasured ? 0.5 * sample.secondsPerFile + 0.5 * perFile : perFile
                sample.isMeasured = true
            }
            all[volumeID] = sample
        }
        let snapshot = samples.current
        if let data = try? JSONEncoder().encode(snapshot) {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
