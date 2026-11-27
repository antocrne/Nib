import Foundation
import IOKit.pwr_mgt

/// Empêche la mise en veille système pendant une copie (IOPMAssertion).
/// L'écran peut s'éteindre ; seul le sommeil du Mac est bloqué.
final class SleepAssertion: @unchecked Sendable {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var held = false
    private let reason: String

    init(reason: String) { self.reason = reason }

    func acquire() {
        lock.lock(); defer { lock.unlock() }
        guard !held else { return }
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID)
        held = result == kIOReturnSuccess
    }

    func release() {
        lock.lock(); defer { lock.unlock() }
        guard held else { return }
        IOPMAssertionRelease(assertionID)
        held = false
    }

    deinit { release() }
}
