import Foundation

/// Historique des opérations terminées : `History/<uuid>.summary.json` (léger, pour la liste)
/// et `History/<uuid>.report.json` (détail par fichier, chargé à la demande).
public final class HistoryStore: @unchecked Sendable {
    public let baseURL: URL

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(baseURL: URL) {
        self.baseURL = baseURL
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }

    private func summaryURL(_ id: UUID) -> URL { baseURL.appendingPathComponent("\(id.uuidString).summary.json") }
    private func reportURL(_ id: UUID) -> URL { baseURL.appendingPathComponent("\(id.uuidString).report.json") }

    public func save(_ report: JobReport) throws {
        try Self.encoder.encode(report).write(to: reportURL(report.summary.id), options: .atomic)
        try Self.encoder.encode(report.summary).write(to: summaryURL(report.summary.id), options: .atomic)
    }

    /// Résumés, du plus récent au plus ancien.
    public func summaries() -> [JobReportSummary] {
        let files = (try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(".summary.json") }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? Self.decoder.decode(JobReportSummary.self, from: $0) } }
            .sorted { $0.finishedAt > $1.finishedAt }
    }

    public func report(id: UUID) -> JobReport? {
        (try? Data(contentsOf: reportURL(id))).flatMap { try? Self.decoder.decode(JobReport.self, from: $0) }
    }

    public func delete(id: UUID) {
        try? FileManager.default.removeItem(at: summaryURL(id))
        try? FileManager.default.removeItem(at: reportURL(id))
    }
}
