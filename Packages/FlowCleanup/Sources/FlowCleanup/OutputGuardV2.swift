// Guard v2 (port of flowdictate-evals tools/guard.py check_v2): OutputGuard.check plus meaning locks so the LLM can
// polish but never change what was said.
//  (a) every number in the LLM text must be one the speaker said (digits or spoken words; list numbering excepted);
//  (b) numbers and capitalized names in the rules text may only disappear when the transcript has a correction marker;
//  (c) dropped non-filler words are budgeted: 15% of the rules words + 4 per correction marker (+1).

extension OutputGuard {
    static let freeWords: Set<String> = Set(("um uh er ah hmm erm like you know so okay well just i mean basically literally actually no wait sorry make that " +
        "scratch delete never mind or oops first second third fourth fifth sixth one two three four five six seven eight nine ten number bullet point dash comma period full stop question " +
        "exclamation mark new line paragraph colon open close quote a m p am pm oclock o clock dollars dollar percent cents and the to at hey hi")
        .split(separator: " ").map(String.init))
    static let markers = ["no wait", "actually", "i mean", "sorry", "make that", "scratch that", "wait no", "no weight", "or no", "delete that", "never mind", "no"]

    static let units: [String: Int] = {
        var d: [String: Int] = [:]
        for (i, w) in "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen"
            .split(separator: " ").enumerated() { d[String(w)] = i }
        return d
    }()
    static let tens: [String: Int] = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    static let ordinals: [String: Int] = ["first": 1, "second": 2, "third": 3, "fifth": 5, "eighth": 8, "ninth": 9, "twelfth": 12]

    static func wordValue(_ w: String) -> Int? {
        if let v = units[w] ?? tens[w] ?? ordinals[w] { return v }
        if w.hasSuffix("ieth"), let v = tens[String(w.dropLast(4)) + "y"] { return v }
        if w.hasSuffix("th"), let v = units[String(w.dropLast(2))] { return v }
        return nil
    }

    /// Digit runs in a text ("$1,200" -> 1200, "3:30" -> 3, 30).
    static func digitNumbers(_ s: String) -> [Int] {
        var out: [Int] = []
        var cur = ""
        for ch in s where ch != "," {
            if ch.isNumber { cur.append(ch) } else if !cur.isEmpty { if let v = Int(cur) { out.append(v) }; cur = "" }
        }
        if !cur.isEmpty, let v = Int(cur) { out.append(v) }
        return out
    }

    /// Every number a spoken phrase could mean: single words, tens+ones, hundreds/thousands, digit strings.
    static func spokenNumbers(_ text: String) -> Set<Int> {
        var vals = Set(digitNumbers(text))
        var run: [(String, Int?)] = []
        func flush() {
            guard !run.isEmpty else { return }
            let nums = run.compactMap { $0.1 }
            vals.formUnion(nums)
            if nums.count > 1 { for i in 0..<(nums.count - 1) where nums[i] % 10 == 0 && nums[i] >= 20 && nums[i] <= 90 && nums[i + 1] < 10 { vals.insert(nums[i] + nums[i + 1]) } }
            var total = 0, cur = 0
            for (w, v) in run {
                if w == "hundred" { cur = max(cur, 1) * 100 } else if w == "thousand" { total += max(cur, 1) * 1000; cur = 0 } else if let v { cur += v }
            }
            vals.insert(total + cur)
            if !nums.isEmpty, nums.count <= 10, let joined = Int(nums.map(String.init).joined()) { vals.insert(joined) }
            run = []
        }
        for w in normWords(text) {
            if let v = wordValue(w) { run.append((w, v)); continue }
            if ["hundred", "thousand", "oh", "and"].contains(w), !run.isEmpty { run.append((w, nil)); continue }
            flush()
        }
        flush()
        return vals
    }

