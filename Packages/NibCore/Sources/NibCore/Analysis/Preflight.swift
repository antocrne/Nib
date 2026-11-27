import Foundation
import Darwin

/// Vérifications préalables (aucune écriture) : permissions, noms, tailles, chemins,
/// fichiers verrouillés ou utilisés. L'espace disque dépend des choix de conflits :
/// il est vérifié par `PlanBuilder`.
struct Preflight {
    let destinationRoot: String
    let destinationVolume: VolumeInfo
    let sourceVolumes: [VolumeInfo]

    /// Problèmes qui concernent toute l'opération.
    func globalIssues(sources: [URL], contentsRoots: [Bool]) -> [Issue] {
        var issues: [Issue] = []
        if destinationVolume.isReadOnly {
            issues.append(Issue(kind: .destinationReadOnly, severity: .blocking, path: destinationRoot,
                                detail: destinationVolume.fileSystemType))
        } else if access(destinationRoot, W_OK) != 0 {
            issues.append(Issue(kind: .destinationNotWritable, severity: .blocking, path: destinationRoot))
        }
        for (index, source) in sources.enumerated() {
            let sourcePath = source.path
            // En mode dossier, copier « /X/A » dans « /X » reviendrait à copier A sur lui-même.
            let target = (destinationRoot as NSString).appendingPathComponent(source.lastPathComponent)
            let ontoItself = !contentsRoots[index] && target == sourcePath
            if destinationRoot == sourcePath || destinationRoot.hasPrefix(sourcePath + "/") || ontoItself {
                issues.append(Issue(kind: .destinationInsideSource, severity: .blocking, path: sourcePath))
            }
        }
        return issues
    }

    /// Ajoute aux éléments les problèmes propres à chacun.
    func checkItems(_ items: inout [AnalyzedItem], cancellation: CancellationFlag? = nil,
                    sourcePath: (AnalyzedItem) -> String) throws {
        let family = destinationVolume.family
        let rootBytes = destinationRoot.utf8.count + 1
        var checkedParents: [String: Bool] = [:]

        for index in items.indices {
            if index % 1_024 == 0, cancellation?.isCancelled == true { throw CancellationError() }
            let item = items[index]
            // Inutile de contrôler ce qui ne sera pas écrit.
            switch item.classification {
            case .identical, .directory(exists: true): continue
            default: break
            }
            var issues: [Issue] = []
            let source = item.source
            let path = source.relativePath
            let name = (item.destinationPath as NSString).lastPathComponent

            // Noms interdits ou trop longs pour la cible.
            for problem in FileSystemRules.validate(name: name, family: family) {
                issues.append(Issue(kind: problem.kind, severity: problem.severity, path: path,
                                    detail: name, suggestedName: problem.suggestedName))
            }
            // Chemin complet trop long.
            if rootBytes + item.destinationPath.utf8.count > FileSystemRules.maxPathBytes {
                issues.append(Issue(kind: .pathTooLong, severity: .blocking, path: path))
            }
            // FAT32 : 4 Go maximum.
            if source.kind == .file && FileSystemRules.exceedsMaxFileSize(source.size, family: family) {
                issues.append(Issue(kind: .fileTooLargeForFileSystem, severity: .blocking, path: path,
                                    detail: Formatting.bytes(source.size)))
            }

            let absolute = sourcePath(item)
            switch source.kind {
            case .file:
                if !source.isDataless {
                    if access(absolute, R_OK) != 0 {
                        let code = errno
                        issues.append(Issue(kind: code == EPERM || code == EACCES ? .permissionDenied : .unreadable,
                                            severity: .blocking, path: path, detail: String(cString: strerror(code))))
                    } else if sourceVolumes[item.rootIndex].isLocal && Self.isLockedByAnotherProcess(absolute) {
                        issues.append(Issue(kind: .fileInUse, severity: .warning, path: path))
                    }
                }
                if source.isLocked {
                    issues.append(Issue(kind: .sourceLocked, severity: .info, path: path))
                }
            case .directory:
                if access(absolute, R_OK | X_OK) != 0 {
                    issues.append(Issue(kind: .permissionDenied, severity: .blocking, path: path))
                }
            default:
                break
            }

            // Fichier destination verrouillé : un remplacement échouerait.
            if case .conflict = item.classification, let existing = item.existingDestination, existing.isLocked {
                issues.append(Issue(kind: .destinationLocked, severity: .warning, path: path))
            }

            // Dossier destination existant mais non inscriptible.
            let parent = (item.destinationPath as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                let writable = checkedParents[parent] ?? {
                    let absoluteParent = destinationRoot + "/" + parent
                    let ok = !FileManager.default.fileExists(atPath: absoluteParent) || access(absoluteParent, W_OK) == 0
                    checkedParents[parent] = ok
                    return ok
                }()
                if !writable {
                    issues.append(Issue(kind: .destinationNotWritable, severity: .blocking, path: path, detail: parent))
                }
            }
            items[index].issues.append(contentsOf: issues)
        }
    }

    /// Un autre processus détient-il un verrou exclusif (`flock`/`O_EXLOCK`) sur le fichier ?
    /// C'est le cas des bases de données ouvertes, des disques virtuels, de certains logiciels pro.
    static func isLockedByAnotherProcess(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_SHLOCK | O_CLOEXEC)
        if fd >= 0 {
            close(fd)
            return false
        }
        return errno == EAGAIN || errno == EWOULDBLOCK
    }
}
