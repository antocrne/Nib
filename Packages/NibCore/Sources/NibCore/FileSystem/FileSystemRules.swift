import Foundation

/// Règles de nommage propres à chaque système de fichiers cible.
public enum FileSystemRules {
    /// Limite de longueur d'un chemin complet sur macOS (`PATH_MAX`, octets UTF-8, NUL compris).
    public static let maxPathBytes = 1023
    /// Longueur maximale d'un nom.
    public static let maxNameLength = 255

    /// Caractères interdits par les systèmes de fichiers « Windows » (FAT, exFAT, NTFS, partages SMB Windows).
    static let windowsForbidden: Set<Character> = ["\"", "*", ":", "<", ">", "?", "\\", "|"]

    /// Noms réservés sous Windows (avec ou sans extension).
    static let windowsReservedNames: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for i in 1...9 { names.insert("COM\(i)"); names.insert("LPT\(i)") }
        return names
    }()

    /// Problème de nom détecté pour un système de fichiers donné.
    public struct NameProblem: Equatable, Sendable {
        public var kind: IssueKind
        public var severity: IssueSeverity
        public var suggestedName: String?
    }

    /// Valide un nom (un seul composant) pour la famille de système de fichiers cible.
    public static func validate(name: String, family: FileSystemFamily) -> [NameProblem] {
        var problems: [NameProblem] = []
        let windowsLike = [.fat, .exfat, .ntfs, .smb].contains(family)

        if windowsLike {
            let hasForbidden = name.contains { windowsForbidden.contains($0) || ($0.asciiValue.map { $0 < 0x20 } ?? false) }
            if hasForbidden {
                // Sur un partage SMB, macOS remplace ces caractères par des équivalents Unicode
                // privés : la copie réussit mais les noms seront illisibles sous Windows.
                problems.append(NameProblem(kind: .invalidCharacters,
                                            severity: family == .smb ? .warning : .blocking,
                                            suggestedName: sanitizedName(name, family: family)))
            }
            let base = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
            if windowsReservedNames.contains(base.uppercased()) {
                problems.append(NameProblem(kind: .reservedName, severity: .warning,
                                            suggestedName: sanitizedName(name, family: family)))
            }
            if name.hasSuffix(" ") || name.hasSuffix(".") {
                problems.append(NameProblem(kind: .trailingSpaceOrDot, severity: .warning,
                                            suggestedName: sanitizedName(name, family: family)))
            }
        }

        if nameLength(name, family: family) > maxNameLength {
            problems.append(NameProblem(kind: .nameTooLong, severity: .blocking,
                                        suggestedName: windowsLike ? sanitizedName(name, family: family)
                                                                   : truncatedName(name, family: family)))
        }
        return problems
    }

    /// Longueur au sens du système de fichiers : octets UTF-8 pour APFS, unités UTF-16 sinon.
    static func nameLength(_ name: String, family: FileSystemFamily) -> Int {
        family == .apfs ? name.utf8.count : name.utf16.count
    }

    /// Nom corrigé proposé à l'utilisateur.
    public static func sanitizedName(_ name: String, family: FileSystemFamily) -> String {
        var result = String(name.map { character -> Character in
            if windowsForbidden.contains(character) { return "_" }
            if let ascii = character.asciiValue, ascii < 0x20 { return "_" }
            return character
        })
        while result.hasSuffix(" ") || result.hasSuffix(".") { result.removeLast() }
        if result.isEmpty { result = "_" }
        let base = result.split(separator: ".", maxSplits: 1).first.map(String.init) ?? result
        if windowsReservedNames.contains(base.uppercased()) {
            result = "_" + result
        }
        if nameLength(result, family: family) > maxNameLength {
            result = truncatedName(result, family: family)
        }
        return result
    }

    /// Tronque un nom trop long en conservant l'extension.
    static func truncatedName(_ name: String, family: FileSystemFamily) -> String {
        let ext = (name as NSString).pathExtension
        var stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        let suffix = ext.isEmpty ? "" : "." + ext
        while !stem.isEmpty && nameLength(stem + "…" + suffix, family: family) > maxNameLength {
            stem.removeLast()
        }
        return stem + "…" + suffix
    }

    /// Le fichier dépasse-t-il la taille maximale du système de fichiers (FAT32 : 4 Go) ?
    public static func exceedsMaxFileSize(_ size: Int64, family: FileSystemFamily) -> Bool {
        guard let limit = family.maxFileSize else { return false }
        return size > limit
    }
}
