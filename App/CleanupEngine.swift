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
}

struct CleanupRequest {
    let raw: String
    let spokenPunctuation: Bool
    let style: WritingStyle
}

/// A cleanup engine. The pipeline runs the preferred engine and falls back to "rules".
/// A later build adds an onboard open model ("onboard-llm") and an engine picker.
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
        let text = TextPipeline.rules(request.raw, spokenPunctuation: request.spokenPunctuation)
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
        let result = await LLMPolisher.polish(raw: request.raw, spokenCommands: request.spokenPunctuation, style: request.style)
        return EngineRun(engine: id, text: result.text, status: result.status, seconds: Date().timeIntervalSince(start))
    }
}

enum CleanupEngines {
    static let rules = RulesEngine()
    static let appleFM = AppleFoundationModelEngine()
    static let all: [CleanupEngine] = [rules, appleFM]

    static func engine(id: String) -> CleanupEngine? { all.first { $0.id == id } }
}
