import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
import FlowCleanup

/// Apple Intelligence cleanup inside the keyboard extension process.
///
/// The app's own AFM calls are backgrounded (the app is backgrounded while the user dictates from the
/// keyboard) and get rateLimited after repeated use; the extension process counts as foreground for that
/// limiter (probe: 10/10 while the app was confirmed latched), so the real AFM cleanup runs here instead.
/// This mirrors LLMPolisher's production path — same prompt, same chunking, same validator, same PostPolish —
/// but with a 15 s hard timeout per model call (like the probe) and no app-side state. It never blocks insert:
/// any failure falls back to the rules text from the polish record.
///
/// The settings in force (prompt instructions, chunk size, style, spoken punctuation, vocabulary) ride in the
/// polish record the app wrote, because the keyboard extension cannot read the app's Prefs.
enum AFMExtensionPolish {
    /// One model call may take at most this long; a hung call falls back to the rules for that piece.
    static let timeoutSeconds: Double = 15

    struct Result {
        let text: String
        let usedAI: Bool
        let status: String
        /// Total polish time in milliseconds, for Diagnostics.
        let ms: Double
    }

    /// Polishes one handoff record. Never throws: on any failure the rules text is the outcome.
    static func polish(record: [String: Any]) async -> Result {
        let started = Date()
        let raw = record["raw"] as? String ?? ""
        let rulesText = record["rules"] as? String ?? ""
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return done(rulesText, usedAI: false, status: "Nothing to clean.", started: started)
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                return done(rulesText, usedAI: false, status: "Apple Intelligence model unavailable, used rules.", started: started)
            }
            return await polishWithModel(raw: raw, rulesText: rulesText, record: record, started: started)
        }
        #endif
        return done(rulesText, usedAI: false, status: "Needs iOS 26 with Apple Intelligence turned on, used rules.", started: started)
    }

    private static func done(_ text: String, usedAI: Bool, status: String, started: Date) -> Result {
        Result(text: text, usedAI: usedAI, status: status, ms: Date().timeIntervalSince(started) * 1000)
    }

    /// The rules-only cleanup of one piece, exactly as the app's RulesEngine does it (TextCleaner + PostPolish).
    private static func rulesReference(_ chunk: String, spokenCommands: Bool, vocabulary: [String]) -> String {
        var options = CleanupOptions()
        options.spokenPunctuation = spokenCommands
        options.vocabulary = vocabulary
        let cleaned = TextCleaner.clean(chunk, options: options)
        return PostPolish.finish(cleaned, paragraphs: true, fixQuestions: false)
    }

    /// Does the raw text contain a real question the recognizer marked, or a spoken "question mark"?
    private static func rawHasQuestion(_ raw: String) -> Bool {
        raw.contains("?") || raw.lowercased().contains("question mark")
    }

    #if canImport(FoundationModels)
    /// Guided generation keeps the model's answer to just the cleaned text (no "Sure, here's..." wrapper).
    @available(iOS 26.0, *)
    @Generable
    struct ExtensionCleanedDictation {
        @Guide(description: "The whole cleaned-up dictation, every sentence kept, ready to paste. Never a summary. No labels, quotes or commentary.")
        var text: String
    }

    /// Chunks the raw transcript per the user's chunk-size setting, polishes each piece, and joins them —
    /// the same shape as LLMPolisher.polish, with the 15 s per-call cap.
    @available(iOS 26.0, *)
    private static func polishWithModel(raw: String, rulesText: String, record: [String: Any], started: Date) async -> Result {
        let style = WritingStyle(rawValue: record["style"] as? String ?? "") ?? StyleStore.current
        let spoken = record["spoken"] as? Bool ?? true
        let instructions = record["instructions"] as? String ?? PolishPrompt.instructions
        let vocabulary = record["vocabulary"] as? [String] ?? []
        let chunks: [String]
        switch record["chunkSize"] as? String ?? "standard" {
        case "large":
            chunks = PolishChunker.chunks(raw, target: 300, max: 360)
        case "whole":
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            chunks = text.isEmpty ? [] : [text]
        default:
            chunks = PolishChunker.chunks(raw, target: PolishChunker.defaultTarget, max: PolishChunker.defaultMax)
        }
        guard !chunks.isEmpty else { return done(rulesText, usedAI: false, status: "Nothing to clean.", started: started) }

        var outputs: [String] = []
        var aiParts = 0
        var problems: [String] = []
        var notes: [String] = []
        for (index, chunk) in chunks.enumerated() {
            let piece = await polishPiece(chunk, instructions: instructions, spokenCommands: spoken, style: style,
                                          vocabulary: vocabulary, part: index + 1, of: chunks.count, depth: 0)
            if let text = piece.text {
                outputs.append(text)
                aiParts += 1
                notes.append(piece.status)
            } else {
                outputs.append(rulesReference(chunk, spokenCommands: spoken, vocabulary: vocabulary))
                problems.append(piece.status)
            }
        }
        guard aiParts > 0 else {
            return done(rulesText, usedAI: false, status: (problems.first ?? "Model failed") + ", used rules.", started: started)
        }
        var text = ChunkJoin.join(outputs.filter { !$0.isEmpty })
        text = PostPolish.finish(text, paragraphs: true, fixQuestions: !rawHasQuestion(raw))
        if chunks.count == 1 {
            return done(text, usedAI: true, status: "Apple Intelligence (\(style.title)): \(notes.first ?? "ok").", started: started)
        }
        var status = "Apple Intelligence (\(style.title)) cleaned \(aiParts) of \(chunks.count) parts"
        if let first = problems.first { status += "; rules for the rest (\(first))" }
        return done(text, usedAI: true, status: status + ".", started: started)
    }

    private struct PieceResult {
        let text: String?
        let status: String
    }

    private enum CallOutcome {
        case text(String)
        case failed(String)
        case contextExceeded
        case timedOut
    }

    /// One piece through the model, validated. Splits the piece in two if it overflows the context window.
    /// If the answer is rejected, or still contains a spoken correction the rules already resolved ("no wait",
    /// "scratch that"), the model gets one more try on the rule-corrected text; after that the caller uses the rules.
    @available(iOS 26.0, *)
    private static func polishPiece(_ chunk: String, instructions: String, spokenCommands: Bool, style: WritingStyle,
                                    vocabulary: [String], part: Int, of parts: Int, depth: Int) async -> PieceResult {
        let outcome = await runTimed(chunk, instructions: instructions, spokenCommands: spokenCommands, style: style,
                                     part: part, of: parts, seconds: timeoutSeconds)
        switch outcome {
        case .timedOut:
            return PieceResult(text: nil, status: "model took longer than \(Int(timeoutSeconds)) s")
        case .contextExceeded:
            let halves = PolishChunker.chunks(chunk, target: max(20, PolishChunker.wordCount(chunk) / 2),
                                              max: max(30, PolishChunker.wordCount(chunk) / 2 + 10))
            guard depth < 2, halves.count > 1 else { return PieceResult(text: nil, status: "text too long for the model") }
            var texts: [String] = []
            for half in halves {
                let r = await polishPiece(half, instructions: instructions, spokenCommands: spokenCommands, style: style,
                                          vocabulary: vocabulary, part: part, of: parts, depth: depth + 1)
                texts.append(r.text ?? rulesReference(half, spokenCommands: spokenCommands, vocabulary: vocabulary))
            }
            return PieceResult(text: texts.joined(separator: " "), status: "ok (split to fit)")
        case .failed(let message):
            return PieceResult(text: nil, status: "model error: \(message)")
        case .text(let candidate):
            let reference = rulesReference(chunk, spokenCommands: spokenCommands, vocabulary: vocabulary)
            let verdict = PolishValidator.evaluate(candidate, original: chunk, reference: reference)
            var problem: String
            if let text = verdict.text {
                guard let residue = PolishValidator.correctionResidue(in: text, reference: reference) else {
                    return PieceResult(text: text, status: verdict.reason)
                }
                problem = "left \"\(residue)\" in the text"
            } else {
                problem = "output rejected: \(verdict.reason)"
            }
            guard !reference.isEmpty else { return PieceResult(text: nil, status: "model " + problem) }
            // Second try, from the text with the corrections already applied.
            let again = await runTimed(reference, instructions: instructions, spokenCommands: spokenCommands, style: style,
                                       part: part, of: parts, seconds: timeoutSeconds)
            if case .text(let second) = again {
                let v2 = PolishValidator.evaluate(second, original: reference, reference: reference)
                if let text = v2.text, PolishValidator.correctionResidue(in: text, reference: reference) == nil {
                    return PieceResult(text: text, status: "ok on second try (first: " + problem + ")")
                }
            }
            return PieceResult(text: nil, status: "model " + problem + " (twice)")
        }
    }

    /// Runs the model on one input with a time limit.
    @available(iOS 26.0, *)
    private static func runTimed(_ input: String, instructions: String, spokenCommands: Bool, style: WritingStyle,
                                 part: Int, of parts: Int, seconds: Double) async -> CallOutcome {
        await withTaskGroup(of: CallOutcome.self) { group in
            group.addTask { await runModel(input, instructions: instructions, spokenCommands: spokenCommands, style: style, part: part, of: parts) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
    }

    /// One model call in a fresh session: no earlier text in the context window.
    @available(iOS 26.0, *)
    private static func runModel(_ raw: String, instructions: String, spokenCommands: Bool, style: WritingStyle,
                                 part: Int, of parts: Int) async -> CallOutcome {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                to: PolishPrompt.prompt(for: raw, spokenCommands: spokenCommands, part: part, of: parts, tone: style.toneInstruction),
                generating: ExtensionCleanedDictation.self,
                options: GenerationOptions(temperature: 0)
            )
            return .text(response.content.text)
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error { return .contextExceeded }
            return .failed(String(describing: error).prefix(120).description)
        } catch {
            return .failed(String(describing: error).prefix(120).description)
        }
    }
    #endif
}
