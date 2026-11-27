import Foundation

/// Erreurs fonctionnelles d'une copie de fichier. Chaque erreur dit si elle est transitoire
/// (le fichier est mis de côté puis réessayé) ou définitive (listé en échec dans le rapport).
public enum CopyFailure: Error, Sendable, Equatable {
    case posix(POSIXFailure)
    case sourceModifiedDuringCopy(path: String)
    case sourceIsDataless(path: String)
    case destinationAppeared(path: String)
    case destinationLocked(path: String)
    case fileInUse(path: String)
    case unsupportedFileType(path: String)
    case verificationMismatch(path: String)

    public var isTransient: Bool {
        switch self {
        case .posix(let failure): failure.isTransient
        case .sourceModifiedDuringCopy, .fileInUse: true
        default: false
        }
    }

    public var isOutOfSpace: Bool {
        if case .posix(let failure) = self { return failure.isOutOfSpace }
        return false
    }

    public var message: String {
        switch self {
        case .posix(let failure):
            return failure.description
        case .sourceModifiedDuringCopy:
            return L10n.tr("The source file changed while it was being copied.")
        case .sourceIsDataless:
            return L10n.tr("The file is stored in iCloud and is not downloaded on this Mac.")
        case .destinationAppeared:
            return L10n.tr("A file with the same name appeared in the destination after the analysis. It was left untouched.")
        case .destinationLocked:
            return L10n.tr("The destination file is locked and cannot be replaced.")
        case .fileInUse:
            return L10n.tr("The file is in use by another application.")
        case .unsupportedFileType:
            return L10n.tr("This file type (socket, device, pipe) cannot be copied.")
        case .verificationMismatch:
            return L10n.tr("The copy does not match the source (different checksum).")
        }
    }

    /// Normalise n'importe quelle erreur en `CopyFailure`.
    static func wrap(_ error: Error) -> CopyFailure {
        if let failure = error as? CopyFailure { return failure }
        if let posix = error as? POSIXFailure { return .posix(posix) }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            return .posix(POSIXFailure(code: Int32(ns.code), operation: "I/O", path: ""))
        }
        return .posix(POSIXFailure(code: EIO, operation: ns.localizedDescription, path: ""))
    }
}
