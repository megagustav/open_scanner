import Foundation

/// Fixes the user made to captions read off backs, learned so the same misreading is fixed next time:
/// "Wie Benhasel" → "Weißenhasel" once, and every later back in the batch gets it right.
public enum CaptionCorrections {
    /// Word runs replaced between what was read and what the user kept: short runs (up to 3 words each way) that
    /// still look alike, so a rewrite isn't taken for a correction. Keys and values without edge punctuation.
    public static func learn(read: String, kept: String) -> [String: String] {
        let a = words(read), b = words(kept)
        let ca = a.map(clean), cb = b.map(clean)
        // Longest common subsequence of the cleaned words, then the runs between matches.
        var lcs = [[Int]](repeating: [Int](repeating: 0, count: cb.count + 1), count: ca.count + 1)
        for i in stride(from: ca.count - 1, through: 0, by: -1) {
            for j in stride(from: cb.count - 1, through: 0, by: -1) {
                lcs[i][j] = ca[i] == cb[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [String: String] = [:]
        var i = 0, j = 0, runA: [String] = [], runB: [String] = []
        func flush() {
            defer { runA = []; runB = [] }
            let from = runA.filter { !$0.isEmpty }, to = runB.filter { !$0.isEmpty }
            guard !from.isEmpty, !to.isEmpty, from.count <= 3, to.count <= 3 else { return }
            let x = from.joined(separator: " "), y = to.joined(separator: " ")
            guard x != y, BackReader.editDistance(x, y) <= max(x.count, y.count) / 2 + 1 else { return }
            out[x] = y
        }
        while i < ca.count || j < cb.count {
            if i < ca.count, j < cb.count, ca[i] == cb[j] {
                flush(); i += 1; j += 1
            } else if j < cb.count, i == ca.count || lcs[i][j + 1] >= lcs[i + 1][j] {
                runB.append(cb[j]); j += 1
            } else {
                runA.append(ca[i]); i += 1
            }
        }
        flush()
        return out
    }

    /// `text` with the learned fixes applied, word for word (punctuation around the words is kept).
    public static func apply(_ text: String, _ fixes: [String: String]) -> String {
        guard !fixes.isEmpty else { return text }
        let keys = fixes.keys.map { ($0, $0.split(separator: " ").map(String.init)) }.sorted { $0.1.count > $1.1.count }
        var tokens = words(text)
        var i = 0
        while i < tokens.count {
            var replaced = false
            for (key, parts) in keys where i + parts.count <= tokens.count {
                let span = tokens[i..<(i + parts.count)]
                guard zip(span, parts).allSatisfy({ clean($0) == $1 }), let value = fixes[key] else { continue }
                // Keep what stood around the words: "(Wie Benhasel," → "(Weißenhasel,".
                let first = span.first!, last = span.last!
                let bare = { (w: String) in BackReader.cleanWord(w).isEmpty }
                let lead = bare(first) ? "" : String(first.prefix { !$0.isLetter && !$0.isNumber })
                let trail = bare(last) ? "" : String(last.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
                let new = value.split(separator: " ").map(String.init)
                var fixed = new
                fixed[0] = lead + fixed[0]
                fixed[fixed.count - 1] += trail
                tokens.replaceSubrange(i..<(i + parts.count), with: fixed)
                i += new.count
                replaced = true
                break
            }
            if !replaced { i += 1 }
        }
        return tokens.joined(separator: " ")
    }

    /// A word without the punctuation around it; a sign on its own ("+", "&") stays as it is.
    static func clean(_ word: String) -> String {
        let c = BackReader.cleanWord(word)
        return c.isEmpty ? word : c
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
