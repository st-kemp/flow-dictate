// Rule-based cleanup for dictated text. Pure Swift (no Foundation/UIKit) so it is
// unit-testable anywhere, including Linux.

public struct CleanupOptions: Equatable, Sendable {
    public var removeFillers: Bool
    public var collapseRepeats: Bool
    public var applySelfCorrections: Bool
    public var spokenPunctuation: Bool
    public var ensureTerminalPunctuation: Bool
    /// Phone numbers, money, percentages, clock times and dates as digits.
    public var convertNumbers: Bool
    /// Words and names the user wants spelled and capitalized their way ("Stephen Kemp", "iPhone", "GitHub").
    /// Matching is per word and ignores case.
    public var vocabulary: [String]

    public init(
        removeFillers: Bool = true,
        collapseRepeats: Bool = true,
        applySelfCorrections: Bool = true,
        spokenPunctuation: Bool = true,
        ensureTerminalPunctuation: Bool = true,
        vocabulary: [String] = [],
        convertNumbers: Bool = true
    ) {
        self.convertNumbers = convertNumbers
        self.vocabulary = vocabulary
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
        if options.spokenPunctuation {
            tokens = SpokenPunctuation.apply(tokens)
            tokens = Addresses.apply(tokens)
            tokens = Lists.apply(tokens)
        }
        if options.removeFillers { tokens = Fillers.remove(tokens) }
        if options.applySelfCorrections { tokens = SelfCorrections.apply(tokens) }
        if options.collapseRepeats { tokens = Repeats.collapse(tokens) }
        if options.convertNumbers { tokens = Numbers.apply(tokens) }
        tokens = Places.apply(tokens)
        return Formatter.render(tokens, ensureTerminalPunctuation: options.ensureTerminalPunctuation,
                                vocabulary: Names.map(extra: options.vocabulary))
    }
}

// MARK: - Tokens

