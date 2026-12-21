import AppKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Makes a note read off a back read as written: the Mac's own language model fixes misread words ("Maintain,
/// Pa" → "Mountain, Pa", "Prom it's location" → "From its location"). Every change is checked against what was
/// read, so nothing is made up: a changed word stays only when another reading has it, or when it's a real word
/// close to what was read. Anything else is put back as read.
public enum Proofreader {
    /// The note proofread, or nil when the language model isn't there (Apple Intelligence off, or an older Mac).
    /// - readings: other readings of the same note; their words count as read.
    public static func proofread(_ text: String, readings: [String]) async -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable,
              text.split(whereSeparator: \.isWhitespace).count >= 3 else { return nil }
        let session = LanguageModelSession(instructions: instructions)
        guard let fixed = try? await session.respond(to: text, generating: ProofreadNote.self).content.text else { return nil }
        return await MainActor.run { checked(fixed, against: text, readings: readings) }
        #else
        return nil
        #endif
    }

    static let instructions = """
    You proofread machine readings of handwritten notes on the backs of family photos. The reading has letters \
    wrong. Fix each word that isn't a real word, or doesn't make sense where it stands, to the word the writer \
    meant, judging by its letters and the sentence ("Maintain, Pa" → "Mountain, Pa", "Prom it's location" → \
    "From its location", "Dauid" → "David", "affer dinner" → "after dinner"). Write in the note's own language. \
    Keep people's names and place names unless they are plainly misread. Don't add, drop or reorder anything, \
    don't rephrase, and don't guess at words you can't make out: leave those as they are.
    """

    /// `fixed`, keeping only the changes the readings support.
    @MainActor static func checked(_ fixed: String, against text: String, readings: [String]) -> String {
        let old = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let new = fixed.split(whereSeparator: \.isWhitespace).map(String.init)
        let key = Proofreader.key
        let pool = Set((readings + [text]).flatMap { $0.split(whereSeparator: \.isWhitespace).map { key(String($0)) } })
        let a = old.map(key), b = new.map(key)
        // Longest common subsequence of the words, then each run between matches on its own.
        var lcs = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [String] = []
        var runA: [String] = [], runB: [String] = []
        func flush() {
            defer { runA = []; runB = [] }
            guard !runA.isEmpty || !runB.isEmpty else { return }
            if accepted(runA, runB, pool: pool) {
                out += runA.count == runB.count ? zip(runB, runA).map(punctuated) : runB
                return
            }
            // Not as a whole: keep the word-for-word fixes at either end ("yeers" → "years" next to a "(?)" kept).
            var head: [String] = [], tail: [String] = []
            while let x = runA.first, let y = runB.first, runA.count > 1 || runB.count > 1, accepted([x], [y], pool: pool),
                  BackReader.editDistance(key(x), key(y)) <= tolerance(key(x)) {
                head.append(punctuated(y, like: x)); runA.removeFirst(); runB.removeFirst()
            }
            while let x = runA.last, let y = runB.last, runA.count > 1 || runB.count > 1, accepted([x], [y], pool: pool),
                  BackReader.editDistance(key(x), key(y)) <= tolerance(key(x)) {
                tail.insert(punctuated(y, like: x), at: 0); runA.removeLast(); runB.removeLast()
            }
            out += head + (accepted(runA, runB, pool: pool) ? runB : runA) + tail
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                flush(); out.append(punctuated(new[j], like: old[i])); i += 1; j += 1
            } else if j < b.count, i == a.count || lcs[i][j + 1] >= lcs[i + 1][j] {
                runB.append(new[j]); j += 1
            } else {
                runA.append(old[i]); i += 1
            }
        }
        flush()
        return out.joined(separator: " ")
    }

    /// The proofread word with the reading's punctuation around it: the model fixes letters, it doesn't move
    /// full stops ("aus. Obestiel") or add commas.
    static func punctuated(_ word: String, like original: String) -> String {
        func core(_ w: String) -> (String, String, String) {
            let chars = Array(w)
            guard let first = chars.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = chars.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return (w, "", "") }
            return (String(chars[..<first]), String(chars[first...last]), String(chars[(last + 1)...]))
        }
        let (lead, _, trail) = core(original), (_, letters, _) = core(word)
        return letters.isEmpty ? original : lead + letters + trail
    }

    /// Whether the words `to` may replace the words `from`.
    @MainActor static func accepted(_ from: [String], _ to: [String], pool: Set<String>) -> Bool {
        // Nothing added out of nowhere, and nothing dropped: not a word, a number, nor the writer's "(?)".
        if from.isEmpty || to.isEmpty { return false }
        let marks = { (w: [String]) in w.joined().filter { $0.isNumber || "?!'’".contains($0) } }
        guard marks(from) == marks(to) else { return false }
        if from.count == to.count {
            return zip(from, to).allSatisfy { x, y in
                let kx = key(x), ky = key(y)
                return kx == ky || pool.contains(ky) || (isWord(ky) && BackReader.editDistance(kx, ky) <= tolerance(kx))
            }
        }
        // Split or joined ("Conyng ham" → "Conyngham"): the same letters, give or take a few.
        let jx = from.map(key).joined(), jy = to.map(key).joined()
        return BackReader.editDistance(jx, jy) <= tolerance(jx) && to.allSatisfy { pool.contains(key($0)) || isWord(key($0)) }
    }

    /// A word for comparing: lower case, without the punctuation around it, apostrophes kept ("Catherman's").
    static func key(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’")).inverted)
    }

    static func tolerance(_ word: String) -> Int {
        word.count <= 3 ? 1 : word.count <= 5 ? 2 : Int((Double(word.count) * 0.4).rounded(.up))
    }

    @MainActor static func isWord(_ word: String) -> Bool {
        guard !word.isEmpty, word.allSatisfy(\.isLetter) else { return word.allSatisfy { $0.isNumber || $0 == "'" } }
        let checker = NSSpellChecker.shared
        for language in ["en", "de"] {
            let miss = checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                             inSpellDocumentWithTag: 0, wordCount: nil)
            if miss.location == NSNotFound { return true }
        }
        return false
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable struct ProofreadNote {
    @Guide(description: "The note with misread words fixed, as one paragraph")
    var text: String
}
#endif
