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
    @Guide(description: "The whole cleaned-up dictation, every sentence kept, ready to paste. Never a summary. No labels, quotes or commentary.")
    var text: String
}
#endif

/// Apple Intelligence chunk size, chosen in Settings > Cleanup. Larger chunks give the model more of the message
/// at once, so it can judge the whole shape (lists, paragraphs, sign-off) instead of one piece at a time — at the
/// cost of slower, more variable cleanups. "Whole message" still splits a piece that overflows the model's context
/// window (polishPiece handles that), so it cannot hang the cleanup. Standard is the current default.
enum AppleChunkSize: String, CaseIterable {
    case standard, large, whole

    var title: String {
        switch self {
        case .standard: return "Standard (~130 words)"
        case .large: return "Large (~300 words)"
        case .whole: return "Whole message"
        }
    }

    /// (target, max) words for PolishChunker, or nil for a single chunk.
    var chunkWords: (target: Int, max: Int)? {
        switch self {
        case .standard: return (PolishChunker.defaultTarget, PolishChunker.defaultMax)
        case .large: return (300, 360)
        case .whole: return nil
        }
    }

    static var current: AppleChunkSize {
        AppleChunkSize(rawValue: Prefs.string(Prefs.appleChunkSize, default: standard.rawValue)) ?? .standard
    }
}

/// Apple Intelligence cleanup prompt, chosen in Settings > Cleanup. The default is the compact prompt
/// (lab winner runs 3–4, mean F1 0.966 over 30 cases); detailed v2 is the previous default, kept as a
/// choice, and variants 1–6 are Stephen's A/B-test prompts, used verbatim. Only applies when the engine is Apple Intelligence.
enum ApplePromptVariant: String, CaseIterable {
    case compact, detailedV2, strongLists, paragraphClarity, correctionMishearing, naturalFlow, explicitIntent, extendedLists

    var title: String {
        switch self {
        case .compact: return "Compact (default)"
        case .detailedV2: return "Detailed v2"
        case .strongLists: return "Strong list detection"
        case .paragraphClarity: return "Paragraph & clarity"
        case .correctionMishearing: return "Correction & mishearing"
        case .naturalFlow: return "Natural flow"
        case .explicitIntent: return "Explicit intent & lists"
        case .extendedLists: return "Extended lists"
        }
    }

    var instructions: String {
        switch self {
        case .compact: return PolishPrompt.variantCompact
        case .detailedV2: return PolishPrompt.instructions
        case .strongLists: return PolishPrompt.variantStrongLists
        case .paragraphClarity: return PolishPrompt.variantParagraphClarity
        case .correctionMishearing: return PolishPrompt.variantCorrectionMishearing
        case .naturalFlow: return PolishPrompt.variantNaturalFlow
        case .explicitIntent: return PolishPrompt.variantExplicitIntent
        case .extendedLists: return PolishPrompt.variantExtendedLists
        }
    }

    static var current: ApplePromptVariant {
        ApplePromptVariant(rawValue: Prefs.string(Prefs.applePromptVariant, default: compact.rawValue)) ?? .compact
    }
}

/// Main cleanup on iOS 26 with Apple Intelligence: Apple's on-device Foundation Model rewrites the RAW transcript
/// (fillers, self-corrections, punctuation, paragraphs, lists, tone).
///
/// Long dictation is split into paragraph-sized pieces (PolishChunker, ~130 words) and each piece is edited on its
/// own, in a fresh session, so the small model edits instead of summarizing and never fills its context window.
/// Every piece's output is checked against the rule-based cleanup of the same piece (PolishValidator); a piece that
/// fails, errors or times out uses the rules instead. Returns no text when no piece could use the model.
enum LLMPolisher {
    struct Result {
        let text: String?
        /// Short human-readable status for the result screen and the Test cleanup screen.
        let status: String
        /// The model's accepted output before PostPolish (nil when a piece fell back to the rules or failed).
        /// The Prompt Test Lab records this as the raw model output; production callers ignore it.
        /// No default here: a `let` with a default value can't be assigned again in an initializer,
        /// which is why the memberwise init never exposed `raw:` (builds #6/#7) and an explicit init
        /// assigning it failed too (build #8). The default lives on the init parameter instead.
        let raw: String?
        init(text: String?, status: String, raw: String? = nil) {
            self.text = text
            self.status = status
            self.raw = raw
        }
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

