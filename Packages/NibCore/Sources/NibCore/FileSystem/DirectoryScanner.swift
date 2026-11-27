import Foundation
import Darwin

/// Résultat du parcours d'une arborescence.
struct ScanOutput: Sendable {
    var entries: [FileEntry] = []
    var issues: [Issue] = []
    /// Éléments écartés par les règles d'exclusion (un dossier exclu compte pour un).
    var excludedCount = 0
    /// Quelques exemples, pour les citer dans le rapport.
    var excludedSample: [String] = []
    /// Fichiers temporaires de Nib trouvés, en chemins relatifs.
    var internalTemporaries: [String] = []
}

/// Parcours récursif rapide basé sur `fts(3)`.
///
/// `fts` fournit le `stat` de chaque entrée sans appel supplémentaire, ne suit pas les liens
/// symboliques (`FTS_PHYSICAL`) et ne traverse pas les points de montage (`FTS_XDEV`).
/// C'est nettement plus rapide que `FileManager.enumerator` sur des centaines de milliers d'entrées.
enum DirectoryScanner {
    /// Parcourt `root` et préfixe chaque chemin relatif par `prefix`
    /// (le nom de l'élément déposé, comme le ferait Finder). Avec un préfixe vide, seul le
    /// contenu est listé : la racine elle-même n'apparaît pas dans le résultat.
    static func scan(
        root: URL,
        prefix: String,
        rules: ExclusionRules,
        cancellation: CancellationFlag? = nil,
        onProgress: ((Int) -> Void)? = nil
    ) throws -> ScanOutput {
        var rootPath = root.standardizedFileURL.path
        while rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }

        var output = ScanOutput()
        guard let cPath = strdup(rootPath) else { return output }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]

        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            throw POSIXFailure.current("fts_open", rootPath)
        }
        defer { fts_close(fts) }

        let rootLength = rootPath == "/" ? 1 : rootPath.utf8.count + 1
        var counter = 0

        while let entry = fts_read(fts) {
            counter += 1
            if counter % 2_000 == 0 {
                if cancellation?.isCancelled == true { throw CancellationError() }
                onProgress?(output.entries.count)
            }

            let info = Int32(entry.pointee.fts_info)
            if info == FTS_DP { continue } // post-ordre d'un dossier, déjà traité

            let fullPath = String(cString: entry.pointee.fts_path)
            let level = Int(entry.pointee.fts_level)
            let inner: String = level == 0 ? "" : String(decoding: fullPath.utf8.dropFirst(rootLength), as: UTF8.self)
            let relativePath = prefix.isEmpty ? inner : (inner.isEmpty ? prefix : prefix + "/" + inner)
            let name = (fullPath as NSString).lastPathComponent

            switch info {
            case FTS_DNR, FTS_ERR, FTS_NS:
                let code = entry.pointee.fts_errno
                let kind: IssueKind = (code == EPERM || code == EACCES) ? .permissionDenied : .unreadable
                output.issues.append(Issue(kind: kind, severity: .blocking, path: relativePath,
                                           detail: String(cString: strerror(code))))
                continue
            case FTS_DC:
                continue // cycle (ne devrait pas arriver sans suivre les liens)
            default:
                break
            }

            guard let st = entry.pointee.fts_statp?.pointee else { continue }
            if level == 0 && prefix.isEmpty { continue } // racine : on ne liste que son contenu
            let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR

            if level > 0 && rules.isExcluded(name: name, relativePath: relativePath, isDirectory: isDirectory) {
                if isDirectory { fts_set(fts, entry, FTS_SKIP) }
                if ExclusionRules.isInternalTemporary(name) {
                    output.internalTemporaries.append(relativePath)
                } else {
                    output.excludedCount += 1
                    if output.excludedSample.count < 5 { output.excludedSample.append(relativePath) }
                }
                continue
            }

            let fileEntry = FileEntry(relativePath: relativePath, stat: st)
            if fileEntry.kind == .other {
                output.issues.append(Issue(kind: .unsupportedFileType, severity: .blocking, path: relativePath))
                continue
            }
            // Dossier iCloud non matérialisé : le parcourir déclencherait un téléchargement.
            if isDirectory && fileEntry.isDataless {
                output.issues.append(Issue(kind: .cloudDataless, severity: .blocking, path: relativePath))
                fts_set(fts, entry, FTS_SKIP)
                continue
            }
            output.entries.append(fileEntry)
        }
        onProgress?(output.entries.count)
        return output
    }
}
