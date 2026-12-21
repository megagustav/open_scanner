import CoreImage
import Foundation
import NaturalLanguage
import Vision

/// Reads handwriting on the back of a photo (German, English, French).
///
/// Handwriting on old prints is often diagonal or upside down, so the back is read
/// at several rotations and readings that agree are grouped. The result is only a
/// suggestion: the app always shows it next to a picture of the back for review.
public enum BackReader {
    public enum Result: Sendable, Equatable {
        /// No ink on the back (photo-paper logos don't count).
        case blank
        /// Best reading, plus other readings worth showing. `sure`: read clearly, the same way every time.
        case suggestion(String, alternatives: [String], sure: Bool = false)
        /// There is ink, but nothing could be read twice the same way.
        case unreadable
    }

    /// Paper-brand marks printed on the backs; never part of the description.
    static let paperBrands = ["AGFA", "KODAK", "FUJI", "FUJICOLOR", "KONICA", "ILFORD", "PRESTIGE", "PAPER", "CRYSTAL", "ARCHIVE", "POLAROID"]

    /// Share of sampled pixels dark enough to be ink. Paper logos are printed pale and stay below this.
    /// - below: how dark counts as ink (110: pen; 160: pencil too).
    public static func inkShare(_ image: RGBImage, below: UInt8 = 110) -> Double {
        var dark = 0, total = 0
        image.pixels.withUnsafeBufferPointer { px in
            for y in stride(from: 0, to: image.height, by: 3) {
                for x in stride(from: 0, to: image.width, by: 3) {
                    let i = (y * image.width + x) * 4
                    if max(px[i], px[i + 1], px[i + 2]) < below { dark += 1 }
                    total += 1
                }
            }
        }
        return total > 0 ? Double(dark) / Double(total) : 0
    }

    /// The back with stickers painted white (a lab's or paper maker's label, "REVUE oberflächenveredelt"): solid
    /// patches of colour, where writing, even in blue or red ink, is thin strokes on the paper.
    public static func withoutStickers(_ image: RGBImage) -> RGBImage {
        let cell = 4
        let gw = image.width / cell, gh = image.height / cell
        guard gw > 10, gh > 10 else { return image }
        // Coloured cells, sampled at each cell's centre.
        var coloured = [Bool](repeating: false, count: gw * gh)
        image.pixels.withUnsafeBufferPointer { px in
            for gy in 0..<gh {
                for gx in 0..<gw {
                    let i = ((gy * cell + cell / 2) * image.width + gx * cell + cell / 2) * 4
                    let hi = max(px[i], px[i + 1], px[i + 2]), lo = min(px[i], px[i + 1], px[i + 2])
                    coloured[gy * gw + gx] = Int(hi) - Int(lo) > 60
                }
            }
        }
        // Patches: coloured cells joined across small gaps (a sticker's white lettering).
        let gap = 2
        var seen = [Bool](repeating: false, count: gw * gh)
        var boxes: [(x0: Int, y0: Int, x1: Int, y1: Int)] = []
        let mm = 600.0 / 25.4 / Double(cell)  // cells per millimetre at 600 dpi
        for start in coloured.indices where coloured[start] && !seen[start] {
            var stack = [start], count = 0
            seen[start] = true
            var (x0, y0, x1, y1) = (gw, gh, 0, 0)
            while let c = stack.popLast() {
                let cx = c % gw, cy = c / gw
                count += 1
                x0 = min(x0, cx); y0 = min(y0, cy); x1 = max(x1, cx); y1 = max(y1, cy)
                for ny in max(0, cy - gap)...min(gh - 1, cy + gap) {
                    for nx in max(0, cx - gap)...min(gw - 1, cx + gap) {
                        let n = ny * gw + nx
                        if coloured[n] && !seen[n] { seen[n] = true; stack.append(n) }
                    }
                }
            }
            let w = x1 - x0 + 1, h = y1 - y0 + 1
            // A sticker: at least 6 mm across both ways, and mostly colour (strokes fill a small share of their box).
            if Double(min(w, h)) >= 6 * mm && Double(count) >= Double(w * h) * 0.4 { boxes.append((x0, y0, x1, y1)) }
        }
        guard !boxes.isEmpty else { return image }
        if ProcessInfo.processInfo.environment["STICKERS"] != nil {
            for b in boxes { print("sticker", b.x0 * cell, b.y0 * cell, (b.x1 - b.x0 + 1) * cell, (b.y1 - b.y0 + 1) * cell) }
        }
        var out = image
        let margin = Int(1.5 * mm)
        for b in boxes {
            let px0 = max(0, (b.x0 - margin) * cell), px1 = min(image.width, (b.x1 + margin + 1) * cell)
            let py0 = max(0, (b.y0 - margin) * cell), py1 = min(image.height, (b.y1 + margin + 1) * cell)
            for y in py0..<py1 {
                for x in px0..<px1 {
                    let i = (y * image.width + x) * 4
                    out.pixels[i] = 255; out.pixels[i + 1] = 255; out.pixels[i + 2] = 255
                }
            }
        }
        return out
    }

