import Foundation
import Darwin

/// Phases 3 et 4 : exécution d'un plan (copie, nouvelles tentatives, vérification, manifeste).
///
/// Le moteur est repris à l'identique après une interruption : le plan est figé sur disque,
/// chaque changement d'état d'un élément est journalisé, et les fichiers temporaires ont un nom
/// déterministe (`.nib-<tâche>-<élément>.partial`) qui permet de les retrouver et de les nettoyer.
public final class CopyEngine: @unchecked Sendable {
    // MARK: Types internes

    struct ItemRuntime: Sendable {
        var status: ItemStatus = .pending
        var hash: String?
        var attempts = 0
        var error: String?
        var transient = false
        var cloned = false
        var warnings: [String]?
    }

    private struct Roots: Sendable {
        /// Dossier de base de chaque source déposée (son parent, ou elle-même en mode contenu).
        var sourceBases: [String]
        /// Chemin complet de chaque source déposée.
        var sourceRoots: [String]
        var destination: String
    }

    private enum Outcome: Sendable {
        case finished
        case cancelled
        case failed(String)
        case crashed
    }

    // MARK: État

    public let descriptor: JobDescriptor
    public var id: UUID { descriptor.id }
    public let control = JobControl()

    let items: [PlanItem]
    private let store: JobStore
    private let configuration: EngineConfiguration
    private let events: @Sendable (JobEvent) -> Void
    private let runtime: Locked<[ItemRuntime]>
    private let record: Locked<JobRecord>
    private let progress = ProgressTracker()
    private let clock: ActiveClock
    private let journal: JournalWriter
    private let rateLimiter: RateLimiter?
    private let sleepAssertion: SleepAssertion
    private let roots: Locked<Roots>
    /// Dernier état actif (pour revenir de la pause dans le bon état).
    private let activeState = Locked(JobState.running)
    /// Éléments recopiés après un échec de vérification (remplacement de notre propre copie autorisé).
    private let recopySlots = Locked(Set<Int>())
    /// Éléments dont l'empreinte ne correspond pas lors de la dernière vérification.
    private let mismatchSlots = Locked(Set<Int>())
    private let needsCleanup: Locked<Bool>
    private let needsReconcile: Locked<Bool>
    /// Problèmes du parcours : ces éléments ne figurent pas dans le plan, mais le rapport doit les citer.
    private let scanIssues: [Issue]
    /// Temps passé à copier dans cette session, hors vérification.
    private let copyClock = ActiveClock()
    /// Données réellement écrites dans cette session, hors clones.
    private let measuredCopy = Locked((bytes: Int64(0), files: 0))

    private var options: CopyOptions { descriptor.options }

    // MARK: Création / chargement

    /// Crée une nouvelle tâche et la persiste.
    public static func create(
        descriptor: JobDescriptor, plan: CopyPlan, store: JobStore,
        configuration: EngineConfiguration = EngineConfiguration(),
        events: @escaping @Sendable (JobEvent) -> Void = { _ in }
    ) throws -> CopyEngine {
        let record = JobRecord(descriptor: descriptor, state: .queued)
        try store.create(record: record, items: plan.items, scanIssues: plan.scanIssues)
        return try CopyEngine(record: record, items: plan.items, journal: [], scanIssues: plan.scanIssues, store: store,
                              configuration: configuration, events: events)
    }

    /// Recharge une tâche persistée (après un plantage, un redémarrage ou une simple relance).
    public static func load(
        id: UUID, store: JobStore,
        configuration: EngineConfiguration = EngineConfiguration(),
        events: @escaping @Sendable (JobEvent) -> Void = { _ in }
    ) throws -> CopyEngine {
        let record = try store.loadRecord(id)
        let items = try store.loadPlan(id)
        let entries = JournalWriter.read(url: store.journalURL(id))
        return try CopyEngine(record: record, items: items, journal: entries, scanIssues: store.loadScanIssues(id), store: store,
                              configuration: configuration, events: events)
    }

