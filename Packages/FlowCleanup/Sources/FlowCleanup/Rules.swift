// Spoken punctuation, filler removal and stutter collapsing.

enum SpokenPunctuation {
    static let commands: [(words: [String], mark: String)] = [
        (["new", "paragraph"], "\n\n"),
        (["new", "line"], "\n"),
        (["question", "mark"], "?"),
        (["exclamation", "point"], "!"),
        (["exclamation", "mark"], "!"),
        (["full", "stop"], "."),
        (["semicolon"], ";"),
        (["comma"], ","),
        (["period"], "."),
    ]

    /// "the period of time" is not a command.
    static let periodBlockers: Set<String> = [
        "the", "a", "an", "this", "that", "grace", "trial", "waiting", "time", "my", "your", "his", "her",
        "our", "their", "each", "per", "free", "same", "billing", "first", "second", "third", "last", "next",
    ]

    static func apply(_ input: [Token]) -> [Token] {
        var out: [Token] = []
        var i = 0
        while i < input.count {
            if let cmd = commands.first(where: { Match.words($0.words, input, i) }),
               !(cmd.words == ["period"] && (out.last.map { periodBlockers.contains($0.key) } ?? false)) {
                if !out.isEmpty {
                    let p = out.count - 1
                    if cmd.mark.first == "\n" {
                        out[p].trail += cmd.mark
                    } else {
                        out[p].trail = Punct.stripped(out[p].trail) + cmd.mark
                    }
                }
                i += cmd.words.count
                continue
            }
            out.append(input[i])
            i += 1
        }
        return out
    }
}

enum Fillers {
    static let simple: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "ahh", "hmm", "hm", "mm", "mmm"]

    /// Conservative: "like" / "you know" / "I mean" are only removed when set off by pauses (commas).
    static func remove(_ input: [Token]) -> [Token] {
        var t = input
        var i = 0
        while i < t.count {
            let key = t[i].key
            let atClauseStart = i == 0 || t[i - 1].endsSentence
            let afterPause = i == 0 || t[i - 1].hasPause
            if simple.contains(key) {
                Edit.remove(&t, i..<(i + 1))
                continue
            }
            if i + 1 < t.count {
                let next = t[i + 1]
                let nextPausesOrEnds = next.hasPause || i + 2 == t.count
                if key == "you", next.key == "know", afterPause, nextPausesOrEnds {
                    Edit.remove(&t, i..<(i + 2))
                    continue
                }
                if key == "i", next.key == "mean", atClauseStart, next.trail.contains(",") {
                    Edit.remove(&t, i..<(i + 2))
                    continue
                }
            }
            if key == "like", afterPause, t[i].trail.contains(",") {
                Edit.remove(&t, i..<(i + 1))
                continue
            }
            i += 1
        }
        return t
    }
}

enum Repeats {
    /// Words that are often repeated on purpose ("had had", "very very", "bye bye").
    static let intentional: Set<String> = [
        "had", "that", "very", "really", "so", "no", "bye", "ha", "haha", "yeah", "yes", "much", "many",
        "far", "more", "okay", "ok", "go", "knock", "tsk", "blah", "la", "na",
    ]

    static func collapse(_ input: [Token]) -> [Token] {
        var t = input
        // Cut-off stutters: "th- the" -> "the".
        var i = 0
        while i + 1 < t.count {
            if t[i].trail == "-", t[i + 1].key.count > t[i].key.count, t[i + 1].key.hasPrefix(t[i].key) {
                t[i + 1].lead = t[i].lead + t[i + 1].lead
                t.remove(at: i)
                continue
            }
            i += 1
        }
        // Repeated phrases of 3, 2 and 1 words: "I think I think" -> "I think", "I I I" -> "I".
        for n in [3, 2, 1] {
            var j = 0
            while j + 2 * n <= t.count {
                if isRepeat(t, at: j, length: n) {
                    let lead = t[j].lead
                    t.removeSubrange(j..<(j + n))
                    if t[j].lead.isEmpty { t[j].lead = lead }
                    continue
                }
                j += 1
            }
        }
        return t
    }

    static func isRepeat(_ t: [Token], at i: Int, length n: Int) -> Bool {
        for k in 0..<n {
            let a = t[i + k]
            let b = t[i + n + k]
            if a.key != b.key || a.endsSentence { return false }
            if a.core.allSatisfy({ $0.isNumber }) { return false } // "5 5 5" in phone numbers
        }
        if n == 1, intentional.contains(t[i].key) { return false }
        return true
    }
}
