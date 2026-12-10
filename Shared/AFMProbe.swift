import Foundation

/// Diagnostic probe: does an Apple Foundation Models call made FROM the keyboard extension get rate-limited
/// like the backgrounded app, or does the extension count as foreground? The app's own background AFM calls
/// get rateLimited after repeated use and then latch ~12 minutes; the budget is per-process, and the extension
/// is a separate process. Arming and results live in the shared App Group container (the same channel as
/// result hand-off), so the app can arm the probe and the keyboard can see it. Shared/ compiles into both
/// targets, so this file must stay Foundation-only.
enum AFMProbeArm {
    private static let file = "afm-probe-arm.json"

    /// True when the app armed the probe and the keyboard hasn't run it yet.
    static var isArmed: Bool {
        (SharedFiles.read(file)?["armed"] as? Bool) == true
    }

    /// Arms or disarms the probe. Returns false when the shared container isn't available (the write failed).
    @discardableResult
    static func setArmed(_ armed: Bool) -> Bool {
        SharedFiles.write(file, ["armed": armed, "date": Date().timeIntervalSince1970])
    }

    /// Clears the flag. The keyboard calls this when the burst starts, so one arming = one burst even if the
    /// keyboard is killed mid-burst.
    static func clear() {
        _ = setArmed(false)
    }
}

/// The keyboard writes one row per probe call; the app reads it for Diagnostics. Stored as a plain dict in the
/// shared container so both processes can read it without a shared model type.
enum AFMProbeResult {
    private static let file = "afm-probe-result.json"

    static func write(started: Date, calls: [[String: Any]], memBeforeMB: Double, memAfterMB: Double?,
                      finishedAt: Date?, status: String) {
        var d: [String: Any] = [
            "started": started.timeIntervalSince1970,
            "status": status,
            "memBeforeMB": memBeforeMB,
            "calls": calls,
        ]
        if let finishedAt { d["finished"] = finishedAt.timeIntervalSince1970 }
        if let memAfterMB { d["memAfterMB"] = memAfterMB }
        SharedFiles.write(file, d)
    }

    static func read() -> [String: Any]? { SharedFiles.read(file) }

    /// One-line summary for Diagnostics, e.g. "7/10 ok, 3 rateLimited, 18.2 s total, 10:42, mem 41→48 MB".
    static func summary() -> String? {
        guard let d = read() else { return nil }
        guard let calls = d["calls"] as? [[String: Any]], !calls.isEmpty else {
            // No calls yet: a non-"running" status is itself the result (e.g. "model unavailable").
            let status = d["status"] as? String
            return (status == nil || status == "running") ? nil : status
        }
        let ok = calls.filter { ($0["ok"] as? Bool) == true }.count
        let errors = calls.compactMap { $0["error"] as? String }
        let rateLimited = errors.filter { AFMProbeState.isRateLimited($0) }.count
        let totalMs = calls.compactMap { $0["ms"] as? Double }.reduce(0, +)
        var s = "\(ok)/\(calls.count) ok"
        if rateLimited > 0 { s += ", \(rateLimited) rateLimited" }
        else if let first = errors.first { s += ", first error: " + String(first.prefix(60)) }
        s += String(format: ", %.1f s total", totalMs / 1000)
        if let started = d["started"] as? Double {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            s += ", " + f.string(from: Date(timeIntervalSince1970: started))
        }
        if let before = d["memBeforeMB"] as? Double, before >= 0,
           let after = d["memAfterMB"] as? Double, after >= 0 {
            s += String(format: ", mem %.0f→%.0f MB", before, after)
        }
        if let status = d["status"] as? String, status != "done" { s += " (" + status + ")" }
        return s
    }

    /// Per-call breakdown for Diagnostics, e.g. "1 ok 1.8s · 2 ok 1.6s · 3 FAIL rateLimited 0.1s".
    static var detail: String? {
        guard let d = read(), let calls = d["calls"] as? [[String: Any]], !calls.isEmpty else { return nil }
        return calls.map { call -> String in
            let i = call["index"] as? Int ?? 0
            let ms = call["ms"] as? Double ?? 0
            if (call["ok"] as? Bool) == true {
                return "\(i) ok " + String(format: "%.1f", ms / 1000) + "s"
            }
            let err = (call["error"] as? String ?? "?").prefix(40)
            return "\(i) FAIL \(err) " + String(format: "%.1f", ms / 1000) + "s"
        }.joined(separator: " · ")
    }

    static var status: DiagLine.Status {
        guard let d = read(), let calls = d["calls"] as? [[String: Any]], !calls.isEmpty else { return .info }
        let ok = calls.filter { ($0["ok"] as? Bool) == true }.count
        if ok == calls.count { return .ok }
        if calls.contains(where: { ($0["error"] as? String).map(AFMProbeState.isRateLimited) == true }) { return .bad }
        return .warn
    }
}

/// App-side AFM state: the last time the backgrounded app's own AFM call was rate-limited, so Diagnostics can
/// show the app was latched when the keyboard probe ran. The keyboard only ever READS this file — it never
/// writes afm-state.json; only the app's LLMPolisher records into it.
enum AFMProbeState {
    private static let file = "afm-state.json"

    /// A latch lasts ~12 minutes of zero successes in the field data; 15 minutes is the judgment window for
    /// "currently latched" — deliberately a bit longer than the observed latch, so the flag doesn't flicker off
    /// while the throttle is still in effect.
    static let latchWindow: TimeInterval = 15 * 60

    /// True when an error string describes a rate limit, on either iOS version:
    /// iOS 26 throws GenerationError.rateLimited ("rateLimited"); iOS 27 throws
    /// LanguageModelError, whose message reads "Request has been rate limited".
    /// Normalizing case and spaces covers both spellings.
    static func isRateLimited(_ s: String) -> Bool {
        s.lowercased().replacingOccurrences(of: " ", with: "").contains("ratelimited")
    }

