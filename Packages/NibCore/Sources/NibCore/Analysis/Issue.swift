import Foundation

/// Gravité d'un problème détecté avant la copie.
public enum IssueSeverity: String, Codable, Sendable, Comparable {
    /// Simple information (ex. fichier verrouillé : il sera copié verrouillé).
    case info
    /// Copie possible mais résultat à surveiller.
    case warning
    /// L'élément (ou toute l'opération, pour un problème global) ne peut pas être copié.
    case blocking

    private var rank: Int { [.info: 0, .warning: 1, .blocking: 2][self]! }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// Nature d'un problème.
public enum IssueKind: String, Codable, Sendable {
    // Globaux
    case insufficientSpace
    case destinationReadOnly
    case destinationNotWritable
    case destinationMissing
    case sourceMissing
    case destinationInsideSource
    // Par élément
    case fileTooLargeForFileSystem
    case invalidCharacters
    case reservedName
    case trailingSpaceOrDot
    case nameTooLong
    case pathTooLong
    case unreadable
    case permissionDenied
    case sourceLocked
    case destinationLocked
    case fileInUse
    case cloudDataless
    case nameCollision
    case typeMismatch
    case unsupportedFileType
    case parentBlocked
    case excludedByRules

    /// Problèmes de nom qu'un renommage automatique peut corriger.
    var isFixableByRenaming: Bool {
        [.invalidCharacters, .reservedName, .trailingSpaceOrDot, .nameTooLong].contains(self)
    }
}

/// Problème détecté par les vérifications préalables, avec un message et une suggestion de correction.
public struct Issue: Sendable, Codable, Hashable, Identifiable {
    public var kind: IssueKind
    public var severity: IssueSeverity
    /// Chemin relatif concerné (`nil` pour un problème global).
    public var path: String?
    /// Détail technique (message système, tailles…).
    public var detail: String?
    /// Nom corrigé proposé, le cas échéant.
    public var suggestedName: String?

    public init(kind: IssueKind, severity: IssueSeverity, path: String? = nil,
                detail: String? = nil, suggestedName: String? = nil) {
        self.kind = kind
        self.severity = severity
        self.path = path
        self.detail = detail
        self.suggestedName = suggestedName
    }

    public var id: String { "\(kind.rawValue)|\(severity.rawValue)|\(path ?? "")|\(detail ?? "")" }

    public var title: String {
        switch kind {
        case .insufficientSpace: L10n.tr("Not enough space on the destination")
        case .destinationReadOnly: L10n.tr("The destination volume is read-only")
        case .destinationNotWritable: L10n.tr("You don't have permission to write to the destination")
        case .destinationMissing: L10n.tr("The destination cannot be found")
        case .sourceMissing: L10n.tr("A source cannot be found")
        case .destinationInsideSource: L10n.tr("The destination is inside the source")
        case .fileTooLargeForFileSystem: L10n.tr("File too large for the destination file system (4 GB limit)")
        case .invalidCharacters: L10n.tr("Name contains characters not allowed on the destination")
        case .reservedName: L10n.tr("Name reserved on Windows")
        case .trailingSpaceOrDot: L10n.tr("Name ends with a space or a dot")
        case .nameTooLong: L10n.tr("Name too long for the destination")
        case .pathTooLong: L10n.tr("Path too long for the destination")
        case .unreadable: L10n.tr("Cannot be read")
        case .permissionDenied: L10n.tr("Access denied")
        case .sourceLocked: L10n.tr("Locked file")
        case .destinationLocked: L10n.tr("Destination file is locked")
        case .fileInUse: L10n.tr("File in use by another application")
        case .cloudDataless: L10n.tr("iCloud file not downloaded")
        case .nameCollision: L10n.tr("Two items would have the same name in the destination")
        case .typeMismatch: L10n.tr("A file and a folder have the same name")
        case .unsupportedFileType: L10n.tr("Unsupported file type")
        case .parentBlocked: L10n.tr("Parent folder cannot be copied")
        case .excludedByRules: L10n.tr("Items excluded from the copy")
        }
    }

    public var suggestion: String {
        switch kind {
        case .insufficientSpace:
            return L10n.tr("Free up space on the destination, choose another destination, or exclude some items.")
        case .destinationReadOnly:
            return L10n.tr("This volume cannot be written to. NTFS volumes, for example, are read-only on macOS. Check that the disk is not locked, or choose another destination.")
        case .destinationNotWritable, .permissionDenied:
            return L10n.tr("Check the permissions in Finder (Get Info). For protected folders, grant Full Disk Access to Nib in System Settings › Privacy & Security.")
        case .destinationMissing, .sourceMissing:
            return L10n.tr("Reconnect the volume or choose the location again.")
        case .destinationInsideSource:
            return L10n.tr("Choose a destination outside of the copied folder.")
        case .fileTooLargeForFileSystem:
            return L10n.tr("FAT32 cannot store files over 4 GB. Reformat the volume as exFAT or APFS.")
        case .invalidCharacters, .reservedName, .trailingSpaceOrDot, .nameTooLong:
            if let suggestedName {
                return L10n.tr("Rename to “\(suggestedName)” (can be applied automatically).")
            }
            return L10n.tr("Rename the item before copying.")
        case .pathTooLong:
            return L10n.tr("Shorten the folder names or copy to a less deeply nested location.")
        case .unreadable:
            return L10n.tr("Check that the file is not damaged and that you can open it.")
        case .sourceLocked:
            return L10n.tr("The copy will also be locked, as in Finder.")
        case .destinationLocked:
            return L10n.tr("Unlock the destination file in Finder (Get Info) to replace it.")
        case .fileInUse:
            return L10n.tr("Close the application using the file. Nib will retry automatically.")
        case .cloudDataless:
            return L10n.tr("Download the item in Finder (right-click › Download Now), then analyze again. Nib never downloads without your consent.")
        case .nameCollision:
            return L10n.tr("Rename one of the items (the destination may not distinguish upper and lower case), or copy the folders themselves rather than their contents.")
        case .typeMismatch:
            return L10n.tr("Rename or move the item in the destination.")
        case .unsupportedFileType:
            return L10n.tr("Sockets, pipes and devices are skipped.")
        case .parentBlocked:
            return L10n.tr("Fix the problem on the parent folder first.")
        case .excludedByRules:
            return L10n.tr("System and temporary files (.DS_Store, ._*, ~$*, *.swp…) are not copied.")
        }
    }
}
