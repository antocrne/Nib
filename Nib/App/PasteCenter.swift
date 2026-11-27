import AppKit
import Observation
import NibCore

/// Collage demandé depuis le Finder (« Coller avec Nib »).
@MainActor
@Observable
final class FinderPaste: Identifiable {
    enum State: Equatable {
        case analyzing
        /// Des conflits (ou un problème bloquant) demandent une décision dans la fenêtre.
        case needsDecision(String)
        /// Tout est déjà dans la destination.
        case nothingToCopy(String)
        case failed(String)
    }

    let id = UUID()
    let sources: [URL]
    let destination: Destination
    var state: State = .analyzing
    var progress: AnalysisProgress?
    var analysis: AnalysisResult?
    var digest: AnalysisDigest?
    @ObservationIgnored var task: Task<Void, Never>?

    init(sources: [URL], destination: Destination) {
        self.sources = sources
        self.destination = destination
    }

    var name: String { "\(CopyFlow.name(of: sources)) → \(destination.name)" }
}

/// Collages depuis le Finder : l'analyse tourne sans ouvrir de fenêtre. Si rien ne demande de
/// décision, la copie démarre seule et s'affiche dans la barre des menus ; sinon la fenêtre s'ouvre
/// sur la décision. Nib ne remplace jamais un fichier sans qu'on le lui demande.
@MainActor
@Observable
final class PasteCenter {
    private(set) var pastes: [FinderPaste] = []

    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private let flow: CopyFlow
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored var showWindow: () -> Void = {}

    init(engine: Engine, flow: CopyFlow, preferences: Preferences) {
        self.engine = engine
        self.flow = flow
        self.preferences = preferences
    }

    /// Un collage attend une décision : un point s'affiche sur l'icône de la barre des menus.
    var needsAttention: Bool {
        pastes.contains { if case .needsDecision = $0.state { true } else { false } }
    }

    func paste(sources: [URL], into target: URL) {
        // Un fichier sélectionné comme cible : on colle dans son dossier, comme le Finder.
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
        let folder = exists && !isDirectory.boolValue ? target.deletingLastPathComponent() : target
        let paste = FinderPaste(sources: sources, destination: Destination.folder(folder))
        pastes.append(paste)

        let options = CopyOptions.nibBeta(manifest: preferences.writeManifest, algorithm: preferences.hashAlgorithm,
                                          verify: preferences.verifyAfterCopy)
        let request = AnalysisRequest(sources: sources, destination: folder, options: options)
        let analyzer = Analyzer(throughputStore: engine.throughput)
        paste.task = Task {
            do {
                let result = try await analyzer.analyze(request) { progress in
                    Task { @MainActor in paste.progress = progress }
                }
                try Task.checkCancellation()
                let digest = await Task.detached(priority: .userInitiated) {
                    AnalysisDigest(analysis: result, policy: .skip)
                }.value
                try Task.checkCancellation()
                paste.analysis = result
                paste.digest = digest
                await analyzed(paste, result: result, digest: digest)
            } catch is CancellationError {
                // Collage retiré.
            } catch {
                paste.state = .failed(error.localizedDescription)
            }
        }
    }

    private func analyzed(_ paste: FinderPaste, result: AnalysisResult, digest: AnalysisDigest) async {
        switch CopyFlow.stage(after: digest) {
        case .ready:
            do {
                _ = try await engine.enqueue(analysis: result, plan: digest.plan, name: paste.name)
                preferences.noteUsed([paste.destination])
                pastes.removeAll { $0.id == paste.id }
            } catch {
                paste.state = .failed(error.localizedDescription)
            }
        case .nothingToCopy:
            paste.state = .nothingToCopy(String(localized: "Tout est déjà sur \(paste.destination.name)."))
            if !NSApp.isActive {
                engine.notifier.notify(title: paste.name, body: String(localized: "Tout est déjà là : rien à copier."))
            }
        default:
            let reason = digest.globalIssue?.title
                ?? (digest.conflictCount == 1
                    ? String(localized: "1 fichier existe déjà avec un contenu différent")
                    : String(localized: "\(Format.count(digest.conflictCount)) fichiers existent déjà avec un contenu différent"))
            paste.state = .needsDecision(reason)
            if !flow.isPreparing && flow.stage != .copying {
                review(paste)
            } else if !NSApp.isActive {
                engine.notifier.notify(title: paste.name, body: String(localized: "Une décision est nécessaire : \(reason)."), sound: true)
            }
        }
    }

    /// Ouvre la décision dans la fenêtre. Un choix en préparation n'est remplacé qu'après confirmation.
    func review(_ paste: FinderPaste) {
        guard let analysis = paste.analysis, let digest = paste.digest else { return }
        if flow.isPreparing {
            let alert = NSAlert()
            alert.messageText = String(localized: "Remplacer la copie en préparation ?")
            alert.informativeText = String(localized: "La fenêtre affichera la décision pour « \(paste.name) ».")
            alert.addButton(withTitle: String(localized: "Remplacer"))
            alert.addButton(withTitle: String(localized: "Annuler"))
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        flow.present(sources: paste.sources, destination: paste.destination, analysis: analysis, digest: digest)
        pastes.removeAll { $0.id == paste.id }
        showWindow()
    }

    func dismiss(_ paste: FinderPaste) {
        paste.task?.cancel()
        pastes.removeAll { $0.id == paste.id }
    }
}
