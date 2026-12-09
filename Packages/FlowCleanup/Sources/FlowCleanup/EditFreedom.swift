import Foundation

/// How freely the on-device model may change words ("AI edit freedom" in Settings).
/// - strict:   allowed-words grammar + guard v3 (the model cannot introduce words that were not said).
/// - balanced: no grammar. Word substitutions are allowed only when the new word sounds like the old one (phonetic key
///             or letter similarity), is in the custom vocabulary, or is a known mishearing pair ("under"/"number").
///             The share of changed words is capped (15%). Correction residue, dropped content, lost question marks and
///             reworded question openers are still blocked.
/// - loose:    the guard only blocks big meaning changes (the v1 checks: empty, dropped content, too long, mostly novel).
public enum EditFreedom: String, CaseIterable, Sendable {
    case strict, balanced, loose

    public static let defaultLevel = EditFreedom.strict

    public var title: String {
        switch self {
        case .strict: return "Strict"
        case .balanced: return "Balanced"
        case .loose: return "Loose"
        }
    }

    public var usesGrammar: Bool { self == .strict }
}

/// Letter-level and phonetic similarity for deciding whether a substituted word "sounds like" the one it replaced.
public enum SoundAlike {
    /// Classic Soundex: first letter + 3 digits.
    public static func soundex(_ word: String) -> String {
        let letters = Array(word.lowercased().filter { $0.isASCII && $0.isLetter })
        guard let first = letters.first else { return "" }
        func code(_ c: Character) -> Character? {
            switch c {
            case "b", "f", "p", "v": return "1"
            case "c", "g", "j", "k", "q", "s", "x", "z": return "2"
            case "d", "t": return "3"
            case "l": return "4"
            case "m", "n": return "5"
            case "r": return "6"
            default: return nil
            }
        }
        var out = String(first).uppercased()
        var prev = code(first)
        for c in letters.dropFirst() {
            let k = code(c)
            if let k, k != prev { out.append(k) }
            if c != "h", c != "w" { prev = k }
            if out.count == 4 { break }
        }
        while out.count < 4 { out.append("0") }
        return out
    }

    public static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = cur
        }
        return prev[y.count]
    }

    /// 1 = identical, 0 = nothing in common.
    public static func letterRatio(_ a: String, _ b: String) -> Double {
        let n = max(a.count, b.count)
        guard n > 0 else { return 1 }
        return 1 - Double(levenshtein(a, b)) / Double(n)
    }

    /// Mishearings that neither spelling nor Soundex catches.
    static let knownPairs: Set<String> = [
        "under|number", "number|under",
        "their|there", "there|their", "your|you're", "you're|your", "its|it's", "it's|its", "then|than", "than|then",
        "write|right", "right|write", "hear|here", "here|hear", "no|know", "know|no", "weak|week", "week|weak",
        "weather|whether", "whether|weather", "by|buy", "buy|by", "see|sea", "sea|see",
    ]

    /// True when b plausibly is what the speaker said and a is how it was heard (or the reverse).
    public static func alike(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        if x == y { return true }
        if knownPairs.contains(x + "|" + y) { return true }
        // Numbers: "$859" heard for "$59" (one shares the other's digits as a suffix, differs by a leading digit).
        let dx = x.filter( { $0.isNumber }), dy = y.filter( { $0.isNumber })
        if !dx.isEmpty, !dy.isEmpty, dx != dy, dx.hasSuffix(dy) || dy.hasSuffix(dx), abs(dx.count - dy.count) <= 1 { return true }
        let ratio = letterRatio(x, y)
        if ratio >= 0.6 { return true }
        if soundex(x) == soundex(y), ratio >= 0.34 { return true }
        return false
    }
}
