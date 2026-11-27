import Foundation

/// Limiteur de débit partagé par tous les threads d'une tâche (seau à jetons).
/// Chaque thread « consomme » les octets écrits et dort si le budget est dépassé.
final class RateLimiter: @unchecked Sendable {
    private let bytesPerSecond: Double
    private let burst: Double
    private let lock = NSLock()
    private var available: Double
    private var lastRefill: UInt64

    init(bytesPerSecond: Int64) {
        self.bytesPerSecond = Double(max(bytesPerSecond, 64 * 1024))
        burst = self.bytesPerSecond / 4
        available = burst
        lastRefill = DispatchTime.now().uptimeNanoseconds
    }

    func consume(_ bytes: Int) {
        lock.lock()
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = Double(now - lastRefill) / 1_000_000_000
        lastRefill = now
        available = min(burst, available + elapsed * bytesPerSecond)
        available -= Double(bytes)
        let deficit = -available
        lock.unlock()
        if deficit > 0 {
            usleep(useconds_t(min(deficit / bytesPerSecond, 5) * 1_000_000))
        }
    }
}
