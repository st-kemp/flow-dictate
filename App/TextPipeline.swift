import Foundation
import FlowCleanup

/// On-device model as the main cleaner (fed the raw transcript), rule-based cleanup as the fallback.
enum TextPipeline {
    struct Output {
        let text: String
        let usedAI: Bool
        /// What the rules alone produce (shown on the Test cleanup screen and in the raw/cleaned comparison).
        let rulesText: String
        let aiStatus: String
    }

    static func rules(_ raw: String, spokenPunctuation: Bool) -> String {
        var options = CleanupOptions()
        options.spokenPunctuation = spokenPunctuation
        return TextCleaner.clean(raw, options: options)
    }

    static func process(_ raw: String, aiPolish: Bool, spokenPunctuation: Bool) async -> Output {
        let ruleBased = rules(raw, spokenPunctuation: spokenPunctuation)
        guard aiPolish, !ruleBased.isEmpty else {
            return Output(text: ruleBased, usedAI: false, rulesText: ruleBased, aiStatus: aiPolish ? "Nothing to clean." : "AI cleanup is off.")
        }
        // The model gets the raw transcript, so rule mistakes can't compound.
        let result = await LLMPolisher.polish(raw: raw, spokenCommands: spokenPunctuation)
        guard let polished = result.text else {
            return Output(text: ruleBased, usedAI: false, rulesText: ruleBased, aiStatus: result.status)
        }
        return Output(text: polished, usedAI: true, rulesText: ruleBased, aiStatus: result.status)
    }
}