    /// - angleStep: only used when the writing has no clear direction (then the back is read at several rotations).
    /// - maxSide: reading size; 1200 px read thick marker best in tests (3 of 3 scans, against 2 of 3 at 1600).
    public static func read(_ whole: RGBImage, angleStep: Double = 45, maxSide: Int = 1200) -> Result {
        // A postcard: only its message, not the stamp, postmark or address.
        let back = Postcard.messageSide(whole) ?? whole
        let raw = readRaw(back, angleStep: angleStep, maxSide: maxSide)
        guard case let .suggestion(text, alternatives, sure) = raw else { return raw }
        let tidy = CaptionCleanup.tidy(text)
        // One word or less ("NE" from a lab's "NEG.NR."): not worth a caption.
        let words = tidy.split(whereSeparator: \.isWhitespace).filter { $0.filter(\.isLetter).count >= 2 }
        guard words.count >= 2, !CaptionCleanup.isOnlyWatermark(text) else { return .blank }
        // Only pale marks on the back, and the text all in capitals: a faded stamp, not a pencil note.
        let letters = text.filter(\.isLetter)
        let border = max(back.width, back.height) * 3 / 100
        if inkShare(withoutStickers(back.trimmed(by: border))) < 0.0005, Double(letters.filter(\.isUppercase).count) >= 0.85 * Double(letters.count) { return .blank }
        let others = alternatives.map(CaptionCleanup.tidy).filter { !$0.isEmpty && $0 != tidy }
        return .suggestion(tidy, alternatives: Array(NSOrderedSet(array: others).array as! [String]), sure: sure)
    }

