import AppKit
import Observation
import NibCore

/// Le moteur, partagé par la fenêtre, la barre des menus et les collages depuis le Finder :
/// une seule file d'attente, une seule source de vérité sur les copies en cours.
@MainActor
@Observable
final class Engine {
    /// Copies en cours ou en attente, telles que publiées par le moteur.
    private(set) var entries: [QueueEntry] = []
    /// Copies terminées récemment, la plus récente d'abord (pour la barre des menus).
    private(set) var recent: [JobReport] = []
    /// Historique complet, du plus récent au plus ancien.
    private(set) var history: [JobReportSummary] = []

    @ObservationIgnored let queue: JobQueue
    @ObservationIgnored let throughput: ThroughputStore
    @ObservationIgnored let historyStore: HistoryStore
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored private var finishHandlers: [(JobReport) -> Void] = []
    @ObservationIgnored private var started = false

    init() {
        NibCore.configureProcess()
                let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nib", isDirectory: true)
        let locations = NibCore.Locations.standard(base: base)
        throughput = ThroughputStore(fileURL: locations.throughput)
        historyStore = HistoryStore(baseURL: locations.history)
        queue = JobQueue(store: JobStore(baseURL: locations.jobs),
                         history: historyStore,
                         throughput: throughput)
    }

    /// Branche le moteur et reprend les copies interrompues (plantage, Mac éteint pendant une copie).
    func start() async {
        guard !started else { return }
        started = true
        await queue.setObservers(
            onChange: { [weak self] entries in
                Task { @MainActor in self?.entries = entries }
            },
            onFinish: { [weak self] report, _ in
                Task { @MainActor in self?.finished(report) }
            })
        await queue.restore(autoResume: true)
        entries = await queue.snapshot()
        reloadHistory()
        notifier.requestAuthorization()
    }

    // MARK: Historique

    func reloadHistory() {
        let store = historyStore
        Task {
            history = await Task.detached(priority: .utility) { store.summaries() }.value
        }
    }

    /// Lit un rapport complet hors du fil principal : il peut peser lourd.
    func report(for id: UUID) async -> JobReport? {
        let store = historyStore
        return await Task.detached(priority: .userInitiated) { store.report(id: id) }.value
    }

    func deleteFromHistory(_ id: UUID) {
        historyStore.delete(id: id)
        recent.removeAll { $0.summary.id == id }
        reloadHistory()
    }

    /// Appelé à la fin de chaque copie, quelle que soit son origine (fenêtre ou Finder).
    func onFinish(_ handler: @escaping (JobReport) -> Void) {
        finishHandlers.append(handler)
    }

    private func finished(_ report: JobReport) {
        recent.removeAll { $0.summary.id == report.summary.id }
        recent.insert(report, at: 0)
        if recent.count > 5 { recent.removeLast(recent.count - 5) }
        let id = report.summary.id
        Task { await queue.dismiss(id) }
        reloadHistory()
        finishHandlers.forEach { $0(report) }
        if !NSApp.isActive { notifier.notifyFinished(report.summary) }
    }

    // MARK: Commandes

    func enqueue(analysis: AnalysisResult, plan: CopyPlan, name: String) async throws -> UUID {
        let id = try await queue.enqueue(analysis: analysis, plan: plan, name: name)
        entries = await queue.snapshot()
        return id
    }

    func togglePause(_ entry: QueueEntry) {
        let id = entry.id
        if entry.state == .paused || entry.state == .interrupted {
            Task { await queue.resume(id) }
        } else {
            Task { await queue.pause(id) }
        }
    }

    func cancel(_ id: UUID) {
        Task { await queue.cancel(id) }
    }

    func forget(_ id: UUID) {
        recent.removeAll { $0.summary.id == id }
    }

    func prepareForTermination() async {
        await queue.prepareForTermination()
    }

    // MARK: État

    var activeEntries: [QueueEntry] { entries.filter { !$0.state.isFinal } }

    /// Une copie tourne (une copie interrompue attend la prochaine reprise : quitter ne lui fait rien perdre).
    var hasActiveCopy: Bool {
        entries.contains { !$0.state.isFinal && $0.state != .interrupted }
    }

    /// Avancement de toutes les copies en cours (de 0 à 1), pondéré par leur taille.
    var overallProgress: Double? {
        let active = entries.filter { !$0.state.isFinal && $0.state != .interrupted }
        guard !active.isEmpty else { return nil }
        let weights = active.map { Double(max($0.summary.transferBytes, 1)) }
        let done = zip(active, weights).map { ProgressInfo(entry: $0).overall * $1 }.reduce(0, +)
        return done / weights.reduce(0, +)
    }
}

extension CopyOptions {
    /// Les règles de Nib, pour la fenêtre comme pour les collages.
    static func nibBeta(manifest: Bool, algorithm: HashAlgorithm, verify: Bool) -> CopyOptions {
        var options = CopyOptions()
        options.copyFolderContents = false   // comme le Finder : « Sauvegarde/Photos/… »
        options.verifyAfterCopy = verify     // relecture de chaque fichier : activée par défaut, désactivable
        options.detectRenamedFiles = false   // hors périmètre de la beta
        options.applySuggestedNames = true   // noms interdits sur la destination : adaptés et signalés
        options.conflictPolicy = .skip
        options.writeManifest = manifest     // empreintes de chaque fichier, déposées avec la copie
        options.hashAlgorithm = algorithm
        return options
    }
}