    /// Time allowed for one piece: longer pieces take longer to rewrite.
    static func timeout(for raw: String) -> Double {
        let words = Double(PolishChunker.wordCount(raw))
        return min(25, 8 + words * 0.08)
    }

    /// Runs one built-in variant. Production callers should pass
    /// `instructions: PromptChoice.current.instructions` instead, so a custom prompt selected in
    /// Settings is honoured; this overload exists for code that wants a specific built-in variant.
    /// The parameter is required (no default) so a bare polish() call can never silently ignore
    /// the active custom prompt.
    static func polish(raw: String, spokenCommands: Bool = true, style: WritingStyle = StyleStore.current,
                       vocabulary: [String] = [], variant: ApplePromptVariant) async -> Result {
        await polish(raw: raw, spokenCommands: spokenCommands, style: style, vocabulary: vocabulary,
                     instructions: variant.instructions)
    }

    /// The real implementation. `instructions` is the full system prompt handed to the model: a
    /// built-in variant's instructions, or a custom prompt's. Lab custom prompts and the active
    /// prompt (built-in or custom) both come through here, so every prompt runs the same chunking,
    /// validator and retry as production — lab results compare prompts, not code paths.
    static func polish(raw: String, spokenCommands: Bool = true, style: WritingStyle = StyleStore.current,
                       vocabulary: [String] = [], instructions: String) async -> Result {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable else { return Result(text: nil, status: availabilityDescription) }
            let size = AppleChunkSize.current
            let chunks: [String]
            if let words = size.chunkWords {
                chunks = PolishChunker.chunks(raw, target: words.target, max: words.max)
            } else {
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                chunks = text.isEmpty ? [] : [text]
            }
            guard !chunks.isEmpty else { return Result(text: nil, status: "Nothing to clean.") }

            var outputs: [String] = []
            var rawPieces: [String?] = []
            var aiParts = 0
            var problems: [String] = []
            var notes: [String] = []
            for (index, chunk) in chunks.enumerated() {
                let piece = await polishPiece(chunk, spokenCommands: spokenCommands, style: style, vocabulary: vocabulary,
                                              instructions: instructions, part: index + 1, of: chunks.count, depth: 0)
                rawPieces.append(piece.raw)
                if let text = piece.text {
                    outputs.append(text)
                    aiParts += 1
                    notes.append(piece.status)
                } else {
                    outputs.append(TextPipeline.rules(chunk, spokenPunctuation: spokenCommands, vocabulary: vocabulary))
                    problems.append(piece.status)
                }
            }
            guard aiParts > 0 else {
                return Result(text: nil, status: (problems.first ?? "Model failed") + ", used rules.")
            }
            let text = ChunkJoin.join(outputs.filter { !$0.isEmpty })
            // The raw model output is only meaningful when every piece used the model; a piece that fell
            // back to the rules has no model output, so the whole raw is nil then.
            let raw: String? = rawPieces.count == chunks.count && !rawPieces.contains(nil)
                ? ChunkJoin.join(rawPieces.compactMap { $0 }) : nil
            if chunks.count == 1 {
                return Result(text: text, status: "Apple Intelligence (\(style.title)): \(notes.first ?? "ok").", raw: raw)
            }
            var status = "Apple Intelligence (\(style.title)) cleaned \(aiParts) of \(chunks.count) parts"
            if let first = problems.first { status += "; rules for the rest (\(first))" }
            return Result(text: text, status: status + ".", raw: raw)
        }
        #endif
        return Result(text: nil, status: availabilityDescription)
    }

