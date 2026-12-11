import Foundation

// Final tidy-up for text from the on-device model (and paragraphs for long rule-cleaned text). The model is good at
// words and weak at the small stuff, and a real test showed what it gets wrong: trailing double spaces, lowercase list
// items, "?" on statements, no closing period, and one giant paragraph for 150 words.

public enum PostPolish {
    /// - fixQuestions: replace "?" on statements. Turn off when the speaker dictated a question mark.
    public static func finish(_ input: String, paragraphs: Bool = true, fixQuestions: Bool = true) -> String {
        var text = input.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { trimTrailing(String($0)) }
        for i in lines.indices { lines[i] = capitalizeListItem(lines[i]) }
        for i in lines.indices { lines[i] = periodListItem(lines[i]) }
        text = lines.joined(separator: "\n")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        text = Formatter.trimmed(text)
        if fixQuestions { text = fixQuestionMarks(text) }
        if !text.contains("\n") { text = ensureTerminal(text) }
        if paragraphs { text = paragraphize(text) }
        text = splitSignOff(text)
        return text
    }

    // MARK: - Pieces

    static func trimTrailing(_ s: String) -> String {
        var sub = Substring(s)
        while let l = sub.last, l == " " || l == "\t" { sub.removeLast() }
        return String(sub)
    }

    /// "- passport" -> "- Passport", "2. get legal" -> "2. Get legal".
    static func capitalizeListItem(_ line: String) -> String {
        let chars = Array(line)
        var i = 0
        while i < chars.count, chars[i] == " " { i += 1 }
        var j = i
        if j < chars.count, chars[j] == "-" || chars[j] == "•" || chars[j] == "*" {
            j += 1
        } else {
            var k = j
            while k < chars.count, chars[k].isNumber { k += 1 }
            guard k > j, k < chars.count, chars[k] == "." || chars[k] == ")" else { return line }
            j = k + 1
        }
        guard j < chars.count, chars[j] == " " else { return line }
        j += 1
        guard j < chars.count, chars[j].isLowercase else { return line }
        var out = chars
        out[j] = Character(String(chars[j]).uppercased())
        return String(out)
    }

    /// "1. Preheat the oven" -> "1. Preheat the oven." Numbered steps are sentences (h122, g061, h116).
    /// Bullets stay bare — packing lists ("- passport") have no periods, and one-word fragments ("1. Eggs") don't
    /// get one either. (Gold is inconsistent here: g053 has numbered items without periods.)
    static func periodListItem(_ line: String) -> String {
        let chars = Array(line)
        var k = 0
        while k < chars.count, chars[k].isNumber { k += 1 }
        guard k > 0, k < chars.count, chars[k] == "." || chars[k] == ")", k + 1 < chars.count, chars[k + 1] == " " else { return line }
        let content = line.dropFirst(k + 2)
        guard content.split(whereSeparator: { $0.isWhitespace }).count >= 2 else { return line }
        guard let last = chars.last, last.isLetter || last.isNumber || last == "%" || last == ")" || last == "\"" || last == "”" else { return line }
        return line + "."
    }

    /// Sign-off phrases whose name belongs on its own line: "Thanks, Stephen." -> "Thanks,\nStephen" (h133/h138/h139).
    /// Multi-word phrases first so "best regards" wins over "regards".
    static let signOffPhrases: [String] = [
        "thank you", "best regards", "kind regards", "take care",
        "thanks", "best", "regards", "sincerely", "cheers", "warmly",
    ]

    /// Splits a trailing sign-off onto its own line. PostPolish runs on every engine's final text (rules,
    /// Apple FM, onboard LLM — CleanupEngine.swift, OnboardLLMEngine.swift), so this also covers a future 4B
    /// model that writes the sign-off on one line: its 0/8 email_format bucket disappears in the app.
    /// Only fires when the phrase starts at the text start, after a sentence ender, or at a line start, and the
    /// name (1-2 words) is the last thing in the text — so "say thanks, Stephen, for your help" is untouched.
    static func splitSignOff(_ text: String) -> String {
        let trimmed = Formatter.trimmed(text)
        let lower = trimmed.lowercased()
        for phrase in signOffPhrases {
            var searchFrom = lower.startIndex
            while let range = lower.range(of: phrase, range: searchFrom..<lower.endIndex) {
                searchFrom = lower.index(after: range.lowerBound)
                // Phrase must start at a boundary.
                let prefix = String(trimmed[..<range.lowerBound])
                let trimmedPrefix = Formatter.trimmed(prefix)
                let boundaryOK = trimmedPrefix.isEmpty || trimmedPrefix.hasSuffix(".") || trimmedPrefix.hasSuffix("?")
                    || trimmedPrefix.hasSuffix("!") || trimmedPrefix.hasSuffix("\n")
                guard boundaryOK else { continue }
                // Then ", <Name>" and nothing but an optional "." / "!" after it.
                var rest = trimmed[range.upperBound...]
                guard rest.hasPrefix(",") else { continue }
                rest = rest.dropFirst()
                while let f = rest.first, f == " " || f == "\t" { rest = rest.dropFirst() }
                let nameEnd = rest.firstIndex(where: { !$0.isLetter && $0 != "'" && $0 != "’" && $0 != " " }) ?? rest.endIndex
                let name = String(rest[..<nameEnd]).split(separator: " ").map { word -> String in
                    guard let f = word.first else { return String(word) }
                    return f.uppercased() + word.dropFirst()
                }.joined(separator: " ")
                guard !name.isEmpty, name.split(separator: " ").count <= 2 else { continue }
                var tail = rest[nameEnd...]
                while let f = tail.first, f == " " || f == "\t" { tail = tail.dropFirst() }
                guard tail.isEmpty || tail == "." || tail == "!" else { continue }
                // Rebuild: body, blank line, phrase, name on its own line.
                let signOff = phrase.prefix(1).uppercased() + phrase.dropFirst()
                if trimmedPrefix.isEmpty { return signOff + ",\n" + name }
                return trimmedPrefix + "\n\n" + signOff + ",\n" + name
            }
        }
        return text
    }

