import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - App Group discovery

/// Finds the App Group that really works in this process.
///
/// Free signing (Sideloadly, AltStore) may rewrite the bundle id, the group id, or drop the App Groups entitlement
/// altogether. UserDefaults(suiteName:) hides that: it returns a normal-looking object even when the group isn't
/// granted, and each process then gets its own private copy. The container URL, on the other hand, is nil when the
/// group isn't available, so that is what is checked. Candidates: the configured id, every group listed in the
/// embedded provisioning profile, ALTAppGroups from Info.plist (AltStore / SideStore), and "group.<actual bundle id>".
enum SharedContainer {
    struct Resolution {
        let groupID: String?
        let containerURL: URL?
        let candidates: [String]
        let embeddedGroups: [String]
        var isShared: Bool { containerURL != nil }
    }

    static let resolved: Resolution = resolve()

    static func resolve() -> Resolution {
        let embedded = embeddedGroups()
        var candidates = [AppConfig.appGroupID]
        for g in embedded where !candidates.contains(g) { candidates.append(g) }
        // AltStore / SideStore rewrite the group id per team and list the real ones here.
        for g in (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? [] where !candidates.contains(g) { candidates.append(g) }
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let appBundle = bundle.hasSuffix(".keyboard") ? String(bundle.dropLast(".keyboard".count)) : bundle
        let derived = "group." + appBundle
        if !appBundle.isEmpty, !candidates.contains(derived) { candidates.append(derived) }
        for id in candidates {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return Resolution(groupID: id, containerURL: url, candidates: candidates, embeddedGroups: embedded)
            }
        }
        return Resolution(groupID: nil, containerURL: nil, candidates: candidates, embeddedGroups: embedded)
    }

    /// Groups listed in the signed provisioning profile that ships inside the bundle (present in sideloaded builds).
    static func embeddedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return [] }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups
    }
}

// MARK: - Small JSON files in the shared container (more reliable across processes than UserDefaults)

enum SharedFiles {
    static func read(_ name: String) -> [String: Any]? {
        guard let dir = SharedContainer.resolved.containerURL,
              let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    @discardableResult
    static func write(_ name: String, _ object: [String: Any]) -> Bool {
        guard let dir = SharedContainer.resolved.containerURL,
              let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil
    }
}

// MARK: - Handoff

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

/// Session state and the last dictation, written by the app to app.json in the App Group container. When there is no
/// shared container (App Group not granted), state travels over Darwin notifications instead (SessionProbe) and
/// results over the clipboard (PasteboardHandoff).
struct HandoffStore {
    /// The app refreshes the state every 2 s; older than this means the app is gone or suspended.
    static let staleAfter: TimeInterval = 7
    private let file = "app.json"

    var isShared: Bool { SharedContainer.resolved.isShared }

    @discardableResult
    func save(_ text: String, id: String = UUID().uuidString) -> String {
        var d = SharedFiles.read(file) ?? [:]
        d["text"] = text
        d["date"] = Date().timeIntervalSince1970
        d["id"] = id
        SharedFiles.write(file, d)
        return id
    }

    func latest() -> HandoffEntry? {
        guard let d = SharedFiles.read(file), let text = d["text"] as? String, !text.isEmpty, let id = d["id"] as? String,
              let t = d["date"] as? Double else { return nil }
        return HandoffEntry(id: id, text: text, date: Date(timeIntervalSince1970: t))
    }

    func setState(_ state: SessionState) {
        var d = SharedFiles.read(file) ?? [:]
        d["state"] = state.rawValue
        d["stateTime"] = state == .none ? 0 : Date().timeIntervalSince1970
        SharedFiles.write(file, d)
    }

    /// Seconds since the app last wrote its state, nil if never / not shared.
    var heartbeatAge: TimeInterval? {
        guard let t = SharedFiles.read(file)?["stateTime"] as? Double, t > 0 else { return nil }
        return Date().timeIntervalSince1970 - t
    }

    var state: SessionState {
        guard let d = SharedFiles.read(file), let t = d["stateTime"] as? Double, t > 0,
              Date().timeIntervalSince1970 - t < Self.staleAfter,
              let raw = d["state"] as? String, let s = SessionState(rawValue: raw) else { return .none }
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

// MARK: - Darwin ping / pong (works without an App Group)

/// Keyboard side: asks "is a session alive?" over Darwin notifications. The app answers with pong.<state>.
final class SessionProbe {
    private var observers: [DarwinObserver] = []
    private(set) var lastState: SessionState?
    private(set) var lastPongAt: Date?
    private var waiting: [UUID: (SessionState?, TimeInterval?) -> Void] = [:]
    private var pingSentAt = Date()
    private(set) var lastRoundTrip: TimeInterval?

    init() {
        let pairs: [(String, SessionState)] = [
            (DarwinName.pongReady, .ready), (DarwinName.pongRecording, .recording), (DarwinName.pongProcessing, .processing),
        ]
        observers = pairs.map { name, state in
            DarwinObserver(name: name) { [weak self] in self?.gotPong(state) }
        }
    }

    /// Last answered state if it is recent enough to trust.
    var knownState: SessionState {
        guard let state = lastState, let at = lastPongAt, Date().timeIntervalSince(at) < 6 else { return .none }
        return state
    }

    func ping() {
        pingSentAt = Date()
        DarwinNotifier.post(DarwinName.ping)
    }

    func query(timeout: TimeInterval = 0.8, completion: @escaping (SessionState?, TimeInterval?) -> Void) {
        let id = UUID()
        waiting[id] = completion
        ping()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let done = self?.waiting.removeValue(forKey: id) else { return }
            done(nil, nil)
        }
    }

    private func gotPong(_ state: SessionState) {
        lastState = state
        lastPongAt = Date()
        lastRoundTrip = Date().timeIntervalSince(pingSentAt)
        let pending = waiting
        waiting = [:]
        for (_, done) in pending { done(state, lastRoundTrip) }
    }
}
