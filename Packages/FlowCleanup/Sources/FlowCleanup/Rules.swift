// Spoken punctuation, list commands, spoken email/web addresses, filler removal and stutter collapsing.

enum SpokenPunctuation {
    static let commands: [(words: [String], mark: String)] = [
        (["new", "paragraph"], "\n\n"),
        (["next", "paragraph"], "\n\n"),
        (["new", "line"], "\n"),
        (["question", "mark"], "?"),
        (["exclamation", "point"], "!"),
        (["exclamation", "mark"], "!"),
        (["full", "stop"], "."),
        (["dot", "dot", "dot"], "..."),
        (["semicolon"], ";"),
        (["colon"], ":"),
        (["comma"], ","),
        (["period"], "."),
    ]

    /// "the period of time" is not a command.
    static let periodBlockers: Set<String> = [
        "the", "a", "an", "this", "that", "grace", "trial", "waiting", "time", "my", "your", "his", "her",
        "our", "their", "each", "per", "free", "same", "billing", "first", "second", "third", "last", "next",
    ]
    /// "the new line of products", "a new paragraph", "a full stop", "the comma splice": a determiner right before
    /// a command word means the words are meant literally.
    static let literalBlockers: Set<String> = ["the", "a", "an", "this", "that", "our", "my", "your", "his", "her", "their", "another", "each", "every"]
    static let quoteOpen: [[String]] = [["open", "quote"], ["begin", "quote"], ["quote", "unquote"]]
    static let quoteClose: [[String]] = [["close", "quote"], ["end", "quote"], ["unquote"]]
    /// "a colon cleanse", "the colon": only a command after an ordinary word.
    static let colonBlockers: Set<String> = ["the", "a", "an", "my", "your", "his", "her", "their", "our"]

    static func apply(_ input: [Token]) -> [Token] {
        var out: [Token] = []
        var i = 0
        var openQuote = false
        var pendingLead = ""
        while i < input.count {
            // open quote ... close quote -> "..."
            if let q = quoteOpen.first(where: { Match.words($0, input, i) }), q != ["quote", "unquote"],
               quoteClose.contains(where: { c in (i + q.count..<input.count).contains { Match.words(c, input, $0) } }) {
                pendingLead += "\""; openQuote = true; i += q.count; continue
            }
            if openQuote, let c = quoteClose.first(where: { Match.words($0, input, i) }), let p = out.indices.last {
                out[p].trail = Punct.stripped(out[p].trail) + "\""; openQuote = false; i += c.count; continue
            }
            if let cmd = commands.first(where: { Match.words($0.words, input, i) }),
               !(literalBlockers.contains(out.last?.key ?? "") && cmd.words != ["period"] && cmd.words != ["colon"]),
               !(cmd.words == ["period"] && (out.last.map { periodBlockers.contains($0.key) } ?? false)),
               !(cmd.words == ["colon"] && (out.last.map { colonBlockers.contains($0.key) } ?? true)) {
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
            var tok = input[i]
            if !pendingLead.isEmpty {
                // A quotation starts a sentence of its own: "she said open quote call me" -> she said, "Call me
                tok.lead = pendingLead + tok.lead; pendingLead = ""
                if let f = tok.core.first, f.isLowercase { tok.core = f.uppercased() + tok.core.dropFirst() }
                if let p = out.indices.last, ["said", "says", "say", "asked", "asks", "wrote", "replied", "told", "yelled"].contains(out[p].key),
                   Punct.stripped(out[p].trail) == out[p].trail { out[p].trail += "," }
            }
            out.append(tok)
            i += 1
        }
        return out
    }
}

/// "3:30 p m" / "seven a m": the recognizer splits am/pm into two letters. Join them after a number.
enum Meridiem {
    static let numberWords: Set<String> = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "fifteen", "thirty", "forty", "fifty", "oclock", "o'clock", "twenty"]
    static func join(_ input: [Token]) -> [Token] {
        var t = input
        var i = 1
        while i + 1 < t.count {
            let prev = t[i - 1]
            if ["a", "p"].contains(t[i].key), t[i + 1].key == "m", t[i].trail.isEmpty, prev.trail.isEmpty,
               prev.core.last?.isNumber == true || numberWords.contains(prev.key) {
                t[i].core = t[i].key + "m"; t[i].trail = t[i + 1].trail
                t.remove(at: i + 1)
            }
            i += 1
        }
        return t
    }
}

