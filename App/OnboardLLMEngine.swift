import Foundation
import FlowCleanup
import UIKit

/// Onboard open model (Qwen2.5 via llama.cpp), the default cleanup engine from v4.
///
/// Hybrid, exactly like the eval's "hybrid + guard" config: rules first (TextCleaner), then the model with prompt v4 fed
/// the rules output, then OutputGuard (word retention / length / novel words against the rules output) and the
/// correction-word validator; a chunk that fails, errors or times out keeps the rules output. PostPolish last.
/// Until the model is downloaded and verified the engine reports itself unavailable and the pipeline uses the rules.
struct OnboardLLMEngine: CleanupEngine {
    let id = "onboard-llm"
    var displayName: String { "On-device model (" + LLMModel.selected.title + ")" }

    var isAvailable: Bool { LlamaRunner.isCompiledIn && ModelFiles.readyURL(for: LLMModel.selected) != nil }

    var unavailableReason: String {
        if !LlamaRunner.isCompiledIn { return "llama.cpp isn't in this build (Simulator)." }
        return "Model not downloaded yet (Settings > Cleanup model)."
    }

    /// Per-chunk deadline: 8 s on Metal (the eval's limit), longer on the slower CPU backend.
    static func timeout(words: Int, gpu: Bool) -> Double {
        let base = gpu ? 8.0 : 15.0
        return base + Double(words) * (gpu ? 0.03 : 0.08)
    }

    func clean(_ request: CleanupRequest) async -> EngineRun {
        let start = Date()
        let model = LLMModel.selected
        var detail: [String: String] = ["model": model.rawValue, "prompt": LLMPromptV5.version]
        guard LlamaRunner.isCompiledIn, let url = ModelFiles.readyURL(for: model) else {
            detail["fallback"] = "unavailable"
            return EngineRun(engine: id, text: nil, status: unavailableReason + " Rules used.",
                             seconds: Date().timeIntervalSince(start), detail: detail)
        }
        let rules = TextPipeline.rules(request.raw, spokenPunctuation: request.spokenPunctuation, vocabulary: request.vocabulary)
        guard !rules.isEmpty else {
            return EngineRun(engine: id, text: nil, status: "Nothing to clean.", seconds: 0, detail: detail)
        }
        let active = await MainActor.run { UIApplication.shared.applicationState == .active }
        let gpu = LLMBackendPolicy.useGPU(appActive: active, keyboardSession: Self.keyboardSession)
        detail["backend"] = gpu ? "metal" : "cpu"

        let chunks = PolishChunker.chunks(rules, target: 110, max: 150)
        var pieces: [String] = []
        var reasons: [String] = []
        var usedModel = 0
        var tokensOut = 0, prefill = 0, generate = 0, load = 0
        var cached = true
        // Overall budget for all chunks (review finding): a long dictation can't sit in "Cleaning up" for minutes. Chunks
        // that don't fit keep the rules text, and the status line says so.
        let budget = gpu ? 30.0 : 45.0
        for chunk in chunks {
            let words = PolishChunker.wordCount(chunk)
            let left = budget - Date().timeIntervalSince(start)
            if left < 3 || CleanupCancel.isRequested {
                let why = CleanupCancel.isRequested ? "cancelled" : "budget"
                if !reasons.contains(why) { reasons.append(why) }
                pieces.append(chunk)
                continue
            }
            let timeout = min(Self.timeout(words: words, gpu: gpu), left)
            do {
                // Grammar over the raw transcript and this chunk's rules text (AllowedWordsGrammar).
                let grammar = AllowedWordsGrammar.build(transcript: request.raw, rules: chunk)
                let out = try await LlamaRunner.shared.generate(transcript: chunk, path: url.path, gpu: gpu,
                                                                inputWords: words, timeout: timeout, grammar: grammar)
                tokensOut += out.outputTokens; prefill += out.prefillMs; generate += out.generateMs; load += out.loadMs
                cached = cached && out.prefixWasCached
                if out.timedOut { reasons.append("timeout"); pieces.append(chunk); continue }
                let cleaned = OutputGuard.cleanOutput(out.text)
                switch OutputGuard.checkWording(raw: request.raw, output: cleaned, rules: chunk) {
                case .rejected(let why):
                    reasons.append(why); pieces.append(chunk)
                case .ok:
                    if let residue = PolishValidator.correctionResidue(in: cleaned, reference: chunk) {
                        reasons.append("correction_residue:" + residue); pieces.append(chunk)
                    } else {
                        usedModel += 1; pieces.append(cleaned)
                    }
                }
            } catch {
                reasons.append("error:" + error.localizedDescription)
                pieces.append(chunk)
            }
        }
        detail["chunks"] = String(chunks.count)
        detail["modelChunks"] = String(usedModel)
        detail["guard"] = reasons.isEmpty ? "ok" : reasons.joined(separator: "; ")
        detail["tokensOut"] = String(tokensOut)
        detail["prefillMs"] = String(prefill)
        detail["generateMs"] = String(generate)
        detail["loadMs"] = String(load)
        detail["prefixCached"] = cached ? "yes" : "no"
        let seconds = Date().timeIntervalSince(start)
        guard usedModel > 0 else {
            detail["fallback"] = "rules"
            return EngineRun(engine: id, text: nil, status: "Model output rejected (" + reasons.joined(separator: ", ") + "); rules used.",
                             seconds: seconds, detail: detail)
        }
        let joined = ChunkJoin.join(pieces)
        let text = PostPolish.finish(joined, paragraphs: true, fixQuestions: !TextPipeline.rawHasQuestion(request.raw))
        let status: String
        if usedModel == chunks.count {
            let backend = gpu ? "Metal" : "CPU"
            status = "On-device model (\(backend), \(String(format: "%.1f", seconds)) s)."
        } else {
            status = "On-device model for \(usedModel) of \(chunks.count) parts; rules for the rest (\(reasons.joined(separator: ", ")))."
        }
        return EngineRun(engine: id, text: text, status: status, seconds: seconds, detail: detail)
    }

