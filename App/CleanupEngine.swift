import Foundation
import FlowCleanup

/// One engine's output for a dictation (kept for the Test Lab export, one entry per engine that ran).
struct EngineRun: Codable, Equatable {
    /// Engine id: "rules", "apple-fm", later "onboard-llm".
    let engine: String
    /// The engine's text, or nil when it produced nothing usable (unavailable, timed out, rejected).
    let text: String?
    let status: String
    let seconds: Double
    /// Engine specifics for the Test Lab export (onboard-llm: model, backend, guard, tokens, timings, fallback).
    var detail: [String: String]? = nil
}

struct CleanupRequest {
    let raw: String
    let spokenPunctuation: Bool
    let style: WritingStyle
    /// The user's custom vocabulary (names, product words): spelled as written.
    var vocabulary: [String] = []
}

/// A cleanup engine. The pipeline runs the selected engine and falls back to "rules".
/// An onboard open model drops in as another CleanupEngine: implement clean(_:), add it to CleanupEngines.all, and it
/// appears in the Settings picker (and in Test Lab exports under its id).
protocol CleanupEngine {
    var id: String { get }
    var displayName: String { get }
    var isAvailable: Bool { get }
    func clean(_ request: CleanupRequest) async -> EngineRun
}

/// Rule-based cleanup (FlowCleanup). Always available, tone-neutral.
struct RulesEngine: CleanupEngine {
    let id = "rules"
    let displayName = "Rules"
    var isAvailable: Bool { true }

    func clean(_ request: CleanupRequest) async -> EngineRun {
        let start = Date()
        let cleaned = TextPipeline.rules(request.raw, spokenPunctuation: request.spokenPunctuation, vocabulary: request.vocabulary)
        // Layout only (closing period, paragraph breaks, trailing spaces); question marks are the recognizer's.
        let text = PostPolish.finish(cleaned, paragraphs: true, fixQuestions: false)
        return EngineRun(engine: id, text: text, status: "ok", seconds: Date().timeIntervalSince(start))
    }
}

/// Apple's on-device Foundation Model (iOS 26 + Apple Intelligence), chunked and validated by LLMPolisher.
struct AppleFoundationModelEngine: CleanupEngine {
    let id = "apple-fm"
    let displayName = "Apple Intelligence"
    var isAvailable: Bool { LLMPolisher.isAvailable }

    func clean(_ request: CleanupRequest) async -> EngineRun {
        let start = Date()
        // The active prompt: a built-in variant, or a custom prompt chosen in Settings. The
        // instructions string is what the model sees; the variant overload is only for code that
        // wants one specific built-in.
        let result = await LLMPolisher.polish(raw: request.raw, spokenCommands: request.spokenPunctuation,
                                              style: request.style, vocabulary: request.vocabulary,
                                              instructions: PromptChoice.current.instructions)
        var text = result.text
        if let t = text {
            text = PostPolish.finish(t, paragraphs: true, fixQuestions: !TextPipeline.rawHasQuestion(request.raw))
        }
        return EngineRun(engine: id, text: text, status: result.status, seconds: Date().timeIntervalSince(start))
    }
}

enum CleanupEngines {
    static let rules = RulesEngine()
    static let appleFM = AppleFoundationModelEngine()
    static let onboardLLM = OnboardLLMEngine()
    /// Register new engines here.
    static let all: [CleanupEngine] = [onboardLLM, appleFM, rules]
    /// v4: the onboard model (falls back to the rules until it is downloaded).
    static let defaultID = "onboard-llm"

    static func engine(id: String) -> CleanupEngine? { all.first { $0.id == id } }

    /// The engine chosen in Settings (the onboard model unless changed).
    static var selected: CleanupEngine {
        engine(id: Prefs.string(Prefs.cleanupEngine, default: defaultID)) ?? onboardLLM
    }

    /// v4 makes the onboard model the default once, even for people who had Apple Intelligence selected before.
    static func migrateToV4() {
        let key = "cleanupEngineMigratedV4"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        // Only switch to the onboard model once it is downloaded: otherwise cleanup would silently become rules-only.
        // Until then the old choice stays and the switch is retried on a later launch.
        guard ModelFiles.readyURL(for: LLMModel.selected) != nil else { return }
        UserDefaults.standard.set(defaultID, forKey: Prefs.cleanupEngine)
        UserDefaults.standard.set(true, forKey: key)
    }
}
