import Foundation
import Speech
import SwiftUI
import FlowCleanup

/// CI-only speech test. Runs when the app is launched with FD_SELFTEST=1: transcribes every audio
/// file in FD_SELFTEST_DIR (or Documents/selftest) with SFSpeechURLRecognitionRequest, with and
/// without recognizer punctuation, runs each transcript through the app's TextPipeline, and writes
/// JSON to FD_SELFTEST_OUT (and Documents/selftest-results.json). Never runs in normal use.
@MainActor
final class SelfTestRunner: ObservableObject {
    @Published private(set) var status = "SELFTEST starting"

    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["FD_SELFTEST"] == "1"
    }

    enum SelfTestError: Error { case recognizerUnavailable, timeout }

    func run() async {
        let env = ProcessInfo.processInfo.environment
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let clipsDir = env["FD_SELFTEST_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? docs.appendingPathComponent("selftest", isDirectory: true)

        status = "SELFTEST requesting speech permission"
        let auth = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        let audioExtensions: Set<String> = ["wav", "aiff", "aif", "m4a", "caf"]
        let files = ((try? FileManager.default.contentsOfDirectory(at: clipsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { audioExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var results: [[String: Any]] = []
        for file in files {
            var entry: [String: Any] = ["file": file.lastPathComponent]
            for punctuation in [true, false] {
                let tag = punctuation ? "punctuated" : "plain"
                status = "SELFTEST " + file.lastPathComponent + " (" + tag + ")"
                let started = Date()
                do {
                    guard let recognizer, recognizer.isAvailable else { throw SelfTestError.recognizerUnavailable }
                    // On-device first (what the app prefers), then Apple's server recognizer.
                    var transcript: String?
                    var mode = ""
                    var errors: [String] = []
                    for onDevice in (recognizer.supportsOnDeviceRecognition ? [true, false] : [false]) {
                        do {
                            transcript = try await Self.transcribe(file, recognizer: recognizer, punctuation: punctuation, onDevice: onDevice)
                            mode = onDevice ? "on-device" : "server"
                            break
                        } catch {
                            errors.append((onDevice ? "on-device: " : "server: ") + String(describing: error))
                        }
                    }
                    guard let raw = transcript else { throw NSError(domain: "SelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: errors.joined(separator: " | ")]) }
                    let output = await TextPipeline.process(raw, aiPolish: true, spokenPunctuation: true)
                    entry[tag] = ["raw": raw, "cleaned": output.text, "usedAI": output.usedAI, "mode": mode,
                                  "failedAttempts": errors, "seconds": Date().timeIntervalSince(started)] as [String: Any]
                } catch {
                    entry[tag] = ["error": String(describing: error)]
                }
            }
            results.append(entry)
        }

        let summary: [String: Any] = [
            "speechAuthorization": auth.rawValue,
            "recognizerAvailable": recognizer?.isAvailable ?? false,
            "supportsOnDeviceRecognition": recognizer?.supportsOnDeviceRecognition ?? false,
            "foundationModelsAvailable": LLMPolisher.isAvailable,
            "clipsDirectory": clipsDir.path,
            "fileCount": files.count,
            "results": results,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: docs.appendingPathComponent("selftest-results.json"))
            if let out = env["FD_SELFTEST_OUT"] {
                try? data.write(to: URL(fileURLWithPath: out))
            }
        }
        status = "SELFTEST DONE (" + String(files.count) + " clips, auth " + String(auth.rawValue) + ")"
    }

    nonisolated private static func transcribe(_ url: URL, recognizer: SFSpeechRecognizer, punctuation: Bool, onDevice: Bool) async throws -> String {
        let request = SFSpeechURLRecognitionRequest(url: url)
        // Partial results, joined by TranscriptAccumulator: since iOS 18 the final result of a task only holds the
        // last stretch of speech, which is exactly the bug the app's recorder used to have.
        request.shouldReportPartialResults = true
        request.addsPunctuation = punctuation
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = onDevice
        let once = Once()
        let joined = AccumulatorBox()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result {
                    let ended = result.speechRecognitionMetadata != nil || (result.bestTranscription.segments.first?.confidence ?? 0) > 0
                    joined.update(result.bestTranscription.formattedString, utteranceEnded: ended, isFinal: result.isFinal)
                }
                if result?.isFinal == true || error != nil {
                    let text = joined.finish()
                    guard once.claim() else { return }
                    if let error, text.isEmpty { continuation.resume(throwing: error) } else { continuation.resume(returning: text) }
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
                if once.claim() {
                    task.cancel()
                    continuation.resume(throwing: SelfTestError.timeout)
                }
            }
        }
    }
}

/// TranscriptAccumulator behind a lock, for the recognizer's callback thread.
final class AccumulatorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var accumulator: TranscriptAccumulator = {
        var a = TranscriptAccumulator()
        a.beginTask()
        return a
    }()

    func update(_ text: String, utteranceEnded: Bool, isFinal: Bool) {
        lock.lock(); defer { lock.unlock() }
        accumulator.update(text, utteranceEnded: utteranceEnded, isFinal: isFinal)
    }

    func finish() -> String {
        lock.lock(); defer { lock.unlock() }
        accumulator.finish()
        return accumulator.text
    }
}

/// Resumes a continuation exactly once.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

struct SelfTestOverlay: View {
    @StateObject private var runner = SelfTestRunner()

    var body: some View {
        Text(runner.status)
            .font(.caption.monospaced())
            .padding(8)
            .background(Color.yellow.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("selftest-status")
            .task { await runner.run() }
    }
}