    static func recordRateLimited(_ error: String) {
        SharedFiles.write(file, ["lastRateLimited": Date().timeIntervalSince1970, "error": error])
    }

    /// The last rateLimited time, or nil when none was ever recorded.
    static var lastRateLimited: Date? {
        guard let d = SharedFiles.read(file), let t = d["lastRateLimited"] as? Double else { return nil }
        return Date(timeIntervalSince1970: t)
    }

    /// Seconds since the last rateLimited error, or nil when none was ever recorded.
    static var secondsSinceRateLimited: TimeInterval? {
        guard let t = lastRateLimited else { return nil }
        return Date().timeIntervalSince(t)
    }

    /// True when the last rateLimited error is within the latch window (and not in the future).
    static var isLatched: Bool {
        guard let s = secondsSinceRateLimited else { return false }
        return s >= 0 && s < latchWindow
    }

    private static func clockTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// Short status-line form for the keyboard, only when latched: "AFM limited · 10:24".
    /// Nil otherwise — the keyboard shows nothing about AFM when it isn't latched.
    static var statusLine: String? {
        guard isLatched, let t = lastRateLimited else { return nil }
        return "AFM limited · " + clockTime(t)
    }

    /// Full detail for diagnostics, always with a time: "LATCHED · last rateLimited 10:24 (3 min ago)",
    /// "last rateLimited 09:58 (42 min ago) · likely recovered", or "no rate limit seen".
    static var latchLine: String {
        guard let t = lastRateLimited, let s = secondsSinceRateLimited else { return "no rate limit seen" }
        let when = clockTime(t) + " (" + Diagnostics.format(max(s, 0)) + " ago)"
        return isLatched ? "LATCHED · last rateLimited " + when : "last rateLimited " + when + " · likely recovered"
    }

    static var latchStatus: DiagLine.Status {
        guard lastRateLimited != nil else { return .info }
        return isLatched ? .bad : .warn
    }

    static func summary() -> String? {
        guard let d = SharedFiles.read(file), let t = d["lastRateLimited"] as? Double else { return nil }
        let err = (d["error"] as? String) ?? "rateLimited"
        return "last rateLimited " + Diagnostics.format(Date().timeIntervalSince1970 - t) + " ago (" + String(err.prefix(80)) + ")"
    }
}

/// A dictation the app handed to the keyboard for Apple Intelligence polish.
///
/// The app's own AFM calls are backgrounded while the user dictates from the keyboard and get
/// rateLimited; the extension counts as foreground for that limiter (probe: 10/10 while the app was
/// confirmed latched), so the extension polishes instead. The app writes the record (raw transcript +
/// rules fallback + the AFM settings in force) and a result file with the rules text marked pendingAFM;
/// the keyboard polishes when idle and upgrades the result file in place. Shared/ compiles into both
/// targets, so this file must stay Foundation-only.
enum AFMPolishHandoff {
    static let prefix = "afm-polish-"
    /// A polish record older than this is stale: the keyboard inserts the rules text instead of polishing.
    static let staleAfter: TimeInterval = 900

    @discardableResult
    static func save(id: String, raw: String, rulesText: String, style: WritingStyle, spokenCommands: Bool,
                     instructions: String, chunkSize: String, vocabulary: [String]) -> Bool {
        let ok = SharedFiles.writeRecord(prefix, id: id, [
            "id": id, "raw": raw, "rules": rulesText, "date": Date().timeIntervalSince1970,
            "style": style.rawValue, "spoken": spokenCommands, "instructions": instructions,
            "chunkSize": chunkSize, "vocabulary": vocabulary, "polished": false,
        ])
        SharedFiles.prune(prefix, keep: 5)
        return ok
    }

    static func record(id: String) -> [String: Any]? {
        SharedFiles.records(prefix).first { ($0["id"] as? String) == id }
    }

    /// The unpolished, unexpired record for this id, or nil when there is nothing to polish.
    static func pendingRecord(id: String) -> [String: Any]? {
        guard let d = record(id: id), (d["polished"] as? Bool) != true else { return nil }
        guard let t = d["date"] as? Double, Date().timeIntervalSince1970 - t < staleAfter else { return nil }
        return d
    }

    /// Marks the record polished (or fallen back) so it is never polished twice. The last few finished
    /// records are kept for Diagnostics.
    static func markFinished(id: String, status: String, ms: Double) {
        guard var d = record(id: id) else { return }
        d["polished"] = true
        d["status"] = status
        d["ms"] = ms
        d["finishedDate"] = Date().timeIntervalSince1970
        SharedFiles.writeRecord(prefix, id: id, d)
    }

    /// One-line summary of the last finished extension polish, for Diagnostics on both sides,
    /// e.g. "ok 1.2s · 13:44" or "fallback 0.9s · 13:44 (model unavailable, used rules.)".
    static func summary() -> String? {
        let done = SharedFiles.records(prefix).filter { ($0["polished"] as? Bool) == true }
        guard let d = done.first else { return nil }
        let ms = d["ms"] as? Double ?? 0
        let status = d["status"] as? String ?? ""
        let when: String
        if let t = d["finishedDate"] as? Double {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            when = f.string(from: Date(timeIntervalSince1970: t))
        } else { when = "" }
        let kind = status.contains("used rules") ? "fallback" : "ok"
        return kind + " " + String(format: "%.1f s", ms / 1000) + (when.isEmpty ? "" : " · " + when)
            + (kind == "fallback" ? " (" + status + ")" : "")
    }
}