    static let questionStarters: Set<String> = [
        "who", "whom", "whose", "what", "when", "where", "why", "how", "which", "is", "are", "am", "was", "were", "do",
        "does", "did", "can", "could", "will", "would", "should", "shall", "may", "might", "have", "has", "had", "isn't",
        "aren't", "wasn't", "weren't", "don't", "doesn't", "didn't", "can't", "couldn't", "won't", "wouldn't",
        "shouldn't", "haven't", "hasn't", "any", "anyone", "anybody", "anything", "ok", "okay", "right", "really", "huh",
    ]

    /// The model puts "?" on statements ("...if that works?"). A sentence longer than three words that has no question
    /// word in its first three words gets a period instead.
    static func fixQuestionMarks(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var sentenceStart = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let atEnd = i + 1 >= chars.count || chars[i + 1].isWhitespace
            if c == "?", atEnd {
                let sentence = String(chars[sentenceStart..<i])
                if isStatement(sentence) { out.append(".") } else { out.append(c) }
                sentenceStart = i + 1
            } else {
                out.append(c)
                if (c == "." || c == "!"), atEnd { sentenceStart = i + 1 }
                if c == "\n" { sentenceStart = i + 1 }
            }
            i += 1
        }
        return out
    }

    static func isStatement(_ sentence: String) -> Bool {
        let words = sentence.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { w in
            String(w).lowercased().trimmingChars(in: "\"“”()-•*0123456789.:")
        }.filter { !$0.isEmpty }
        guard words.count > 3 else { return false }
        if questionStarters.contains(words[0]) { return false }
        let openers: Set<String> = ["so", "and", "but", "or", "well", "then", "also", "hey", "hi", "hello", "okay", "ok", "now", "oh"]
        if openers.contains(words[0]), questionStarters.contains(words[1]) { return false }
        return true
    }

    static func ensureTerminal(_ text: String) -> String {
        guard let last = text.last, last.isLetter || last.isNumber || last == "\"" || last == "”" || last == ")" else { return text }
        // A bare greeting or sign-off line isn't a sentence.
        if text.split(whereSeparator: { $0.isWhitespace }).count < 2 { return text }
        return text + "."
    }

    // MARK: - Paragraphs

    static let paragraphMarkers = [
        "on the other hand", "my plan", "so my plan", "also", "anyway", "anyways", "finally", "lastly", "overall",
        "meanwhile", "in the meantime", "separately", "one more thing", "another thing", "by the way", "as for",
        "after that", "afterwards", "that said", "however", "next", "first of all", "to start", "in short",
        // Everyday blurt transitions: a long spoken thought usually changes topic on one of these.
        "then", "and then", "honestly", "but", "so",
    ]

    static func startsParagraph(_ sentence: String) -> Bool {
        let lower = sentence.lowercased()
        if paragraphMarkers.contains(where: { lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + ",") }) { return true }
        // "On the marketing side ...", "On our end ..."
        if lower.hasPrefix("on the "), let side = lower.range(of: " side") ?? lower.range(of: " front") {
            return lower.distance(from: lower.startIndex, to: side.lowerBound) < 30
        }
        return false
    }

    /// Splits one long block into paragraphs: at topic markers once a paragraph has some length, and at a length cap.
    /// The sentence floor is 2, not 4: a blurt is often two or three very long sentences, and the 55-word total
    /// plus the length cap already keep short texts intact. The cap is 30 words: at 60, a two-sentence blurt
    /// (~105 words) never split because the second sentence starts below the cap; at 40 it does, and 30 also
    /// catches a 33-word lead-in (blurt-03's third sentence). The lab set shows no other case changes at 30.
    static func paragraphize(_ text: String) -> String {
        guard !text.contains("\n") else { return text }
        let sentences = PolishChunker.splitSentences(text)
        let total = sentences.reduce(0) { $0 + PolishChunker.wordCount($1) }
        guard sentences.count >= 2, total >= 55 else { return text }
        var paragraphs: [[String]] = [[]]
        var words = 0
        for s in sentences {
            let n = PolishChunker.wordCount(s)
            if words >= 25, startsParagraph(s) || words >= 30 {
                paragraphs.append([])
                words = 0
            }
            paragraphs[paragraphs.count - 1].append(s)
            words += n
        }
        // No tiny last paragraph.
        if paragraphs.count > 1, let last = paragraphs.last, last.reduce(0, { $0 + PolishChunker.wordCount($1) }) < 12 {
            paragraphs.removeLast()
            paragraphs[paragraphs.count - 1].append(contentsOf: last)
        }
        return paragraphs.map { $0.joined(separator: " ") }.joined(separator: "\n\n")
    }
}

extension String {
    func trimmingChars(in set: String) -> String {
        var sub = Substring(self)
        while let f = sub.first, set.contains(f) { sub.removeFirst() }
        while let l = sub.last, set.contains(l) { sub.removeLast() }
        return String(sub)
    }
}
