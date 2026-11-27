import Foundation

/// Boîte protégée par un verrou. Utilisée pour l'état partagé entre les threads d'I/O
/// (qui sont des threads GCD bloquants, hors du pool coopératif de Swift Concurrency).
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    @discardableResult
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    var current: Value { withLock { $0 } }
}

/// Exécute un travail bloquant (appels POSIX, lecture/écriture) sur une file GCD,
/// pour ne jamais bloquer les threads coopératifs de Swift Concurrency.
func runBlocking<T: Sendable>(
    qos: DispatchQoS.QoSClass = .utility,
    _ body: @escaping @Sendable () throws -> T
) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: qos).async {
            continuation.resume(with: Result { try body() })
        }
    }
}

/// Variante de `runBlocking` pour un travail qui ne peut pas échouer.
func runBlockingValue<T: Sendable>(
    qos: DispatchQoS.QoSClass = .utility,
    _ body: @escaping @Sendable () -> T
) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: qos).async {
            continuation.resume(returning: body())
        }
    }
}

/// Applique `body` à chaque élément avec au plus `maxConcurrent` tâches simultanées.
/// La première erreur annule le groupe et est propagée.
func forEachConcurrent<T: Sendable>(
    _ items: [T],
    maxConcurrent: Int,
    _ body: @escaping @Sendable (T) async throws -> Void
) async throws {
    guard !items.isEmpty else { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
        var iterator = items.makeIterator()
        for _ in 0..<max(1, maxConcurrent) {
            guard let item = iterator.next() else { break }
            group.addTask { try await body(item) }
        }
        while try await group.next() != nil {
            if let item = iterator.next() {
                group.addTask { try await body(item) }
            }
        }
    }
}

/// Variante qui renvoie les résultats dans l'ordre des entrées.
func concurrentMap<T: Sendable, R: Sendable>(
    _ items: [T],
    maxConcurrent: Int,
    _ transform: @escaping @Sendable (T) async throws -> R
) async throws -> [R] {
    guard !items.isEmpty else { return [] }
    return try await withThrowingTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        for _ in 0..<max(1, maxConcurrent) where next < items.count {
            let index = next, item = items[index]
            group.addTask { (index, try await transform(item)) }
            next += 1
        }
        while let (index, value) = try await group.next() {
            results[index] = value
            if next < items.count {
                let i = next, item = items[i]
                group.addTask { (i, try await transform(item)) }
                next += 1
            }
        }
        return results.map { $0! }
    }
}

/// Drapeau d'annulation lisible depuis un thread GCD (où `Task.isCancelled` n'existe pas).
final class CancellationFlag: @unchecked Sendable {
    private let flag = Locked(false)
    var isCancelled: Bool { flag.current }
    func cancel() { flag.withLock { $0 = true } }
}

/// Exécute `body` en reliant l'annulation de la tâche Swift courante à un `CancellationFlag`.
func withCancellationFlag<T: Sendable>(
    _ body: (CancellationFlag) async throws -> T
) async throws -> T {
    let flag = CancellationFlag()
    return try await withTaskCancellationHandler {
        try await body(flag)
    } onCancel: {
        flag.cancel()
    }
}
