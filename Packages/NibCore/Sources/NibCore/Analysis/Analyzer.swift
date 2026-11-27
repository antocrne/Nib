import Foundation
import Darwin

/// Erreurs qui empêchent toute analyse.
public enum AnalysisError: Error, Sendable, LocalizedError {
    case noSources
    case sourceMissing(String)
    case destinationMissing(String)

    public var errorDescription: String? {
        switch self {
        case .noSources: L10n.tr("Choose at least one item to copy.")
        case .sourceMissing(let path): L10n.tr("The source “\(path)” cannot be found.")
        case .destinationMissing(let path): L10n.tr("The destination “\(path)” cannot be found or is not a folder.")
        }
    }
}

/// Phase 1 : analyse complète, sans aucune écriture.
///
/// 1. Parcours de la source et de la destination en parallèle.
/// 2. Comparaison par étapes, de la moins coûteuse à la plus coûteuse :
///    métadonnées → hash partiel → hash complet (seulement si nécessaire).
/// 3. Recherche des contenus déjà présents ailleurs dans la destination.
/// 4. Vérifications préalables (espace, noms, permissions, iCloud…).
public final class Analyzer: Sendable {
    private let throughputStore: ThroughputStore?

    public init(throughputStore: ThroughputStore? = nil) {
        self.throughputStore = throughputStore
    }

    public func analyze(
        _ request: AnalysisRequest,
        progress: (@Sendable (AnalysisProgress) -> Void)? = nil
    ) async throws -> AnalysisResult {
        let started = Date()
        let fm = FileManager.default
        let options = request.options

        guard !request.sources.isEmpty else { throw AnalysisError.noSources }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: request.destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw AnalysisError.destinationMissing(request.destination.path)
        }
        for source in request.sources where !fm.fileExists(atPath: source.path) {
            throw AnalysisError.sourceMissing(source.path)
        }

        let destinationVolume = try VolumeInfo.inspect(request.destination)
        let sourceVolumes = try request.sources.map(VolumeInfo.inspect)
        let destinationRoot = request.destination.path
        // Dossier « contenu » : chemins relatifs à l'intérieur du dossier, sans préfixe.
        let contentsRoots = request.sources.map {
            options.copyFolderContents && ((try? FileStat.lstat($0.path))?.isDirectory ?? false)
        }
        let sourceBases = request.sources.enumerated().map { index, url in
            contentsRoots[index] ? url.path : url.deletingLastPathComponent().path
        }
        let sourcePrefixes = request.sources.enumerated().map { index, url in
            contentsRoots[index] ? "" : url.lastPathComponent
        }

        // Profil d'I/O : le support le plus lent impose sa stratégie.
        let sourceMedia: MediaKind = {
            let kinds = Set(sourceVolumes.map(\.mediaKind))
            if kinds.contains(.hdd) { return .hdd }
            if kinds.contains(.network) { return .network }
            if kinds == [.ssd] { return .ssd }
            return .unknown
        }()
        let profile = IOProfile.make(source: sourceMedia, destination: destinationVolume.mediaKind)
        let cloneableRoots = sourceVolumes.map {
            options.useCloning && destinationVolume.supportsCloning && $0.deviceID == destinationVolume.deviceID
        }

        let state = Locked(AnalysisProgress(phase: .scanning, scannedSource: 0, scannedDestination: 0, hashedFiles: 0, filesToHash: 0))
        // Au plus dix mises à jour par seconde : hacher des milliers de petits fichiers ne doit pas saturer l'interface.
        let lastPublish = Locked(TimeInterval(0))
        let publish: @Sendable (_ force: Bool) -> Void = { force in
            let now = ProcessInfo.processInfo.systemUptime
            let isDue = lastPublish.withLock { last -> Bool in
                guard force || now - last >= 0.1 else { return false }
                last = now
                return true
            }
            if isDue { progress?(state.current) }
        }

