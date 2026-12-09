import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct HandoffEntry: Equatable {
    let id: String
    let text: String
    let date: Date

    var age: TimeInterval { Date().timeIntervalSince(date) }
}

/// What the app is doing, as the keyboard sees it.
enum SessionState: String {
    /// No dictation session: the keyboard has to open the app.
    case none
    /// Session active in the background: the keyboard can start recording without leaving the current app.
    case ready
    case recording
    case processing
}

/// Last dictation + session state, shared between app and keyboard via App Group UserDefaults.
/// If the App Group is not provisioned (possible with free sideloading) the suite silently becomes
/// per-process; the keyboard then sees no session (it opens the app each time) and inserts from the
/// clipboard, which the app fills with a result marker (PasteboardHandoff).
struct HandoffStore {
    private let defaults: UserDefaults?

    private enum Key {
        static let text = "fd.lastText"
        static let date = "fd.lastDate"
        static let id = "fd.lastID"
        static let state = "fd.sessionState"
        static let stateTime = "fd.sessionStateTime"
    }

    /// The app refreshes the state every 2 s; older than this means the app is gone or suspended.
    static let staleAfter: TimeInterval = 6

    init(suiteName: String = AppConfig.appGroupID) {
        defaults = UserDefaults(suiteName: suiteName)
    }

    @discardableResult
    func save(_ text: String, id: String = UUID().uuidString) -> String {
        guard let defaults else { return id }
        defaults.set(text, forKey: Key.text)
        defaults.set(Date().timeIntervalSince1970, forKey: Key.date)
        defaults.set(id, forKey: Key.id)
        return id
    }

    func latest() -> HandoffEntry? {
        guard let defaults,
              let text = defaults.string(forKey: Key.text), !text.isEmpty,
              let id = defaults.string(forKey: Key.id) else { return nil }
        let date = Date(timeIntervalSince1970: defaults.double(forKey: Key.date))
        return HandoffEntry(id: id, text: text, date: date)
    }

    func setState(_ state: SessionState) {
        defaults?.set(state.rawValue, forKey: Key.state)
        defaults?.set(state == .none ? 0 : Date().timeIntervalSince1970, forKey: Key.stateTime)
    }

    var state: SessionState {
        guard let defaults else { return .none }
        let t = defaults.double(forKey: Key.stateTime)
        guard t > 0, Date().timeIntervalSince1970 - t < Self.staleAfter,
              let raw = defaults.string(forKey: Key.state), let s = SessionState(rawValue: raw) else { return .none }
        return s
    }

    var isRecording: Bool { state == .recording }
}

#if canImport(UIKit)
/// Clipboard fallback for when the App Group isn't shared: the app puts the text on the clipboard together with a
/// private marker (result id + time), so the keyboard only auto-inserts a fresh result it hasn't inserted yet.
enum PasteboardHandoff {
    static let markerType = "com.stephenkemp.flowdictate.result-marker"

    static func write(text: String, id: String) {
        let marker = id + "|" + String(Date().timeIntervalSince1970)
        UIPasteboard.general.setItems([[
            "public.utf8-plain-text": text,
            markerType: Data(marker.utf8),
        ]])
    }

    /// The marked result on the clipboard, if any.
    static func read() -> HandoffEntry? {
        let pb = UIPasteboard.general
        guard pb.contains(pasteboardTypes: [markerType]),
              let data = pb.data(forPasteboardType: markerType),
              let marker = String(data: data, encoding: .utf8),
              let text = pb.string, !text.isEmpty else { return nil }
        let parts = marker.split(separator: "|")
        guard parts.count == 2, let t = Double(parts[1]) else { return nil }
        return HandoffEntry(id: String(parts[0]), text: text, date: Date(timeIntervalSince1970: t))
    }
}
#endif
