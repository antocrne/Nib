import Foundation

/// Transforme une analyse + les décisions de l'utilisateur en plan de copie.
/// Fonction pure et rapide (O(n)) : l'interface la rappelle à chaque changement de décision.
public enum PlanBuilder {
    public static func build(
        _ analysis: AnalysisResult,
        decisions: ConflictDecisions? = nil,
        presentElsewherePolicy: PresentElsewherePolicy? = nil,
        applySuggestedNames: Bool? = nil
    ) -> CopyPlan {
        let options = analysis.request.options
        let decisions = decisions ?? ConflictDecisions(defaultPolicy: options.conflictPolicy)
        let elsewherePolicy = presentElsewherePolicy ?? options.presentElsewherePolicy
        let applyNames = applySuggestedNames ?? options.applySuggestedNames
        let caseSensitive = analysis.destinationVolume.isCaseSensitive
        let blockSize = max(analysis.destinationVolume.blockSize, 4096)

        var items: [PlanItem] = []
        items.reserveCapacity(analysis.items.count)
        var summary = PlanSummary()
        summary.availableSpace = analysis.destinationVolume.availableCapacity
        summary.usesCloning = analysis.cloneableRoots.contains(true)

        // Noms déjà pris dans la destination (existants + nouveaux), pour « garder les deux ».
        var takenKeys = analysis.destinationKeys
        // Les noms des autres éléments sont réservés au premier besoin : l'un d'eux, plus loin dans la liste,
        // pourrait porter le nom proposé (« foo 2 » pour un conflit sur « foo »).
        var reservedAllNames = false
        // Dossiers renommés (ancien chemin destination → nouveau) et dossiers bloqués.
        var renamedDirectories: [String: String] = [:]
        var blockedDirectories: Set<String> = []
        var cloneBytes: Int64 = 0

        func rounded(_ size: Int64) -> Int64 { (size + blockSize - 1) / blockSize * blockSize }

        for analyzed in analysis.items {
            var destinationPath = rewrite(analyzed.destinationPath, with: renamedDirectories)
            var item = PlanItem(
                id: analyzed.id, kind: analyzed.source.kind, rootIndex: analyzed.rootIndex,
                sourcePath: analyzed.source.relativePath, destinationPath: destinationPath,
                size: analyzed.source.size, modificationDate: analyzed.source.modificationDate,
                inode: analyzed.source.inode, action: .skip, skipReason: nil, detail: nil)

            // Contenu d'un dossier bloqué : bloqué aussi.
            if isInside(analyzed.destinationPath, anyOf: blockedDirectories) {
                item.skipReason = .blocked
                item.detail = Issue(kind: .parentBlocked, severity: .blocking).title
                summary.blocked += 1
                items.append(item)
                continue
            }

            // Problèmes bloquants : renommage automatique si possible, sinon élément ignoré.
            var blocking = analyzed.issues.filter { $0.severity == .blocking }
            if applyNames, !blocking.isEmpty, blocking.allSatisfy({ $0.kind.isFixableByRenaming }),
               let newName = blocking.compactMap(\.suggestedName).last {
                let parent = (destinationPath as NSString).deletingLastPathComponent
                let renamed = parent.isEmpty ? newName : parent + "/" + newName
                if analyzed.source.kind == .directory { renamedDirectories[analyzed.destinationPath] = renamed }
                destinationPath = renamed
                item.destinationPath = renamed
                blocking = []
            }
            if let first = blocking.first {
                item.skipReason = .blocked
                item.detail = first.title
                summary.blocked += 1
                if analyzed.source.kind == .directory { blockedDirectories.insert(analyzed.destinationPath) }
                items.append(item)
                continue
            }

            let cloneable = analysis.cloneableRoots[analyzed.rootIndex]
            switch analyzed.classification {
            case .directory(let exists):
                if exists { continue } // rien à faire, inutile d'encombrer le plan
                item.action = .createDirectory
                summary.directoriesToCreate += 1
                takenKeys.insert(PathKey.make(destinationPath, caseSensitive: caseSensitive))

            case .new:
                item.action = .copy
                summary.filesToCopy += 1
                summary.bytesToCopy += item.size
                if cloneable { cloneBytes += item.size } else { summary.requiredSpace += rounded(item.size) }
                takenKeys.insert(PathKey.make(destinationPath, caseSensitive: caseSensitive))

            case .identical:
                item.skipReason = .identical
                summary.identicalFiles += 1
                summary.identicalBytes += item.size

            case .presentElsewhere(let path):
                if elsewherePolicy == .skip {
                    item.skipReason = .presentElsewhere
                    item.detail = path
                    summary.presentElsewhereSkipped += 1
                } else {
                    item.action = .copy
                    item.detail = path
                    summary.filesToCopy += 1
                    summary.bytesToCopy += item.size
                    if cloneable { cloneBytes += item.size } else { summary.requiredSpace += rounded(item.size) }
                    takenKeys.insert(PathKey.make(destinationPath, caseSensitive: caseSensitive))
                }

            case .conflict(let details):
                var policy = decisions.policy(for: analyzed.source.relativePath)
                if policy == .keepNewer {
                    policy = details.sourceIsNewer ? .replace : .skip
                    if policy == .skip {
                        item.skipReason = .olderThanDestination
                        summary.olderSkipped += 1
                        items.append(item)
                        continue
                    }
                }
                switch policy {
                case .skip, .keepNewer:
                    item.skipReason = .conflictSkipped
                    summary.conflictsSkipped += 1
                case .replace:
                    if analyzed.existingDestination?.isLocked == true {
                        item.skipReason = .blocked
                        item.detail = Issue(kind: .destinationLocked, severity: .blocking).title
                        summary.blocked += 1
                    } else {
                        item.action = .replace
                        summary.filesToReplace += 1
                        summary.bytesToReplace += item.size
                        // On écrit d'abord la nouvelle version, puis on remplace : il faut la place des deux.
                        summary.requiredSpace += rounded(item.size)
                    }
                case .keepBoth:
                    if !reservedAllNames {
                        reservedAllNames = true
                        for other in analysis.items {
                            takenKeys.insert(PathKey.make(other.destinationPath, caseSensitive: caseSensitive))
                        }
                    }
                    let unique = uniqueName(for: destinationPath, taken: takenKeys, caseSensitive: caseSensitive)
                    takenKeys.insert(PathKey.make(unique, caseSensitive: caseSensitive))
                    item.destinationPath = unique
                    item.action = .copy
                    summary.filesToCopy += 1
                    summary.bytesToCopy += item.size
                    if cloneable { cloneBytes += item.size } else { summary.requiredSpace += rounded(item.size) }
                }
            }
            items.append(item)
        }

        let transferFiles = summary.filesToCopy + summary.filesToReplace
        let clonedFiles = summary.usesCloning ? items.filter { $0.isTransfer && analysis.cloneableRoots[$0.rootIndex] }.count : 0
        // La vérification relit tout ce qui a été écrit : elle compte dans la durée annoncée.
        let copiedBytes = summary.transferBytes - cloneBytes
        let verificationBytes = options.verifyAfterCopy ? copiedBytes : 0
        summary.estimatedDuration = analysis.throughput.estimate(
            bytes: copiedBytes + verificationBytes,
            files: transferFiles - clonedFiles + summary.directoriesToCreate
        ) + Double(clonedFiles) * 0.000_2

        var globalIssues = analysis.globalIssues
        if analysis.excludedItems > 0 {
            summary.excludedItems = analysis.excludedItems
            let examples = analysis.excludedSample.joined(separator: ", ")
            globalIssues.append(Issue(
                kind: .excludedByRules, severity: .info, path: nil,
                detail: L10n.tr("\(String(analysis.excludedItems)) items, including: \(examples)")))
        }
        // Marge de sécurité de 1 % (métadonnées, attributs étendus, fichiers AppleDouble).
        let needed = summary.requiredSpace + summary.requiredSpace / 100
        if needed > summary.availableSpace {
            globalIssues.insert(Issue(
                kind: .insufficientSpace, severity: .blocking, path: nil,
                detail: L10n.tr("\(Formatting.bytes(needed)) needed, \(Formatting.bytes(summary.availableSpace)) available")),
                at: 0)
        }
        return CopyPlan(items: items, summary: summary, globalIssues: globalIssues, scanIssues: analysis.scanIssues)
    }

    /// Le chemin est-il à l'intérieur d'un des dossiers donnés ?
    static func isInside(_ path: String, anyOf directories: Set<String>) -> Bool {
        guard !directories.isEmpty else { return false }
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            if directories.contains(parent) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Réécrit le début d'un chemin si un dossier parent a été renommé.
    static func rewrite(_ path: String, with renamed: [String: String]) -> String {
        guard !renamed.isEmpty else { return path }
        var prefix = (path as NSString).deletingLastPathComponent
        while !prefix.isEmpty {
            if let replacement = renamed[prefix] {
                return replacement + path.dropFirst(prefix.count)
            }
            prefix = (prefix as NSString).deletingLastPathComponent
        }
        return path
    }

    /// « Rapport.pdf » → « Rapport 2.pdf », « Rapport 3.pdf »… comme Finder.
    static func uniqueName(for path: String, taken: Set<String>, caseSensitive: Bool) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            let candidate = parent.isEmpty ? candidateName : parent + "/" + candidateName
            if !taken.contains(PathKey.make(candidate, caseSensitive: caseSensitive)) { return candidate }
            counter += 1
        }
    }
}
