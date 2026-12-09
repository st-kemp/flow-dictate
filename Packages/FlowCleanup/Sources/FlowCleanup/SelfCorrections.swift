// Spoken self-corrections: "meet Monday no wait make that Tuesday" -> "meet Tuesday",
// "buy milk. scratch that. buy eggs" -> "buy eggs".
//
// These rules are a safety net under the on-device model, so they are deliberately bounded: a
// correction only ever removes a small span (the corrected value, the last few words, or one
// clause), never a greeting, and never the whole message. When a correction can't be placed with
// confidence the text is left alone (the marker words are dropped only for unmistakable markers
// like "no wait").

enum SelfCorrections {
    /// Words before a mid-sentence replacement marker that may be corrected.
    static let replaceWindow = 8
    /// Words of the previous sentence that may be corrected when the marker starts a new sentence.
    static let sentenceWindow = 20
    /// Most words "scratch that" may remove when it lands on a clause start.
    static let scratchWindow = 16

    private enum Strength { case strong, medium, needsPause, actuallyMakeThat, makeThat, iMean, sorry, bareNo, bareActually, actuallyMaybe }
    private struct Marker {
        let words: [String]
        let strength: Strength
    }
    private struct Hit {
        var length: Int
        /// Only apply when the words after the marker clearly line up with words before it.
        var needsAlignment: Bool
        /// Unmistakable marker: if nothing can be aligned, drop the marker words and keep the rest.
        var dropMarkerIfUnsure: Bool
        /// Bare "no" / "actually": only when the words after it clearly restate the words before it.
        var strict: Bool = false
    }

    private static let deletion: [[String]] = [["scratch", "that"], ["delete", "that"], ["strike", "that"]]

    /// Longest first.
    private static let replacement: [Marker] = [
        Marker(words: ["no", "wait", "make", "that"], strength: .strong),
        Marker(words: ["no", "actually", "make", "that"], strength: .strong),
        Marker(words: ["no", "make", "that"], strength: .strong),
        Marker(words: ["no", "wait", "i", "mean"], strength: .strong),
        Marker(words: ["no", "wait"], strength: .strong),
        Marker(words: ["no", "weight"], strength: .strong),
        // Mishearing of "no wait" (Test Lab v4 corr-005, golden g121 "set the alarm for six no way seven").
        Marker(words: ["no", "way"], strength: .strong),
        Marker(words: ["no", "sorry"], strength: .medium),
        Marker(words: ["actually", "make", "that"], strength: .actuallyMakeThat),
        Marker(words: ["wait", "no"], strength: .medium),
        Marker(words: ["or", "actually", "no"], strength: .strong),
        Marker(words: ["actually", "no"], strength: .needsPause),
        Marker(words: ["no", "actually"], strength: .medium),
        Marker(words: ["or", "rather"], strength: .needsPause),
        Marker(words: ["make", "that"], strength: .makeThat),
        Marker(words: ["i", "mean"], strength: .iMean),
        Marker(words: ["sorry"], strength: .sorry),
        Marker(words: ["no"], strength: .bareNo),
        Marker(words: ["actually", "maybe"], strength: .actuallyMaybe),
        Marker(words: ["actually", "perhaps"], strength: .actuallyMaybe),
        Marker(words: ["actually"], strength: .bareActually),
    ]

    /// Verbs after "we should" in a restated suggestion: "actually maybe we should go to the German restaurant instead".
    private static let suggestionVerbs: Set<String> = [
        "go", "do", "try", "get", "meet", "have", "eat", "order", "pick", "use", "take", "visit", "make", "book", "see",
        "watch", "buy", "call", "move", "switch", "choose", "grab",
    ]
    private static let determiners: Set<String> = ["the", "a", "an", "my", "our", "your", "his", "her", "their", "this", "that"]

