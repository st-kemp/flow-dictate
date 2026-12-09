// Joins Apple Speech results into one transcript across pauses and recognition restarts.
//
// Since iOS 18, on-device SFSpeechRecognizer splits long dictation into utterances at natural pauses. Each new
// utterance starts a fresh bestTranscription, and the task's final result only holds the LAST utterance, so code that
// keeps only result.bestTranscription.formattedString loses everything said before the last pause. Older iOS (and
// server recognition) instead report the whole task so far in every result. This accumulator handles both: it commits
// an utterance when the recognizer marks it finished (speechRecognitionMetadata or segment confidence on the result),
// when a task ends, or when a new partial is clearly a restart (much shorter and not a continuation), and it strips the
// already-committed text when a result replays it cumulatively.

public struct TranscriptAccumulator: Sendable {
    /// Utterances already committed, in order.
    public private(set) var segments: [String] = []
    /// Best guess for the utterance in progress.
    public private(set) var current = ""
    /// Utterances committed during the current recognition task (for detecting cumulative replays).
    private var taskCommitted: [String] = []

    public init() {}

    /// Everything heard so far.
    public var text: String {
        (segments + [current]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public var wordCount: Int { Self.normWords(text).count }

    /// Call when a new recognition task starts (after one ended on its own). Keeps all text.
    public mutating func beginTask() {
        commitCurrent()
        taskCommitted = []
    }

    /// Call when the task failed or the caller gives up waiting for a final result.
    public mutating func finish() {
        commitCurrent()
    }

    /// Feed one recognition result.
    /// - Parameters:
    ///   - text: result.bestTranscription.formattedString
    ///   - utteranceEnded: the recognizer marked this result as the end of an utterance
    ///     (speechRecognitionMetadata != nil, or segment confidences > 0)
    ///   - isFinal: result.isFinal (the task is done)
    public mutating func update(_ text: String, utteranceEnded: Bool = false, isFinal: Bool = false) {
        var incoming = Self.trimmed(text)
        let baseWords = Self.normWords(taskCommitted.joined(separator: " "))
        if !baseWords.isEmpty, !incoming.isEmpty {
            let inWords = Self.normWords(incoming)
            if Self.isCumulative(inWords, base: baseWords) {
                // Whole task replayed (older iOS / server): keep only the part after what is committed.
                incoming = Self.dropLeadingWords(incoming, count: baseWords.count)
            } else if current.isEmpty, (isFinal || utteranceEnded), Self.endsWith(baseWords, inWords) {
                // Final result repeating the utterance that was just committed.
                return
            }
        }

        if !incoming.isEmpty {
            if !current.isEmpty, Self.looksLikeRestart(from: current, to: incoming) {
                commitCurrent()
            }
            current = incoming
        }
        if utteranceEnded || isFinal {
            commitCurrent()
        }
    }

    private mutating func commitCurrent() {
        let c = Self.trimmed(current)
        current = ""
        guard !c.isEmpty else { return }
        segments.append(c)
        taskCommitted.append(c)
    }

    // MARK: - Heuristics

    /// The new partial is a new utterance rather than a revision of the current one:
    /// it is shorter and does not start the way the current one does.
    static func looksLikeRestart(from old: String, to new: String) -> Bool {
        let o = normWords(old), n = normWords(new)
        guard !o.isEmpty, !n.isEmpty else { return false }
        let shared = zip(o, n).prefix { $0 == $1 }.count
        if n.count >= o.count { return false }
        // Clearly shorter (lost 2+ words, or less than half) with no shared start.
        if shared == 0 && (n.count + 2 <= o.count || n.count * 2 < o.count) { return true }
        // Big drop that keeps at most one word in common at the start ("I" ... "I").
        if o.count >= 6 && n.count * 3 < o.count && shared <= 1 { return true }
        return false
    }

    /// Incoming words begin with all of the committed words. Exact on purpose: a fuzzy match would swallow a new
    /// utterance that happens to start like the last one ("This is item two..." after "This is item one...").
    /// A missed replay at worst duplicates text; it never loses any.
    static func isCumulative(_ words: [String], base: [String]) -> Bool {
        guard words.count >= base.count else { return false }
        return Array(words.prefix(base.count)) == base
    }

    static func endsWith(_ base: [String], _ words: [String]) -> Bool {
        guard !words.isEmpty, words.count <= base.count else { return false }
        return Array(base.suffix(words.count)) == words
    }

    /// Drops the first count words (by normalized word), keeping the rest's formatting.
    static func dropLeadingWords(_ s: String, count: Int) -> String {
        let tokens = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var seen = 0
        var index = 0
        while index < tokens.count, seen < count {
            seen += normWords(tokens[index]).count
            index += 1
        }
        return tokens[index...].joined(separator: " ")
    }

    static func normWords(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for c in s.lowercased() {
            if c.isLetter || c.isNumber || c == "'" || c == "’" {
                if c.isLetter || c.isNumber { cur.append(c) }
            } else if !cur.isEmpty {
                out.append(cur)
                cur = ""
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func trimmed(_ s: String) -> String {
        Formatter.trimmed(s)
    }
}
