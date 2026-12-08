// Spoken self-corrections: "meet Monday no wait make that Tuesday" -> "meet Tuesday",
// "buy milk. scratch that. buy eggs" -> "buy eggs".

enum SelfCorrections {
    private enum Strength { case strong, needsPause, iMean, sorry }
    private struct Marker {
        let words: [String]
        let strength: Strength
    }

    private static let deletion: [[String]] = [["scratch", "that"], ["delete", "that"], ["strike", "that"]]

    /// Longest first. Weak markers only count when set off by a pause so normal speech is left alone.
    private static let replacement: [Marker] = [
        Marker(words: ["no", "wait", "make", "that"], strength: .strong),
        Marker(words: ["no", "wait", "i", "mean"], strength: .strong),
        Marker(words: ["actually", "make", "that"], strength: .needsPause),
        Marker(words: ["no", "wait"], strength: .strong),
        Marker(words: ["wait", "no"], strength: .needsPause),
        Marker(words: ["actually", "no"], strength: .needsPause),
        Marker(words: ["no", "actually"], strength: .needsPause),
        Marker(words: ["or", "rather"], strength: .needsPause),
        Marker(words: ["make", "that"], strength: .needsPause),
        Marker(words: ["i", "mean"], strength: .iMean),
        Marker(words: ["sorry"], strength: .sorry),
    ]

    private static let noWaitBlockers: Set<String> = ["there's", "theres", "is", "was", "be", "the", "a", "with", "no"]
    private static let iMeanBlockers: Set<String> = ["what", "you", "do", "don't", "didn't", "did", "does", "i", "said", "really", "if"]
    private static let sorryBlockers: Set<String> = [
        "i'm", "im", "am", "so", "very", "really", "be", "feel", "felt", "was", "were", "is", "are", "say", "said",
        "i", "we", "you", "they", "he", "she", "too", "it's", "not",
    ]
    private static let sorryNextBlockers: Set<String> = ["about", "for", "to", "but", "that", "i", "we"]

    /// Function words that only look capitalized because the recognizer started a sentence at the marker.
    private static let commonLowercase: Set<String> = [
        "the", "a", "an", "at", "on", "in", "to", "for", "with", "from", "by", "it", "we", "you", "they", "he",
        "she", "let's", "and", "but", "or", "make", "send", "call", "meet", "about", "around", "of", "this",
        "that", "my", "our", "your",
    ]

    static func apply(_ input: [Token]) -> [Token] {
        var t = input
        var i = 0
        var budget = 10_000
        while i < t.count, budget > 0 {
            budget -= 1
            if deletion.contains(where: { Match.words($0, t, i) }) {
                let start = clauseStart(t, before: i)
                t.removeSubrange(start..<(i + 2))
                i = start
                continue
            }
            if let m = replacementMarkerLength(t, at: i), let resume = replace(&t, markerAt: i, length: m) {
                i = resume
                continue
            }
            i += 1
        }
        return t
    }

    /// Start of the clause a marker at i refers to: the current sentence, or the previous one if the
    /// marker begins a new sentence.
    static func clauseStart(_ t: [Token], before i: Int) -> Int {
        guard i > 0 else { return 0 }
        var j = i - 1
        if t[j].endsSentence { j -= 1 }
        while j >= 0 && !t[j].endsSentence { j -= 1 }
        return j + 1
    }

    private static func replacementMarkerLength(_ t: [Token], at i: Int) -> Int? {
        guard i > 0 else { return nil }
        for m in replacement where Match.words(m.words, t, i) {
            let last = i + m.words.count - 1
            guard last + 1 < t.count else { continue }
            let prev = t[i - 1]
            let pause = prev.hasPause || t[last].hasPause
            switch m.strength {
            case .strong:
                if noWaitBlockers.contains(prev.key) && !pause { continue }
            case .needsPause:
                if !pause { continue }
            case .iMean:
                if prev.endsSentence || !prev.hasPause || iMeanBlockers.contains(prev.key) { continue }
            case .sorry:
                if !t[i].trail.contains(",") || !prev.hasPause || sorryBlockers.contains(prev.key)
                    || sorryNextBlockers.contains(t[i + 1].key) { continue }
            }
            return m.words.count
        }
        return nil
    }

    /// Replaces the corrected part of the clause before the marker with the words after it.
    /// Returns where to resume scanning, or nil if this is not a usable correction.
    private static func replace(_ t: inout [Token], markerAt i: Int, length m: Int) -> Int? {
        let start = clauseStart(t, before: i)
        var clause = Array(t[start..<i])
        guard !clause.isEmpty else { return nil }
        var end = i + m
        while end < t.count, !t[end].endsSentence { end += 1 }
        end = min(end + 1, t.count)
        var repl = Array(t[(i + m)..<end])
        guard !repl.isEmpty else { return nil }

        clause[clause.count - 1].trail = Punct.stripped(clause[clause.count - 1].trail)
        if commonLowercase.contains(repl[0].key) { repl[0].core = repl[0].core.lowercased() }

        let newClause: [Token]
        if let k = clause.lastIndex(where: { $0.key == repl[0].key }) {
            // "meet at 5 no wait at 6": restart from the repeated word.
            newClause = Array(clause[..<k]) + repl
        } else if repl.count == 1, let cls = WordClass.of(repl[0].key),
                  let k = clause.lastIndex(where: { WordClass.of($0.key) == cls }), k < clause.count - 1 {
            // "two coffees, make that three": swap the word of the same kind in place.
            var c = clause
            c[k].core = repl[0].core
            c[c.count - 1].trail += Punct.enders(repl[0].trail) + Punct.newlines(repl[0].trail)
            newClause = c
        } else if repl.count <= 3 {
            // Short fix replaces the last word: "meet Monday no wait Tuesday".
            newClause = Array(clause.dropLast()) + repl
        } else {
            // Long restatement replaces the whole clause.
            newClause = repl
        }
        t.replaceSubrange(start..<end, with: newClause)
        return start
    }
}

enum WordClass: Equatable {
    case weekday, month, number, timeOfDay

    private static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "yesterday"]
    private static let months: Set<String> = ["january", "february", "april", "june", "july", "august", "september", "october", "november", "december"]
    private static let numbers: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "fifteen", "twenty", "thirty", "forty", "fifty", "hundred", "thousand",
    ]
    private static let times: Set<String> = ["morning", "afternoon", "evening", "tonight", "noon", "midnight"]

    static func of(_ key: String) -> WordClass? {
        if weekdays.contains(key) { return .weekday }
        if months.contains(key) { return .month }
        if times.contains(key) { return .timeOfDay }
        if numbers.contains(key) { return .number }
        if let f = key.first, f.isNumber { return .number }
        return nil
    }
}