/// A word with the punctuation glued to it: lead + core + trail ("(hello," -> "(", "hello", ",").
struct Token: Equatable {
    var lead: String
    var core: String
    var trail: String
    /// Emails and URLs: rendered exactly as built (no capitalization).
    var verbatim: Bool = false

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
    /// Weekdays and months are always capitalized. "may" and "march" are left alone ("march" only after "in", "from"...).
    static let properNouns: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "april", "june", "july", "august", "september", "october", "november", "december",
    ]
    static let beforeMonth: Set<String> = ["in", "from", "to", "until", "since", "by", "early", "late", "mid", "of", "next", "last", "this", "through"]

    static func render(_ tokens: [Token], ensureTerminalPunctuation: Bool, vocabulary: [String: String] = [:]) -> String {
        var out = ""
        var capitalizeNext = true
        var prevKey = ""
        for token in tokens {
            var core = token.core
            let key = token.key
            if !token.verbatim {
                if key == "i" || key.hasPrefix("i'") || key.hasPrefix("i’") { core = "I" + core.dropFirst() }
                if properNouns.contains(key) || (key == "march" && beforeMonth.contains(prevKey)) { core = capitalizedFirst(core) }
                if let spelled = vocabulary[key] { core = spelled }
                if capitalizeNext { core = capitalizedFirst(core) }
            }
            let trail = normalized(token.trail)
            if !out.isEmpty, out.last != "\n" { out += " " }
            out += token.lead + core + trail
            capitalizeNext = trail.contains(where: { Punct.sentenceEnders.contains($0) || $0 == "\n" })
            prevKey = key
        }
        out = trimmed(out)
        if ensureTerminalPunctuation { out = terminated(out) }
        return out
    }

    static func isListLine(_ line: Substring) -> Bool {
        if line.hasPrefix("- ") { return true }
        let digits = line.prefix(while: { $0.isNumber })
        return !digits.isEmpty && line.dropFirst(digits.count).hasPrefix(". ")
    }

    /// Adds the final period (or question mark) unless the text ends a list, a line-per-item note or a sign-off.
    static func terminated(_ text: String) -> String {
        guard let last = text.last else { return text }
        var out = text
        if Punct.soft.contains(last) {
            out.removeLast()
            if out.last.map({ $0.isLetter || $0.isNumber }) != true { return out }
        } else if !(last.isLetter || last.isNumber || last == "%") {
            return out
        }
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        let lastLine = lines.last ?? Substring(out)
        if lines.count >= 2 {
            let prevLine = lines[lines.count - 2]
            if isListLine(lastLine) {
                // Match the other items: periods only if they have them.
                let others = lines.dropLast().filter { isListLine($0) }
                if let o = others.last, let e = o.last, Punct.sentenceEnders.contains(e) { return out + "." }
                return out
            }
            let words = lastLine.split(separator: " ").count
            if prevLine.last == ",", words <= 3 { return out }                   // "Best,\nStephen"
            if !prevLine.isEmpty, let e = prevLine.last, !Punct.sentenceEnders.contains(e), prevLine.last != ":" {
                return out                                                       // "Add eggs\nAdd milk\nAdd bread"
            }
        }
        return out + (isQuestion(lastSentence(of: out)) ? "?" : ".")
    }

    static func lastSentence(of text: String) -> Substring {
        var s = Substring(text)
        if let idx = text.lastIndex(where: { Punct.sentenceEnders.contains($0) || $0 == "\n" }) {
            s = text[text.index(after: idx)...]
        }
        return s
    }

    static let whWords: Set<String> = ["what", "when", "where", "who", "why", "how", "which"]
    static let whNext: Set<String> = ["is", "are", "was", "were", "do", "does", "did", "time", "can", "could", "would", "will", "should", "about", "if", "else", "happened", "happens", "kind", "much", "many", "long", "far", "often", "day"]
    static let auxWords: Set<String> = ["can", "could", "would", "will", "do", "does", "did", "is", "are", "was", "were", "should", "shall", "have", "has", "am", "isn't", "aren't", "don't", "doesn't", "didn't", "won't", "can't", "couldn't", "wouldn't", "shouldn't"]
    static let subjects: Set<String> = ["i", "you", "we", "they", "he", "she", "it", "there", "this", "that", "the", "anyone", "anybody", "everyone", "someone", "somebody", "your", "my", "our", "his", "her", "their"]

    /// "what time is the meeting", "can you send me the file", "do you like sushi or pizza".
    static func isQuestion(_ sentence: Substring) -> Bool {
        let words = sentence.split(separator: " ").map { w in
            String(w.lowercased().filter { $0.isLetter || $0 == "'" || $0 == "’" })
        }.filter { !$0.isEmpty }
        guard words.count >= 3 else { return false }
        var w = words
        if ["so", "and", "but", "okay", "ok", "also", "hey"].contains(w[0]) { w.removeFirst() }
        guard w.count >= 2 else { return false }
        if ["what's", "where's", "when's", "who's", "how's"].contains(w[0]) { return true }
        if whWords.contains(w[0]) { return whNext.contains(w[1]) }
        if auxWords.contains(w[0]) {
            // "Do the dishes" is an instruction; "Is the meeting at 3" is a question.
            if ["do", "does", "did", "have", "has", "don't", "doesn't", "didn't"].contains(w[0]) {
                return subjects.contains(w[1]) && !["the", "this", "that", "your", "my", "our", "his", "her", "their"].contains(w[1])
            }
            return subjects.contains(w[1])
        }
        return false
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

/// Capitalization for names the recognizer leaves lowercase when it isn't adding punctuation.
enum Names {
    /// First names that are not also everyday words (no "will", "mark", "bill", "grace", "rose", "hope", "pat").
    static let common: [String] = [
        "john", "mary", "sarah", "mike", "michael", "dave", "david", "jessica", "jennifer", "james", "robert", "emily",
        "chris", "christopher", "matt", "matthew", "daniel", "dan", "andrew", "andy", "joe", "joseph", "tom", "thomas",
        "steve", "steven", "stephen", "kevin", "brian", "jason", "jeff", "jeffrey", "ryan", "eric", "josh", "joshua",
        "nick", "nicholas", "alex", "alexander", "sam", "samuel", "ben", "benjamin", "adam", "peter", "paul", "mark's",
        "anna", "emma", "olivia", "sophia", "isabella", "ashley", "amanda", "melissa", "nicole", "stephanie", "rachel",
        "lauren", "megan", "hannah", "samantha", "katie", "kate", "katherine", "laura", "lisa", "karen", "susan",
        "linda", "patricia", "barbara", "elizabeth", "liz", "jen", "amy", "angela", "michelle", "kim", "kimberly",
        "heather", "julie", "julia", "maria", "carlos", "jose", "luis", "juan", "miguel", "ahmed", "ali", "raj",
        "priya", "wei", "chen", "jake", "luke", "jack", "tyler", "zach", "zachary", "nate", "nathan", "ethan",
        "mason", "logan", "owen", "henry", "oliver", "leo", "max", "tim", "timothy", "greg", "gregory", "scott",
        "jim", "jimmy", "bob", "rob", "richard", "rick", "ron", "donald", "frank", "larry", "gary", "jerry",
        "sue", "tina", "nancy", "diana", "carol", "sandra", "donna", "jenny", "jill", "beth", "erin", "molly",
        "mom", "dad",
    ].filter { !$0.contains("'") && $0 != "mom" && $0 != "dad" }

    /// lowercased word -> spelling, for built-in names and the user's vocabulary. Only vocabulary words that have
    /// capitals in them are used (an all-lowercase entry teaches the recognizer a word but needs no re-casing).
    static func map(extra: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for name in common { out[name] = String(name.prefix(1)).uppercased() + name.dropFirst() }
        for phrase in extra {
            for word in phrase.split(whereSeparator: { $0.isWhitespace }) {
                let w = String(word)
                guard w.contains(where: { $0.isUppercase }) else { continue }
                out[w.lowercased()] = w
            }
        }
        return out
    }
}