    private init(record: JobRecord, items: [PlanItem], journal entries: [JournalEntry], scanIssues: [Issue], store: JobStore,
                 configuration: EngineConfiguration, events: @escaping @Sendable (JobEvent) -> Void) throws {
        descriptor = record.descriptor
        self.items = items
        self.scanIssues = scanIssues
        self.store = store
        self.configuration = configuration
        self.events = events

        var states = [ItemRuntime](repeating: ItemRuntime(), count: items.count)
        for entry in entries where entry.i >= 0 && entry.i < states.count {
            states[entry.i].status = entry.s
            if let hash = entry.h { states[entry.i].hash = hash }
            if let attempts = entry.a { states[entry.i].attempts = attempts }
            states[entry.i].error = entry.e
            states[entry.i].transient = entry.t ?? false
            if let cloned = entry.c { states[entry.i].cloned = cloned }
            if let warnings = entry.w { states[entry.i].warnings = warnings }
        }
        runtime = Locked(states)
        self.record = Locked(record)
        clock = ActiveClock(accumulated: record.activeDuration)
        journal = try JournalWriter(url: store.journalURL(record.descriptor.id))
        rateLimiter = record.descriptor.options.speedLimit.map { RateLimiter(bytesPerSecond: $0) }
        sleepAssertion = SleepAssertion(reason: "Nib : \(record.descriptor.name)")
        let isResuming = record.startedAt != nil || !entries.isEmpty
        needsCleanup = Locked(isResuming)
        needsReconcile = Locked(isResuming)
        roots = Locked(Roots(
            sourceBases: record.descriptor.sources.enumerated().map { record.descriptor.sourceBase($0, url: $1.url) },
            sourceRoots: record.descriptor.sources.map(\.path),
            destination: record.descriptor.destination.path))
    }

    // MARK: Commandes

    public var state: JobState { record.withLock { $0.state } }

    public func pause() {
        control.pause()
        setState(.paused)
    }

    public func resume() {
        control.resume()
        setState(activeState.current)
    }

    public func cancel() {
        control.cancel()
    }

    /// Avant de quitter l'app : arrête les écritures et enregistre l'état, pour une reprise sans perte.
    func suspendForTermination() {
        control.pause()
        setState(.paused)
    }

    func flushJournal() {
        journal.flush()
    }

    /// Mémorise la priorité, pour qu'elle survive à un redémarrage.
    func updatePriority(_ priority: Int) {
        let snapshot: JobRecord = record.withLock {
            $0.descriptor.priority = priority
            return $0
        }
        try? store.save(snapshot)
    }

    /// Progression déjà acquise d'une tâche rechargée, pour ne pas l'afficher à zéro.
    func currentProgress() -> JobProgress {
        resetCopyProgress()
        return progress.snapshot()
    }

    // MARK: Exécution

