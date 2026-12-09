// Guardrail for the onboard LLM (port of flowdictate-evals tools/guard.py, the "+guard" rows of the eval):
// fall back to the rules output when the model summarised, hallucinated or rambled.

public enum OutputGuard {
    public enum Verdict: Equatable, Sendable {
        case ok
        case rejected(String)

        public var isOK: Bool { self == .ok }
        public var reason: String {
            if case .rejected(let r) = self { return r }
            return "ok"
        }
    }

    static let numberWords: Set<String> = Set(("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen " +
        "seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand first second third " +
        "fourth fifth dollars dollar cents percent oclock am pm at dot slash dash underscore").split(separator: " ").map(String.init))

    /// Same normalisation as the eval's flowscore.norm: lowercase, punctuation to spaces, apostrophes dropped.
    public static func normWords(_ s: String) -> [String] {
        var out = ""
        for ch in s.lowercased() {
            if ch == "'" || ch == "’" { continue }
            if ch.isLetter || ch.isNumber || ch == "_" { out.append(ch) } else { out.append(" ") }
        }
        return out.split(separator: " ").map(String.init)
    }

    /// raw = transcript, output = LLM text, rules = FlowCleanup text (the conservative reference).
    public static func check(raw: String, output: String, rules: String) -> Verdict {
        let o = normWords(output), r = normWords(rules)
        let w = Set(normWords(raw))
        if o.isEmpty { return .rejected("empty") }
        if r.count >= 8, Double(o.count) < 0.6 * Double(r.count) { return .rejected("dropped_content") }
        if Double(o.count) > 1.6 * Double(max(r.count, 4)) + 4 { return .rejected("too_long") }
        let novel = o.filter { x in
            !w.contains(x) && !x.allSatisfy(\.isNumber) && !numberWords.contains(x) && !isOrdinalDigits(x) && !x.contains("@")
        }
        if o.count >= 4, Double(novel.count) / Double(o.count) > 0.35 { return .rejected("novel_words") }
        return .ok
    }

    /// Question / hedge openers the model tends to swap ("how does 8:30 sound" -> "how about 8:30").
    static let rewordPhrases = ["how does", "how do", "how did", "how is", "how are", "how about", "how was", "what about",
                                "can you", "could you", "would you", "will you", "do you", "does that", "is that", "are you",
                                "let me know", "i was wondering", "i think", "i guess", "maybe we", "we should", "let us", "lets"]

    /// Guard v3 (word retention, new numbers, dropped names, at most one added word, kept line breaks) plus wording locks: rejects the model's text when
    /// - it keeps a spoken correction phrase that the rules resolved ("actually maybe"), or
    /// - it swaps a question/hedge opener that the rules kept ("how does" -> "how about"), or
    /// - it drops a question mark that the rules put in.
    /// Used by the onboard-llm engine; falls back to the rules text.
    public static func checkWording(raw: String, output: String, rules: String) -> Verdict {
        let base = checkV3(raw: raw, output: output, rules: rules)
        if !base.isOK { return base }
        if let residue = PolishValidator.correctionResidue(in: output, reference: rules) {
            return .rejected("correction_residue:" + residue)
        }
        let o = " " + normWords(output).joined(separator: " ") + " "
        let r = " " + normWords(rules).joined(separator: " ") + " "
        for phrase in rewordPhrases where r.contains(" " + phrase + " ") && !o.contains(" " + phrase + " ") {
            return .rejected("reworded:" + phrase)
        }
        if rules.contains("?"), !output.contains("?") { return .rejected("lost_question_mark") }
        return .ok
    }

    static func isOrdinalDigits(_ x: String) -> Bool {
        let digits = x.prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return false }
        let rest = x.dropFirst(digits.count)
        return rest.isEmpty || ["st", "nd", "rd", "th"].contains(String(rest))
    }

    /// The eval's clean_output: strips a "Text:" style label, code fences and wrapping quotes.
    public static func cleanOutput(_ text: String) -> String {
        var t = text.trimmingWhitespace()
        if t.hasPrefix("```") { t = String(t.drop(while: { $0 == "`" })).trimmingWhitespace(); while t.hasSuffix("`") { t.removeLast() }; t = t.trimmingWhitespace() }
        for p in ["Text:", "Cleaned text:", "Output:", "Transcript:"] where t.lowercased().hasPrefix(p.lowercased()) {
            t = String(t.dropFirst(p.count)).trimmingWhitespace()
        }
        if t.count > 2, t.first == "\"", t.last == "\"", !t.dropFirst().dropLast().contains("\"") {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }
}

extension String {
    func trimmingWhitespace() -> String {
        var s = Substring(self)
        while let f = s.first, f.isWhitespace { s.removeFirst() }
        while let l = s.last, l.isWhitespace { s.removeLast() }
        return String(s)
    }
}