    /// Bare "no" is usually just "no": these before or after it keep it.
    private static let bareNoPrev: Set<String> = [
        "there's", "theres", "is", "was", "be", "the", "a", "with", "no", "said", "say", "says", "saying", "have", "has",
        "had", "are", "were", "there", "been", "answer", "means", "yes", "or", "and", "of", "almost", "absolutely",
        "definitely", "got", "get", "take", "takes", "know", "knew", "i", "we", "you", "they", "he", "she", "it", "oh",
        "by", "in", "for", "make", "made", "mean", "meant", "to", "just", "but", "so",
    ]
    private static let bareNoNext: Set<String> = [
        "one", "problem", "problems", "way", "longer", "more", "matter", "idea", "thanks", "doubt", "need", "big", "worries",
        "rush", "clue", "reason", "time", "chance", "less", "fewer", "sense", "good", "such", "other", "offense", "pressure",
        "comment", "kidding", "thank", "i", "we", "you", "it", "that", "not", "and", "but", "worry", "need", "longer",
        "matter", "deal", "excuse", "joke", "rain", "luck", "signal", "service", "power", "wifi", "money",
    ]
    private static let bareActuallyPrev: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "was", "is", "are", "were", "be", "been", "not", "really", "i'm",
        "it's", "that's", "we're", "you're", "they're", "i've", "do", "did", "does", "can", "could", "would", "will",
        "should", "to", "and", "but", "so", "or", "this", "that",
    ]
    private static let prepositions: Set<String> = ["at", "on", "in", "to", "for", "with", "from", "by", "near", "under", "behind"]

    private static let noWaitBlockers: Set<String> = ["there's", "theres", "is", "was", "be", "the", "a", "with", "no"]
    private static let iMeanBlockers: Set<String> = ["what", "you", "do", "don't", "didn't", "did", "does", "i", "said", "really", "if"]
    private static let sorryBlockers: Set<String> = [
        "i'm", "im", "am", "so", "very", "really", "be", "feel", "felt", "was", "were", "is", "are", "say", "said",
        "i", "we", "you", "they", "he", "she", "too", "it's", "not", "saying", "sincerely", "truly",
    ]
    private static let sorryNextBlockers: Set<String> = ["about", "for", "to", "but", "that", "i", "we", "if", "and"]
    /// "I'll actually make that cake": "actually make that" after these is a plain verb phrase.
    private static let modalBlockers: Set<String> = [
        "i", "i'll", "i'd", "we", "we'll", "you", "you'll", "they", "he", "she", "will", "can", "could", "would",
        "should", "to", "gonna", "might", "must", "let's", "did", "didn't", "never",
    ]
    /// "I need to scratch that itch": "scratch that" after these is a plain verb phrase.
    private static let scratchBlockers: Set<String> = [
        "to", "will", "can", "could", "would", "should", "i'll", "we'll", "gonna", "not", "don't", "didn't",
        "just", "please", "must", "might", "you", "i", "we", "they",
    ]

    /// Words that usually start a new clause; corrections and "scratch that" never reach past them.
    static let clauseStarters: Set<String> = [
        "i", "i'll", "i'm", "i'd", "i've", "we", "we'll", "we're", "we've", "we'd", "let's", "you", "you'll",
        "you're", "he", "he's", "she", "she's", "they", "they're", "it's", "there's", "please", "also", "so",
        "but", "and", "then", "actually", "maybe", "anyway",
    ]
    /// Function words: never treated as "the word being corrected" on their own.
    static let functionWords: Set<String> = [
        "the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "from", "by", "and", "or", "but", "so",
        "is", "are", "was", "were", "be", "it", "this", "that", "my", "your", "our", "his", "her", "their", "i",
        "we", "you", "they", "he", "she", "me", "us", "them", "if", "as", "just", "about", "around", "up",
    ]
    private static let softeners: Set<String> = ["just", "only", "actually", "maybe", "probably", "really", "like"]
    private static let greetings: Set<String> = ["hi", "hey", "hello", "dear", "yo", "hiya", "howdy"]
    private static let questionAux: Set<String> = ["can", "could", "would", "will", "do", "did", "does", "are", "is", "should"]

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
                if let resume = scratch(&t, at: i) {
                    i = resume
                } else {
                    i += 2
                }
                continue
            }
            if let hit = marker(t, at: i) {
                if i == 0 {
                    if hit.dropMarkerIfUnsure {
                        // A leading "no wait" has nothing to correct.
                        t.removeSubrange(0..<min(hit.length, t.count))
                        continue
                    }
                } else if let resume = correct(&t, markerAt: i, hit: hit) {
                    i = resume
                    continue
                }
            }
            i += 1
        }
        return t
    }

    // MARK: - Spans

    /// First index of the sentence (or line) that contains index i.
    static func sentenceStart(_ t: [Token], containing i: Int) -> Int {
        var j = i - 1
        while j >= 0 && !t[j].endsSentence { j -= 1 }
        return j + 1
    }

    /// Tokens of an opening greeting ("Hi Sarah", "Good morning everyone") that corrections must never remove.
    static func greetingFloor(_ t: [Token]) -> Int {
        guard let first = t.first else { return 0 }
        var n = 0
        if greetings.contains(first.key) {
            n = 1
        } else if first.key == "good", t.count > 1, ["morning", "afternoon", "evening"].contains(t[1].key) {
            n = 2
        } else {
            return 0
        }
        if n < t.count, !t[n - 1].endsSentence, !t[n - 1].hasPause {
            let next = t[n]
            if questionAux.contains(next.key) { return 0 } // "hey can you ..." is one clause
            if !functionWords.contains(next.key), !clauseStarters.contains(next.key), !softeners.contains(next.key),
               !["so", "um", "uh", "okay", "ok", "just", "quick"].contains(next.key) {
                n += 1
            }
        }
        return min(n, t.count)
    }

    /// The words after a marker, up to the end of their sentence (at most limit words).
    private static func repair(_ t: [Token], from s: Int, limit: Int = 6) -> [Token] {
        var out: [Token] = []
        var j = s
        while j < t.count, out.count < limit {
            out.append(t[j])
            if t[j].endsSentence { break }
            j += 1
        }
        return out
    }

    private static func lastIndex(_ t: [Token], in range: Range<Int>, _ pred: (Token) -> Bool) -> Int? {
        guard !range.isEmpty else { return nil }
        for k in range.reversed() where pred(t[k]) { return k }
        return nil
    }

    /// Where the words after a marker line up with the words before it: the first index to delete, or a value
    /// swapped in place ("about fifty of them actually make that sixty").
    private enum Alignment { case deleteFrom(Int), swapped(resume: Int) }

    private static func align(_ t: inout [Token], window: Range<Int>, markerAt i: Int, markerEnd mEnd: Int) -> Alignment? {
        let rep = repair(t, from: mEnd)
        guard let r0 = rep.first else { return nil }
        // 1. Restart from a repeated word: "meet at 5 no wait at 6", "seven no wait seven thirty".
        if let k = lastIndex(t, in: window, { $0.key == r0.key }) { return .deleteFrom(k) }
        // 2. Same kind of value: "for four no wait five people", "49 dollars no wait 59 dollars".
        if let cls = WordClass.of(r0.key), let k = lastIndex(t, in: window, { WordClass.of($0.key) == cls }) {
            let between = Array(t[(k + 1)..<i]).map(\.key)
            let after = rep.dropFirst().map(\.key)
            if between.isEmpty || Array(after.prefix(between.count)) == between {
                return .deleteFrom(k) // the repair restates the units: replace the whole value
            }
            if between.count <= 4 {
                // "two coffees, make that three" / "about fifty of them, actually make that sixty"
                t[k].core = r0.core
                if !r0.lead.isEmpty { t[k].lead = r0.lead }
                t[i - 1].trail = Punct.stripped(t[i - 1].trail) + Punct.enders(r0.trail) + Punct.newlines(r0.trail)
                t.removeSubrange(i..<(mEnd + 1))
                return .swapped(resume: window.lowerBound)
            }
        }
        // 4. Same ending, different middle: "turn left at the light no sorry right at the light".
        if let k = suffixAligned(t, window: window, rep: rep, markerAt: i) { return .deleteFrom(k) }
        // 3. A later content word lines up: "12 oak street no wait 14 oak street", "milk ... scratch that just milk".
        if rep.count > 1 {
            for j in 1..<min(3, rep.count) {
                if rep[j - 1].endsSentence { break }
                let key = rep[j].key
                guard !functionWords.contains(key), !clauseStarters.contains(key) else { continue }
                if let k = lastIndex(t, in: window, { $0.key == key }) {
                    let offset = rep[0..<j].filter { !softeners.contains($0.key) }.count
                    return .deleteFrom(max(window.lowerBound, k - offset))
                }
            }
        }
        return nil
    }

    /// Index to delete from when the repair ends with the same 2+ words as the text before the marker and differs only
    /// in the 1-3 words in front of them.
    private static func suffixAligned(_ t: [Token], window: Range<Int>, rep: [Token], markerAt i: Int) -> Int? {
        guard rep.count >= 3, rep.count < 6 || rep.last?.endsSentence == true else { return nil }
        let before = t[window].map(\.key)
        let after = rep.map(\.key)
        var c = 0
        while c < before.count, c < after.count, before[before.count - 1 - c] == after[after.count - 1 - c] { c += 1 }
        let core = after.count - c
        guard c >= 2, core >= 1, core <= 3 else { return nil }
        let k = i - c - core
        guard k >= window.lowerBound else { return nil }
        return k
    }

    /// For bare "no" / "actually": do the words after the marker restate what came before it?
    private static func restates(_ t: [Token], window: Range<Int>, markerAt i: Int, markerEnd mEnd: Int) -> Bool {
        let rep = repair(t, from: mEnd)
        guard let r0 = rep.first else { return false }
        let paused = t[i - 1].hasPause || t[mEnd - 1].hasPause
        // Same kind of value: "Monday, actually, Tuesday", "six am actually seven am".
        if let cls = WordClass.of(r0.key), lastIndex(t, in: window, { WordClass.of($0.key) == cls }) != nil { return true }
        if suffixAligned(t, window: window, rep: rep, markerAt: i) != nil { return true }
        for k in window where t[k].key == r0.key {
            if paused { return true }                                              // "option A, no, option B"
            guard rep.count > 1, k + 1 < i else { continue }
            let r1 = rep[1].key, b1 = t[k + 1].key
            if r1 == b1 { return true }                                            // "she's from spain actually she's from portugal"
            if let c = WordClass.of(r1), WordClass.of(b1) == c { return true }     // "it's tuesday actually it's wednesday"
            if let rl = rep.last?.key, rl == t[i - 1].key, rep.count >= 2 { return true } // "the blue folder no the green folder"
        }
        return false
    }

    // MARK: - Replacement markers

    private static func marker(_ t: [Token], at i: Int) -> Hit? {
        for m in replacement where Match.words(m.words, t, i) {
            let last = i + m.words.count - 1
            guard last + 1 < t.count else { continue }
            var length = m.words.count
            if t[last + 1].key == "actually", last + 2 < t.count { length += 1 } // "no wait, actually, ..."
            if i == 0 {
                if m.strength == .strong { return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: true) }
                continue
            }
            let prev = t[i - 1]
            let pause = prev.hasPause || t[last].hasPause
            switch m.strength {
            case .strong:
                if noWaitBlockers.contains(prev.key) && !pause { continue }
                return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: true)
            case .medium:
                if noWaitBlockers.contains(prev.key) && !pause { continue }
                return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: false)
            case .bareNo:
                if prev.endsSentence || bareNoPrev.contains(prev.key) || bareNoNext.contains(t[last + 1].key) { continue }
                return Hit(length: length, needsAlignment: true, dropMarkerIfUnsure: false, strict: true)
            case .actuallyMaybe:
                // Always a candidate; correct() applies it only when the replacement restates something before it.
                if prev.endsSentence { continue }
                return Hit(length: length, needsAlignment: true, dropMarkerIfUnsure: false, strict: false)
            case .bareActually:
                if prev.endsSentence || bareActuallyPrev.contains(prev.key) { continue }
                return Hit(length: length, needsAlignment: true, dropMarkerIfUnsure: false, strict: true)
            case .needsPause:
                if !pause { continue }
                return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: false)
            case .actuallyMakeThat:
                if !pause && modalBlockers.contains(prev.key) { continue }
                return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: true)
            case .makeThat:
                if pause { return Hit(length: length, needsAlignment: false, dropMarkerIfUnsure: false) }
                if modalBlockers.contains(prev.key) { continue }
                return Hit(length: length, needsAlignment: true, dropMarkerIfUnsure: false)
            case .iMean:
                if prev.endsSentence || iMeanBlockers.contains(prev.key) { continue }
                return Hit(length: length, needsAlignment: !prev.hasPause, dropMarkerIfUnsure: false)
            case .sorry:
                if prev.endsSentence || sorryBlockers.contains(prev.key) || sorryNextBlockers.contains(t[i + 1].key) { continue }
                let paused = t[i].trail.contains(",") && prev.hasPause
                return Hit(length: length, needsAlignment: !paused, dropMarkerIfUnsure: false)
            }
        }
        return nil
    }

    /// Applies a replacement marker at i. Returns where to resume scanning, or nil to leave it alone.
    private static func correct(_ t: inout [Token], markerAt i: Int, hit: Hit) -> Int? {
        let mEnd = i + hit.length
        guard mEnd < t.count else { return nil }
        let floor = greetingFloor(t)
        let s: Int
        if t[i - 1].endsSentence {
            // The marker starts a new sentence: it corrects the previous sentence.
            s = max(sentenceStart(t, containing: i - 1), floor, i - sentenceWindow)
        } else {
            s = max(sentenceStart(t, containing: i), floor, i - replaceWindow)
        }
        guard s < i else {
            if hit.dropMarkerIfUnsure { t.removeSubrange(i..<mEnd); return i }
            return nil
        }
        let window = s..<i
        let pauseBefore = t[i - 1].trail.contains(",")

        if hit.length == 2, t[i].key == "actually", ["maybe", "perhaps"].contains(t[i + 1].key) {
            return actuallyMaybe(&t, window: window, markerAt: i, markerEnd: mEnd)
        }

        if hit.strict, !restates(t, window: window, markerAt: i, markerEnd: mEnd) { return nil }

        // "maybe we could try the Italian place or actually no let's do the Thai place": the repair is a new suggestion
        // ("let's ..."), so the earlier suggestion that starts at "maybe" is dropped.
        if t[i].key == "or", t[mEnd].key == "let's" || t[mEnd].key == "lets",
           let k = lastIndex(t, in: max(sentenceStart(t, containing: i), floor)..<i, { $0.key == "maybe" }),
           k > max(sentenceStart(t, containing: i), floor) {
            t.removeSubrange(k..<mEnd)
            lowercaseCommon(&t, at: k)
            return window.lowerBound
        }
        if let a = align(&t, window: window, markerAt: i, markerEnd: mEnd) {
            switch a {
            case .swapped(let resume):
                return resume
            case .deleteFrom(let k):
                t.removeSubrange(k..<mEnd)
                lowercaseCommon(&t, at: k)
                return window.lowerBound
            }
        }
        if hit.needsAlignment { return nil }

        // "call me at home no wait on my cell": the repair restarts at a preposition; replace from the last one.
        if prepositions.contains(t[mEnd].key), let k = lastIndex(t, in: window, { prepositions.contains($0.key) }), k > window.lowerBound {
            t.removeSubrange(k..<mEnd)
            lowercaseCommon(&t, at: k)
            return window.lowerBound
        }

        // Nothing lines up. Swap just the last word when it is a content word and the repair is not a new clause:
        // "flying to Boston no wait Chicago on Friday". Otherwise keep everything and drop only an unmistakable marker.
        let last = t[i - 1]
        let r0 = t[mEnd]
        if !last.endsSentence, !functionWords.contains(last.key), !clauseStarters.contains(r0.key),
           !functionWords.contains(r0.key) {
            t.removeSubrange((i - 1)..<mEnd)
            let k = i - 1
            if pauseBefore, t[k].trail == ",", k + 1 < t.count, functionWords.contains(t[k + 1].key) {
                t[k].trail = "" // "Boston, no wait, Chicago, on Friday" -> "Chicago on Friday"
            }
            lowercaseCommon(&t, at: k)
            return window.lowerBound
        }
        if hit.dropMarkerIfUnsure {
            t.removeSubrange(i..<mEnd)
            return i
        }
        return nil
    }

    private static func lowercaseCommon(_ t: inout [Token], at k: Int) {
        guard k < t.count, k > 0, !t[k - 1].endsSentence else { return }
        if commonLowercase.contains(t[k].key) { t[k].core = t[k].core.lowercased() }
    }

    /// "X, actually maybe Y": the speaker offers Y in place of X.
    /// 1. Y restates a clause: "at the Italian place actually maybe we should go to the German restaurant instead"
    ///    -> "at the German restaurant". The words from the subject ("we") to the verb phrase's preposition, and a
    ///    trailing "instead", are dropped; the replacement must line up with the old phrase (same preposition before
    ///    it, or both start with a determiner).
    /// 2. Y is a value of the same kind: "dinner this Tuesday actually maybe Wednesday" -> "dinner Wednesday".
    private static func actuallyMaybe(_ t: inout [Token], window: Range<Int>, markerAt i: Int, markerEnd mEnd: Int) -> Int? {
        var end = mEnd
        while end < t.count, !t[end].endsSentence { end += 1 }
        let insteadAt: Int? = (mEnd..<end).first { t[$0].key == "instead" }

        // 1. Restated suggestion.
        var j = mEnd
        if j + 1 < end, ["we", "i", "let's", "lets"].contains(t[j].key), ["should", "could", "can", "shall"].contains(t[j + 1].key) {
            j += 2
            if j < end, suggestionVerbs.contains(t[j].key) {
                j += 1
                var newStart = j
                if j < end, prepositions.contains(t[j].key) { newStart = j + 1 }
                let newEnd = insteadAt ?? end
                if newStart < newEnd {
                    let before = i - 1
                    var oldStart: Int?
                    var keptPrep = false
                    for k in window.reversed() {
                        if prepositions.contains(t[k].key) { oldStart = k + 1; keptPrep = true; break }
                        if determiners.contains(t[k].key) { oldStart = k }
                    }
                    let newHasDet = determiners.contains(t[newStart].key)
                    let oldHasDet = oldStart.map { determiners.contains(t[$0].key) } ?? false
                    if let os = oldStart, os <= before, keptPrep || (newHasDet && oldHasDet) {
                        t.removeSubrange(os..<newStart)
                        let shift = newStart - os
                        if let ia = insteadAt {
                            let k = ia - shift
                            if k >= 0, k < t.count, t[k].key == "instead" {
                                let trail = t[k].trail
                                t.remove(at: k)
                                if k > 0, !trail.isEmpty, t[k - 1].trail.isEmpty { t[k - 1].trail = trail }
                            }
                        }
                        lowercaseCommon(&t, at: os)
                        return window.lowerBound
                    }
                }
            }
        }

        // 2. Same kind of value right after the marker.
        let r0 = t[mEnd]
        if let cls = WordClass.of(r0.key), let k = lastIndex(t, in: window, { WordClass.of($0.key) == cls }) {
            var start = k
            if start - 1 >= window.lowerBound, ["this", "next", "last"].contains(t[start - 1].key) { start -= 1 }
            t.removeSubrange(start..<mEnd)
            if start > 0, t[start - 1].trail.hasSuffix(",") { t[start - 1].trail = String(t[start - 1].trail.dropLast()) }
            lowercaseCommon(&t, at: start)
            return window.lowerBound
        }
        return nil
    }

    // MARK: - "scratch that"

    /// Applies "scratch that" at i. Returns where to resume, or nil to leave it alone.
    private static func scratch(_ t: inout [Token], at i: Int) -> Int? {
        let mEnd = i + 2
        if i == 0 {
            guard mEnd < t.count else { return nil }
            t.removeSubrange(0..<mEnd)
            return 0
        }
        let floor = greetingFloor(t)
        var start: Int?
        if t[i - 1].endsSentence {
            // "Buy milk. Scratch that." removes the previous sentence (or line).
            let s = max(sentenceStart(t, containing: i - 1), floor)
            if i - s <= sentenceWindow { start = s }
        } else {
            if scratchBlockers.contains(t[i - 1].key) { return nil }
            let ss = max(sentenceStart(t, containing: i), floor)
            var scratchCopy = t
            if ss < i, case .deleteFrom(let k)? = align(&scratchCopy, window: max(ss, i - replaceWindow)..<i, markerAt: i, markerEnd: mEnd) {
                start = k
            } else {
                // The nearest clause start: "thanks for the update i'll review it tomorrow scratch that".
                let lo = max(ss, i - scratchWindow)
                if lo < i {
                    for c in (lo..<i).reversed() where c == ss || clauseStarters.contains(t[c].key) {
                        var c = c
                        // "i also need to ..." starts at "i", not "also".
                        while c - 1 >= lo, !t[c - 1].endsSentence, clauseStarters.contains(t[c - 1].key) || questionAux.contains(t[c - 1].key) { c -= 1 }
                        if c == 1, greetings.contains(t[0].key), !t[0].endsSentence { c = 0 }
                        start = c
                        break
                    }
                }
            }
        }
        guard let s = start, s < i else { return nil }
        // Never wipe the whole message: "great job scratch that" keeps the words and drops the marker.
        if s == 0 && mEnd >= t.count {
            Edit.remove(&t, i..<mEnd)
            return t.count
        }
        Edit.remove(&t, s..<mEnd)
        if s < t.count { lowercaseCommon(&t, at: s) }
        return s
    }
}

enum WordClass: Equatable {
    case weekday, month, number, ordinal, timeOfDay

    static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "today", "tomorrow", "yesterday", "tonight"]
    static let months: Set<String> = ["january", "february", "april", "june", "july", "august", "september", "october", "november", "december"]
    static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "half", "dozen",
    ]
    static let ordinals: Set<String> = [
        "first", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh",
        "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth",
        "nineteenth", "twentieth", "thirtieth",
    ]
    private static let times: Set<String> = ["morning", "afternoon", "evening", "noon", "midnight"]

    static func of(_ key: String) -> WordClass? {
        if weekdays.contains(key) { return .weekday }
        if months.contains(key) { return .month }
        if times.contains(key) { return .timeOfDay }
        if numberWords.contains(key) { return .number }
        if ordinals.contains(key) { return .ordinal }
        if let f = key.first, f.isNumber {
            if ["st", "nd", "rd", "th"].contains(where: { key.hasSuffix($0) }) { return .ordinal }
            return .number
        }
        return nil
    }
}
