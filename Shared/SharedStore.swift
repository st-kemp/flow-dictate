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
    /// One file per record, so writers never read-modify-write the same file (two processes, or a timer and a result).
    static let resultPrefix = "result-"
    static let eventPrefix = "kbevent-"

    /// File name for a record: prefix + id (letters/digits/dashes only, 60 chars) + ".json".
    static func recordFileName(_ prefix: String, id: String) -> String {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return prefix + String(safe.prefix(60)) + ".json"
    }

    @discardableResult
    static func writeRecord(_ prefix: String, id: String, _ object: [String: Any]) -> Bool {
        return write(recordFileName(prefix, id: id), object)
    }

    /// Deletes all but the newest keep records with this prefix.
    static func prune(_ prefix: String, keep: Int) {
        guard let dir = SharedContainer.resolved.containerURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        var dated: [(name: String, date: Double)] = []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let d = read(name)
            let t: Double = (d?["date"] as? Double) ?? 0
            dated.append((name: name, date: t))
        }
        dated.sort { $0.date > $1.date }
        for item in dated.dropFirst(keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(item.name))
        }
    }

    /// Records with this prefix, newest first. Prunes records older than maxAge.
    static func records(_ prefix: String, maxAge: TimeInterval? = 3600) -> [[String: Any]] {
        guard let dir = SharedContainer.resolved.containerURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [[String: Any]] = []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let maxAge, let t = d["date"] as? Double, Date().timeIntervalSince1970 - t > maxAge {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            out.append(d)
        }
        return out.sorted { ($0["date"] as? Double ?? 0) > ($1["date"] as? Double ?? 0) }
    }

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
    /// Set when the cleanup fell back to the rules (e.g. the model ran out of time): shown on the keyboard after inserting.
    var note: String = ""
    /// The app handed this result to the keyboard for Apple Intelligence polish: the text is the rules
    /// fallback until the extension upgrades it. The keyboard must not insert it as-is while the polish
    /// record is live.
    var pendingAFM = false
    /// True when the dictation was started from the keyboard. The keyboard only auto-inserts
    /// keyboard-started results: an in-app dictation (testing, or the Copy fallback's source) must not
    /// paste itself into whatever field the keyboard next opens. Records written before this field
    /// existed read as false, so they never auto-insert (manual Insert still works).
    var fromKeyboard = false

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

    /// Whether the last save() wrote its per-result file (for Diagnostics).
    nonisolated(unsafe) static var lastResultFileWritten = false

    /// Writes the result to its own file (result-<id>.json). app.json is only the legacy copy: before v4.1 the
    /// heartbeat's read-modify-write of app.json could overwrite a result saved a moment earlier.
    @discardableResult
    func save(_ text: String, id: String = UUID().uuidString, note: String = "", pendingAFM: Bool = false, fromKeyboard: Bool = false) -> String {
        let now = Date().timeIntervalSince1970
        Self.lastResultFileWritten = SharedFiles.writeRecord(SharedFiles.resultPrefix, id: id, ["text": text, "date": now, "id": id, "note": note, "pendingAFM": pendingAFM, "fromKeyboard": fromKeyboard])
        SharedFiles.prune(SharedFiles.resultPrefix, keep: 10)
        var d = SharedFiles.read(file) ?? [:]
        d["text"] = text
        d["date"] = now
        d["id"] = id
        d["pendingAFM"] = pendingAFM
        d["fromKeyboard"] = fromKeyboard
        SharedFiles.write(file, d)
        return id
    }

    /// Replaces the text of an existing result file (and the legacy app.json copy when it holds the same id),
    /// e.g. after the keyboard polished it with Apple Intelligence. The date is kept, so the entry's age
    /// still counts from the dictation. Returns false when no result file exists for the id.
    @discardableResult
    func updateResult(id: String, text: String, note: String, pendingAFM: Bool) -> Bool {
        let name = SharedFiles.recordFileName(SharedFiles.resultPrefix, id: id)
        guard var d = SharedFiles.read(name), let t = d["date"] as? Double else { return false }
        d["text"] = text
        d["note"] = note
        d["pendingAFM"] = pendingAFM
        d["date"] = t
        guard SharedFiles.write(name, d) else { return false }
        var legacy = SharedFiles.read(file) ?? [:]
        if (legacy["id"] as? String) == id {
            legacy["text"] = text
            legacy["date"] = t
            legacy["pendingAFM"] = pendingAFM
            SharedFiles.write(file, legacy)
        }
        return true
    }

    /// Recent results, newest first (per-result files plus the legacy app.json copy).
    func recent() -> [HandoffEntry] {
        var entries: [HandoffEntry] = []
        for d in SharedFiles.records(SharedFiles.resultPrefix) {
            if let text = d["text"] as? String, !text.isEmpty, let id = d["id"] as? String, let t = d["date"] as? Double {
                entries.append(HandoffEntry(id: id, text: text, date: Date(timeIntervalSince1970: t), note: (d["note"] as? String) ?? "",
                                            pendingAFM: (d["pendingAFM"] as? Bool) ?? false,
                                            fromKeyboard: (d["fromKeyboard"] as? Bool) ?? false))
            }
        }
        if let d = SharedFiles.read(file), let text = d["text"] as? String, !text.isEmpty, let id = d["id"] as? String,
           let t = d["date"] as? Double, !entries.contains(where: { $0.id == id }) {
            entries.append(HandoffEntry(id: id, text: text, date: Date(timeIntervalSince1970: t),
                                        pendingAFM: (d["pendingAFM"] as? Bool) ?? false,
                                        fromKeyboard: (d["fromKeyboard"] as? Bool) ?? false))
        }
        return entries.sorted { $0.date > $1.date }
    }

    func latest() -> HandoffEntry? { recent().first }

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
///
/// Background warning: iOS silently drops pasteboard writes from a process that isn't in the foreground — no error,
/// changeCount doesn't move (measured on-device and documented since iOS 9; a background task assertion does not
/// help, because the gate is foreground state, not suspension). So a write issued while the app is backgrounded
/// (the normal keyboard-driven case) is expected to fail, and the caller must verify and record exactly how.
enum PasteboardHandoff {
    static let markerType = "com.stephenkemp.flowdictate.result-marker"

