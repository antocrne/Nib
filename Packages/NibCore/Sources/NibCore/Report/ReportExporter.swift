import Foundation

/// Export des rapports en CSV (tableur) ou JSON (traitement automatisé).
public enum ReportExporter {
    public enum Format: String, CaseIterable, Sendable {
        case csv, json
        public var fileExtension: String { rawValue }
    }

    public static func export(_ report: JobReport, format: Format) throws -> Data {
        switch format {
        case .csv: return Data(csv(report).utf8)
        case .json: return try json(report)
        }
    }

    public static func json(_ report: JobReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }

    public static func csv(_ report: JobReport) -> String {
        var lines = ["source,destination,action,outcome,skip_reason,size_bytes,hash,attempts,error"]
        lines.reserveCapacity(report.items.count + 1)
        for item in report.items {
            lines.append([
                escape(item.sourcePath), escape(item.destinationPath), item.action.rawValue, item.outcome.rawValue,
                item.skipReason?.rawValue ?? "", String(item.size), item.hash ?? "", String(item.attempts),
                escape(([item.error] + (item.warnings ?? [])).compactMap { $0 }.joined(separator: " | ")),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Échappement RFC 4180, et neutralisation des formules pour les tableurs.
    static func escape(_ value: String) -> String {
        var value = value
        if let first = value.first, "=+-@".contains(first) { value = "'" + value }
        if value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

/// Manifeste de sommes de contrôle écrit dans la destination, vérifiable sans Nib :
/// `xxhsum -c fichier.xxh64` ou `shasum -a 256 -c fichier.sha256` depuis le dossier destination.
enum ManifestWriter {
    static func write(entries: [(path: String, hash: String)], algorithm: HashAlgorithm,
                      destinationRoot: URL, jobName: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let safeName = FileSystemRules.sanitizedName(jobName.replacingOccurrences(of: "/", with: "-"), family: .exfat)
        let fileName = "Nib-\(safeName.prefix(60))-\(formatter.string(from: Date())).\(algorithm.manifestExtension)"
        let url = destinationRoot.appendingPathComponent(fileName)
        var text = ""
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            text += "\(entry.hash)  \(entry.path)\n"
        }
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