/// "bullet point milk bullet point eggs" -> "- Milk" / "- Eggs" lines;
/// "number one unplug it number two wait" -> "1. Unplug it" / "2. Wait" lines.
enum Lists {
    static let bulletCommands: [[String]] = [["bullet", "point"], ["new", "bullet"], ["next", "bullet"], ["bullet"]]
    static let ordinalWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                               "eighteen", "nineteen", "twenty"]

    static func numberValue(_ key: String) -> Int? {
        if let k = ordinalWords.firstIndex(of: key) { return k + 1 }
        if !key.isEmpty, key.allSatisfy({ $0.isNumber }), let v = Int(key), v >= 1, v <= 50 { return v }
        return nil
    }

    private static func bulletLength(_ t: [Token], _ i: Int, strictSingle: Bool) -> Int? {
        for cmd in bulletCommands where Match.words(cmd, t, i) {
            if cmd == ["bullet"] && strictSingle { continue }
            return cmd.count
        }
        return nil
    }

    /// The recognizer writes "bullet point two" as "bullet .2": put the words back.
    static func repairBulletNumbers(_ input: [Token]) -> [Token] {
        var t = input
        var i = 0
        while i + 1 < t.count {
            if t[i].key == "bullet", t[i + 1].lead == ".", let v = Int(t[i + 1].core), v >= 1, v <= 20 {
                t[i + 1].lead = ""
                t[i + 1].core = ordinalWords[v - 1]
                t.insert(Token(lead: "", core: "point", trail: ""), at: i + 1)
            }
            i += 1
        }
        return t
    }

    static func apply(_ original: [Token]) -> [Token] {
        let input = repairBulletNumbers(original)
        // Bullets: needs two commands, or one at the very start, so "the bullet point on slide 3" is left alone.
        var bulletHits = 0
        var j = 0
        while j < input.count {
            if let n = bulletLength(input, j, strictSingle: true) { bulletHits += 1; j += n } else { j += 1 }
        }
        let bulletsOn = bulletHits >= 2 || bulletLength(input, 0, strictSingle: true) != nil
        // Numbered: "number one" must be followed later by "number two".
        var numbersOn = false
        if let one = (0..<input.count).first(where: { input[$0].key == "number" && $0 + 1 < input.count && numberValue(input[$0 + 1].key) == 1 }) {
            numbersOn = ((one + 2)..<max(one + 2, input.count - 1)).contains { input[$0].key == "number" && numberValue(input[$0 + 1].key) == 2 }
        }
        guard bulletsOn || numbersOn else { return input }

        var out: [Token] = []
        var pendingLead: String?
        var itemCount = 0
        var nextNumber = 1
        var i = 0
        while i < input.count {
            var lead: String?
            var skip = 0
            if bulletsOn, let n = bulletLength(input, i, strictSingle: true) {
                lead = "- "; skip = n
            } else if numbersOn, input[i].key == "number", i + 1 < input.count,
                      let v = numberValue(input[i + 1].key), v == nextNumber {
                lead = "\(v). "; skip = 2; nextNumber += 1
            } else if numbersOn, nextNumber >= 3, input[i].key == "under", i + 1 < input.count,
                      let v = numberValue(input[i + 1].key), v == nextNumber {
                // "number four" heard as "under four" once the list is under way.
                lead = "\(v). "; skip = 2; nextNumber += 1
            }
            if let lead, i + skip < input.count {
                if let p = out.indices.last {
                    if !out[p].trail.contains("\n") {
                        let enders = Punct.enders(out[p].trail)
                        if itemCount == 0 && enders.isEmpty {
                            out[p].trail = Punct.stripped(out[p].trail) + ":"
                        } else {
                            out[p].trail = Punct.stripped(out[p].trail) + enders
                        }
                        out[p].trail += "\n"
                    }
                }
                pendingLead = lead
                itemCount += 1
                i += skip
                continue
            }
            var tok = input[i]
            if let l = pendingLead {
                tok.lead = l + tok.lead
                pendingLead = nil
            }
            out.append(tok)
            i += 1
        }
        return out
    }
}

/// "john dot smith at gmail dot com" -> "john.smith@gmail.com", "example dot com slash pricing" -> "example.com/pricing".
/// Only fires when a spoken "dot" is followed by a common top-level domain.
enum Addresses {
    static let tlds: Set<String> = ["com", "org", "net", "io", "edu", "gov", "co", "ai", "app", "dev", "us", "uk", "ca", "me", "info", "biz", "tv", "xyz"]
    static let notLabels: Set<String> = [
        "the", "a", "an", "this", "that", "my", "your", "our", "their", "his", "her", "is", "are", "was", "to",
        "of", "and", "or", "but", "in", "on", "at", "for", "with", "go", "visit", "check", "dot",
    ]
    static let notLocalParts: Set<String> = [
        "me", "us", "him", "her", "them", "you", "it", "here", "there", "online", "look", "out", "up", "site",
        "website", "page", "available", "live", "posted", "find", "reach", "see", "email", "mail", "contact",
        "is", "are", "was", "be", "go", "visit", "check", "home", "work", "us",
    ]

