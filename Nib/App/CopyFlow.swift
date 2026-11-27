import AppKit
import Observation
import NibCore

/// Le parcours de la fenêtre : choisir → analyser → (décider) → copier et vérifier → bilan.
/// Une copie peut viser plusieurs destinations : chacune a sa propre analyse et sa propre tâche,
/// et la fenêtre les présente comme une seule opération.
///
/// L'interface ne contient aucune logique de copie : elle pilote `NibCore` à travers `Engine`.
@MainActor
@Observable
final class CopyFlow {
    enum Stage: Equatable {
        /// Choix de la source et des destinations.
        case choosing
        case analyzing
        /// Rien à décider : un clic sur Copier suffit.
        case ready
        /// Des fichiers existent déjà avec un contenu différent.
        case decision
        /// Impossible de copier (espace insuffisant, volume en lecture seule, analyse impossible…).
        case blocked
        /// Tout est déjà dans la destination.
        case nothingToCopy
        case copying
        case finished
        case cancelled
    }

    /// Une destination de la copie, avec son analyse puis sa copie.
    struct Target: Identifiable {
        let destination: Destination
        var analysis: AnalysisResult?
        var digest: AnalysisDigest?
        var error: String?
        var jobID: UUID?
        var report: JobReport?

        var id: URL { destination.url }
        var isBlocked: Bool { error != nil || digest?.globalIssue != nil }
    }

    private(set) var stage: Stage = .choosing
    private(set) var sources: [URL] = []
    private(set) var targets: [Target] = []
    private(set) var analysisProgress: AnalysisProgress?
    private(set) var isRebuilding = false
    var policy: ConflictPolicy = .skip {
        didSet { if policy != oldValue { rebuildDigests() } }
    }
    var showsConflictList = false
    private(set) var isStarting = false
    var confirmingCancel = false
    private(set) var ejected = false
    var alertMessage: String?
    /// Préréglage appliqué : ses destinations et ses options (manifeste, éjection).
    private(set) var preset: Preset?

    @ObservationIgnored let engine: Engine
    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var suspendRebuild = false
    @ObservationIgnored private var rebuildGeneration = 0
    /// Rapports arrivés avant que l'identifiant de la tâche soit connu (copie très courte).
    @ObservationIgnored private var earlyReports: [UUID: JobReport] = [:]

    init(engine: Engine, preferences: Preferences) {
        self.engine = engine
        self.preferences = preferences
        engine.onFinish { [weak self] report in self?.finished(report) }
    }

    /// Reprend l'affichage d'une copie retrouvée au lancement.
    func start() {
        if let active = engine.activeEntries.first {
            attach(active)
            return
        }
        #if DEBUG
        // Pour tester sans glisser-déposer :
        // open Nib.app --args -NibSource <chemin> -NibDestination <dossier>
        let defaults = UserDefaults.standard
        if let source = defaults.string(forKey: "NibSource"),
           let target = defaults.string(forKey: "NibDestination") {
            addSources([URL(fileURLWithPath: source)])
            choose(Destination.folder(URL(fileURLWithPath: target)))
        }
        #endif
    }

    // MARK: Accès simples

    var destinations: [Destination] { targets.map(\.destination) }
    /// Première destination (la seule, le plus souvent).
    var destination: Destination? { targets.first?.destination }
    var isMultiple: Bool { targets.count > 1 }
    /// Analyse de la première destination.
    var digest: AnalysisDigest? { targets.first?.digest }
    /// Bilan de la première destination.
    var report: JobReport? { targets.first?.report }
    var reports: [JobReport] { targets.compactMap(\.report) }

    func isSelected(_ destination: Destination) -> Bool {
        targets.contains { $0.destination.url.standardizedFileURL == destination.url.standardizedFileURL }
    }

    /// Les copies lancées depuis la fenêtre, telles que publiées par le moteur.
    var entries: [QueueEntry] {
        targets.compactMap { target in target.jobID.flatMap { id in engine.entries.first { $0.id == id } } }
    }

    /// La copie en cours (ou la première), pour l'affichage d'une seule destination.
    var entry: QueueEntry? {
        entries.first { !$0.state.isFinal } ?? entries.first
    }

    var writesManifest: Bool { preset?.writeManifest ?? preferences.writeManifest }
    var hashAlgorithm: HashAlgorithm { preset?.hashAlgorithm ?? preferences.hashAlgorithm }
    var ejectsWhenDone: Bool { preset?.ejectWhenDone ?? false }

