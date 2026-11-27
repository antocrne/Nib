import Foundation

/// Fichier en cours de traitement.
public struct ActiveFile: Sendable, Codable, Identifiable, Equatable {
    public var id: Int
    public var name: String
    public var bytesDone: Int64
    public var size: Int64
}

/// Phase affichée dans la progression.
public enum JobPhase: String, Sendable, Codable {
    case copying
    case verifying
}

/// Instantané de progression d'une tâche.
public struct JobProgress: Sendable, Codable, Equatable {
    public var phase: JobPhase = .copying
    public var totalBytes: Int64 = 0
    public var completedBytes: Int64 = 0
    public var totalFiles = 0
    public var completedFiles = 0
    public var failedFiles = 0
    /// Débit sur les dernières secondes.
    public var bytesPerSecond: Double = 0
    public var estimatedRemaining: TimeInterval?
    public var activeFiles: [ActiveFile] = []

    public var fraction: Double {
        totalBytes > 0 ? min(1, Double(completedBytes) / Double(totalBytes))
            : (totalFiles > 0 ? Double(completedFiles) / Double(totalFiles) : 0)
    }

    public init() {}
}

/// Agrège la progression de tous les threads d'une tâche.
final class ProgressTracker: @unchecked Sendable {
    private struct Sample { let time: TimeInterval; let bytes: Int64 }

    private let lock = NSLock()
    private var progress = JobProgress()
    private var inFlight: [Int: ActiveFile] = [:]
    private var samples: [Sample] = []
    private var sessionBytes: Int64 = 0

    func reset(phase: JobPhase, totalBytes: Int64, totalFiles: Int, completedBytes: Int64, completedFiles: Int, failedFiles: Int) {
        lock.lock(); defer { lock.unlock() }
        progress = JobProgress()
        progress.phase = phase
        progress.totalBytes = totalBytes
        progress.totalFiles = totalFiles
        progress.completedBytes = completedBytes
        progress.completedFiles = completedFiles
        progress.failedFiles = failedFiles
        inFlight = [:]
        samples = []
    }

    func begin(id: Int, name: String, size: Int64) {
        lock.lock(); defer { lock.unlock() }
        inFlight[id] = ActiveFile(id: id, name: name, bytesDone: 0, size: size)
    }

    @discardableResult
    func add(id: Int, bytes: Int) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        inFlight[id]?.bytesDone += Int64(bytes)
        sessionBytes += Int64(bytes)
        return sessionBytes
    }

    /// Fin d'un fichier : réussi (compté) ou abandonné (ses octets en cours sont retirés).
    func finish(id: Int, success: Bool, countedBytes: Int64? = nil) {
        lock.lock(); defer { lock.unlock() }
        let file = inFlight.removeValue(forKey: id)
        if success {
            progress.completedFiles += 1
            progress.completedBytes += countedBytes ?? file?.size ?? 0
        }
    }

    func markFailed() {
        lock.lock(); defer { lock.unlock() }
        progress.failedFiles += 1
    }

    /// Instantané avec débit glissant sur 5 secondes et temps restant.
    func snapshot() -> JobProgress {
        lock.lock(); defer { lock.unlock() }
        var result = progress
        let inFlightBytes = inFlight.values.reduce(Int64(0)) { $0 + $1.bytesDone }
        result.completedBytes = min(result.totalBytes, progress.completedBytes + inFlightBytes)
        result.activeFiles = inFlight.values.sorted { $0.id < $1.id }

        let now = ProcessInfo.processInfo.systemUptime
        samples.append(Sample(time: now, bytes: sessionBytes))
        samples.removeAll { now - $0.time > 5 }
        if let first = samples.first, let last = samples.last, last.time - first.time > 0.5 {
            result.bytesPerSecond = Double(last.bytes - first.bytes) / (last.time - first.time)
        }
        let remaining = result.totalBytes - result.completedBytes
        result.estimatedRemaining = result.bytesPerSecond > 1 ? Double(remaining) / result.bytesPerSecond : nil
        return result
    }
}

/// Chronomètre du temps actif (hors pauses / attentes).
final class ActiveClock: @unchecked Sendable {
    private let lock = NSLock()
    private var accumulated: TimeInterval
    private var startedAt: TimeInterval?

    init(accumulated: TimeInterval = 0) { self.accumulated = accumulated }

    func start() {
        lock.lock(); defer { lock.unlock() }
        if startedAt == nil { startedAt = ProcessInfo.processInfo.systemUptime }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        if let startedAt { accumulated += ProcessInfo.processInfo.systemUptime - startedAt }
        startedAt = nil
    }

    var elapsed: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return accumulated + (startedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0)
    }
}