    private static func isLabel(_ t: Token) -> Bool {
        !t.core.isEmpty && !notLabels.contains(t.key) && t.core.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
            && t.trail.isEmpty
    }

    static func apply(_ input: [Token]) -> [Token] {
        var t = input
        var i = 1
        while i + 1 < t.count {
            guard t[i].key == "dot", tlds.contains(t[i + 1].key), isLabel(t[i - 1]), t[i].trail.isEmpty else { i += 1; continue }
            // Domain labels backwards: "mail dot example dot com".
            var s = i - 1
            while s - 2 >= 0, t[s - 1].key == "dot", t[s - 1].trail.isEmpty, isLabel(t[s - 2]) { s -= 2 }
            var e = i + 1
            while e + 2 < t.count, t[e].trail.isEmpty, t[e + 1].key == "dot", t[e + 1].trail.isEmpty, tlds.contains(t[e + 2].key) { e += 2 }
            var text = ""
            for k in stride(from: s, through: e, by: 2) { text += (text.isEmpty ? "" : ".") + t[k].core.lowercased() }
            // Path: "slash pricing".
            while e + 2 < t.count, t[e].trail.isEmpty, t[e + 1].key == "slash", t[e + 1].trail.isEmpty, isLabel(t[e + 2]) || !t[e + 2].core.isEmpty {
                text += "/" + t[e + 2].core.lowercased()
                e += 2
                if !t[e].trail.isEmpty { break }
            }
            // Email: "<local> at <domain>".
            var start = s
            if s - 2 >= 0, t[s - 1].key == "at", t[s - 1].trail.isEmpty, t[s - 2].trail.isEmpty, isLabel(t[s - 2]),
               !notLocalParts.contains(t[s - 2].key) {
                var ls = s - 2
                while ls - 2 >= 0, ["dot", "underscore"].contains(t[ls - 1].key), t[ls - 1].trail.isEmpty, t[ls - 2].trail.isEmpty, isLabel(t[ls - 2]) { ls -= 2 }
                var local = ""
                var k = ls
                while k < s - 1 {
                    let key = t[k].key
                    if key == "dot" { local += "." } else if key == "underscore" { local += "_" } else { local += t[k].core.lowercased() }
                    k += 1
                }
                text = local + "@" + text
                start = ls
            }
            var tok = Token(lead: t[start].lead, core: text, trail: t[e].trail)
            tok.verbatim = true
            t.replaceSubrange(start...e, with: [tok])
            i = start + 1
        }
        return t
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
                // Keep a list bullet that was attached to the filler.
                if !t[i].lead.isEmpty, i + 1 < t.count { t[i + 1].lead = t[i].lead + t[i + 1].lead }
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
        "long", "big", "little", "super", "way", "too", "please", "now", "never", "again",
    ]
    /// Digits read out one by one ("five five five one two three four") are never stutters.
    static let digitWords: Set<String> = ["zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "double", "triple"]

    static func collapse(_ input: [Token]) -> [Token] {
        var t = input
        // Cut-off stutters: "th- the" -> "the", "i th- i think" -> "i i think" (then collapsed below).
        var i = 0
        while i + 1 < t.count {
            if t[i].trail == "-", t[i].core.allSatisfy({ $0.isLetter }) {
                if t[i + 1].key.count > t[i].key.count, t[i + 1].key.hasPrefix(t[i].key) {
                    t[i + 1].lead = t[i].lead + t[i + 1].lead
                    t.remove(at: i)
                    continue
                }
                if t[i].key.count <= 3, !["re", "pre", "co", "non", "anti", "ex", "self"].contains(t[i].key) {
                    t[i + 1].lead = t[i].lead + t[i + 1].lead
                    t.remove(at: i)
                    continue
                }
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
            if a.key != b.key || a.endsSentence || a.verbatim { return false }
            if !b.lead.isEmpty && b.lead != a.lead { return false } // a new list item
            if a.core.allSatisfy({ $0.isNumber }) { return false } // "5 5 5" in phone numbers
            if digitWords.contains(a.key) { return false }
        }
        if n == 1, intentional.contains(t[i].key) { return false }
        return true
    }
}