    public static func checkV2(raw: String, output: String, rules: String) -> Verdict {
        let o = normWords(output)
        let rContent = normWords(rules).filter { !freeWords.contains($0) }
        if o.isEmpty { return .rejected("empty") }
        if rContent.count >= 8, Double(o.filter { !freeWords.contains($0) }.count) < 0.6 * Double(rContent.count) { return .rejected("dropped_content") }
        let v1 = check(raw: raw, output: output, rules: rules)
        if case .rejected(let why) = v1, why != "dropped_content" { return v1 }

        // (a) numbers must come from the speaker
        let known = Set(digitNumbers(rules)).union(spokenNumbers(raw)).union(spokenNumbers(rules))
        var listNumbers = Set<Int>()
        for line in output.split(separator: "\n") {
            let t = line.drop(while: { $0 == " " })
            let d = t.prefix(while: { $0.isNumber })
            if !d.isEmpty, let v = Int(d), t.dropFirst(d.count).first == "." || t.dropFirst(d.count).first == ")" { listNumbers.insert(v) }
        }
        let outNumbers = digitNumbers(output)
        if outNumbers.contains(where: { !known.contains($0) && !listNumbers.contains($0) }) { return .rejected("new_number") }

        // (b) numbers and names may only disappear after a correction marker
        let low = " " + normWords(raw).joined(separator: " ") + " "
        var markerCount = 0
        for m in markers {
            var from = low.startIndex
            while let r = low.range(of: " \(m) ", range: from..<low.endIndex) { markerCount += 1; from = r.upperBound }
        }
        let rulesNumbers = digitNumbers(rules)
        if markerCount == 0, rulesNumbers.count <= 6, rulesNumbers.contains(where: { !outNumbers.contains($0) }) { return .rejected("dropped_number") }
        let outSet = Set(o)
        let words = rules.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var names = Set<String>()
        for (i, w) in words.enumerated() where i > 0 {
            guard let f = w.first, f.isUppercase else { continue }
            let prev = words[i - 1]
            if prev.hasSuffix(".") || prev.hasSuffix("!") || prev.hasSuffix("?") || prev.hasSuffix(":") { continue }
            let n = normWords(w).joined()
            if n.isEmpty || ["i", "im", "ill", "ive", "id"].contains(n) || freeWords.contains(n) { continue }
            names.insert(n)
        }
        if markerCount == 0, names.contains(where: { !outSet.contains($0) }) { return .rejected("dropped_name") }

        // (c) budget for dropped words
        let r = normWords(rules)
        let dropped = r.filter { !outSet.contains($0) && !freeWords.contains($0) && !$0.allSatisfy(\.isNumber) }
        if Double(dropped.count) > 0.15 * Double(r.count) + 4 * Double(markerCount) + 1 { return .rejected("dropped_words") }
        return .ok
    }
}

extension OutputGuard {
    /// Guard v3 (tools/guard.py check_v3): v2 plus tight word locks. The LLM may fix punctuation, casing, numbers and
    /// layout, remove fillers and apply corrections, but (a) may add at most 1 word the speaker never said, (b) may drop at
    /// most 1 non-filler word of the rules text (+4 per correction marker), (c) must keep every line break of the rules text.
    public static func checkV3(raw: String, output: String, rules: String) -> Verdict {
        let v2 = checkV2(raw: raw, output: output, rules: rules)
        guard v2.isOK else { return v2 }
        let heard = Set(normWords(raw)).union(normWords(rules))
        let o = normWords(output)
        let novel = o.filter { x in
            !heard.contains(x) && !freeWords.contains(x) && !numberWords.contains(x) && !x.allSatisfy(\.isNumber) && !isOrdinalDigits(x) && !x.contains("@")
        }
        if novel.count > 1 { return .rejected("added_words") }
        let low = " " + normWords(raw).joined(separator: " ") + " "
        var markerCount = 0
        for m in markers {
            var from = low.startIndex
            while let r = low.range(of: " \(m) ", range: from..<low.endIndex) { markerCount += 1; from = r.upperBound }
        }
        let outSet = Set(o)
        let dropped = normWords(rules).filter { !outSet.contains($0) && !freeWords.contains($0) && !$0.allSatisfy(\.isNumber) }
        if dropped.count > 1 + 4 * markerCount { return .rejected("dropped_words_strict") }
        let lines = { (s: String) in s.split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.count }
        if lines(rules) > 1, lines(output) < lines(rules) { return .rejected("lost_lines") }
        return .ok
    }
}
