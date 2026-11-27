import Foundation

/// Entrée de la file d'attente, telle que vue par l'interface.
public struct QueueEntry: Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var sources: [String]
    public var destination: String
    public var destinationVolumeName: String
    public var createdAt: Date
    public var priority: Int
    public var state: JobState
    public var message: String?
    public var progress: JobProgress
    public var summary: PlanSummary
    public var options: CopyOptions
    public var report: JobReportSummary?
}

/// File d'attente des tâches.
///
/// - Les tâches qui partagent un volume s'exécutent l'une après l'autre (elles se ralentiraient
///   mutuellement) ; celles qui touchent des volumes différents tournent en parallèle.
///   Une tâche en pause ou en attente d'un volume laisse passer les suivantes.
/// - Ordre : priorité décroissante, puis ancienneté.
/// - Les tâches inachevées sont retrouvées au lancement (plantage, redémarrage).
public actor JobQueue {
    private let store: JobStore
    private let history: HistoryStore
    private let throughput: ThroughputStore?
    private let configuration: EngineConfiguration

    private var entries: [UUID: QueueEntry] = [:]
    private var engines: [UUID: CopyEngine] = [:]
    private var descriptors: [UUID: JobDescriptor] = [:]
    private var running: Set<UUID> = []

    private var onChange: (@Sendable ([QueueEntry]) -> Void)?
    private var onFinish: (@Sendable (JobReport, JobDescriptor) -> Void)?
    private let eventStream: AsyncStream<JobEvent>
    private let eventContinuation: AsyncStream<JobEvent>.Continuation
    private var pump: Task<Void, Never>?

    public init(store: JobStore, history: HistoryStore, throughput: ThroughputStore? = nil,
                configuration: EngineConfiguration = EngineConfiguration()) {
        self.store = store
        self.history = history
        self.throughput = throughput
        self.configuration = configuration
        (eventStream, eventContinuation) = AsyncStream.makeStream(of: JobEvent.self, bufferingPolicy: .bufferingNewest(512))
    }

    /// Branche les observateurs (l'interface) et démarre le traitement des événements du moteur.
    public func setObservers(
        onChange: @escaping @Sendable ([QueueEntry]) -> Void,
        onFinish: @escaping @Sendable (JobReport, JobDescriptor) -> Void
    ) {
        self.onChange = onChange
        self.onFinish = onFinish
        if pump == nil {
            let stream = eventStream
            pump = Task { [weak self] in
                for await event in stream {
                    await self?.handle(event)
                }
            }
        }
        publish()
    }

    // MARK: Ajout / restauration

    /// Ajoute une tâche issue d'une analyse validée par l'utilisateur.
    @discardableResult
    public func enqueue(analysis: AnalysisResult, plan: CopyPlan, name: String? = nil, priority: Int = 0) async throws -> UUID {
        let descriptor = JobDescriptor.make(analysis: analysis, plan: plan, name: name, priority: priority)
        let continuation = eventContinuation
        let (store, configuration) = (self.store, self.configuration)
        // Un gros plan prend plusieurs secondes à écrire : la file reste disponible pendant ce temps.
        let engine = try await runBlocking {
            try CopyEngine.create(descriptor: descriptor, plan: plan, store: store,
                                  configuration: configuration) { continuation.yield($0) }
        }
        await removeStaleTemporaries(analysis)
        register(engine, state: .queued)
        schedule()
        return descriptor.id
    }

    /// Supprime les fichiers temporaires orphelins vus par l'analyse (copie annulée alors que le volume
    /// était absent, par exemple). Ceux d'une tâche encore connue servent à sa reprise et sont conservés.
    private func removeStaleTemporaries(_ analysis: AnalysisResult) async {
        guard !analysis.staleTemporaries.isEmpty else { return }
        let known = Set(store.jobIDs().map(JobDescriptor.shortID(for:)))
        let root = analysis.request.destination.path
        let stale = analysis.staleTemporaries.filter { path in
            let name = (path as NSString).lastPathComponent
            return ExclusionRules.temporaryJobID(name).map { !known.contains($0) } ?? false
        }
        await runBlockingValue {
            for path in stale { unlinkQuietly(root == "/" ? "/" + path : root + "/" + path) }
        }
    }

    /// Recharge les tâches inachevées trouvées sur disque.
    /// - Parameter autoResume: relancer immédiatement, ou attendre que l'utilisateur clique « Reprendre ».
    public func restore(autoResume: Bool) async {
        let (store, history, configuration, continuation) = (self.store, self.history, self.configuration, eventContinuation)
        for id in store.jobIDs() where entries[id] == nil {
            guard let record = try? store.loadRecord(id) else { continue }
            if record.state.isFinal {
                // Terminée mais pas encore archivée (plantage juste après la fin).
                await runBlockingValue {
                    if let report = store.loadReport(id) { try? history.save(report) }
                    store.remove(id)
                }
                continue
            }
            let loaded = await runBlockingValue { () -> (CopyEngine, JobProgress)? in
                guard let engine = try? CopyEngine.load(id: id, store: store, configuration: configuration,
                                                        events: { continuation.yield($0) }) else { return nil }
                return (engine, engine.currentProgress())
            }
            guard let loaded else { continue }
            register(loaded.0, state: autoResume ? .queued : .interrupted, progress: loaded.1)
        }
        schedule()
    }

    private func register(_ engine: CopyEngine, state: JobState, progress restored: JobProgress? = nil) {
        let descriptor = engine.descriptor
        engines[descriptor.id] = engine
        descriptors[descriptor.id] = descriptor
        var progress = restored ?? JobProgress()
        if restored == nil {
            progress.totalBytes = descriptor.summary.transferBytes
            progress.totalFiles = descriptor.summary.transferFiles
        }
        entries[descriptor.id] = QueueEntry(
            id: descriptor.id, name: descriptor.name, sources: descriptor.sources.map(\.path),
            destination: descriptor.destination.path, destinationVolumeName: descriptor.destinationVolumeName,
            createdAt: descriptor.createdAt, priority: descriptor.priority, state: state,
            message: state == .interrupted ? L10n.tr("Interrupted. Click Resume to continue where it stopped.") : nil,
            progress: progress, summary: descriptor.summary, options: descriptor.options, report: nil)
        publish()
    }

    // MARK: Commandes

    public func pause(_ id: UUID) {
        guard var entry = entries[id] else { return }
        if running.contains(id) {
            engines[id]?.pause()
            entries[id]?.state = .paused
            publish()
            schedule()
        } else if entry.state == .queued {
            entry.state = .paused
            entries[id] = entry
            publish()
        }
    }

    public func resume(_ id: UUID) {
        guard var entry = entries[id] else { return }
        if running.contains(id) {
            engines[id]?.resume()
        } else if entry.state == .paused || entry.state == .interrupted {
            // Reprise explicite : démarrage immédiat, même si un autre job utilise le disque.
            entry.state = .queued
            entry.message = nil
            entries[id] = entry
            start(id)
        }
    }

    public func cancel(_ id: UUID) {
        guard let entry = entries[id] else { return }
        if running.contains(id) {
            engines[id]?.cancel()
        } else if !entry.state.isFinal {
            // Jamais démarrée (ou interrompue) : on la démarre en mode annulé pour nettoyer proprement.
            engines[id]?.cancel()
            start(id)
        }
    }

    public func setPriority(_ id: UUID, priority: Int) {
        guard var entry = entries[id] else { return }
        entry.priority = priority
        entries[id] = entry
        descriptors[id]?.priority = priority
        engines[id]?.updatePriority(priority)
        publish()
        schedule()
    }

    /// Retire une tâche terminée de la liste (elle reste dans l'historique).
    public func dismiss(_ id: UUID) {
        guard let entry = entries[id], entry.state.isFinal else { return }
        entries[id] = nil
        descriptors[id] = nil
        publish()
    }

    public func snapshot() -> [QueueEntry] { ordered() }

    /// Avant de quitter l'app : met les copies en pause et enregistre leur état, pour une reprise sans perte.
    public func prepareForTermination() async {
        let active = running.compactMap { engines[$0] }
        for engine in active { engine.suspendForTermination() }
        // Laisse les fichiers en cours d'achèvement atteindre leur point de contrôle.
        try? await Task.sleep(nanoseconds: 200_000_000)
        for engine in active { engine.flushJournal() }
    }

    // MARK: Ordonnancement

    private func ordered() -> [QueueEntry] {
        entries.values.sorted {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            return $0.createdAt < $1.createdAt
        }
    }

    private func schedule() {
        let busyDevices = Set(running.filter { entries[$0]?.state.occupiesDevices == true }
            .compactMap { descriptors[$0] }.flatMap(\.deviceIDs))
        var claimed = busyDevices
        for entry in ordered() where entry.state == .queued && !running.contains(entry.id) {
            guard let descriptor = descriptors[entry.id] else { continue }
            let devices = Set(descriptor.deviceIDs)
            if devices.isDisjoint(with: claimed) {
                claimed.formUnion(devices)
                start(entry.id)
            } else {
                // Les tâches suivantes ne doublent pas une tâche prioritaire bloquée sur les mêmes disques.
                claimed.formUnion(devices)
            }
        }
    }

    private func start(_ id: UUID) {
        guard let engine = engines[id], !running.contains(id) else { return }
        running.insert(id)
        entries[id]?.state = .running
        publish()
        Task.detached { [weak self] in
            let report = await engine.run()
            await self?.didFinish(id, report: report)
        }
    }

    private func didFinish(_ id: UUID, report: JobReport) async {
        running.remove(id)
        guard let descriptor = descriptors[id] else { return }
        let state = report.summary.finalState
        entries[id]?.state = state
        entries[id]?.report = report.summary
        publish()
        schedule()
        guard state.isFinal else { return }

        engines[id] = nil
        // L'écriture d'un gros rapport prend plusieurs secondes : la file reste disponible pendant ce temps.
        let (history, store, throughput) = (self.history, self.store, self.throughput)
        await runBlockingValue {
            try? history.save(report)
            store.remove(id)
            // Une copie bridée ne dit rien de la vitesse du volume.
            if descriptor.options.speedLimit == nil, !descriptor.options.lowPriorityIO,
               let bytes = report.summary.measuredCopyBytes, bytes > 0 {
                throughput?.record(volumeID: descriptor.destinationVolumeID, media: descriptor.destinationMedia,
                                   bytes: bytes, files: report.summary.measuredCopyFiles ?? 0,
                                   duration: report.summary.measuredCopyDuration ?? 0)
            }
        }
        onFinish?(report, descriptor)
    }

    private func handle(_ event: JobEvent) {
        switch event {
        case .state(let id, let state, let message):
            guard entries[id] != nil, !(entries[id]?.state.isFinal ?? false) || state.isFinal else { return }
            entries[id]?.state = state
            entries[id]?.message = message
            // Une tâche en pause (disque plein) ou sans volume libère la place pour les suivantes.
            if !state.occupiesDevices && !state.isFinal { schedule() }
        case .progress(let id, let progress):
            entries[id]?.progress = progress
        }
        publish()
    }

    private func publish() {
        onChange?(ordered())
    }
}
