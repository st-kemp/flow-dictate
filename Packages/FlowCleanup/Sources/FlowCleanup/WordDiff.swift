/// Word-level comparison of two texts (whitespace tokens), used by the Balanced guard and by History to mark the words
/// the AI changed.
public enum WordDiff {
    public enum Kind: Sendable { case same, replaced, inserted, deleted }

    public struct Op: Sendable {
        public let kind: Kind
        /// Tokens of the reference (before) text covered by this op.
        public let before: [String]
        /// Tokens of the new (after) text covered by this op.
        public let after: [String]
    }

    static func key(_ w: String) -> String { OutputGuard.normWords(w).joined(separator: " ") }

    /// Diff of whitespace tokens. Adjacent delete+insert runs are merged into one replacement.
    public static func diff(before: String, after: String) -> [Op] {
        let a = before.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let b = after.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let ka = a.map(key), kb = b.map(key)
        var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        if !a.isEmpty && !b.isEmpty {
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    dp[i][j] = ka[i] == kb[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var ops: [Op] = []
        var i = 0, j = 0
        var del: [String] = [], ins: [String] = []
        func flush() {
            if !del.isEmpty || !ins.isEmpty {
                let kind: Kind = del.isEmpty ? .inserted : (ins.isEmpty ? .deleted : .replaced)
                ops.append(Op(kind: kind, before: del, after: ins))
                del = []; ins = []
            }
        }
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, ka[i] == kb[j] {
                flush()
                ops.append(Op(kind: .same, before: [a[i]], after: [b[j]]))
                i += 1; j += 1
            } else if j < b.count, (i == a.count || dp[i][j + 1] >= dp[i + 1][j]) {
                ins.append(b[j]); j += 1
            } else {
                del.append(a[i]); i += 1
            }
        }
        flush()
        return ops
    }

    /// Share of reference words that were changed, dropped or added (0...1+).
    public static func changedShare(before: String, after: String) -> Double {
        let ops = diff(before: before, after: after)
        let total = before.split(whereSeparator: { $0.isWhitespace }).count
        guard total > 0 else { return 0 }
        var changed = 0
        for op in ops where op.kind != .same { changed += max(op.before.count, op.after.count) }
        return Double(changed) / Double(total)
    }
}
