import Foundation
import FlowCleanup
#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(FoundationModels)
/// Guided generation keeps the model's answer to just the cleaned text (no "Sure, here's..." wrapper).
@available(iOS 26.0, *)
@Generable
struct CleanedDictation {
    @Guide(description: "Only the cleaned-up dictation text, ready to paste. No labels, quotes or commentary.")
    var text: String
}
#endif

/// Main cleanup on iOS 26 with Apple Intelligence: Apple's on-device Foundation Model rewrites the RAW transcript
/// (fillers, self-corrections, punctuation, paragraphs, lists). Returns no text whenever the model is missing,
/// slow, errors, or its output fails PolishValidator; the caller then uses the rule-based cleanup.
enum LLMPolisher {
    struct Result {
        let text: String?
        /// Short human-readable status for the Test cleanup screen.
        let status: String
    }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static var availabilityDescription: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "On-device model available."
            case .unavailable(let reason): return "Apple Intelligence model unavailable (\(String(describing: reason)))."
            }
        }
        #endif
        return "Needs iOS 26 with Apple Intelligence turned on. Rule-based cleanup is used otherwise."
    }

    /// Time allowed for one cleanup: longer dictation takes longer to rewrite.
    static func timeout(for raw: String) -> Double {
        let words = Double(raw.split(whereSeparator: { $0.isWhitespace }).count)
        return min(25, 8 + words * 0.05)
    }

    static func polish(raw: String, spokenCommands: Bool = true) async -> Result {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable else { return Result(text: nil, status: availabilityDescription) }
            let seconds = timeout(for: raw)
            let outcome: Outcome = await withTaskGroup(of: Outcome.self) { group in
                group.addTask { await runModel(raw, spokenCommands: spokenCommands) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    return .timedOut
                }
                let first = await group.next() ?? .timedOut
                group.cancelAll()
                return first
            }
            switch outcome {
            case .timedOut:
                return Result(text: nil, status: "Model took longer than \(Int(seconds)) s, used rules.")
            case .failed(let message):
                return Result(text: nil, status: "Model error (\(message)), used rules.")
            case .text(let candidate):
                let verdict = PolishValidator.evaluate(candidate, original: raw)
                if let text = verdict.text { return Result(text: text, status: "Apple Intelligence: \(verdict.reason).") }
                return Result(text: nil, status: "Model output rejected (\(verdict.reason)), used rules.")
            }
        }
        #endif
        return Result(text: nil, status: availabilityDescription)
    }

    private enum Outcome: Sendable {
        case text(String)
        case failed(String)
        case timedOut
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func runModel(_ raw: String, spokenCommands: Bool) async -> Outcome {
        let session = LanguageModelSession(instructions: PolishPrompt.instructions)
        do {
            let response = try await session.respond(
                to: PolishPrompt.prompt(for: raw, spokenCommands: spokenCommands),
                generating: CleanedDictation.self,
                options: GenerationOptions(temperature: 0)
            )
            return .text(response.content.text)
        } catch {
            return .failed(String(describing: error).prefix(120).description)
        }
    }
    #endif
}