    /// Relire chaque fichier copié sur la destination et le comparer à l'original.
    /// Réglable sur l'écran de préparation ; le choix est retenu pour les copies suivantes.
    var verifies: Bool {
        get { preferences.verifyAfterCopy }
        set {
            guard newValue != preferences.verifyAfterCopy, canEditRoute else { return }
            preferences.verifyAfterCopy = newValue
            // L'analyse reste valable : seuls le plan et la durée estimée changent.
            for index in targets.indices {
                targets[index].analysis = targets[index].analysis?.settingVerification(newValue)
            }
            rebuildDigests()
        }
    }

    private var copyOptions: CopyOptions {
        .nibBeta(manifest: writesManifest, algorithm: hashAlgorithm, verify: verifies)
    }

    // MARK: Choix

    func addSources(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !fileURLs.isEmpty, canEditRoute else { return }
        var known = Set(sources)
        for url in fileURLs where known.insert(url).inserted { sources.append(url) }
        analyzeIfReady()
    }

    func removeSources() {
        cancelAnalysis()
        sources = []
        stage = .choosing
    }

    /// Choisit cette destination seule.
    func choose(_ destination: Destination) {
        guard canEditRoute else { return }
        if targets.count == 1, isSelected(destination) { return }
        targets = [Target(destination: destination)]
        analyzeIfReady()
    }

    /// Ajoute une destination : la copie ira aussi là.
    func add(_ destination: Destination) {
        guard canEditRoute, !isSelected(destination) else { return }
        targets.append(Target(destination: destination))
        analyzeIfReady()
    }

    /// Retire une destination. Les analyses des autres restent valables.
    func remove(_ destination: Destination) {
        guard canEditRoute else { return }
        targets.removeAll { $0.destination.url.standardizedFileURL == destination.url.standardizedFileURL }
        if targets.isEmpty || sources.isEmpty {
            cancelAnalysis()
            stage = .choosing
        } else if stage != .choosing && stage != .analyzing {
            stage = aggregateStage()
        } else {
            analyzeIfReady()
        }
    }

