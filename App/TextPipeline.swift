import Foundation
import FlowCleanup

/// Rule-based cleanup, then an optional on-device LLM polish that falls back to the rules on any problem.
enum TextPipeline {
    struct Output {
        let text: String
        let usedAI: Bool
    }

    static func process(_ raw: String, aiPolish: Bool, spokenPunctuation: Bool) async -> Output {
        var options = CleanupOptions()
        options.spokenPunctuation = spokenPunctuation
        let ruleBased = TextCleaner.clean(raw, options: options)
        guard aiPolish, !ruleBased.isEmpty, let polished = await LLMPolisher.polish(ruleBased) else {
            return Output(text: ruleBased, usedAI: false)
        }
        return Output(text: polished, usedAI: true)
    }
}
