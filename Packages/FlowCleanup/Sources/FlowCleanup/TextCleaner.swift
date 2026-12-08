// Rule-based cleanup for dictated text. Pure Swift (no Foundation/UIKit) so it is
// unit-testable anywhere, including Linux.

public struct CleanupOptions: Equatable, Sendable {
    public var removeFillers: Bool
    public var collapseRepeats: Bool
    public var applySelfCorrections: Bool
    public var spokenPunctuation: Bool
    public var ensureTerminalPunctuation: Bool

    public init(
        removeFillers: Bool = true,
        collapseRepeats: Bool = true,
        applySelfCorrections: Bool = true,
        spokenPunctuation: Bool = true,
        ensureTerminalPunctuation: Bool = true
    ) {
        self.removeFillers = removeFillers
        self.collapseRepeats = collapseRepeats
        self.applySelfCorrections = applySelfCorrections
        self.spokenPunctuation = spokenPunctuation
        self.ensureTerminalPunctuation = ensureTerminalPunctuation
    }
}

public enum TextCleaner {
    /// Cleans a raw transcript: spoken punctuation, fillers, self-corrections, stutters, formatting.
    public static func clean(_ raw: String, options: CleanupOptions = CleanupOptions()) -> String {
        var tokens = Tokenizer.tokenize(raw)
        if options.spokenPunctuation { tokens = SpokenPunctuation.apply(tokens) }
        if options.removeFillers { tokens = Fillers.remove(tokens) }
        if options.applySelfCorrections { tokens = SelfCorrections.apply(tokens) }
        if options.collapseRepeats { tokens = Repeats.collapse(tokens) }
        return Formatter.render(tokens, ensureTerminalPunctuation: options.ensureTerminalPunctuation)
    }
}

// MARK: - Tokens

/// A word with the punctuation glued to it: lead + core + trail ("(hello," -> "(", "hello", ",").
struct Token: Equatable {
    var lead: String
    var core: String
    var trail: String

    var key: String { core.lowercased() }
    var endsSentence: Bool { trail.contains(where: { Punct.sentenceEnders.contains($0) || $0 == "\n" }) }
    var hasPause: Bool { trail.contains(where: { Punct.pause.contains($0) }) }
}

enum Punct {
    static let sentenceEnders: Set<Character> = [".", "?", "!"]
    static let soft: Set<Character> = [",", ";", ":"]
    static let pause: Set<Character> = [",", ";", ":", ".", "?", "!", "\n", "—", "–"]

    /// Trail without sentence/soft punctuation (quotes, brackets and line breaks are kept).
    static func stripped(_ trail: String) -> String {
        trail.filter { !sentenceEnders.contains($0) && !soft.contains($0) }
    }
    static func enders(_ trail: String) -> String { trail.filter { sentenceEnders.contains($0) } }
    static func newlines(_ trail: String) -> String { trail.filter { $0 == "\n" } }
}

enum Match {
    static func words(_ words: [String], _ t: [Token], _ i: Int) -> Bool {
        guard i >= 0, i + words.count <= t.count else { return false }
        for (k, w) in words.enumerated() where t[i + k].key != w { return false }
        return true
    }
}

enum Tokenizer {
    static func tokenize(_ text: String) -> [Token] {
        var out: [Token] = []
        for piece in text.split(whereSeparator: { $0.isWhitespace }) {
            let chars = Array(piece)
            var s = 0
            var e = chars.count
            while s < e && !isWordChar(chars[s]) { s += 1 }
            while e > s && !isWordChar(chars[e - 1]) { e -= 1 }
            let core = String(chars[s..<e])
            if core.isEmpty {
                // Pure punctuation ("," or "-") sticks to the previous word.
                if !out.isEmpty { out[out.count - 1].trail += String(chars) }
                continue
            }
            out.append(Token(lead: String(chars[0..<s]), core: core, trail: String(chars[e..<chars.count])))
        }
        return out
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
}

enum Edit {
    /// Removes tokens[range]; sentence-ending punctuation or line breaks move to the previous token,
    /// and a comma pair around the removed words collapses ("I think, um, we" -> "I think we").
    static func remove(_ t: inout [Token], _ range: Range<Int>) {
        guard !range.isEmpty else { return }
        let lastTrail = t[range.upperBound - 1].trail
        t.removeSubrange(range)
        let p = range.lowerBound - 1
        guard p >= 0 else { return }
        let enders = Punct.enders(lastTrail)
        let breaks = Punct.newlines(lastTrail)
        if !enders.isEmpty || !breaks.isEmpty {
            if !t[p].endsSentence { t[p].trail = Punct.stripped(t[p].trail) + String(enders.prefix(1)) }
            t[p].trail += breaks
        } else if lastTrail.contains(","), t[p].trail.hasSuffix(",") {
            t[p].trail.removeLast()
        }
    }
}

// MARK: - Output formatting

enum Formatter {
    static func render(_ tokens: [Token], ensureTerminalPunctuation: Bool) -> String {
        var out = ""
        var capitalizeNext = true
        for token in tokens {
            var core = token.core
            let key = token.key
            if key == "i" || key.hasPrefix("i'") || key.hasPrefix("i’") { core = "I" + core.dropFirst() }
            if capitalizeNext { core = capitalizedFirst(core) }
            let trail = normalized(token.trail)
            if !out.isEmpty, out.last != "\n" { out += " " }
            out += token.lead + core + trail
            capitalizeNext = trail.contains(where: { Punct.sentenceEnders.contains($0) || $0 == "\n" })
        }
        out = trimmed(out)
        if ensureTerminalPunctuation, let last = out.last {
            if Punct.soft.contains(last) {
                out.removeLast()
                out += "."
            } else if last.isLetter || last.isNumber {
                out += "."
            }
        }
        return out
    }

    /// Collapses runs like ",." -> "." and ",," -> ",".
    static func normalized(_ trail: String) -> String {
        var result = ""
        for c in trail {
            let isMark = Punct.soft.contains(c) || Punct.sentenceEnders.contains(c)
            if isMark, let last = result.last, Punct.soft.contains(last) || Punct.sentenceEnders.contains(last) {
                if Punct.sentenceEnders.contains(c) && Punct.soft.contains(last) {
                    result.removeLast()
                    result.append(c)
                }
                continue
            }
            result.append(c)
        }
        return result
    }

    static func capitalizedFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.uppercased() + s.dropFirst()
    }

    static func trimmed(_ s: String) -> String {
        var sub = Substring(s)
        while let f = sub.first, f.isWhitespace { sub.removeFirst() }
        while let l = sub.last, l.isWhitespace { sub.removeLast() }
        return String(sub)
    }
}
