import CoreImage
import Foundation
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
        /// Best reading, plus other readings worth showing.
        case suggestion(String, alternatives: [String])
        /// There is ink, but nothing could be read twice the same way.
        case unreadable
    }

    /// Paper-brand marks printed on the backs; never part of the description.
    static let paperBrands = ["AGFA", "KODAK", "FUJI", "FUJICOLOR", "KONICA", "ILFORD", "PRESTIGE", "PAPER", "CRYSTAL", "ARCHIVE"]

    /// Share of sampled pixels dark enough to be ink. Paper logos are printed pale and stay below this.
    public static func inkShare(_ image: RGBImage) -> Double {
        var dark = 0, total = 0
        image.pixels.withUnsafeBufferPointer { px in
            for y in stride(from: 0, to: image.height, by: 3) {
                for x in stride(from: 0, to: image.width, by: 3) {
                    let i = (y * image.width + x) * 4
                    if max(px[i], px[i + 1], px[i + 2]) < 110 { dark += 1 }
                    total += 1
                }
            }
        }
        return total > 0 ? Double(dark) / Double(total) : 0
    }

    /// - angleStep: only used when the writing has no clear direction (then the back is read at several rotations).
    /// - maxSide: reading size; 1200 px read thick marker best in tests (3 of 3 scans, against 2 of 3 at 1600).
    public static func read(_ back: RGBImage, angleStep: Double = 45, maxSide: Int = 1200) -> Result {
        // Ignore a 3% border: the scanner's crop can leave a dark edge.
        let border = max(back.width, back.height) * 3 / 100
        let inner = back.trimmed(by: border)
        if inkShare(inner) < 0.0005 { return .blank }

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
        var printed = Set(lines.indices.filter { isLabPrint(lines[$0].0) || isCompanyPrint(lines[$0].0) })
        // Grow each printed block line by line (a stamp's address runs on below its name).
        var grew = !printed.isEmpty
        while grew {
            let more = lines.indices.filter { i in !printed.contains(i) && printed.contains { near(lines[$0].1, lines[i].1) } }
            grew = !more.isEmpty
            printed.formUnion(more)
        }
        return lines.indices.filter { !printed.contains($0) }.map { lines[$0].0 }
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