        return try await withCancellationFlag { flag in
            // MARK: 1. Parcours parallèle source / destination
            let rules = options.exclusions
            async let sourceScan: [ScanOutput] = runBlocking {
                var outputs: [ScanOutput] = []
                var total = 0
                for (index, source) in request.sources.enumerated() {
                    let base = total
                    let output = try DirectoryScanner.scan(root: source, prefix: sourcePrefixes[index], rules: rules, cancellation: flag) { count in
                        state.withLock { $0.scannedSource = base + count }
                        publish(false)
                    }
                    total += output.entries.count
                    outputs.append(output)
                }
                return outputs
            }
            async let destinationScan: [ScanOutput] = runBlocking {
                // Mode contenu : tout le dossier destination est parcouru (doublons, fichiers déplacés…).
                if contentsRoots.contains(true) {
                    let output = try DirectoryScanner.scan(root: request.destination, prefix: "", rules: rules, cancellation: flag) { count in
                        state.withLock { $0.scannedDestination = count }
                        publish(false)
                    }
                    return [output]
                }
                var outputs: [ScanOutput] = []
                var total = 0
                for name in sourcePrefixes {
                    let candidate = request.destination.appendingPathComponent(name)
                    guard (try? FileStat.lstat(candidate.path)) != nil else { continue }
                    // Nom réel sur le disque (la casse peut différer sur un volume insensible à la casse).
                    let actualName = (try? candidate.resourceValues(forKeys: [.nameKey]))?.name ?? name
                    let base = total
                    let output = try DirectoryScanner.scan(root: candidate, prefix: actualName, rules: rules, cancellation: flag) { count in
                        state.withLock { $0.scannedDestination = base + count }
                        publish(false)
                    }
                    total += output.entries.count
                    outputs.append(output)
                }
                return outputs
            }
            let sourceOutputs = try await sourceScan
            let destinationOutputs = try await destinationScan
            try Task.checkCancellation()

            let destinationEntries = destinationOutputs.flatMap(\.entries)
            var scanIssues = sourceOutputs.flatMap(\.issues)
            scanIssues += destinationOutputs.flatMap(\.issues).map {
                var issue = $0
                issue.severity = .warning
                return issue
            }

            // MARK: 2. Comparaison par métadonnées
            state.withLock { $0.phase = .comparing }
            publish(true)

            let tolerance = max(destinationVolume.family.timestampResolution,
                                sourceVolumes.map(\.family.timestampResolution).max() ?? 0)

            @Sendable func sourcePath(_ root: Int, _ relativePath: String) -> String {
                let parent = sourceBases[root]
                return parent == "/" ? "/" + relativePath : parent + "/" + relativePath
            }
            @Sendable func destinationPath(_ relativePath: String) -> String {
                destinationRoot == "/" ? "/" + relativePath : destinationRoot + "/" + relativePath
            }

            // Hors du pool coopératif : ces boucles durent sur des centaines de milliers d'éléments.
            let comparison = try await runBlocking { () -> (items: [AnalyzedItem], needsHash: [Int], keys: Set<String>) in
                var sourceEntries: [(root: Int, entry: FileEntry)] = []
                for (root, output) in sourceOutputs.enumerated() {
                    sourceEntries.append(contentsOf: output.entries.map { (root, $0) })
                }
                // Ordre déterministe : un dossier précède toujours son contenu.
                sourceEntries.sort { $0.entry.relativePath < $1.entry.relativePath }

                let caseSensitive = destinationVolume.isCaseSensitive
                let resolver = DestinationPathResolver(destinationEntries: destinationEntries, caseSensitive: caseSensitive)
                var destinationByKey: [String: FileEntry] = [:]
                destinationByKey.reserveCapacity(destinationEntries.count)
                for entry in destinationEntries {
                    destinationByKey[resolver.key(entry.relativePath)] = entry
                }

                var items: [AnalyzedItem] = []
                items.reserveCapacity(sourceEntries.count)
                var claimedKeys: [String: Int] = [:]
                var needsHash: [Int] = []

                for (index, element) in sourceEntries.enumerated() {
                    if index % 4_096 == 0, flag.isCancelled { throw CancellationError() }
                    let source = element.entry
                    let resolved = resolver.resolve(source.relativePath)
                    let key = resolver.key(resolved)
                    var issues: [Issue] = []
                    // Le même sous-dossier dans deux dossiers déposés : leurs contenus fusionnent, comme dans le Finder.
                    var mergesIntoDirectory = false

                    if let firstIndex = claimedKeys[key] {
                        if source.kind == .directory && sourceEntries[firstIndex].entry.kind == .directory {
                            mergesIntoDirectory = true
                        } else {
                            issues.append(Issue(kind: .nameCollision, severity: .blocking, path: source.relativePath,
                                                detail: sourceEntries[firstIndex].entry.relativePath))
                        }
                    } else {
                        claimedKeys[key] = index
                    }

                    let existing = destinationByKey[key]
                    var classification: ItemClassification

                    switch (source.kind, existing?.kind) {
                    case (.directory, nil):
                        classification = .directory(exists: mergesIntoDirectory)
                    case (.directory, .directory?):
                        classification = .directory(exists: true)
                    case (.directory, _?), (.file, .directory?), (.symlink, .directory?):
                        classification = .directory(exists: false)
                        issues.append(Issue(kind: .typeMismatch, severity: .blocking, path: source.relativePath))
                    case (_, nil):
                        classification = .new
                    case (.symlink, .symlink?):
                        let a = try? readSymlink(sourcePath(element.root, source.relativePath))
                        let b = try? readSymlink(destinationPath(resolved))
                        classification = (a != nil && a == b)
                            ? .identical(.metadata)
                            : .conflict(Self.conflict(source, existing!, by: .metadata, tolerance: tolerance))
                    case (_, let destinationKind?) where destinationKind != source.kind:
                        classification = .conflict(Self.conflict(source, existing!, by: .metadata, tolerance: tolerance))
                    default:
                        let destination = existing!
                        if source.size != destination.size {
                            classification = .conflict(Self.conflict(source, destination, by: .metadata, tolerance: tolerance))
                        } else if source.size == 0 {
                            classification = .identical(.metadata)
                        } else if !options.strictComparison
                                    && abs(source.modificationDate.timeIntervalSince(destination.modificationDate)) <= tolerance {
                            classification = .identical(.metadata)
                        } else {
                            classification = .new // provisoire, tranché par le hachage
                            needsHash.append(index)
                        }
                    }

                    // Un fichier iCloud déjà présent à l'identique dans la destination n'a pas besoin d'être lu.
                    if source.isDataless, classification != .identical(.metadata) {
                        issues.append(Issue(kind: .cloudDataless, severity: .blocking, path: source.relativePath))
                    }

                    items.append(AnalyzedItem(id: index, source: source, rootIndex: element.root,
                                              destinationPath: resolved, existingDestination: existing,
                                              classification: classification, issues: issues))
                }
                return (items, needsHash, Set(destinationByKey.keys))
            }
            var items = comparison.items
            let needsHash = comparison.needsHash

            // MARK: 3. Hash partiel puis complet, seulement pour les cas ambigus
            let cache = HashCache()
            let checkpoint: @Sendable () throws -> Void = { if flag.isCancelled { throw CancellationError() } }
            state.withLock { $0.filesToHash = needsHash.count }
            publish(true)

            let snapshot = items
            let hashed = try await concurrentMap(needsHash, maxConcurrent: profile.analysisConcurrency) { index -> (Int, ItemClassification, Issue?) in
                let item = snapshot[index]
                let result: (ItemClassification, Issue?) = try await runBlocking {
                    try checkpoint()
                    return Self.compareContent(
                        source: item.source, sourcePath: sourcePath(item.rootIndex, item.source.relativePath),
                        destination: item.existingDestination!, destinationPath: destinationPath(item.destinationPath),
                        tolerance: tolerance, cache: cache, checkpoint: checkpoint)
                }
                state.withLock { $0.hashedFiles += 1 }
                publish(false)
                return (index, result.0, result.1)
            }
            for (index, classification, issue) in hashed {
                items[index].classification = classification
                if let issue { items[index].issues.append(issue) }
            }

            // MARK: 4. Contenus déjà présents ailleurs dans la destination
            if options.detectRenamedFiles {
                state.withLock { $0.phase = .searchingMoved }
                publish(true)
                var destinationBySize: [Int64: [FileEntry]] = [:]
                for entry in destinationEntries where entry.kind == .file && entry.size > 0 && !entry.isDataless {
                    destinationBySize[entry.size, default: []].append(entry)
                }
                let candidates = items.filter {
                    $0.classification == .new && $0.source.kind == .file && $0.source.size > 0
                        && !$0.isBlocked && destinationBySize[$0.source.size] != nil
                }
                let bySize = destinationBySize
                let matches = try await concurrentMap(candidates, maxConcurrent: profile.analysisConcurrency) { item -> (Int, String?) in
                    let match: String? = try await runBlocking {
                        try checkpoint()
                        return Self.findSameContent(
                            source: item.source, sourcePath: sourcePath(item.rootIndex, item.source.relativePath),
                            candidates: bySize[item.source.size] ?? [], destinationPath: destinationPath,
                            cache: cache, checkpoint: checkpoint)
                    }
                    return (item.id, match)
                }
                for case let (index, path?) in matches {
                    items[index].classification = .presentElsewhere(destinationPath: path)
                }
            }

            // MARK: 5. Vérifications préalables
            state.withLock { $0.phase = .checking }
            publish(true)
            let preflight = Preflight(destinationRoot: destinationRoot, destinationVolume: destinationVolume,
                                      sourceVolumes: sourceVolumes)
            var globalIssues = preflight.globalIssues(sources: request.sources, contentsRoots: contentsRoots)
            let unchecked = items
            let checkedItems = try await runBlocking { () -> [AnalyzedItem] in
                var checked = unchecked
                try preflight.checkItems(&checked, cancellation: flag,
                                         sourcePath: { sourcePath($0.rootIndex, $0.source.relativePath) })
                return checked
            }
            globalIssues.sort { $0.severity > $1.severity }

            let throughput = self.throughputStore?.sample(for: destinationVolume)
                ?? .defaults(for: destinationVolume.mediaKind)

            return AnalysisResult(
                request: request,
                sourceVolumes: sourceVolumes,
                destinationVolume: destinationVolume,
                items: checkedItems,
                globalIssues: globalIssues,
                scanIssues: scanIssues,
                ioProfile: profile,
                cloneableRoots: cloneableRoots,
                contentsRoots: contentsRoots,
                throughput: throughput,
                duration: Date().timeIntervalSince(started),
                destinationKeys: comparison.keys,
                excludedItems: sourceOutputs.reduce(0) { $0 + $1.excludedCount },
                excludedSample: Array(sourceOutputs.flatMap(\.excludedSample).prefix(5)),
                staleTemporaries: destinationOutputs.flatMap(\.internalTemporaries)
            )
        }
    }

    // MARK: - Comparaisons

    static func conflict(_ source: FileEntry, _ destination: FileEntry, by stage: ComparisonStage,
                         tolerance: TimeInterval) -> ConflictDetails {
        ConflictDetails(
            destinationSize: destination.size,
            destinationModificationDate: destination.modificationDate,
            detectedBy: stage,
            sourceIsNewer: source.modificationDate.timeIntervalSince(destination.modificationDate) > tolerance
        )
    }

    /// Compare deux fichiers de même taille : hash partiel, puis complet si nécessaire.
    static func compareContent(
        source: FileEntry, sourcePath: String,
        destination: FileEntry, destinationPath: String,
        tolerance: TimeInterval, cache: HashCache,
        checkpoint: @escaping @Sendable () throws -> Void
    ) -> (ItemClassification, Issue?) {
        // Jamais de lecture d'un fichier iCloud non téléchargé.
        if source.isDataless || destination.isDataless {
            return (.conflict(conflict(source, destination, by: .metadata, tolerance: tolerance)), nil)
        }
        do {
            let partialSource = try cache.partialHash(path: sourcePath, entry: source)
            let partialDestination = try cache.partialHash(path: destinationPath, entry: destination)
            if partialSource != partialDestination {
                return (.conflict(conflict(source, destination, by: .partialHash, tolerance: tolerance)), nil)
            }
            if FileHasher.partialCoversWholeFile(size: source.size) {
                return (.identical(.partialHash), nil)
            }
            let fullSource = try cache.fullHash(path: sourcePath, entry: source, checkpoint: checkpoint)
            let fullDestination = try cache.fullHash(path: destinationPath, entry: destination, checkpoint: checkpoint)
            return fullSource == fullDestination
                ? (.identical(.fullHash), nil)
                : (.conflict(conflict(source, destination, by: .fullHash, tolerance: tolerance)), nil)
        } catch is CancellationError {
            return (.conflict(conflict(source, destination, by: .metadata, tolerance: tolerance)), nil)
        } catch {
            let issue = Issue(kind: .unreadable, severity: .warning, path: source.relativePath,
                              detail: CopyFailure.wrap(error).message)
            return (.conflict(conflict(source, destination, by: .metadata, tolerance: tolerance)), issue)
        }
    }

    /// Cherche, parmi les fichiers destination de même taille, un contenu identique.
    /// Le nombre de candidats est borné pour garder un coût prévisible.
    static func findSameContent(
        source: FileEntry, sourcePath: String, candidates: [FileEntry],
        destinationPath: (String) -> String, cache: HashCache,
        checkpoint: @escaping @Sendable () throws -> Void
    ) -> String? {
        guard let partial = try? cache.partialHash(path: sourcePath, entry: source) else { return nil }
        var full: String?
        for candidate in candidates.prefix(16) {
            let path = destinationPath(candidate.relativePath)
            guard (try? cache.partialHash(path: path, entry: candidate)) == partial else { continue }
            if FileHasher.partialCoversWholeFile(size: source.size) { return candidate.relativePath }
            if full == nil { full = try? cache.fullHash(path: sourcePath, entry: source, checkpoint: checkpoint) }
            guard let full else { return nil }
            if (try? cache.fullHash(path: path, entry: candidate, checkpoint: checkpoint)) == full {
                return candidate.relativePath
            }
        }
        return nil
    }
}