    #if canImport(FoundationModels)
    /// Runs the model on one input with a time limit.
    @available(iOS 26.0, *)
    private static func runTimed(_ input: String, spokenCommands: Bool, style: WritingStyle, instructions: String,
                                 part: Int, of parts: Int, seconds: Double) async -> Outcome {
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask { await runModel(input, spokenCommands: spokenCommands, style: style, instructions: instructions,
                                           part: part, of: parts) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
    }

    /// One piece through the model, validated. Splits the piece in two if it overflows the context window.
    /// If the answer is rejected, or still contains a spoken correction the rules already resolved ("no wait", "scratch
    /// that"), the model gets one more try on the rule-corrected text; after that the caller uses the rules.
    @available(iOS 26.0, *)
    private static func polishPiece(_ chunk: String, spokenCommands: Bool, style: WritingStyle, vocabulary: [String],
                                    instructions: String, part: Int, of parts: Int, depth: Int) async -> Result {
        let seconds = timeout(for: chunk)
        let outcome = await runTimed(chunk, spokenCommands: spokenCommands, style: style, instructions: instructions,
                                     part: part, of: parts, seconds: seconds)
        switch outcome {
        case .timedOut:
            return Result(text: nil, status: "model took longer than \(Int(seconds)) s")
        case .contextExceeded:
            let halves = PolishChunker.chunks(chunk, target: max(20, PolishChunker.wordCount(chunk) / 2),
                                              max: max(30, PolishChunker.wordCount(chunk) / 2 + 10))
            guard depth < 2, halves.count > 1 else { return Result(text: nil, status: "text too long for the model") }
            var texts: [String] = []
            for half in halves {
                let r = await polishPiece(half, spokenCommands: spokenCommands, style: style, vocabulary: vocabulary,
                                          instructions: instructions, part: part, of: parts, depth: depth + 1)
                texts.append(r.text ?? TextPipeline.rules(half, spokenPunctuation: spokenCommands, vocabulary: vocabulary))
            }
            return Result(text: texts.joined(separator: " "), status: "ok (split to fit)")
        case .failed(let message):
            return Result(text: nil, status: "model error: \(message)")
        case .text(let candidate):
            let reference = TextPipeline.rules(chunk, spokenPunctuation: spokenCommands, vocabulary: vocabulary)
            let verdict = PolishValidator.evaluate(candidate, original: chunk, reference: reference)
            var problem: String
            if let text = verdict.text {
                guard let residue = PolishValidator.correctionResidue(in: text, reference: reference) else {
                    return Result(text: text, status: verdict.reason, raw: text)
                }
                problem = "left \"\(residue)\" in the text"
            } else {
                problem = "output rejected: \(verdict.reason)"
            }
            guard !reference.isEmpty else { return Result(text: nil, status: "model " + problem) }
            // Second try, from the text with the corrections already applied.
            let again = await runTimed(reference, spokenCommands: spokenCommands, style: style, instructions: instructions,
                                       part: part, of: parts, seconds: seconds)
            if case .text(let second) = again {
                let v2 = PolishValidator.evaluate(second, original: reference, reference: reference)
                if let text = v2.text, PolishValidator.correctionResidue(in: text, reference: reference) == nil {
                    return Result(text: text, status: "ok on second try (first: " + problem + ")", raw: text)
                }
            }
            return Result(text: nil, status: "model " + problem + " (twice)")
        }
    }
    #endif

    private enum Outcome: Sendable {
        case text(String)
        case failed(String)
        case contextExceeded
        case timedOut
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private static func runModel(_ raw: String, spokenCommands: Bool, style: WritingStyle, instructions: String,
                                 part: Int, of parts: Int) async -> Outcome {
        // A fresh session per piece: no earlier text in the context window.
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                to: PolishPrompt.prompt(for: raw, spokenCommands: spokenCommands, part: part, of: parts, tone: style.toneInstruction),
                generating: CleanedDictation.self,
                options: GenerationOptions(temperature: 0)
            )
            return .text(response.content.text)
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error { return .contextExceeded }
            // Record the background rate limit for Diagnostics: the probe result is only meaningful if the
            // app was latched when the keyboard burst ran. Matched on the error string because the case
            // shape differs between the iOS 26 and iOS 27 error types.
            if AFMProbeState.isRateLimited(String(describing: error)) {
                AFMProbeState.recordRateLimited(String(describing: error).prefix(200).description)
            }
            return .failed(String(describing: error).prefix(120).description)
        } catch {
            // iOS 27 throws LanguageModelError, not GenerationError, so it lands here; the same
            // string match records its rate limit.
            if AFMProbeState.isRateLimited(String(describing: error)) {
                AFMProbeState.recordRateLimited(String(describing: error).prefix(200).description)
            }
            return .failed(String(describing: error).prefix(120).description)
        }
    }
    #endif
}
