import Foundation

/// Contrôle d'une tâche en cours : pause, reprise, annulation, interruptions.
///
/// Les threads d'I/O appellent `checkpoint()` entre deux blocs : en pause ils s'y bloquent,
/// en cas d'annulation ou d'interruption ils reçoivent une erreur et s'arrêtent proprement.
public final class JobControl: @unchecked Sendable {
    /// Raison d'un arrêt de la passe en cours.
    public enum Interruption: Error, Sendable, Equatable {
        case cancelled
        /// Un volume source ou destination a disparu.
        case volumeLost
        /// Destination pleine.
        case diskFull
        /// Plantage simulé (tests uniquement).
        case crashed
    }

    private let condition = NSCondition()
    private var paused = false
    private var interruption: Interruption?

    public init() {}

    public var isPaused: Bool {
        condition.lock(); defer { condition.unlock() }
        return paused
    }

    public var isCancelled: Bool { currentInterruption == .cancelled }

    var currentInterruption: Interruption? {
        condition.lock(); defer { condition.unlock() }
        return interruption
    }

    public func pause() {
        condition.lock()
        paused = true
        condition.unlock()
    }

    public func resume() {
        condition.lock()
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    public func cancel() {
        condition.lock()
        interruption = .cancelled
        paused = false
        condition.broadcast()
        condition.unlock()
    }

    /// Signale une interruption. L'annulation est prioritaire et n'est jamais remplacée.
    func interrupt(_ reason: Interruption) {
        condition.lock()
        if interruption == nil || reason == .cancelled { interruption = reason }
        condition.broadcast()
        condition.unlock()
    }

    /// Efface une interruption récupérable (volume revenu, espace libéré).
    func clearRecoverableInterruption() {
        condition.lock()
        if interruption == .volumeLost || interruption == .diskFull { interruption = nil }
        condition.unlock()
    }

    /// Point de contrôle appelé entre deux blocs d'I/O.
    func checkpoint() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused && interruption == nil {
            condition.wait()
        }
        if let interruption { throw interruption }
    }

    /// Attente asynchrone tant que la tâche est en pause (sans bloquer de thread coopératif).
    func waitWhilePaused() async {
        while isPaused && currentInterruption == nil {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}
