import Foundation
import Darwin
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Diagnostic probe: 10 sequential Apple Foundation Models calls from the keyboard extension process, to find
/// out whether the extension counts as foreground for the background rate limit (the app's own background calls
/// get rateLimited after repeated use and then latch ~12 minutes). Runs only when armed from Developer settings
/// and only while the keyboard is idle (not recording/processing); never touches the text field or the session.
/// Results go to the shared container (afm-probe-result.json, written after every call so a killed keyboard
/// still leaves partial data) and the keyboard event log, so the app's Diagnostics screen can show them. One
/// arming = one burst. The prompt is a small fixed inline text: the full Polish prompt lives in FlowCleanup,
/// which the keyboard target deliberately does not link (memory limit).
enum AFMProbeRunner {
    static let callCount = 10
    static let timeoutSeconds: Double = 15
    static let instructions = "Clean up this voice-dictation transcript: remove fillers and stutters, fix punctuation and capitalization. Output only the cleaned text, no labels or commentary."
    static let transcript = "um hey can you remind me to pick up milk bread and eggs from the store on the way home oh and also text mom that I'll be late for dinner tonight"

    private(set) static var isRunning = false

    /// Starts the burst if armed and idle. isBusy is evaluated on the main actor between calls; a dictation
    /// starting mid-burst aborts the remaining calls. When busy at the start, the flag stays armed for the next
    /// idle appearance (arming is only consumed by a burst that actually starts).
    static func runIfArmed(isBusy: @escaping @MainActor () -> Bool) async {
        guard !isRunning else { return }
        guard AFMProbeArm.isArmed else { return }
        guard #available(iOS 26.0, *) else {
            AFMProbeArm.clear()
            KeyboardEventLog.record("AFM probe skipped", detail: "needs iOS 26")
            return
        }
        let busyAtStart = await MainActor.run { isBusy() }
        guard !busyAtStart else { return }
        isRunning = true
        defer { isRunning = false }
        AFMProbeArm.clear() // one arming = one burst, even if the keyboard is killed mid-burst
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .unavailable(let reason) = SystemLanguageModel.default.availability {
                let detail = "model unavailable (\(String(describing: reason)))"
                KeyboardEventLog.record("AFM probe skipped", detail: detail)
                AFMProbeResult.write(started: Date(), calls: [], memBeforeMB: -1, memAfterMB: nil, finishedAt: Date(), status: detail)
                return
            }
        }
        #endif
        let startedAt = Date()
        var calls: [[String: Any]] = []
        let memBefore = residentMemoryMB()
        AFMProbeResult.write(started: startedAt, calls: calls, memBeforeMB: memBefore, memAfterMB: nil, finishedAt: nil, status: "running")
        KeyboardEventLog.record("AFM probe started", detail: "\(callCount)-call burst in keyboard process")
        for index in 1...callCount {
            if await MainActor.run { isBusy() } {
                AFMProbeResult.write(started: startedAt, calls: calls, memBeforeMB: memBefore, memAfterMB: residentMemoryMB(), finishedAt: Date(), status: "aborted: dictation started at call \(index)")
                KeyboardEventLog.record("AFM probe aborted", detail: "dictation started at call \(index)")
                return
            }
            let call = await runOneCall(index: index)
            calls.append(call)
            AFMProbeResult.write(started: startedAt, calls: calls, memBeforeMB: memBefore, memAfterMB: nil, finishedAt: nil, status: "running")
            KeyboardEventLog.record("AFM probe call \(index)/\(callCount)", detail: callSummary(call))
        }
        AFMProbeResult.write(started: startedAt, calls: calls, memBeforeMB: memBefore, memAfterMB: residentMemoryMB(), finishedAt: Date(), status: "done")
        KeyboardEventLog.record("AFM probe done", detail: AFMProbeResult.summary() ?? "")
    }

    private static func callSummary(_ call: [String: Any]) -> String {
        let ms = call["ms"] as? Double ?? 0
        if (call["ok"] as? Bool) == true { return String(format: "ok in %.0f ms", ms) }
        return "FAILED in " + String(format: "%.0f ms", ms) + ": " + String((call["error"] as? String ?? "?").prefix(120))
    }

    private enum CallOutcome { case ok(String); case failed(String); case timedOut }

    /// One call with a hard time cap, so a hung first call can't stall the keyboard for the whole burst.
    @available(iOS 26.0, *)
    private static func runOneCall(index: Int) async -> [String: Any] {
        let start = Date()
        let outcome: CallOutcome = await withTaskGroup(of: CallOutcome.self) { group in
            group.addTask { await callModel() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
        let ms = Date().timeIntervalSince(start) * 1000
        var call: [String: Any] = ["index": index, "ms": ms]
        switch outcome {
        case .ok(let text):
            call["ok"] = true
            call["chars"] = text.count
        case .failed(let error):
            call["ok"] = false
            call["error"] = error
        case .timedOut:
            call["ok"] = false
            call["error"] = "timed out after \(Int(timeoutSeconds)) s"
        }
        return call
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func callModel() async -> CallOutcome {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(to: transcript)
            return .ok(response.content)
        } catch {
            return .failed(String(describing: error).prefix(200).description)
        }
    }
    #else
    private static func callModel() async -> CallOutcome {
        .failed("FoundationModels framework not available in this build")
    }
    #endif

    /// Resident memory of this (extension) process, in MB; -1 when it can't be read.
    private static func residentMemoryMB() -> Double {
        var info = task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / 1_000_000
    }
}