    static func readRaw(_ back: RGBImage, angleStep: Double, maxSide: Int) -> Result {
        // Ignore a 3% border: the scanner's crop can leave a dark edge.
        let border = max(back.width, back.height) * 3 / 100
        let inner = withoutStickers(back.trimmed(by: border))
        // Pencil is pale: grey strokes count too ("May 31, 1989 Wießenhasel…" in soft pencil had almost no dark ink).
        if inkShare(inner) < 0.0005 && inkShare(inner, below: 160) < 0.001 { return .blank }

        // Most notes are written along an edge: read the back a quarter turn at a time, at full detail, and keep
        // the clearest reading whole, line by line. A long note ("May 31, 1989 – Home of the Wenks in …") reads
        // far better this way than word by word.
        // Untrimmed: a note can start right at the edge ("May 31, 1989" lost its digits with the border cut off).
        if let whole = wholeReading(withoutStickers(back)) { return whole }

        // Keep only ink: grey, then push everything lighter than ink to white.
        let smallCG = inner.downscaled(maxSide: maxSide)
        let inkOnly = CIImage(cgImage: smallCG)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.35, y: 0.2),
                "inputPoint2": CIVector(x: 0.55, y: 0.75), "inputPoint3": CIVector(x: 0.65, y: 1),
                "inputPoint4": CIVector(x: 1, y: 1)])

        // Handwriting is often diagonal. Turn the back so the writing is level (both ways up),
        // and read it a few times at small offsets: each reading gets different letters wrong.
        var angles: [Double]
        if let small = try? RGBImage(cgImage: smallCG), let theta = writingAngle(small) {
            angles = [0.0, 180].flatMap { flip in [-6.0, -3, 0, 3, 6].map { -theta + flip + $0 } }
        } else {
            angles = Array(stride(from: 0.0, to: 360.0, by: angleStep))
        }

        let ctx = CIContext()
        var readings: [[String]] = []
        for angle in angles {
            let turned = inkOnly.transformed(by: CGAffineTransform(rotationAngle: angle * .pi / 180))
            guard let img = ctx.createCGImage(turned, from: turned.extent) else { continue }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["de-DE", "en-US", "fr-FR"]
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: img).perform([req])
            if ProcessInfo.processInfo.environment["BACKLINES"] != nil {
                for o in req.results ?? [] {
                    guard let c = o.topCandidates(1).first else { continue }
                    print(String(format: "%4.0f° %.2f h%.3f ", angle, c.confidence, o.boundingBox.height), c.string)
                }
            }
            let lines = (req.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0.string, o.boundingBox) } }
            let kept = handwritten(lines)
            let text = kept.joined(separator: " ")
            let words = text.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).map(cleanWord).filter(isUsableWord)
            if !words.isEmpty { readings.append(words) }
        }
        // Only print on it (a lab's stamp, a logo), an index number, or stray marks: nothing worth reading.
        if readings.isEmpty { return .blank }
        let result = combine(readings)
        // Unreadable only when words keep turning up but never agree: real writing to look at. Words in only a
        // few readings are a sticker's or a smudge's.
        if result == .unreadable && readings.count * 2 < angles.count { return .blank }
        return result
    }

    /// The back read a quarter turn at a time: the turn whose lines read most clearly, joined in order, when it
    /// reads clearly enough (otherwise nil: diagonal writing, read at more angles below).
    static func wholeReading(_ back: RGBImage) -> Result? {
        let ink = DateDetector.backInk(back)
        guard let first = wholeReading(ink, languages: nil) else { return nil }
        // Read again in the note's own language, with the language model on: English gets no "é", German its "ß",
        // and misread words lean towards real ones ("Germaky" → "Germany").
        if ProcessInfo.processInfo.environment["BACKLINES"] != nil, case let .suggestion(t, _, _) = first {
            let r = NLLanguageRecognizer(); r.languageConstraints = [.english, .german, .french]; r.processString(t)
            print("language", r.languageHypotheses(withMaximum: 2))
        }
        guard case let .suggestion(text, _, _) = first, let language = language(of: text),
              let again = wholeReading(ink, languages: [language]),
              case let .suggestion(retext, _, _) = again,
              // Only when it's the same note (not a different reading of it).
              editDistance(text, retext) * 4 <= text.count,
              case let .suggestion(_, alternatives, sure) = again else { return withSigns(first) }
        return withSigns(.suggestion(rejoined(retext, as: text), alternatives: alternatives, sure: sure))
    }

    /// A handwritten "+" between two words is read as a "t" on its own ("mother t grandmother").
    static func plusSigns(_ text: String) -> String {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 3 else { return text }
        for i in 1..<(words.count - 1) where words[i] == "t" && words[i - 1].last?.isLetter == true
            && words[i + 1].first?.isLetter == true {
            words[i] = "+"
        }
        return words.joined(separator: " ")
    }

    static func withSigns(_ r: Result) -> Result {
        guard case let .suggestion(text, alternatives, sure) = r else { return r }
        return .suggestion(plusSigns(text), alternatives: alternatives.map(plusSigns), sure: sure)
    }

    /// The language model splits names it doesn't know ("Catherman" → "Cather man"): join a split back when the
    /// first reading had it as one word and the second part starts lower case. A split at a capital stays
    /// ("ElisabethMeykranz" → "Elisabeth Meykranz").
    static func rejoined(_ text: String, as before: String) -> String {
        let known = Set(before.split(whereSeparator: \.isWhitespace).map { cleanWord($0).lowercased() })
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i + 1 < words.count {
            let next = words[i + 1]
            if next.first?.isLowercase == true, known.contains(cleanWord(words[i] + next).lowercased()),
               !known.contains(cleanWord(next).lowercased()) {
                words[i] += next
                words.remove(at: i + 1)
            } else {
                i += 1
            }
        }
        return words.joined(separator: " ")
    }

    /// The language of some text, as a Vision language code ("en-US", "de-DE", "fr-FR"), when it's clear.
    static func language(of text: String) -> String? {
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.english, .german, .french]
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p > 0.8 else { return nil }
        return ["en": "en-US", "de": "de-DE", "fr": "fr-FR"][lang.rawValue]
    }

    static func wholeReading(_ ink: RGBImage, languages: [String]?) -> Result? {
        var readings: [(text: String, score: Double, letters: Int, lines: [String])] = []
        for turns in 0..<4 {
            let lines = DateDetector.recogniseLines(ink.rotated(clockwiseQuarterTurns: turns), maxSide: 2400, languages: languages)
            if ProcessInfo.processInfo.environment["BACKLINES"] != nil {
                for l in lines { print(String(format: "turn %d %.2f ", turns, l.2), l.0) }
            }
            let confidence = Dictionary(lines.map { ($0.0, $0.2) }, uniquingKeysWith: max)
            // Lab and company print go; so do lines with no real word (an index, "1-4").
            // The date goes in the date field, not the caption: "May 31, 1989 - Home of the Wenks" keeps the words.
            let kept = handwritten(lines.map { ($0.0, $0.1) })
                .map { DateDetector.removingDates($0) }
                .filter { line in line.split(whereSeparator: \.isWhitespace).contains { isUsableWord(cleanWord($0)) } }
            guard !kept.isEmpty else { continue }
            let letters = kept.reduce(0) { $0 + $1.filter(\.isLetter).count }
            // Confidence by the line as read (dates taken out afterwards don't change it).
            let rawKept = handwritten(lines.map { ($0.0, $0.1) })
            let mean = rawKept.isEmpty ? 0 : rawKept.reduce(0.0) { $0 + Double(confidence[$1] ?? 0) } / Double(rawKept.count)
            let score = mean * Double(letters)
            readings.append((kept.joined(separator: " "), score, letters, kept))
        }
        // Clear enough: most of its letters read with good confidence, and more than a word or two.
        let clear = readings.filter { $0.letters >= 12 && $0.score >= Double($0.letters) * 0.6 }
        // Of those, the one closest to all the others: each turn gets different letters wrong ("Itome", "Erikz").
        func medoid(_ texts: [String]) -> String? {
            texts.min { a, b in
                let da = texts.reduce(0) { $0 + editDistance(a, $1) }, db = texts.reduce(0) { $0 + editDistance(b, $1) }
                return da != db ? da < db : a < b
            }
        }
        guard let whole = medoid(clear.map(\.text)), let best = clear.first(where: { $0.text == whole }) else { return nil }
        // Readings with the same lines: each line the version closest to the others ("1961" in one, "1989" in three).
        let same = clear.filter { $0.lines.count == best.lines.count }
        let text = same.count >= 3
            ? best.lines.indices.compactMap { i in medoid(same.map { $0.lines[i] }) }.joined(separator: " ")
            : best.text
        let others = clear.map(\.text).filter { $0.lowercased() != text.lowercased() }
        // Sure: every turn read it clearly (full confidence), and the readings differ by a letter in thirty at most.
        let sure = clear.count >= 3 && clear.allSatisfy { $0.score >= Double($0.letters) * 0.95 }
            && clear.allSatisfy { editDistance($0.text, text) * 30 <= max(30, text.count) }
            // and no stray letter on its own ("mother t grandmother": a mark read as a letter, the same each time).
            && !text.split(whereSeparator: \.isWhitespace).map(cleanWord)
                .contains { $0.count == 1 && $0.first!.isLetter && !["a", "A", "I", "y", "à", "e", "o", "u"].contains($0) }
        return .suggestion(text, alternatives: Array(Set(others)).sorted().prefix(2).map { $0 }, sure: sure)
    }

    /// Direction of the writing in degrees (counter-clockwise from horizontal): the main axis of the ink.
    static func writingAngle(_ img: RGBImage) -> Double? {
        var n = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
        img.pixels.withUnsafeBufferPointer { px in
            for y in stride(from: 0, to: img.height, by: 2) {
                for x in stride(from: 0, to: img.width, by: 2) {
                    let i = (y * img.width + x) * 4
                    guard max(px[i], px[i + 1], px[i + 2]) < 110 else { continue }
                    let fx = Double(x), fy = Double(img.height - 1 - y)  // y up, like the rotation below
                    n += 1; sx += fx; sy += fy; sxx += fx * fx; syy += fy * fy; sxy += fx * fy
                }
            }
        }
        guard n > 50 else { return nil }
        let cxx = sxx / n - (sx / n) * (sx / n), cyy = syy / n - (sy / n) * (sy / n), cxy = sxy / n - (sx / n) * (sy / n)
        // Only trust it if the ink is clearly longer one way than the other (a line of writing).
        let spread = sqrt((cxx - cyy) * (cxx - cyy) + 4 * cxy * cxy)
        guard spread > 0.3 * (cxx + cyy) else { return nil }
        return 0.5 * atan2(2 * cxy, cxx - cyy) * 180 / .pi
    }

    /// Lines that aren't print: lab lines go, and so does the rest of a printed block (a lab's stamp with its
    /// address, a logo's slogan) around a line that is clearly print.
    static func handwritten(_ lines: [(String, CGRect)]) -> [String] {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            // Same block: overlapping sideways and within a couple of line heights.
            let gap = max(a.minY - b.maxY, b.minY - a.maxY)
            if a.minX < b.maxX && b.minX < a.maxX && gap < max(a.height, b.height) * 1.6 { return true }
            // Same row, of similar size: printed inline with it (a lab's date and its negative number).
            let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
            return overlap > min(a.height, b.height) * 0.5 && max(a.height, b.height) < min(a.height, b.height) * 1.6
        }
        // A bare code ("A066218", a negative's number printed along the edge) goes on its own: it often runs right
        // next to the writing, and taking its neighbours too would take the note.
        let codes = Set(lines.indices.filter { isCode(lines[$0].0) })
        var printed = Set(lines.indices.filter { !codes.contains($0) && (isLabPrint(lines[$0].0) || isCompanyPrint(lines[$0].0)) })
        // Grow each printed block line by line (a stamp's address runs on below its name).
        var grew = !printed.isEmpty
        while grew {
            let more = lines.indices.filter { i in !printed.contains(i) && printed.contains { near(lines[$0].1, lines[i].1) } }
            grew = !more.isEmpty
            printed.formUnion(more)
        }
        return lines.indices.filter { !printed.contains($0) && !codes.contains($0) }.map { lines[$0].0 }
    }

    /// Mostly digits, no real word: a code or a number, not writing ("A066218", "0009 013 N N N-2", "1-4").
    static func isCode(_ line: String) -> Bool {
        let letters = line.filter(\.isLetter).count, digits = line.filter(\.isNumber).count
        let hasWord = line.split(whereSeparator: { !$0.isLetter }).contains { $0.count >= 3 }
        return digits > 0 && digits >= letters && !hasWord
    }

    /// Words only print has: labs' and studios' stamps, paper and logo slogans.
    static let printWords: Set<String> = [
        "PHOTO", "PHOTOS", "FOTO", "FOTOS", "FOTOLABOR", "LABOR", "STUDIO", "PHOTOGRAPHIE", "FOTOGRAFIE",
        "DROITS", "REPRODUCTION", "INTERDIT", "INTERDITE", "COPYRIGHT", "COPY", "KOPIEREN", "GESTATTET",
        "QUALITÄT", "QUALITÄTS", "QUALITÄTSBILD", "SORGFALT", "HERGESTELLT", "GMBH", "TEL", "TÉL", "FAX",
        "PROFESSIONAL", "PROFESIONALES", "IMAGES", "IMAGENES", "PROTECTED", "PROTEGIDAS", "ENDURA", "DURALIFE",
        "SUPREME", "PREMIUM", "LUSTER", "LUSTRE", "GLOSSY", "MATT", "SEIDENMATT", "HOCHGLANZ", "PAPIER",
        "QUALITY", "QUALITÉ", "PRINTED", "GEDRUCKT", "LABORATOIRE", "LABORATORY", "SERVICE",
    ]

    /// A line that's clearly print: a phone number, a postcode with its town, or words only print has.
    static func isCompanyPrint(_ line: String) -> Bool {
        if line.range(of: #"\d{2}[ .\-/]\d{2}[ .\-/]\d{2}[ .\-/]\d{2}"#, options: .regularExpression) != nil { return true }
        if line.range(of: #"(?<!\d)\d{4,5} [A-ZÄÖÜa-zäöüß]{3,}"#, options: .regularExpression) != nil { return true }
        let words = line.uppercased().split(whereSeparator: { !$0.isLetter })
        return words.contains { w in
            printWords.contains(String(w)) || paperBrands.contains { w.hasPrefix($0) }
        }
    }

    /// Words labs print next to the date (the negative's number and frame).
    static let labWords: Set<String> = ["NEG", "NR", "NO", "NEGNR", "NEG.NR", "NEG.NO", "FILM", "BILD"]

    /// A line the lab printed, not someone's writing: it has the lab's words ("NEG.NR 29  05/96"), or it's
    /// codes, mostly digits with no real word ("0009 013 N N N-2"). A handwritten "Oma 12.5.96" stays.
    static func isLabPrint(_ line: String) -> Bool {
        // The negative's number, however it's misread: "NEG.NR. 00A", "MEG. NR. 5A", "Mr. 140", "Nr 29".
        if line.range(of: #"^\W*([NMH][EÉeé][GgCc6]\W*)?[NMD]i?[Rr]\b\W*([0-9][0-9A-Za-z]{0,3}|[0-9A-Z]{0,4})\W*$"#, options: .regularExpression) != nil
            || line.range(of: #"(?i)\b[NMH]E[GC6]\b\W*[NM][Rr]"#, options: .regularExpression) != nil { return true }
        let letters = line.filter(\.isLetter).count, digits = line.filter(\.isNumber).count
        let hasWord = line.split(whereSeparator: { !$0.isLetter }).contains { $0.count >= 3 }
        if digits > 0 && digits >= letters && !hasWord { return true }
        let words = line.uppercased().split(whereSeparator: { $0.isWhitespace || $0 == ":" || $0 == "-" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,()#")) }
        return words.contains { labWords.contains($0) || $0.hasPrefix("NEG") }
    }

    static func cleanWord<S: StringProtocol>(_ w: S) -> String {
        String(w).trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
    }

    /// At least 2 letters, Latin script (the reader sometimes "sees" Cyrillic), and not a paper brand.
    static func isUsableWord(_ w: String) -> Bool {
        let letters = w.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 2, letters.allSatisfy({ $0.properties.isAlphabetic && $0.value < 0x0370 }) else { return false }
        let upper = w.uppercased()
        return !paperBrands.contains(where: { upper.contains($0) || ($0.contains(upper) && upper.count >= 3) })
    }

    /// Word-by-word vote over several readings of the same writing.
    static func combine(_ readings: [[String]]) -> Result {
        guard !readings.isEmpty else { return .unreadable }
        // Group spellings of the same word; remember where in the line each one appeared.
        struct Group { var spellings: [String] = []; var positions: [Double] = []; var readings = Set<Int>() }
        var groups: [Group] = []
        for (r, words) in readings.enumerated() {
            for (k, w) in words.enumerated() {
                let pos = words.count > 1 ? Double(k) / Double(words.count - 1) : 0.5
                if let g = groups.firstIndex(where: { g in g.spellings.contains { editDistance($0, w) <= max(1, w.count / 3) } }) {
                    groups[g].spellings.append(w); groups[g].positions.append(pos); groups[g].readings.insert(r)
                } else {
                    groups.append(Group(spellings: [w], positions: [pos], readings: [r]))
                }
            }
        }
        // Merge groups linked by any near-match ("Maxim" ~ "Maxime" ~ "Usxime" are one word read differently).
        func close(_ a: String, _ b: String) -> Bool { editDistance(a, b) <= max(1, min(a.count, b.count) / 3) }
        var merged = true
        while merged {
            merged = false
            outer: for a in groups.indices {
                for b in groups.indices where b > a {
                    if groups[a].spellings.contains(where: { x in groups[b].spellings.contains { close(x, $0) } }) {
                        groups[a].spellings += groups[b].spellings
                        groups[a].positions += groups[b].positions
                        groups[a].readings.formUnion(groups[b].readings)
                        groups.remove(at: b)
                        merged = true
                        break outer
                    }
                }
            }
        }
        // A word must turn up in at least a third of the readings (and at least twice).
        let needed = max(2, readings.count / 3)
        let kept = groups.filter { $0.readings.count >= needed }
        guard !kept.isEmpty else { return .unreadable }
        // Each word: the spelling closest to all the others (letters each reading got wrong cancel out).
        let words = kept
            .sorted { $0.positions.reduce(0, +) / Double($0.positions.count) < $1.positions.reduce(0, +) / Double($1.positions.count) }
            .map { g in
                g.spellings.min { a, b in
                    let da = g.spellings.reduce(0) { $0 + editDistance(a, $1) }, db = g.spellings.reduce(0) { $0 + editDistance(b, $1) }
                    return da != db ? da < db : g.spellings.filter { $0 == a }.count > g.spellings.filter { $0 == b }.count
                }!
            }
        let text = words.joined(separator: " ")
        // Other whole readings that differ, most frequent first, for the review panel.
        var counts: [String: Int] = [:]
        for r in readings { counts[r.joined(separator: " "), default: 0] += 1 }
        let alternatives = counts.filter { $0.key.lowercased() != text.lowercased() && $0.value >= 2 }
            .sorted { ($0.value, $0.key.count) > ($1.value, $1.key.count) }.prefix(3).map(\.key)
        return .suggestion(text, alternatives: Array(alternatives))
    }

    static func editDistance(_ x: String, _ y: String) -> Int {
        let a = Array(x.lowercased()), b = Array(y.lowercased())
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(0...b.count)
        for i in 1...a.count {
            var prev = d[0]
            d[0] = i
            for j in 1...b.count {
                let tmp = d[j]
                d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = tmp
            }
        }
        return d[b.count]
    }
}
