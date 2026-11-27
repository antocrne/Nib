import Foundation

/// Stockage persistant des tâches, un dossier par tâche :
///
/// ```
/// Jobs/<uuid>/
///   job.json        JobRecord : description, options, état (réécrit atomiquement)
///   plan.jsonl      plan figé, un élément par ligne (écrit une fois)
///   journal.jsonl   journal en ajout seul des changements d'état des éléments
///   report.json     rapport final (avant archivage dans l'historique)
/// ```
///
/// Ce découpage sépare ce qui ne change jamais (plan), ce qui change rarement (record)
/// et ce qui change en permanence (journal) : aucune réécriture de gros fichier pendant la copie.
public final class JobStore: @unchecked Sendable {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
        try? FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }

    /// `~/Library/Application Support/Nib`
    public static var defaultApplicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Nib", isDirectory: true)
    }

    func directory(for id: UUID) -> URL { baseURL.appendingPathComponent(id.uuidString, isDirectory: true) }
    func recordURL(_ id: UUID) -> URL { directory(for: id).appendingPathComponent("job.json") }
    func planURL(_ id: UUID) -> URL { directory(for: id).appendingPathComponent("plan.jsonl") }
    func journalURL(_ id: UUID) -> URL { directory(for: id).appendingPathComponent("journal.jsonl") }
    func reportURL(_ id: UUID) -> URL { directory(for: id).appendingPathComponent("report.json") }
    func scanIssuesURL(_ id: UUID) -> URL { directory(for: id).appendingPathComponent("scan-issues.json") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Crée la tâche sur disque. Le plan est écrit dans un fichier temporaire puis renommé.
    func create(record: JobRecord, items: [PlanItem], scanIssues: [Issue] = []) throws {
        let id = record.descriptor.id
        try FileManager.default.createDirectory(at: directory(for: id), withIntermediateDirectories: true)
        var data = Data()
        let lineEncoder = JSONEncoder()
        for item in items {
            data.append(try lineEncoder.encode(item))
            data.append(0x0A)
        }
        try data.write(to: planURL(id), options: .atomic)
        if !scanIssues.isEmpty {
            try Self.encoder.encode(scanIssues).write(to: scanIssuesURL(id), options: .atomic)
        }
        try save(record)
    }

    func loadScanIssues(_ id: UUID) -> [Issue] {
        (try? Data(contentsOf: scanIssuesURL(id))).flatMap { try? Self.decoder.decode([Issue].self, from: $0) } ?? []
    }

    func save(_ record: JobRecord) throws {
        try Self.encoder.encode(record).write(to: recordURL(record.descriptor.id), options: .atomic)
    }

    func loadRecord(_ id: UUID) throws -> JobRecord {
        try Self.decoder.decode(JobRecord.self, from: Data(contentsOf: recordURL(id)))
    }

    func loadPlan(_ id: UUID) throws -> [PlanItem] {
        let data = try Data(contentsOf: planURL(id))
        let decoder = JSONDecoder()
        return try data.split(separator: 0x0A).map { try decoder.decode(PlanItem.self, from: Data($0)) }
    }

    func saveReport(_ report: JobReport) throws {
        try Self.encoder.encode(report).write(to: reportURL(report.summary.id), options: .atomic)
    }

    func loadReport(_ id: UUID) -> JobReport? {
        (try? Data(contentsOf: reportURL(id))).flatMap { try? Self.decoder.decode(JobReport.self, from: $0) }
    }

    /// Identifiants des tâches présentes sur disque.
    public func jobIDs() -> [UUID] {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: baseURL.path)) ?? []
        return contents.compactMap(UUID.init(uuidString:))
    }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: directory(for: id))
    }
}