    static func write(text: String, id: String, fromKeyboard: Bool = false) {
        // Third marker part is the origin: "k" = started from the keyboard (auto-insert), "a" = in-app
        // (no auto-insert). Markers written before this part existed have 2 parts and read as app-origin.
        let marker = id + "|" + String(Date().timeIntervalSince1970) + "|" + (fromKeyboard ? "k" : "a")
        UIPasteboard.general.setItems([[
            "public.utf8-plain-text": text,
            markerType: Data(marker.utf8),
        ]])
    }

    /// The outcome of a verified clipboard write, for Diagnostics (see DictationController.lastHandoffReport).
    struct WriteReport {
        var changedCount: Bool
        var stringMatches: Bool
        var markerPresent: Bool
        /// Exact failure mode, nil on success.
        var failure: String?

        var succeeded: Bool { changedCount && stringMatches && markerPresent }

        var summary: String {
            if succeeded { return "changed the clipboard, string + marker verified" }
            return "did NOT change the clipboard (" + (failure ?? "unknown failure") + ")"
        }
    }

    /// Writes the result and verifies it landed. setItems itself is non-throwing, so a "throw" isn't an
    /// observable mode; the three observable modes are changeCount unchanged, string mismatch, marker missing.
    @discardableResult
    static func writeVerified(text: String, id: String, fromKeyboard: Bool = false) -> WriteReport {
        let before = UIPasteboard.general.changeCount
        write(text: text, id: id, fromKeyboard: fromKeyboard)
        return verify(text: text, before: before)
    }

    /// Checks the clipboard after a write: changeCount moved, the string reads back equal, the marker is present.
    /// The string/marker checks only run when changeCount moved — when the write was dropped there is nothing to
    /// read back, and a background read returns nil anyway.
    static func verify(text: String, before: Int) -> WriteReport {
        let after = UIPasteboard.general.changeCount
        guard after != before else {
            return WriteReport(changedCount: false, stringMatches: false, markerPresent: false,
                               failure: "changeCount unchanged (\(before)→\(after)) — iOS drops pasteboard writes while the app is backgrounded")
        }
        let readBack = UIPasteboard.general.string
        let stringMatches = readBack == text
        let markerPresent = hasMarker
        if !stringMatches {
            return WriteReport(changedCount: true, stringMatches: false, markerPresent: markerPresent,
                               failure: "changeCount moved but clipboard string differs (read back "
                                   + (readBack.map { String($0.count) + " chars" } ?? "nil") + ")")
        }
        if !markerPresent {
            return WriteReport(changedCount: true, stringMatches: true, markerPresent: false,
                               failure: "string landed but result marker missing")
        }
        return WriteReport(changedCount: true, stringMatches: true, markerPresent: true, failure: nil)
    }

    /// Changes whenever anything is copied; lets the keyboard skip pasteboard reads (which can show the paste banner).
    static var changeCount: Int { UIPasteboard.general.changeCount }

    /// True when the clipboard still carries our result marker (no content read, so no paste prompt).
    static var hasMarker: Bool { UIPasteboard.general.contains(pasteboardTypes: [markerType]) }

    /// The marked result on the clipboard, if any.
    static func read() -> HandoffEntry? {
        let pb = UIPasteboard.general
        guard pb.contains(pasteboardTypes: [markerType]),
              let data = pb.data(forPasteboardType: markerType),
              let marker = String(data: data, encoding: .utf8),
              let text = pb.string, !text.isEmpty else { return nil }
        let parts = marker.split(separator: "|")
        guard parts.count == 2 || parts.count == 3, let t = Double(parts[1]) else { return nil }
        // 2-part markers predate the origin field and count as app-origin (no auto-insert).
        return HandoffEntry(id: String(parts[0]), text: text, date: Date(timeIntervalSince1970: t),
                            fromKeyboard: parts.count == 3 && parts[2] == "k")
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

/// Keyboard-side log of the result hand-off (one file per event in the shared container), shown in the app's
/// Diagnostics so a failed insert can be traced afterwards.
enum KeyboardEventLog {
    static func record(_ event: String, detail: String = "") {
        let now = Date().timeIntervalSince1970
        SharedFiles.writeRecord(SharedFiles.eventPrefix, id: String(Int(now * 1000)) + "-" + String(UUID().uuidString.prefix(6)),
                                ["date": now, "event": event, "detail": detail])
        if let dir = SharedContainer.resolved.containerURL,
           let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            let files = names.filter { $0.hasPrefix(SharedFiles.eventPrefix) }.sorted()
            for old in files.dropLast(40) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
        }
    }

    /// Newest first, formatted "HH:mm:ss event detail".
    static func recent(limit: Int = 8) -> [String] {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return SharedFiles.records(SharedFiles.eventPrefix).prefix(limit).map { d -> String in
            let t = f.string(from: Date(timeIntervalSince1970: d["date"] as? Double ?? 0))
            let detail = d["detail"] as? String ?? ""
            return t + " " + (d["event"] as? String ?? "?") + (detail.isEmpty ? "" : " (" + detail + ")")
        }
    }
}
