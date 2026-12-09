import Foundation

/// Set when the user taps "Use basic cleanup now" while the on-device model is still working: the generation loop stops
/// at its next token and the remaining chunks keep the rules text, so the result is delivered right away.
enum CleanupCancel {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requested = false

    static var isRequested: Bool {
        lock.lock(); defer { lock.unlock() }
        return requested
    }

    static func request() {
        lock.lock(); requested = true; lock.unlock()
    }

    static func reset() {
        lock.lock(); requested = false; lock.unlock()
    }
}
