import Foundation
import Darwin

/// Règles d'exclusion configurables (motifs glob, insensibles à la casse).
///
/// - Motif sans « / » : comparé au nom (`.DS_Store`, `*.tmp`).
/// - Motif avec « / » : comparé au chemin relatif (`Projet/build/*`).
/// - Motif terminé par « / » : ne s'applique qu'aux dossiers (`node_modules/`).
public struct ExclusionRules: Codable, Sendable, Equatable {
    public var patterns: [String]

    public init(patterns: [String]) {
        self.patterns = patterns
    }

    public static let defaultPatterns: [String] = [
        ".DS_Store",
        "._*",                       // AppleDouble (métadonnées sur exFAT/FAT/SMB)
        ".Spotlight-V100/",
        ".Trashes/",
        ".fseventsd/",
        ".TemporaryItems/",
        ".DocumentRevisions-V100/",
        ".VolumeIcon.icns",
        "$RECYCLE.BIN/",
        "System Volume Information/",
        "Thumbs.db",
        "desktop.ini",
        "~$*",                       // fichiers de verrou Office
        "*.swp",
    ]

    public static let standard = ExclusionRules(patterns: defaultPatterns)
    public static let none = ExclusionRules(patterns: [])

    /// Fichiers temporaires de Nib : toujours exclus, non configurable.
    static let internalTemporaryPrefix = ".nib-"
    /// Préfixe de l'époque où l'application s'appelait SmartCopy : une copie interrompue a pu en laisser.
    static let legacyTemporaryPrefix = ".smartcopy-"
    static let internalTemporarySuffix = ".partial"

    static func isInternalTemporary(_ name: String) -> Bool {
        (name.hasPrefix(internalTemporaryPrefix) || name.hasPrefix(legacyTemporaryPrefix))
            && name.hasSuffix(internalTemporarySuffix)
    }

    /// Tâche à laquelle appartient un fichier temporaire (`.nib-<tâche>-<n>.partial`).
    /// Une chaîne vide désigne un fichier de l'ancien nom, qu'aucune tâche actuelle ne peut reprendre.
    static func temporaryJobID(_ name: String) -> String? {
        guard isInternalTemporary(name) else { return nil }
        guard name.hasPrefix(internalTemporaryPrefix) else { return "" }
        let parts = name.dropFirst(internalTemporaryPrefix.count).split(separator: "-")
        return parts.count == 2 ? String(parts[0]) : nil
    }

    public func isExcluded(name: String, relativePath: String, isDirectory: Bool) -> Bool {
        if Self.isInternalTemporary(name) { return true }
        for raw in patterns {
            var pattern = raw.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty, !pattern.hasPrefix("#") else { continue }
            if pattern.hasSuffix("/") {
                guard isDirectory else { continue }
                pattern.removeLast()
            }
            let subject = pattern.contains("/") ? relativePath : name
            if fnmatch(pattern, subject, FNM_CASEFOLD) == 0 { return true }
        }
        return false
    }
}