    /// Applique un préréglage : ses destinations branchées et ses options.
    func apply(_ preset: Preset) {
        guard canEditRoute else { return }
        let available = preset.destinations.filter { FileManager.default.fileExists(atPath: $0) }
        let missing = preset.destinations.filter { !FileManager.default.fileExists(atPath: $0) }
        self.preset = preset
        targets = available.map { Target(destination: Destination.folder(URL(fileURLWithPath: $0))) }
        if !missing.isEmpty {
            let names = missing.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and))
            alertMessage = String(localized: "Pas branché pour l’instant : \(names). La copie se fera vers les autres destinations du préréglage.")
        }
        analyzeIfReady()
    }

    /// Remplace une destination par un dossier choisi à l'intérieur (un disque, puis un dossier de ce disque).
    /// Si elle n'était pas choisie, le dossier devient la destination.
    func replace(_ destination: Destination, with folder: Destination) {
        guard canEditRoute else { return }
        let key = destination.url.standardizedFileURL
        guard let index = targets.firstIndex(where: { $0.destination.url.standardizedFileURL == key }) else {
            if NSEvent.modifierFlags.contains(.command) && !targets.isEmpty { add(folder) } else { choose(folder) }
            return
        }
        if isSelected(folder) {
            targets.remove(at: index)
        } else {
            targets[index] = Target(destination: folder)
        }
        analyzeIfReady()
    }

    /// Revient au choix : la source reste, les destinations sont à choisir de nouveau.
    func modify() {
        cancelAnalysis()
        targets = []
        stage = .choosing
    }

    /// Repart de zéro. Pendant une copie, la fenêtre s'en détache : elle continue (barre des menus,
    /// liste « Autres copies »), et on peut en préparer une autre qui attendra son tour si besoin.
    func newCopy() {
        guard canStartNewCopy else { return }
        cancelAnalysis()
        sources = []
        targets = []
        preset = nil
        ejected = false
        confirmingCancel = false
        earlyReports = [:]
        stage = .choosing
    }

    /// Prépare une nouvelle copie des mêmes sources (« Copier aussi vers… » dans l'historique).
    func copyAgain(sources: [URL]) {
        guard canStartNewCopy else { return }
        newCopy()
        addSources(sources)
    }

    var canStartNewCopy: Bool { !isStarting }

    /// Copies du moteur qui ne sont pas celle affichée par la fenêtre (lancées avant, ou depuis le Finder).
    var otherEntries: [QueueEntry] {
        let mine = Set(targets.compactMap(\.jobID))
        return engine.activeEntries.filter { !mine.contains($0.id) }
    }

    /// Affiche dans la fenêtre la progression d'une autre copie. Jamais par-dessus un choix en préparation.
    func show(_ entry: QueueEntry) {
        guard !isPreparing, !isStarting else { return }
        cancelAnalysis()
        preset = nil
        ejected = false
        confirmingCancel = false
        earlyReports = [:]
        attach(entry)
    }

    /// Un choix est en préparation dans la fenêtre : le remplacer ferait perdre quelque chose.
    var isPreparing: Bool {
        switch stage {
        case .analyzing, .ready, .decision: true
        case .choosing: !sources.isEmpty || !targets.isEmpty
        default: false
        }
    }

    private var canEditRoute: Bool {
        [.choosing, .analyzing, .ready, .decision, .blocked, .nothingToCopy].contains(stage)
    }

    /// Affiche dans la fenêtre l'analyse d'un collage depuis le Finder qui demande une décision.
    /// Une copie lancée depuis la fenêtre continue, et reste visible dans la barre des menus.
    func present(sources: [URL], destination: Destination, analysis: AnalysisResult, digest: AnalysisDigest) {
        cancelAnalysis()
        self.sources = sources
        targets = [Target(destination: destination, analysis: analysis, digest: digest)]
        preset = nil
        showsConflictList = false
        withoutRebuild { policy = .skip }
        ejected = false
        confirmingCancel = false
        stage = aggregateStage()
    }

    // MARK: Analyse

    private func analyzeIfReady() {
        guard !sources.isEmpty, !targets.isEmpty else {
            cancelAnalysis()
            stage = .choosing
            return
        }
        analyze()
    }

    /// Analyse (sans rien écrire) chaque destination, en parallèle.
    func analyze() {
        guard !sources.isEmpty, !targets.isEmpty else { return }
        cancelAnalysis()
        let generation = self.generation
        for index in targets.indices {
            targets[index].analysis = nil
            targets[index].digest = nil
            targets[index].error = nil
            targets[index].jobID = nil
            targets[index].report = nil
        }
        analysisProgress = nil
        showsConflictList = false
        withoutRebuild { policy = .skip }
        stage = .analyzing

        let options = copyOptions
        let requests = targets.map { AnalysisRequest(sources: sources, destination: $0.destination.url, options: options) }
        let analyzer = Analyzer(throughputStore: engine.throughput)
        let onProgress: @Sendable (AnalysisProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                if self?.generation == generation { self?.analysisProgress = progress }
            }
        }

        analysisTask = Task {
            let outcomes = await withTaskGroup(of: (Int, Result<AnalysisResult, any Error>, AnalysisDigest?).self) { group in
                for (index, request) in requests.enumerated() {
                    group.addTask {
                        do {
                            let result = try await analyzer.analyze(request, progress: onProgress)
                            return (index, .success(result), AnalysisDigest(analysis: result, policy: .skip))
                        } catch {
                            return (index, .failure(error), nil)
                        }
                    }
                }
                var all: [(Int, Result<AnalysisResult, any Error>, AnalysisDigest?)] = []
                for await outcome in group { all.append(outcome) }
                return all
            }
            guard generation == self.generation, !Task.isCancelled else { return }
            // La vérification a pu être activée ou désactivée pendant l'analyse.
            let verifies = self.verifies
            var needsRebuild = false
            for (index, result, digest) in outcomes where index < targets.count {
                switch result {
                case .success(let analysis):
                    let matches = analysis.request.options.verifyAfterCopy == verifies
                    needsRebuild = needsRebuild || !matches
                    targets[index].analysis = matches ? analysis : analysis.settingVerification(verifies)
                    targets[index].digest = digest
                case .failure(let error):
                    if error is CancellationError { return }
                    targets[index].error = error.localizedDescription
                }
            }
            stage = aggregateStage()
            if needsRebuild { rebuildDigests() }
        }
    }

    /// Étape après l'analyse d'une seule destination (sert aussi aux collages depuis le Finder).
    static func stage(after digest: AnalysisDigest) -> Stage {
        if digest.globalIssue != nil { return .blocked }
        if digest.conflictCount > 0 { return .decision }
        if digest.plan.canStart { return .ready }
        // Rien à copier : tout est déjà là (les fichiers illisibles éventuels sont signalés à part).
        // Bloqué seulement si rien n'est déjà là et que tout le reste est en échec.
        return digest.plan.summary.identicalFiles > 0 || digest.problems.isEmpty ? .nothingToCopy : .blocked
    }

    /// Étape pour l'ensemble des destinations : la plus exigeante l'emporte.
    private func aggregateStage() -> Stage {
        if targets.contains(where: \.isBlocked) { return .blocked }
        let digests = targets.compactMap(\.digest)
        if digests.contains(where: { $0.conflictCount > 0 }) { return .decision }
        if digests.contains(where: { $0.plan.canStart }) { return .ready }
        let identical = digests.contains { $0.plan.summary.identicalFiles > 0 }
        let problems = digests.contains { !$0.problems.isEmpty }
        return identical || !problems ? .nothingToCopy : .blocked
    }

    private func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
        generation += 1
        isRebuilding = false
    }

    private func withoutRebuild(_ change: () -> Void) {
        suspendRebuild = true
        change()
        suspendRebuild = false
    }

    /// Recalcule les plans quand la décision sur les conflits change.
    private func rebuildDigests() {
        guard !suspendRebuild else { return }
        let policy = self.policy
        rebuildGeneration += 1
        let generation = rebuildGeneration
        let work = targets.enumerated().compactMap { index, target in target.analysis.map { (index, $0) } }
        guard !work.isEmpty else { return }
        isRebuilding = true
        Task {
            let digests = await Task.detached(priority: .userInitiated) {
                work.map { ($0.0, AnalysisDigest(analysis: $0.1, policy: policy)) }
            }.value
            guard generation == rebuildGeneration else { return }
            for (index, digest) in digests where index < targets.count && targets[index].analysis != nil {
                targets[index].digest = digest
            }
            isRebuilding = false
        }
    }

    // MARK: Résumés de l'analyse

    var conflictCount: Int { targets.reduce(0) { $0 + ($1.digest?.conflictCount ?? 0) } }

    /// Problèmes de toutes les destinations, regroupés par cause (sans compter deux fois un même fichier).
    var problems: [AnalysisDigest.ProblemGroup] {
        var merged: [String: AnalysisDigest.ProblemGroup] = [:]
        var order: [String] = []
        for group in targets.compactMap(\.digest).flatMap(\.problems) {
            if var existing = merged[group.id] {
                existing.count = max(existing.count, group.count)
                existing.examples = Array(Set(existing.examples + group.examples)).sorted().prefix(3).map { $0 }
                merged[group.id] = existing
            } else {
                merged[group.id] = group
                order.append(group.id)
            }
        }
        return order.compactMap { merged[$0] }
    }

    var problemCount: Int { problems.reduce(0) { $0 + $1.count } }

    // MARK: Copie

    var canCopy: Bool {
        guard !isRebuilding, !isStarting, stage == .ready || stage == .decision else { return false }
        return targets.contains { $0.digest?.plan.canStart == true }
    }

    func copy() {
        guard canCopy else { return }
        isStarting = true
        preferences.noteUsed(destinations)
        let work = targets.enumerated().compactMap { index, target -> (Int, AnalysisResult, CopyPlan, String)? in
            guard let analysis = target.analysis, let plan = target.digest?.plan, plan.canStart else { return nil }
            return (index, analysis, plan, "\(sourceName) → \(target.destination.name)")
        }
        Task {
            for (index, analysis, plan, name) in work {
                do {
                    let id = try await engine.enqueue(analysis: analysis, plan: plan, name: name)
                    guard index < targets.count else { continue }
                    targets[index].jobID = id
                    stage = .copying
                    ejected = false
                    confirmingCancel = false
                    if let early = earlyReports.removeValue(forKey: id) { targets[index].report = early }
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
            isStarting = false
            // Des copies très courtes ont pu finir pendant l'ajout des suivantes.
            checkFinished()
        }
    }

    /// Toutes les copies de la fenêtre sont en pause.
    var isPaused: Bool {
        let active = entries.filter { !$0.state.isFinal }
        return !active.isEmpty && active.allSatisfy { $0.state == .paused || $0.state == .interrupted }
    }

    func togglePause() {
        let active = entries.filter { !$0.state.isFinal }
        let resume = isPaused
        for entry in active {
            let paused = entry.state == .paused || entry.state == .interrupted
            if paused == resume { engine.togglePause(entry) }
        }
    }

    func cancelCopy() {
        confirmingCancel = false
        for entry in entries where !entry.state.isFinal { engine.cancel(entry.id) }
    }

    /// Relance la même copie : les fichiers déjà copiés seront reconnus comme présents et ignorés.
    func copyAgain() {
        analyze()
    }

    private func finished(_ report: JobReport) {
        guard targets.contains(where: { $0.jobID == report.summary.id }) else {
            if isStarting { earlyReports[report.summary.id] = report }
            return
        }
        record(report)
    }

    private func record(_ report: JobReport) {
        guard let index = targets.firstIndex(where: { $0.jobID == report.summary.id }) else { return }
        targets[index].report = report
        checkFinished()
    }

    /// Toutes les copies lancées ont leur bilan : la fenêtre passe au bilan d'ensemble.
    private func checkFinished() {
        guard !isStarting else { return }
        let launched = targets.filter { $0.jobID != nil }
        guard !launched.isEmpty, launched.allSatisfy({ $0.report != nil }) else { return }
        confirmingCancel = false
        let states = launched.compactMap(\.report?.summary.finalState)
        stage = states.allSatisfy { $0 == .cancelled } ? .cancelled : .finished
        if ejectsWhenDone, states.allSatisfy({ $0 == .completed }) { eject() }
    }

    private func attach(_ entry: QueueEntry) {
        sources = entry.sources.map { URL(fileURLWithPath: $0) }
        targets = [Target(destination: Destination.folder(URL(fileURLWithPath: entry.destination)), jobID: entry.id)]
        stage = .copying
    }

    // MARK: Fin de copie

    func showInFinder() {
        for target in targets {
            Reveal.copiedItems(sources: sources, destination: target.destination.url)
        }
    }

    /// Volumes éjectables parmi les destinations.
    private var ejectableVolumes: [URL] {
        var seen = Set<URL>()
        return targets.compactMap { target in
            guard target.destination.isEjectable, let volume = target.destination.volumeURL,
                  seen.insert(volume.standardizedFileURL).inserted else { return nil }
            return volume
        }
    }

    var canEject: Bool { !ejected && !ejectableVolumes.isEmpty }

    var ejectLabel: String {
        let volumes = ejectableVolumes
        if volumes.count > 1 { return ejected ? String(localized: "Disques éjectés") : String(localized: "Éjecter les disques") }
        let name = destination?.volumeName ?? ""
        return ejected ? String(localized: "\(name) éjecté") : String(localized: "Éjecter \(name)")
    }

    func eject() {
        let volumes = ejectableVolumes
        guard !volumes.isEmpty else { return }
        Task {
            var failures: [String] = []
            for volume in volumes {
                if let failure = await Reveal.eject(volume) { failures.append(failure) }
            }
            if let failure = failures.first {
                alertMessage = String(localized: "Le disque n’a pas pu être éjecté : \(failure)")
            } else {
                ejected = true
            }
        }
    }

    // MARK: Textes du trajet

    var sourceName: String { Self.name(of: sources) }

    var sourceSymbol: String {
        guard sources.count == 1 else { return "square.stack" }
        let values = try? sources[0].resourceValues(forKeys: [.isDirectoryKey, .isVolumeKey])
        if values?.isVolume == true { return "sdcard" }
        return values?.isDirectory == true ? "folder" : "doc"
    }

    var sourceDetail: String {
        if let digest {
            return "\(Format.files(digest.sourceFiles)) · \(Format.bytes(digest.sourceBytes))"
        }
        if let entry {
            return "\(Format.files(entry.summary.transferFiles)) · \(Format.bytes(entry.summary.transferBytes))"
        }
        guard sources.count == 1 else { return String(localized: "Fichiers et dossiers") }
        switch sourceSymbol {
        case "sdcard": return String(localized: "Disque entier")
        case "folder": return String(localized: "Dossier")
        default: return String(localized: "Fichier")
        }
    }

    /// « LaCie Rugged » ou « 2 destinations ».
    var destinationsName: String {
        targets.count > 1 ? String(localized: "\(targets.count) destinations") : (destination?.name ?? "")
    }

    /// Détail des destinations pour la carte du trajet.
    var destinationsDetail: String {
        targets.count > 1
            ? destinations.map(\.name).formatted(.list(type: .and))
            : (destination?.routeDetail ?? "")
    }

    /// « Carte A001 », « 3 éléments ».
    static func name(of sources: [URL]) -> String {
        switch sources.count {
        case 0: String(localized: "Rien de choisi")
        case 1: sources[0].lastPathComponent
        default: String(localized: "\(sources.count) éléments")
        }
    }
}

/// Actions sur le résultat d'une copie : l'afficher dans le Finder, éjecter le disque.
@MainActor
enum Reveal {
    static func copiedItems(sources: [URL], destination: URL) {
        let copied = sources
            .map { destination.appendingPathComponent($0.lastPathComponent) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        NSWorkspace.shared.activateFileViewerSelecting(copied.isEmpty ? [destination] : copied)
    }

    static func file(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Renvoie le message d'erreur, ou `nil` si le disque est éjecté.
    static func eject(_ volume: URL) async -> String? {
        await Task.detached(priority: .userInitiated) {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
    }
}
