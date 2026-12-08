import Foundation

struct HandoffEntry: Equatable {
    let id: String
    let text: String
    let date: Date

    var age: TimeInterval { Date().timeIntervalSince(date) }
}

/// Last dictation + recording state, shared between app and keyboard via App Group UserDefaults.
/// If the App Group is not provisioned (common with free sideloading) the suite silently becomes
/// per-process, latest() returns nil in the keyboard, and the clipboard fallback is used instead.
struct HandoffStore {
    private let defaults: UserDefaults?

    private enum Key {
        static let text = "fd.lastText"
        static let date = "fd.lastDate"
        static let id = "fd.lastID"
        static let heartbeat = "fd.recordingHeartbeat"
    }

    init(suiteName: String = AppConfig.appGroupID) {
        defaults = UserDefaults(suiteName: suiteName)
    }

    func save(_ text: String) {
        guard let defaults else { return }
        defaults.set(text, forKey: Key.text)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.date)
        defaults.set(UUID().uuidString, forKey: Key.id)
    }

    func latest() -> HandoffEntry? {
        guard let defaults,
              let text = defaults.string(forKey: Key.text), !text.isEmpty,
              let id = defaults.string(forKey: Key.id) else { return nil }
        let date = Date(timeIntervalSince1970: defaults.double(forKey: Key.date))
        return HandoffEntry(id: id, text: text, date: date)
    }

    /// The app refreshes this every couple of seconds while listening.
    func setRecording(_ on: Bool) {
        defaults?.set(on ? Date().timeIntervalSince1970 : 0, forKey: Key.heartbeat)
    }

    var isRecording: Bool {
        guard let t = defaults?.double(forKey: Key.heartbeat), t > 0 else { return false }
        return Date().timeIntervalSince1970 - t < 6
    }
}
