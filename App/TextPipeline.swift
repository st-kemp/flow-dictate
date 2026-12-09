import Foundation
import FlowCleanup

/// Preferred engine (on-device model) as the main cleaner, fed the raw transcript; rules as the fallback.
enum TextPipeline {
    struct Output {
        let text: String
        /// Id of the engine whose text is used ("apple-fm", "onboard-llm" later, or "rules").
        let engine: String
        /// Every engine that ran, in order (the rules always run: they are the fallback and the reference).
        let runs: [EngineRun]
        let rulesText: String
        let aiStatus: String
        var usedAI: Bool { engine != CleanupEngines.rules.id }
    }

    static func rules(_ raw: String, spokenPunctuation: Bool, vocabulary: [String] = []) -> String {
        var options = CleanupOptions()
        options.spokenPunctuation = spokenPunctuation
        options.vocabulary = vocabulary
        return TextCleaner.clean(raw, options: options)
    }

    /// Does the raw text contain a real question the recognizer marked, or a spoken "question mark"?
    static func rawHasQuestion(_ raw: String) -> Bool {
        raw.contains("?") || raw.lowercased().contains("question mark")
    }

    static func process(_ raw: String, aiPolish: Bool, spokenPunctuation: Bool,
                        style: WritingStyle = StyleStore.current,
                        vocabulary: [String] = Prefs.vocabularyWords,
                        preferred: CleanupEngine = CleanupEngines.selected,
                        runAllEngines: Bool = false) async -> Output {
        let request = CleanupRequest(raw: raw, spokenPunctuation: spokenPunctuation, style: style, vocabulary: vocabulary)
        let rulesRun = await CleanupEngines.rules.clean(request)
        let ruleBased = rulesRun.text ?? ""
        // Test Lab: every model engine runs (one after the other, so they don't compete for memory) and is exported;
        // the selected one still decides the text shown.
        if runAllEngines, !ruleBased.isEmpty {
            var runs = [rulesRun]
            for engine in CleanupEngines.all where engine.id != CleanupEngines.rules.id {
                runs.append(await engine.clean(request))
            }
            let chosen: EngineRun? = aiPolish ? runs.first(where: { $0.engine == preferred.id && !($0.text ?? "").isEmpty }) : nil
            if let chosen, let text = chosen.text {
                return Output(text: text, engine: chosen.engine, runs: runs, rulesText: ruleBased, aiStatus: chosen.status)
            }
            let status = aiPolish ? (runs.first(where: { $0.engine == preferred.id })?.status ?? "Rules only.") : "AI cleanup is off."
            return Output(text: ruleBased, engine: rulesRun.engine, runs: runs, rulesText: ruleBased, aiStatus: status)
        }
        guard aiPolish, !ruleBased.isEmpty, preferred.id != CleanupEngines.rules.id else {
            return Output(text: ruleBased, engine: rulesRun.engine, runs: [rulesRun], rulesText: ruleBased,
                          aiStatus: aiPolish ? (ruleBased.isEmpty ? "Nothing to clean." : "Rules only.") : "AI cleanup is off.")
        }
        // Apple FM gets the raw transcript; the onboard model gets the rules output (the eval's hybrid order).
        let run = await preferred.clean(request)
        guard let polished = run.text, !polished.isEmpty else {
            return Output(text: ruleBased, engine: rulesRun.engine, runs: [rulesRun, run], rulesText: ruleBased,
                          aiStatus: run.status)
        }
        return Output(text: polished, engine: run.engine, runs: [rulesRun, run], rulesText: ruleBased, aiStatus: run.status)
    }
}
