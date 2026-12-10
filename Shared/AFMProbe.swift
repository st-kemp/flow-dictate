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
    static var summary: String? {
        guard let d = read() else { return nil }
        guard let calls = d["calls"] as? [[String: Any]], !calls.isEmpty else {
            // No calls yet: a non-"running" status is itself the result (e.g. "model unavailable").
            let status = d["status"] as? String
            return (status == nil || status == "running") ? nil : status
        }
        let ok = calls.filter { ($0["ok"] as? Bool) == true }.count
        let errors = calls.compactMap { $0["error"] as? String }
        let rateLimited = errors.filter { $0.contains("rateLimited") }.count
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
        if calls.contains(where: { ($0["error"] as? String)?.contains("rateLimited") == true }) { return .bad }
        return .warn
    }
}

/// App-side AFM state: the last time the backgrounded app's own AFM call was rate-limited, so Diagnostics can
/// show the app was latched when the keyboard probe ran.
enum AFMProbeState {
    private static let file = "afm-state.json"

    static func recordRateLimited(_ error: String) {
        SharedFiles.write(file, ["lastRateLimited": Date().timeIntervalSince1970, "error": error])
    }

    static var summary: String? {
        guard let d = SharedFiles.read(file), let t = d["lastRateLimited"] as? Double else { return nil }
        let err = (d["error"] as? String) ?? "rateLimited"
        return "last rateLimited " + Diagnostics.format(Date().timeIntervalSince1970 - t) + " ago (" + String(err.prefix(80)) + ")"
    }
}