    /// True while the current session was started from the keyboard: the app is then in the background whenever the
    /// user dictates, so the model stays on the CPU for the whole session (no Metal load, no reload when the app
    /// moves to the background).
    nonisolated(unsafe) static var keyboardSession = false

    /// Loads the model and caches the prompt prefix ahead of the first dictation, on the backend the session will
    /// dictate on (LLMBackendPolicy). Called when a session starts and when the app changes between foreground and
    /// background; does nothing when the right backend is already loaded.
    static func warmUp() {
        guard LlamaRunner.isCompiledIn, Prefs.bool(Prefs.aiPolish),
              Prefs.string(Prefs.cleanupEngine, default: CleanupEngines.defaultID) == "onboard-llm",
              let url = ModelFiles.readyURL(for: LLMModel.selected) else { return }
        Task { @MainActor in
            let gpu = LLMBackendPolicy.useGPU(appActive: UIApplication.shared.applicationState == .active, keyboardSession: keyboardSession)
            Task.detached(priority: .utility) { _ = try? await LlamaRunner.shared.prepare(path: url.path, gpu: gpu) }
        }
    }

    private static var memoryObserver: NSObjectProtocol?

    /// Unload on memory warnings.
    @MainActor static func installObservers() {
        guard memoryObserver == nil else { return }
        // Moving between foreground and background changes the right backend for in-app sessions: switch right away
        // (in the background of a session nobody is waiting) instead of inside the next dictation.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    if DictationSessionFlag.isActive { warmUp() }
                }
            }
        }
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            Task { await LlamaRunner.shared.unload() }
        }
    }
}

/// Whether a dictation session is alive (set by DictationController); the model only warms up for live sessions.
enum DictationSessionFlag {
    nonisolated(unsafe) static var isActive = false
}
