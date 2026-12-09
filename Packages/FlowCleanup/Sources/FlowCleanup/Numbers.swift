// Spoken numbers written the way people type them, for the cases where that is unambiguous:
// phone numbers ("five five five one two three four" -> 555-1234), money ("twenty five dollars" -> $25),
// percentages (20%), clock times with am/pm or minutes ("three thirty pm" -> 3:30 PM, "at seven thirty" -> at 7:30),
// dates ("december twelfth" -> December 12th) and round quantities ("two hundred copies" -> 200 copies).
// Plain small numbers stay words ("meet at three", "two kids").

enum Numbers {
    static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
        "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15,
        "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "thirtieth": 30,
    ]
    static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]
    static let phoneContext: Set<String> = ["at", "number", "phone", "is", "call", "text", "dial", "reach", "cell", "mobile", "me", "on", "line"]
    static let currencyWords: Set<String> = ["dollars", "dollar", "bucks"]

    static func isDigits(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }

    static func apply(_ input: [Token]) -> [Token] {
        let t = input
        var out: [Token] = []
        var i = 0
        while i < t.count {
            // One pattern at a time (a single ?? chain no longer type-checks).
            let match: (Int, Token)?
            if let m = phone(t, i) { match = m }
            else if let m = digitSequence(t, i) { match = m }
            else if let m = money(t, i) { match = m }
            else if let m = percent(t, i) { match = m }
            else if let m = clock(t, i) { match = m }
            else if let m = date(t, i, out: &out) { match = m }
            else if let m = ordinalDay(t, i) { match = m }
            else if let m = score(t, i) { match = m }
            else { match = quantity(t, i) }
            if let (n, tok) = match {
                out.append(tok)
                i += n
                continue
            }
            out.append(t[i])
            i += 1
        }
        // "3 pm" / "3:30 pm" -> "3 PM"
        for k in out.indices where k > 0 {
            let key = out[k].key
            guard ["am", "pm", "a.m", "p.m"].contains(key), let c = out[k - 1].core.last, c.isNumber,
                  out[k - 1].trail.isEmpty else { continue }
            out[k].core = key.hasPrefix("a") ? "AM" : "PM"
            out[k].verbatim = true
        }
        return out
    }

    /// Joins tokens i..<i+n into one token with the given text (lead of the first, trail of the last).
    static func merged(_ t: [Token], _ i: Int, _ n: Int, _ text: String) -> Token {
        Token(lead: t[i].lead, core: text, trail: t[i + n - 1].trail, verbatim: true)
    }

    /// 0...99 from one or two tokens ("twenty five", "7", "fifteen").
    static func small(_ t: [Token], _ i: Int) -> (value: Int, length: Int)? {
        guard i < t.count else { return nil }
        let k = t[i].key
        if isDigits(k), k.count <= 2 { return (Int(k)!, 1) }
        if let u = units[k] { return (u, 1) }
        if let d = tens[k] {
            if !t[i].endsSentence, !t[i].hasPause, i + 1 < t.count, let u = units[t[i + 1].key], u >= 1, u <= 9 { return (d + u, 2) }
            return (d, 1)
        }
        return nil
    }

    /// A spoken number ("one thousand two hundred", "two hundred fifty", "forty five") or digits ("1,200", "25").
    static func number(_ t: [Token], _ i: Int) -> (value: Int, length: Int, magnitude: Bool, spoken: Bool)? {
        guard i < t.count else { return nil }
        let k = t[i].key.replacingOccurrences(of: ",", with: "")
        if isDigits(k), k.count <= 9 { return (Int(k)!, 1, false, false) }
        var total = 0, cur = 0, j = i, any = false, magnitude = false
        while j < t.count {
            if any, t[j - 1].endsSentence || t[j - 1].hasPause { break }
            let key = t[j].key
            if !isDigits(key), let (v, n) = small(t, j) {
                if any, cur % 100 != 0 { break }  // "five five" is two numbers
                if any, cur == 0, total == 0 { break }
                cur += v; j += n; any = true
                continue
            }
            if any, key == "hundred", cur > 0, cur < 100 { cur *= 100; j += 1; magnitude = true; continue }
            if any, key == "thousand", cur > 0, cur < 1000 { total += cur * 1000; cur = 0; j += 1; magnitude = true; continue }
            if any, key == "and", cur >= 100, cur % 100 == 0, small(t, j + 1) != nil { j += 1; continue }
            break
        }
        guard any else { return nil }
        return (total + cur, j - i, magnitude, true)
    }

    static func grouped(_ v: Int) -> String {
        let s = String(v)
        guard v >= 1000 else { return s }
        var out = ""
        for (n, c) in s.reversed().enumerated() {
            if n > 0, n % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return String(out.reversed())
    }

    // MARK: - Patterns

    static func phone(_ t: [Token], _ i: Int) -> (Int, Token)? {
        var digits = ""
        var j = i
        var words = 0
        while j < t.count {
            let k = t[j].key
            if let u = units[k], u <= 9 { digits += String(u); words += 1 }
            else if k == "oh" { digits += "0"; words += 1 }
            else if isDigits(k), k.count <= 4 { digits += k }
            else { break }
            j += 1
            if t[j - 1].endsSentence { break }
        }
        let n = j - i
        guard n >= 3, words >= 1, t[i].key != "oh" else { return nil }
        let context = (max(0, i - 3)..<i).contains { phoneContext.contains(t[$0].key) }
        let text: String
        switch digits.count {
        case 7 where context:
            text = String(digits.prefix(3)) + "-" + String(digits.suffix(4))
        case 10:
            let d = Array(digits)
            text = String(d[0..<3]) + "-" + String(d[3..<6]) + "-" + String(d[6..<10])
        case 11 where digits.hasPrefix("1"):
            let d = Array(digits)
            text = "1-" + String(d[1..<4]) + "-" + String(d[4..<7]) + "-" + String(d[7..<11])
        default:
            return nil
        }
        return (n, merged(t, i, n, text))
    }

    static func money(_ t: [Token], _ i: Int) -> (Int, Token)? {
        guard !t[i].core.hasPrefix("$"), let num = number(t, i) else { return nil }
        let c = i + num.length
        guard c < t.count, currencyWords.contains(t[c].key), !t[c - 1].endsSentence else { return nil }
        if !num.spoken, t[i].core.contains(".") { return nil }
        return (num.length + 1, merged(t, i, num.length + 1, "$" + grouped(num.value)))
    }

    static func percent(_ t: [Token], _ i: Int) -> (Int, Token)? {
        guard let num = number(t, i) else { return nil }
        let c = i + num.length
        guard c < t.count, t[c].key == "percent", !t[c - 1].endsSentence else { return nil }
        return (num.length + 1, merged(t, i, num.length + 1, grouped(num.value) + "%"))
    }

    /// Minutes after an hour: "thirty", "forty five", "oh five", "fifteen".
    static func minutes(_ t: [Token], _ i: Int) -> (value: Int, length: Int)? {
        guard i < t.count else { return nil }
        if t[i].key == "oh", !t[i].endsSentence, i + 1 < t.count, let u = units[t[i + 1].key], u >= 1, u <= 9 { return (u, 2) }
        if isDigits(t[i].key) { return nil }
        if let (v, n) = small(t, i), v >= 10, v <= 59 { return (v, n) }
        return nil
    }

    static func clock(_ t: [Token], _ i: Int) -> (Int, Token)? {
        let k = t[i].key
        var hour: Int?
        if let u = units[k], u >= 1, u <= 12 { hour = u }
        if isDigits(k), let v = Int(k), v >= 1, v <= 12 { hour = v }
        guard let h = hour else { return nil }
        var j = i + 1
        var minute: Int?
        if !t[i].endsSentence, !t[i].hasPause, let m = minutes(t, j) { minute = m.value; j += m.length }
        let meridiemOK = j < t.count && !t[j - 1].endsSentence && ["am", "pm", "a.m", "p.m"].contains(t[j].key)
        let hourText = String(h) + (minute.map { ":" + ($0 < 10 ? "0" : "") + String($0) } ?? "")
        if meridiemOK {
            let mer = t[j].key.hasPrefix("a") ? "AM" : "PM"
            return (j - i + 1, merged(t, i, j - i + 1, hourText + " " + mer))
        }
        // "at seven thirty" -> "at 7:30" (an hour alone stays a word: "at three").
        guard minute != nil, i > 0, ["at", "around", "by", "until", "till", "before", "after", "from"].contains(t[i - 1].key),
              !isDigits(k) else { return nil }
        return (j - i, merged(t, i, j - i, hourText))
    }

    static func ordinal(_ t: [Token], _ i: Int) -> (value: Int, length: Int)? {
        guard i < t.count else { return nil }
        let k = t[i].key
        if let o = ordinals[k] { return (o, 1) }
        if let d = tens[k], d <= 30, !t[i].endsSentence, i + 1 < t.count, let o = ordinals[t[i + 1].key], o <= 9 { return (d + o, 2) }
        return nil
    }

    /// A day-of-month ordinal after "the": "on the twentieth" -> "on the 20th", "by the fifteenth" -> "by the 15th".
    /// Single-digit ordinals stay words ("on the first", "on the third") — that is the gold convention (h101, g049).
    static func ordinalDay(_ t: [Token], _ i: Int) -> (Int, Token)? {
        guard i > 0, t[i - 1].key == "the", let o = ordinal(t, i), o.value >= 10 else { return nil }
        return (o.length, merged(t, i, o.length, suffixed(o.value)))
    }

    /// A run of single digits spoken as words: "four seven one nine" -> "4719" (a gate code, h090).
    /// Phone numbers still go through phone() first (7/10/11 digits); sequential counting
    /// ("one two three four") stays words. Digit tokens are left alone ("call 5 5 5 1234" stays
    /// split — pinned by testStuttersAndRepeats).
    static func digitSequence(_ t: [Token], _ i: Int) -> (Int, Token)? {
        var digits: [Int] = []
        var j = i
        while j < t.count {
            let k = t[j].key
            if let u = units[k], u <= 9 { digits.append(u) }
            else if k == "oh" { digits.append(0) }
            else { break }
            j += 1
            if t[j - 1].endsSentence || t[j - 1].hasPause { break }
        }
        guard digits.count >= 3 else { return nil }
        let steps = zip(digits, digits.dropFirst()).map { $1 - $0 }
        if steps.allSatisfy({ $0 == 1 }) || steps.allSatisfy({ $0 == -1 }) { return nil }
        return (j - i, merged(t, i, j - i, digits.map(String.init).joined()))
    }

    /// A spoken score: "the score was twenty one to fourteen" -> "the score was 21 to 14" (h100).
    /// Both numbers must be 11 or more, so "two to three weeks" stays words (g207).
    static func score(_ t: [Token], _ i: Int) -> (Int, Token)? {
        guard let a = number(t, i), a.spoken, a.value >= 11, !t[i + a.length - 1].endsSentence,
              i + a.length < t.count, t[i + a.length].key == "to",
              let b = number(t, i + a.length + 1), b.spoken, b.value >= 11 else { return nil }
        let n = a.length + 1 + b.length
        return (n, merged(t, i, n, grouped(a.value) + " to " + grouped(b.value)))
    }

    static func suffixed(_ n: Int) -> String {
        let s: String
        switch (n % 10, n % 100) {
        case (_, 11), (_, 12), (_, 13): s = "th"
        case (1, _): s = "st"
        case (2, _): s = "nd"
        case (3, _): s = "rd"
        default: s = "th"
        }
        return String(n) + s
    }

    /// "december twelfth" -> "December 12th" (the month is emitted here too, capitalized).
    static func date(_ t: [Token], _ i: Int, out: inout [Token]) -> (Int, Token)? {
        guard months.contains(t[i].key), !t[i].endsSentence, let o = ordinal(t, i + 1), o.value <= 31 else { return nil }
        var month = t[i]
        month.core = String(month.core.prefix(1)).uppercased() + month.core.dropFirst()
        out.append(month)
        return (o.length + 1, merged(t, i + 1, o.length, suffixed(o.value)))
    }

    static let units2: Set<String> = ["feet", "foot", "ft", "inches", "inch", "meters", "metres", "centimeters", "cm", "yards", "miles", "kilometers", "km"]

    /// Round quantities: "two hundred copies" -> "200 copies", "one thousand two hundred" -> "1,200";
    /// dimensions: "twelve by fourteen feet" -> "12 by 14 feet".
    static func quantity(_ t: [Token], _ i: Int) -> (Int, Token)? {
        if let a = number(t, i), a.spoken, !t[i + a.length - 1].endsSentence, i + a.length < t.count, t[i + a.length].key == "by",
           let b = number(t, i + a.length + 1), b.spoken {
            let end = i + a.length + 1 + b.length
            if end < t.count, units2.contains(t[end].key), !t[end - 1].endsSentence {
                return (end - i, merged(t, i, end - i, grouped(a.value) + " by " + grouped(b.value)))
            }
        }
        guard let num = number(t, i), num.spoken, num.magnitude else { return nil }
        return (num.length, merged(t, i, num.length, grouped(num.value)))
    }
}

/// "14 oak street" -> "14 Oak Street".
enum Places {
    static let streetWords: Set<String> = ["street", "avenue", "road", "drive", "lane", "boulevard", "court", "place", "parkway"]

    static func apply(_ input: [Token]) -> [Token] {
        var t = input
        for k in t.indices where streetWords.contains(t[k].key) && k >= 2 {
            guard Numbers.isDigits(t[k - 2].key) || t[k - 2].key.hasSuffix("th") || t[k - 2].key.hasSuffix("st"),
                  !t[k - 2].endsSentence, !t[k - 1].endsSentence else { continue }
            for j in [k - 1, k] { t[j].core = String(t[j].core.prefix(1)).uppercased() + t[j].core.dropFirst() }
        }
        return t
    }
}