    /// Exécute (ou reprend) la tâche jusqu'à son terme et renvoie le rapport final.
    public func run() async -> JobReport {
        record.withLock { if $0.startedAt == nil { $0.startedAt = Date() } }
        let interval = UInt64(configuration.progressInterval * 1_000_000_000)
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                self?.emitProgress()
            }
        }
        let outcome = await execute()
        ticker.cancel()
        return await runBlockingValue { [self] in finish(outcome) }
    }

    private func execute() async -> Outcome {
        // Phase 3 : dossiers puis fichiers, avec reprise sur perte de volume et disque plein.
        if let outcome = await runRecoverable(as: .running, {
            try await reconcileIfNeeded()
            try await cleanupIfNeeded()
            try await createDirectories()
            try await copyRounds()
        }) { return outcome }

        // Phase 4 : vérification par comparaison d'empreintes.
        if options.verifyAfterCopy {
            configuration.testHooks.beforeVerification?()
            let outcome = await runRecoverable(as: .verifying, { try await verifyAndRepair() })
            if case .crashed = outcome { return .crashed }
            // Après la vérification : une recopie modifierait les dates et échouerait dans un dossier en lecture seule.
            await runBlockingValue { [self] in applyDirectoryMetadata() }
            if let outcome { return outcome }
        } else {
            await runBlockingValue { [self] in applyDirectoryMetadata() }
        }

        if options.writeManifest {
            do {
                try await writeManifest()
            } catch JobControl.Interruption.cancelled {
                return .cancelled
            } catch {
                record.withLock { $0.message = L10n.tr("The checksum manifest could not be written: \(CopyFailure.wrap(error).message)") }
            }
        }
        return .finished
    }

    /// Exécute une phase en gérant les interruptions récupérables :
    /// volume débranché (attente de son retour) et destination pleine (pause).
    private func runRecoverable(as phase: JobState, _ body: () async throws -> Void) async -> Outcome? {
        while true {
            if control.isCancelled { return .cancelled }
            if let waitMessage = await runBlockingValue({ [self] in resolveRoots() }) {
                setState(.waitingForVolume, message: waitMessage)
                guard await waitForRoots() else { return .cancelled }
                needsCleanup.withLock { $0 = true }
            }
            if control.isPaused {
                setState(.paused)
                await control.waitWhilePaused()
                if control.isCancelled { return .cancelled }
            }
            setState(phase)
            do {
                try await body()
                return nil
            } catch let interruption as JobControl.Interruption {
                switch interruption {
                case .cancelled:
                    return .cancelled
                case .crashed:
                    return .crashed
                case .volumeLost:
                    control.clearRecoverableInterruption()
                    needsCleanup.withLock { $0 = true }
                case .diskFull:
                    control.clearRecoverableInterruption()
                    control.pause()
                    setState(.paused, message: L10n.tr("The destination is full. Free up space, then resume."))
                    await control.waitWhilePaused()
                }
            } catch {
                return .failed(CopyFailure.wrap(error).message)
            }
        }
    }

    // MARK: Volumes

    /// Retrouve les emplacements actuels (le volume a pu être remonté sous un autre nom).
    /// Renvoie la raison d'attendre, ou `nil` si la copie peut continuer.
    ///
    /// Une source disparue de son volume, toujours monté, ne bloque pas le lot : ses éléments
    /// échoueront un par un. Sans la destination, en revanche, rien ne peut être écrit.
    private func resolveRoots() -> String? {
        let useBookmark = !configuration.testHooks.ignoreBookmarks
        guard let destination = descriptor.destination.resolve(useBookmark: useBookmark) else {
            return descriptor.destination.isVolumeMounted()
                ? L10n.tr("The destination folder cannot be found. Put it back, or cancel the copy.")
                : L10n.tr("Waiting for the volume to be reconnected…")
        }
        let previous = roots.current.sourceRoots
        var bases: [String] = []
        var sourceRoots: [String] = []
        for (index, anchor) in descriptor.sources.enumerated() {
            let url: URL
            if let resolved = anchor.resolve(useBookmark: useBookmark) {
                url = resolved
            } else if anchor.isVolumeMounted() {
                url = URL(fileURLWithPath: previous[index])
            } else {
                return L10n.tr("Waiting for the volume to be reconnected…")
            }
            sourceRoots.append(url.path)
            bases.append(descriptor.sourceBase(index, url: url))
        }
        roots.withLock { $0 = Roots(sourceBases: bases, sourceRoots: sourceRoots, destination: destination.path) }
        return nil
    }

    /// Vérification rapide après une erreur : faut-il interrompre la passe pour retrouver les volumes ?
    private func rootsReachable() -> Bool {
        let current = roots.current
        let fm = FileManager.default
        guard fm.fileExists(atPath: current.destination) else { return false }
        for (index, root) in current.sourceRoots.enumerated() where !fm.fileExists(atPath: root) {
            let anchor = descriptor.sources[index]
            let useBookmark = !configuration.testHooks.ignoreBookmarks
            // Volume remonté sous un autre nom, ou élément déplacé : les chemins doivent être recalculés.
            if let resolved = anchor.resolve(useBookmark: useBookmark), resolved.path != root { return false }
            if !anchor.isVolumeMounted() { return false }
        }
        return true
    }

    private func waitForRoots() async -> Bool {
        let interval = UInt64(configuration.volumePollInterval * 1_000_000_000)
        while !control.isCancelled {
            if await runBlockingValue({ [self] in resolveRoots() }) == nil { return true }
            try? await Task.sleep(nanoseconds: interval)
        }
        return false
    }

    // MARK: Chemins

    private func sourcePath(_ slot: Int) -> String {
        let item = items[slot]
        let parent = roots.current.sourceBases[item.rootIndex]
        return parent == "/" ? "/" + item.sourcePath : parent + "/" + item.sourcePath
    }

    private func destinationPath(_ slot: Int) -> String {
        let root = roots.current.destination
        return root == "/" ? "/" + items[slot].destinationPath : root + "/" + items[slot].destinationPath
    }

    private func temporaryPath(_ slot: Int) -> String {
        let parent = (destinationPath(slot) as NSString).deletingLastPathComponent
        return parent + "/" + FileCopier.temporaryName(jobShortID: descriptor.shortID, itemID: items[slot].id)
    }

    // MARK: Journalisation

    private func update(_ slot: Int, _ mutate: (inout ItemRuntime) -> Void) {
        let entry: JournalEntry = runtime.withLock { states in
            mutate(&states[slot])
            let s = states[slot]
            return JournalEntry(i: slot, s: s.status, h: s.hash, a: s.attempts == 0 ? nil : s.attempts,
                                e: s.error, t: s.transient ? true : nil, c: s.cloned ? true : nil, w: s.warnings)
        }
        journal.append(entry)
    }

    private func reconcileIfNeeded() async throws {
        guard needsReconcile.withLock({ let value = $0; $0 = false; return value }) else { return }
        await runBlockingValue { [self] in reconcile() }
    }

    /// Après un plantage, les dernières lignes du journal ont pu être perdues. Un nouveau fichier
    /// dont la destination existe avec la taille et la date de la source (à la précision du système
    /// de fichiers près) a forcément été renommé par nous : le renommage n'intervient qu'une fois
    /// le fichier complet et ses dates posées. Il en va de même d'un lien qui a la même cible.
    private func reconcile() {
        let destinationRoot = URL(fileURLWithPath: roots.current.destination)
        let tolerance = (try? VolumeInfo.inspect(destinationRoot))?.family.timestampResolution ?? 2
        let states = runtime.current
        for (slot, item) in items.enumerated() where item.action == .copy && states[slot].status == .pending {
            guard let existing = try? FileStat.lstat(destinationPath(slot)) else { continue }
            let matches: Bool
            switch item.kind {
            case .file:
                matches = existing.isRegularFile && existing.size == item.size
                    && abs(existing.modificationDate.timeIntervalSince(item.modificationDate)) <= tolerance
            case .symlink:
                let target = try? readSymlink(destinationPath(slot))
                matches = existing.isSymlink && target != nil && target == (try? readSymlink(sourcePath(slot)))
            default:
                matches = false
            }
            if matches { update(slot) { $0.status = .done } }
        }
        // Une vérification en échec n'a peut-être pas eu sa recopie : elle est rejouée.
        for slot in items.indices where items[slot].isTransfer && states[slot].status == .verificationFailed {
            update(slot) { $0.status = .done; $0.error = nil }
        }
        for (slot, item) in items.enumerated() where item.action == .createDirectory && states[slot].status == .pending {
            if let existing = try? FileStat.lstat(destinationPath(slot)), existing.isDirectory {
                update(slot) { $0.status = .done }
            }
        }
    }

    /// Supprime les fichiers temporaires laissés par une session interrompue.
    private func cleanupIfNeeded() async throws {
        guard needsCleanup.withLock({ let value = $0; $0 = false; return value }) else { return }
        try await runBlocking { [self] in removeTemporaryFiles() }
    }

    private func removeTemporaryFiles() {
        let states = runtime.current
        for (slot, item) in items.enumerated() where item.isTransfer && states[slot].status != .done && states[slot].status != .verified {
            unlinkQuietly(temporaryPath(slot))
        }
    }

    // MARK: Dossiers

    private func createDirectories() async throws {
        let slots = runtime.withLock { states in
            items.indices.filter { items[$0].action == .createDirectory && states[$0].status != .done }
        }
        guard !slots.isEmpty else { return }
        try await runBlocking { [self] in
            for slot in slots {
                try control.checkpoint()
                do {
                    _ = try FileCopier.createDirectory(destinationPath(slot), root: roots.current.destination)
                    update(slot) { $0.status = .done; $0.error = nil }
                } catch {
                    let failure = CopyFailure.wrap(error)
                    if !rootsReachable() { control.interrupt(.volumeLost); throw JobControl.Interruption.volumeLost }
                    if failure.isOutOfSpace { control.interrupt(.diskFull); throw JobControl.Interruption.diskFull }
                    update(slot) { $0.status = .failed; $0.attempts += 1; $0.error = failure.message; $0.transient = false }
                }
            }
        }
    }

    /// Les dates des dossiers sont posées à la fin : y créer des fichiers les modifie.
    private func applyDirectoryMetadata() {
        let states = runtime.current
        for slot in items.indices.reversed() where items[slot].action == .createDirectory && states[slot].status == .done {
            FileCopier.applyDirectoryMetadata(from: sourcePath(slot), to: destinationPath(slot))
        }
    }

    // MARK: Copie

    /// Passes successives : la première copie tout, les suivantes réessaient les échecs transitoires
    /// avec un délai croissant. Une erreur sur un fichier ne bloque jamais le lot.
    private func copyRounds() async throws {
        var round = 0
        while true {
            let (slots, onlyRetries) = runtime.withLock { states -> ([Int], Bool) in
                var result: [Int] = []
                var retries = true
                for slot in items.indices where items[slot].isTransfer {
                    let state = states[slot]
                    if state.status == .pending {
                        result.append(slot)
                        retries = false
                    } else if state.status == .failed && state.transient && state.attempts <= options.maxRetries {
                        result.append(slot)
                    }
                }
                return (result, retries)
            }
            if slots.isEmpty { return }
            if onlyRetries && round > 0 {
                try await pauseRespectingControl(min(configuration.retryBaseDelay * pow(2, Double(round - 1)), 30))
            }
            resetCopyProgress()
            try await copyPass(slots)
            round += 1
        }
    }

    private func resetCopyProgress() {
        let states = runtime.current
        var totalBytes: Int64 = 0, doneBytes: Int64 = 0, totalFiles = 0, doneFiles = 0, failedFiles = 0
        for (slot, item) in items.enumerated() where item.isTransfer {
            totalBytes += item.size
            totalFiles += 1
            switch states[slot].status {
            case .done, .verified:
                doneBytes += item.size
                doneFiles += 1
            case .failed where !(states[slot].transient && states[slot].attempts <= options.maxRetries):
                failedFiles += 1
            default:
                break
            }
        }
        progress.reset(phase: .copying, totalBytes: totalBytes, totalFiles: totalFiles,
                       completedBytes: doneBytes, completedFiles: doneFiles, failedFiles: failedFiles)
    }

    /// Ordonnancement d'une passe selon le profil d'I/O.
    private func copyPass(_ slots: [Int]) async throws {
        let profile = descriptor.profile
        if profile.sequential {
            // Disque dur : un seul flux, dans l'ordre des inodes (proche de l'ordre physique).
            let ordered = slots.sorted { items[$0].inode < items[$1].inode }
            try await lane(ordered, concurrency: 1, batchSize: 4)
            return
        }
        // SSD / réseau : deux files simultanées. Les gros fichiers saturent le débit,
        // les petits (traités par lots, dans l'ordre des dossiers) masquent la latence par fichier.
        let large = slots.filter { items[$0].kind == .file && items[$0].size >= profile.largeFileThreshold }
        let small = slots.filter { !(items[$0].kind == .file && items[$0].size >= profile.largeFileThreshold) }
        async let largeLane: Void = lane(large, concurrency: profile.largeFileConcurrency, batchSize: 1)
        async let smallLane: Void = lane(small, concurrency: profile.smallFileConcurrency, batchSize: profile.smallFileBatchSize)
        try await largeLane
        try await smallLane
    }

    private func lane(_ slots: [Int], concurrency: Int, batchSize: Int) async throws {
        guard !slots.isEmpty else { return }
        let batches = stride(from: 0, to: slots.count, by: batchSize).map {
            Array(slots[$0..<min($0 + batchSize, slots.count)])
        }
        try await forEachConcurrent(batches, maxConcurrent: concurrency) { [self] batch in
            try await runBlocking { [self] in try processBatch(batch) }
        }
    }

    private func processBatch(_ batch: [Int]) throws {
        let lowPriority = options.lowPriorityIO
        if lowPriority { setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE) }
        defer { if lowPriority { setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_DEFAULT) } }
        for slot in batch {
            try processItem(slot)
        }
    }

    /// Copie un élément. Ne lève que des `Interruption` : toute autre erreur est consignée
    /// sur l'élément, qui est mis de côté pour une nouvelle tentative ou listé en échec.
    private func processItem(_ slot: Int) throws {
        try control.checkpoint()
        let item = items[slot]
        let temporary = temporaryPath(slot)
        let hooks = configuration.testHooks
        let isRecopy = recopySlots.withLock { $0.contains(slot) }
        progress.begin(id: slot, name: (item.destinationPath as NSString).lastPathComponent, size: item.size)

        let request = FileCopyRequest(
            source: sourcePath(slot),
            destination: destinationPath(slot),
            temporary: temporary,
            destinationRoot: roots.current.destination,
            kind: item.kind,
            replaceExisting: item.action == .replace || isRecopy,
            unlockDestination: isRecopy,
            allowClone: descriptor.cloneableRoots[item.rootIndex],
            hashAlgorithm: options.needsSourceHash ? options.hashAlgorithm : nil,
            bufferSize: descriptor.profile.bufferSize,
            durability: options.durability,
            control: control,
            rateLimiter: rateLimiter,
            onBytes: { [self] bytes in
                let total = progress.add(id: slot, bytes: bytes)
                hooks.onBytes?(total)
                if let limit = hooks.crashAfterBytes, total >= limit { control.interrupt(.crashed) }
            })

        do {
            let result = try FileCopier.copy(request)
            progress.finish(id: slot, success: true, countedBytes: item.size)
            if !result.cloned && item.kind == .file {
                measuredCopy.withLock { $0.bytes += item.size; $0.files += 1 }
            }
            update(slot) {
                $0.status = .done
                $0.hash = result.hash
                $0.cloned = result.cloned
                $0.warnings = result.warnings.isEmpty ? nil : result.warnings
                $0.error = nil
                $0.transient = false
            }
        } catch let interruption as JobControl.Interruption {
            // Un vrai plantage ne nettoie rien : on le simule fidèlement.
            if interruption != .crashed { unlinkQuietly(temporary) }
            progress.finish(id: slot, success: false)
            throw interruption
        } catch {
            unlinkQuietly(temporary)
            progress.finish(id: slot, success: false)
            let failure = CopyFailure.wrap(error)
            if !rootsReachable() {
                control.interrupt(.volumeLost)
                throw JobControl.Interruption.volumeLost
            }
            if failure.isOutOfSpace {
                control.interrupt(.diskFull)
                throw JobControl.Interruption.diskFull
            }
            var willRetry = false
            update(slot) {
                $0.status = .failed
                $0.attempts += 1
                $0.error = failure.message
                $0.transient = failure.isTransient
                willRetry = failure.isTransient && $0.attempts <= options.maxRetries
            }
            if !willRetry { progress.markFailed() }
        }
    }

    private func pauseRespectingControl(_ seconds: TimeInterval) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let interruption = control.currentInterruption { throw interruption }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: Vérification

    /// Vérifie toutes les copies ; un fichier dont l'empreinte diffère est recopié une fois puis revérifié.
    ///
    /// Tout l'état utile est dans les statuts : si un volume disparaît pendant la recopie, cette méthode
    /// est rappelée et reprend les recopies restées en attente avant de vérifier ce qui ne l'est pas encore.
    private func verifyAndRepair() async throws {
        while true {
            let (toCopy, toVerify) = runtime.withLock { states -> (Bool, [Int]) in
                let toCopy = items.indices.contains { items[$0].isTransfer && states[$0].status == .pending }
                let toVerify = items.indices.filter {
                    items[$0].isTransfer && items[$0].kind == .file && states[$0].status == .done && !states[$0].cloned
                }
                return (toCopy, toVerify)
            }
            if toCopy {
                setState(.running)
                try await copyRounds()
                setState(.verifying)
                continue
            }
            try await verifyPass(toVerify)

            let alreadyRecopied = recopySlots.current
            let mismatched = mismatchSlots.withLock { slots -> [Int] in
                defer { slots.removeAll() }
                return slots.subtracting(alreadyRecopied).sorted()
            }
            guard !mismatched.isEmpty else { return }

            recopySlots.withLock { $0.formUnion(mismatched) }
            for slot in mismatched {
                update(slot) { $0.status = .pending; $0.error = nil }
            }
        }
    }

    private func verifyPass(_ slots: [Int]) async throws {
        guard !slots.isEmpty else { return }
        let totalBytes = slots.reduce(Int64(0)) { $0 + items[$1].size }
        progress.reset(phase: .verifying, totalBytes: totalBytes, totalFiles: slots.count,
                       completedBytes: 0, completedFiles: 0, failedFiles: 0)
        let batches = stride(from: 0, to: slots.count, by: 8).map { Array(slots[$0..<min($0 + 8, slots.count)]) }
        // Disque dur : un seul flux, comme pour la copie.
        let concurrency = descriptor.profile.sequential ? 1 : max(2, descriptor.profile.largeFileConcurrency)
        try await forEachConcurrent(batches, maxConcurrent: concurrency) { [self] batch in
            try await runBlocking { [self] in
                for slot in batch { try verifyItem(slot) }
            }
        }
    }

    private func verifyItem(_ slot: Int) throws {
        try control.checkpoint()
        let item = items[slot]
        let algorithm = options.hashAlgorithm
        progress.begin(id: slot, name: (item.destinationPath as NSString).lastPathComponent, size: item.size)
        do {
            let destinationHash = try FileHasher.fullHash(
                path: destinationPath(slot), algorithm: algorithm, bufferSize: descriptor.profile.bufferSize,
                forceNoCache: true, checkpoint: control.checkpoint,
                onBytes: { [self] in progress.add(id: slot, bytes: $0) })
            var sourceHash = runtime.withLock { $0[slot].hash }
            if sourceHash == nil {
                // Élément récupéré après un plantage : l'empreinte source n'a pas été journalisée.
                sourceHash = try FileHasher.fullHash(path: sourcePath(slot), algorithm: algorithm,
                                                     checkpoint: control.checkpoint)
            }
            let matches = destinationHash == sourceHash
            update(slot) {
                $0.hash = sourceHash
                $0.status = matches ? .verified : .verificationFailed
                $0.error = matches ? nil : CopyFailure.verificationMismatch(path: "").message
            }
            progress.finish(id: slot, success: true, countedBytes: item.size)
            if !matches {
                mismatchSlots.withLock { _ = $0.insert(slot) }
                progress.markFailed()
            }
        } catch let interruption as JobControl.Interruption {
            progress.finish(id: slot, success: false)
            throw interruption
        } catch {
            progress.finish(id: slot, success: false)
            if !rootsReachable() {
                control.interrupt(.volumeLost)
                throw JobControl.Interruption.volumeLost
            }
            update(slot) { $0.status = .verificationFailed; $0.error = CopyFailure.wrap(error).message }
            progress.markFailed()
        }
    }

    // MARK: Manifeste

    private func writeManifest() async throws {
        let algorithm = options.hashAlgorithm
        let entries: [(path: String, hash: String)] = try await runBlocking { [self] in
            var result: [(path: String, hash: String)] = []
            let states = runtime.current
            for (slot, item) in items.enumerated() where item.isTransfer && item.kind == .file
                && (states[slot].status == .done || states[slot].status == .verified) {
                let hash = try states[slot].hash
                    ?? FileHasher.fullHash(path: destinationPath(slot), algorithm: algorithm, checkpoint: control.checkpoint)
                result.append((item.destinationPath, hash))
            }
            return result
        }
        guard !entries.isEmpty else { return }
        let url = try ManifestWriter.write(entries: entries, algorithm: algorithm,
                                           destinationRoot: URL(fileURLWithPath: roots.current.destination),
                                           jobName: descriptor.name)
        manifestPath.withLock { $0 = url.path }
    }

    private let manifestPath = Locked<String?>(nil)

    // MARK: Fin

    private func finish(_ outcome: Outcome) -> JobReport {
        clock.stop()
        copyClock.stop()
        sleepAssertion.release()

        let finalState: JobState
        var message: String? = record.withLock { $0.message }
        switch outcome {
        case .crashed:
            // Simulation de plantage : rien n'est nettoyé ni enregistré.
            journal.abandon()
            return buildReport(state: .interrupted)
        case .cancelled:
            removeTemporaryFiles()
            removeEmptyCreatedDirectories()
            finalState = .cancelled
        case .failed(let error):
            removeTemporaryFiles()
            finalState = .failed
            message = error
        case .finished:
            finalState = buildReport(state: .completed).summary.problemCount > 0 ? .completedWithErrors : .completed
        }
        journal.close()
        record.withLock {
            $0.state = finalState
            $0.finishedAt = Date()
            $0.activeDuration = clock.elapsed
            $0.message = message
        }
        try? store.save(record.current)
        let report = buildReport(state: finalState)
        try? store.saveReport(report)
        events(.progress(id: id, progress: progress.snapshot()))
        events(.state(id: id, state: finalState, message: message))
        return report
    }

    /// Après une annulation, retire les dossiers que nous avons créés et qui sont restés vides.
    private func removeEmptyCreatedDirectories() {
        let states = runtime.current
        for slot in items.indices.reversed() where items[slot].action == .createDirectory && states[slot].status == .done {
            _ = rmdir(destinationPath(slot)) // échoue sans conséquence si le dossier n'est pas vide
        }
    }

    func buildReport(state: JobState) -> JobReport {
        let states = runtime.current
        let current = record.current
        var summary = JobReportSummary(
            id: id, name: descriptor.name, isDryRun: false, finalState: state,
            startedAt: current.startedAt ?? descriptor.createdAt, finishedAt: current.finishedAt ?? Date(),
            sources: descriptor.sources.map(\.path), destination: descriptor.destination.path)
        summary.activeDuration = clock.elapsed
        summary.hashAlgorithm = options.needsSourceHash ? options.hashAlgorithm : nil
        summary.manifestPath = manifestPath.current
        summary.excludedItems = descriptor.summary.excludedItems
        let measured = measuredCopy.current
        summary.measuredCopyBytes = measured.bytes
        summary.measuredCopyFiles = measured.files
        summary.measuredCopyDuration = copyClock.elapsed
        var blocked = 0, notProcessed = 0

        var reportItems: [ReportItem] = []
        reportItems.reserveCapacity(items.count)
        for (slot, item) in items.enumerated() {
            let s = states[slot]
            let outcome: ItemOutcome
            switch item.action {
            case .skip:
                outcome = .skipped
                if item.skipReason == .blocked { blocked += 1 } else { summary.skippedFiles += 1 }
            case .createDirectory:
                switch s.status {
                case .done, .verified: outcome = .created; summary.createdDirectories += 1
                case .failed, .verificationFailed: outcome = .failed; summary.failedFiles += 1
                case .pending: outcome = .notProcessed; notProcessed += 1
                }
            case .copy, .replace:
                switch s.status {
                case .verified:
                    outcome = .verified
                    summary.verifiedFiles += 1
                case .done:
                    outcome = s.cloned ? .cloned : (item.action == .replace ? .replaced : .copied)
                case .failed:
                    outcome = .failed
                    summary.failedFiles += 1
                case .verificationFailed:
                    outcome = .verificationFailed
                    summary.verificationFailures += 1
                case .pending:
                    outcome = .notProcessed
                    notProcessed += 1
                }
                if s.status == .done || s.status == .verified {
                    summary.copiedFiles += 1
                    summary.copiedBytes += item.size
                    if s.cloned { summary.clonedFiles += 1 }
                }
            }
            reportItems.append(ReportItem(
                id: item.id, sourcePath: item.sourcePath, destinationPath: item.destinationPath, size: item.size,
                action: item.action, outcome: outcome, skipReason: item.skipReason, hash: s.hash,
                error: s.error ?? (item.action == .skip ? item.detail : nil), attempts: s.attempts, warnings: s.warnings))
        }

        // Ce que le parcours n'a pas pu inclure dans le plan (dossiers illisibles, sockets…).
        let knownBlocked = Set(items.lazy.filter { $0.skipReason == .blocked }.map(\.sourcePath))
        for (index, issue) in scanIssues.enumerated() where issue.severity == .blocking {
            guard let path = issue.path, !knownBlocked.contains(path) else { continue }
            let isProblem = issue.kind != .unsupportedFileType
            if isProblem { blocked += 1 } else { summary.skippedFiles += 1 }
            reportItems.append(ReportItem(
                id: -1 - index, sourcePath: path, destinationPath: "", size: 0, action: .skip, outcome: .skipped,
                skipReason: isProblem ? .blocked : nil, hash: nil,
                error: issue.detail.map { "\(issue.title) (\($0))" } ?? issue.title, attempts: 0, warnings: nil))
        }
        summary.blockedFiles = blocked
        summary.notProcessedFiles = notProcessed
        return JobReport(summary: summary, items: reportItems)
    }

    // MARK: État et événements

    private func setState(_ requested: JobState, message: String? = nil) {
        if [.running, .verifying, .waitingForVolume].contains(requested) {
            activeState.withLock { $0 = requested }
        }
        // Une pause demandée entre deux phases reste une pause : la phase reprendra avec `resume()`.
        let state = (requested == .running || requested == .verifying) && control.isPaused ? JobState.paused : requested
        if state == .running || state == .verifying {
            clock.start()
            if options.preventSleep { sleepAssertion.acquire() }
        } else {
            clock.stop()
            sleepAssertion.release()
        }
        if state == .running { copyClock.start() } else { copyClock.stop() }
        let snapshot: JobRecord = record.withLock {
            $0.state = state
            $0.message = message
            $0.activeDuration = clock.elapsed
            return $0
        }
        try? store.save(snapshot)
        events(.state(id: id, state: state, message: message))
    }

    private func emitProgress() {
        events(.progress(id: id, progress: progress.snapshot()))
    }
}
