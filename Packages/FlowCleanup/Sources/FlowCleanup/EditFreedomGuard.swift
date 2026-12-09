extension OutputGuard {
    /// Checks the model's text at the chosen "AI edit freedom" level.
    /// reference = the rules text (what the user would get without the model).
    public static func checkFreedom(_ level: EditFreedom, raw: String, output: String, rules: String, vocabulary: [String] = []) -> Verdict {
        switch level {
        case .strict:
            return checkWording(raw: raw, output: output, rules: rules)
        case .loose:
            return check(raw: raw, output: output, rules: rules)
        case .balanced:
            return checkBalanced(raw: raw, output: output, rules: rules, vocabulary: vocabulary)
        }
    }

    static let balancedChangedShareCap = 0.15

    /// Balanced: substitutions only when the new words sound like the old ones (or are custom vocabulary); at most 15% of
    /// the words changed; keeps the wording locks (correction residue, reworded question openers, lost question mark) and
    /// the dropped-content check.
    public static func checkBalanced(raw: String, output: String, rules: String, vocabulary: [String] = []) -> Verdict {
        let o = normWords(output), r = normWords(rules)
        if o.isEmpty { return .rejected("empty") }
        if r.count >= 8, Double(o.count) < 0.6 * Double(r.count) { return .rejected("dropped_content") }
        if Double(o.count) > 1.6 * Double(max(r.count, 4)) + 4 { return .rejected("too_long") }

        let vocab = Set(vocabulary.flatMap { normWords($0) })
        let heard = Set(normWords(raw)).union(r)
        var changed = 0
        for op in WordDiff.diff(before: rules, after: output) where op.kind != .same {
            let beforeWords = op.before.flatMap { normWords($0) }
            let afterWords = op.after.flatMap { normWords($0) }
            switch op.kind {
            case .replaced:
                // Join multi-word spans ("under four" -> "number four") and compare as one string too.
                let b = beforeWords.joined(separator: " "), a = afterWords.joined(separator: " ")
                let ok = SoundAlike.alike(b, a)
                    || afterWords.allSatisfy { w in vocab.contains(w) || heard.contains(w) || SoundAlike.alike(b, w) || beforeWords.contains { SoundAlike.alike($0, w) } }
                if !ok { return .rejected("unrelated_substitution") }
                changed += max(beforeWords.count, afterWords.count)
            case .inserted:
                // Added words: allowed for custom vocabulary, numbers/punctuation words, or a sound-alike of a heard word.
                let ok = afterWords.allSatisfy { w in
                    vocab.contains(w) || heard.contains(w) || freeWords.contains(w) || numberWords.contains(w) || w.allSatisfy { $0.isNumber }
                }
                if !ok { return .rejected("added_words") }
                changed += afterWords.count
            case .deleted:
                changed += beforeWords.filter { !freeWords.contains($0) }.count
            case .same:
                break
            }
        }
        if !r.isEmpty, Double(changed) > balancedChangedShareCap * Double(r.count) + 1 { return .rejected("changed_too_much") }

        if let residue = PolishValidator.correctionResidue(in: output, reference: rules) {
            return .rejected("correction_residue:" + residue)
        }
        let os = " " + o.joined(separator: " ") + " "
        let rs = " " + r.joined(separator: " ") + " "
        for phrase in rewordPhrases where rs.contains(" " + phrase + " ") && !os.contains(" " + phrase + " ") {
            return .rejected("reworded:" + phrase)
        }
        if rules.contains("?"), !output.contains("?") { return .rejected("lost_question_mark") }
        return .ok
    }
}
