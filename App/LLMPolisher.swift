import Foundation
import FlowCleanup
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional polish with Apple's on-device Foundation Models (iOS 26+ with Apple Intelligence).
/// Returns nil whenever the model is missing, slow, errors, or its output fails validation.
enum LLMPolisher {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static func polish(_ text: String, timeout seconds: Double = 10) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable else { return nil }
            let candidate: String? = await withTaskGroup(of: String?.self) { group in
                group.addTask { await runModel(text) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let candidate else { return nil }
            return PolishValidator.accept(candidate, original: text)
        }
        #endif
        return nil
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func runModel(_ text: String) async -> String? {
        let instructions: String = PolishPrompt.instructions
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                to: PolishPrompt.prompt(for: text),
                options: GenerationOptions(temperature: 0)
            )
            return response.content
        } catch {
            return nil
        }
    }
    #endif
}
