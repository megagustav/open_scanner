import Foundation

/// Tidying text read off a back into a caption.
public enum CaptionCleanup {
    /// Bullets gone, scraps of the paper's printed watermark gone ("ACTI 'URE", "poN ER RED"), and a note in
    /// capitals in sentence case.
    public static func tidy(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"[•·▪◦●]"#, with: " ", options: .regularExpression)
        t = latinLetters(t)
        t = withoutWatermark(t)
        t = sentenceCase(t)
        t = t.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " ,;-–").union(.whitespaces))
    }

    /// Notes are in English, German or French: a Cyrillic look-alike is the Latin letter ("ІЯ" → "IR"), and an
    /// accent the note's language doesn't use is a misread ("hần ich mạl" → "han ich mal"; no "é" in English).
    static func latinLetters(_ text: String) -> String {
        let lookAlike: [Character: String] = [
            "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T",
            "Х": "X", "І": "I", "Ј": "J", "Ѕ": "S", "Я": "R", "И": "N", "Л": "L", "П": "N", "Г": "r", "Д": "D",
            "а": "a", "в": "b", "е": "e", "к": "k", "м": "m", "н": "n", "о": "o", "р": "p", "с": "c", "т": "t",
            "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s", "я": "r", "и": "u", "л": "l", "п": "n", "г": "r",
            "д": "d", "ь": "b", "ц": "u", "ш": "w", "щ": "w", "з": "3", "ы": "bl", "ё": "e", "ї": "i"]
        let language = BackReader.language(of: text)
        let keep: Set<Character> = switch language {
        case "en-US": []
        case "de-DE": Set("äöüÄÖÜß")
        default: Set("äöüÄÖÜßàâæçéèêëîïôœùûÿÀÂÆÇÉÈÊËÎÏÔŒÙÛŸ")
        }
        var out = ""
        for c in text {
            if let latin = lookAlike[c] { out += latin; continue }
            guard c.isLetter, !c.isASCII, !keep.contains(c) else { out.append(c); continue }
            // The letter without its marks, when that's a plain Latin letter.
            let bare = String(c).decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
            let plain = String(String.UnicodeScalarView(bare))
            out += plain.count == 1 && plain.first!.isASCII ? plain : String(c)
        }
        return out
    }

    /// What paper makers print on the back: its scraps are read as short words in capitals.
    static let watermark = ["THISPAPERMANUFACTUREDBYKODAK", "KODAKPAPER", "AGFA", "FUJICOLOR", "KONICA", "ILFORD",
                            "ROYALPAPER", "EKTACOLOR", "GOLD", "CRYSTALARCHIVE",
                            "INDEUTSCHLANDHERGESTELLT", "PAPIER"]

    /// The whole reading is the paper maker's print ("HERGESTELLT", "WERGESTELLT"): nothing written.
    public static func isOnlyWatermark(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.uppercased().filter(\.isLetter) }.filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= 3 else { return false }
        let print = ["HERGESTELLT", "DEUTSCHLAND", "MANUFACTURED", "KODAK", "PAPER", "PAPIER", "AGFA", "THIS"]
        return words.allSatisfy { w in isScrap(w) || print.contains { BackReader.editDistance($0, w) <= 2 } }
    }

    static func isScrap(_ word: String) -> Bool {
        let w = word.uppercased().filter(\.isLetter)
        return w.count >= 2 && w.count <= 6 && watermark.contains { $0.contains(w) }
    }

    /// Scraps of the paper maker's print: two or more short words in capitals in a row with a scrap among them
    /// ("TURE DA"), and a tail of capitals and short made-up words after the note ("ACTI 'URE", "jeded NUF ONE").
    static func withoutWatermark(_ text: String) -> String {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        // A note all in capitals has no scraps to tell apart.
        let letters = text.filter(\.isLetter)
        guard Double(letters.filter(\.isUppercase).count) < 0.6 * Double(max(letters.count, 1)) else { return text }
        func capitals(_ w: String) -> Bool {
            let l = w.filter(\.isLetter); return l.count >= 1 && l.count <= 9 && l.allSatisfy(\.isUppercase) && !w.contains(where: \.isNumber)
        }
        var drop = Set<Int>()
        var i = 0
        while i < words.count {
            var j = i
            while j < words.count && capitals(words[j]) { j += 1 }
            let run = i..<j
            if run.count >= 2 && run.contains(where: { isScrap(words[$0]) && words[$0].filter(\.isLetter).count >= 2 }) {
                drop.formUnion(run)
            }
            i = max(j, i + 1)
        }
        // The tail: capitals, signs and short lower-case words without punctuation of their own.
        var k = words.count
        while k > 0 {
            let w = words[k - 1]
            let l = w.filter(\.isLetter)
            let lowerScrap = l.count <= 5 && l.allSatisfy(\.isLowercase) && !(w.last.map { ",.;:!?)".contains($0) } ?? false)
            guard capitals(w) || l.isEmpty || lowerScrap else { break }
            k -= 1
        }
        let tail = k..<words.count
        let tailCaps = tail.filter { capitals(words[$0]) }
        if k > 0, tailCaps.count >= 2, tailCaps.contains(where: { words[$0].filter(\.isLetter).count >= 3 }) { drop.formUnion(tail) }
        words = words.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        return words.joined(separator: " ")
    }

    /// A note written all in capitals, in sentence case ("HOME OF THE WENKS." → "Home of the wenks.").
    public static func sentenceCase(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        guard letters.count >= 8, Double(letters.filter(\.isUppercase).count) >= 0.85 * Double(letters.count) else { return text }
        var out = ""
        var start = true
        for c in text.lowercased() {
            if c.isLetter && start { out += c.uppercased(); start = false } else { out.append(c) }
            if ".!?".contains(c) { start = true }
        }
        return out
    }

    /// Names that recur in a batch's notes ("Wenk", "Meikrantz", "Conyngham"), from all of them.
    public static func names(in texts: [String]) -> [String: Int] {
        var count: [String: Int] = [:]
        for t in texts {
            let caps = Set(t.split(whereSeparator: \.isWhitespace).map { BackReader.cleanWord($0) }
                .filter { $0.count >= 4 && $0.first!.isUppercase && $0.dropFirst().allSatisfy(\.isLowercase) })
            for w in caps { count[w, default: 0] += 1 }
        }
        return count
    }

    /// Near-misses of names in `names` fixed ("Menk" → "Wenk", "Relsenweaver's" → "Reisenweaver's",
    /// "Frank furt" → "Frankfurt"): a name counts when it's in two notes, or twice in this one.
    public static func harmonised(_ text: String, names: [String: Int]) -> String {
        var own = names
        for (w, n) in CaptionCleanup.names(in: [text]) { own[w, default: 0] += n }
        // Within this note, a name written twice the same way counts too.
        let words = text.split(whereSeparator: \.isWhitespace).map { BackReader.cleanWord($0) }
        for w in Set(words) where words.filter({ $0 == w }).count >= 2 && w.count >= 4 && w.first?.isUppercase == true {
            own[w, default: 0] += 1
        }
        // A rare "name" a letter off a far more common one is its misreading ("Went" twice, "Wenk" in 15 notes).
        let known = own.filter { name, n in
            n >= 2 && !own.contains { other, m in
                m >= 3 * n && other != name && BackReader.editDistance(other.lowercased(), name.lowercased()) <= 1
            }
        }.map(\.key)
        guard !known.isEmpty else { return text }
        func match(_ w: String) -> String? {
            guard w.count >= 4, !known.contains(w) else { return nil }
            let tolerance = w.count >= 7 ? 2 : 1
            let close = known.filter { abs($0.count - w.count) <= tolerance && BackReader.editDistance($0.lowercased(), w.lowercased()) <= tolerance }
            guard close.count == 1 else { return nil }
            return close[0]
        }
        var tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < tokens.count {
            var core = BackReader.cleanWord(tokens[i])
            // A name's possessive: the name ("Relsenweaver's" → "Relsenweaver").
            for s in ["'s", "’s"] where core.hasSuffix(s) { core = String(core.dropLast(2)) }
            // Split in two: "Frank furt", "Erik a".
            if i + 1 < tokens.count, core.first?.isUppercase == true {
                let joined = core + BackReader.cleanWord(tokens[i + 1])
                if known.contains(joined) || (match(joined) != nil && !known.contains(core)) {
                    let name = known.contains(joined) ? joined : match(joined)!
                    tokens[i] = replace(tokens[i], core, name) + trailing(tokens[i + 1])
                    tokens.remove(at: i + 1)
                    i += 1
                    continue
                }
            }
            if core.first?.isUppercase == true, let name = match(core) { tokens[i] = replace(tokens[i], core, name) }
            // A name written in lower case ("ellen and erika wenk").
            else if core.first?.isLowercase == true, core.count >= 4, let name = known.first(where: { $0.lowercased() == core }) {
                tokens[i] = replace(tokens[i], core, name)
            }
            i += 1
        }
        return tokens.joined(separator: " ")
    }

    static func replace(_ token: String, _ core: String, _ name: String) -> String {
        guard let r = token.range(of: core) else { return token }
        return token.replacingCharacters(in: r, with: name)
    }

    static func trailing(_ token: String) -> String {
        String(token.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
    }
}
