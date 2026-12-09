// Per-dictation GBNF grammar for llama.cpp (port of flowdictate-evals tools/grammar.py): the model can only emit words
// that occur in the transcript or the rules output (any casing), digits, and punctuation/layout characters, so it
// cannot invent words. Pass the string to llama_sampler_init_grammar(vocab, grammar, "root") in the sampler chain.

public enum AllowedWordsGrammar {
    static let extra = ["I", "a", "an", "the", "and", "AM", "PM", "am", "pm"]

    static func literal(_ w: String) -> String {
        var s = "\""
        for c in w { if c == "\\" || c == "\"" { s.append("\\") }; s.append(c) }
        return s + "\""
    }

    /// Words like the eval's regex [A-Za-z]+('[A-Za-z]+)?
    static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isASCII && c.isLetter { cur.append(c) }
            else if c == "'" && !cur.isEmpty && !cur.contains("'") && i + 1 < chars.count && chars[i + 1].isASCII && chars[i + 1].isLetter { cur.append(c) }
            else { if !cur.isEmpty { out.append(cur) }; cur = "" }
            i += 1
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    public static func build(transcript: String, rules: String) -> String {
        var ws = Set<String>()
        for w in words(transcript + " " + rules) + extra {
            let lower = w.lowercased()
            ws.formUnion([w, lower, lower.prefix(1).uppercased() + lower.dropFirst(), w.uppercased()])
        }
        let sorted = ws.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        return [
            "root ::= tok+",
            "tok ::= word | num | punct | sp",
            "word ::= " + sorted.map(literal).joined(separator: " | "),
            "num ::= [0-9]+",
            "punct ::= [.,!?;:'\"()$%&@/#*+=_-] | \"’\" | \"—\"",
            "sp ::= \" \" | \"\\n\"",
        ].joined(separator: "\n")
    }
}
