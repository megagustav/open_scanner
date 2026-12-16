import CoreImage
import Foundation
import Vision

/// Finds a date printed on a photo:
/// - front: a camera's date imprint, orange 7-segment digits in a corner ("'92 11 24", "25 5 '90");
/// - back: a lab's backprint ("06.00 <1> P3", "<16> 03.05") or a written date ("12/97").
///
/// There is no single standard. Camera imprints mark the year with an apostrophe; Japanese cameras default to
/// year-month-day, others could be set to day-month-year or month-day-year. Lab backprints (Agfa, Kodak, Fuji
/// minilabs) usually give the processing month as month.year, so a front date (when the photo was taken) wins
/// over a back date (when it was printed, a little later).
public enum DateDetector {
    public enum Source: String, Sendable { case front, back }

    public struct Found: Sendable, Equatable {
        public let date: PhotoDate
        public let source: Source
        /// The text it was read from.
        public let text: String
        /// False when the order of day/month/year had to be guessed (e.g. "03.04").
        public let certain: Bool
        /// Where it was read, as a fraction of the picture (front) or the back (top-left origin).
        public var region: CGRect?
        /// Clockwise quarter turns that make the region read the right way up.
        public var turns = 0
    }

    /// Both sides' dates, the one to use first. The front's (when it was taken) normally wins over the back's
    /// (when it was printed), but a photo can't be printed before it was taken, and years between the two
    /// usually mean the camera's clock was never set: then the back's, flagged for a check.
    public static func ordered(front: Found?, back: Found?) -> [Found] {
        guard let front, let back else { return [front, back].compactMap { $0 } }
        func months(_ d: PhotoDate) -> Int? {
            switch d {
            case let .day(y, m, _), let .month(y, m): y * 12 + m
            case let .season(y, s): y * 12 + s.middleMonth
            case let .year(y): y * 12 + 6
            case .unknown: nil
            }
        }
        guard let f = months(front.date), let b = months(back.date), f > b + 1 || b - f > 12 else { return [front, back] }
        var unsure = Found(date: back.date, source: .back, text: back.text, certain: false)
        unsure.region = back.region
        unsure.turns = back.turns
        return [unsure, front]
    }

    // MARK: Reading images

    /// The camera's imprint on the front. Only orange/red light pixels are kept, so the picture itself can't be
    /// misread; then the digits are read in each orientation (portrait photos have them sideways).
    /// `upright`: the picture is known to be the right way up, so the imprint is level or (portrait shots) sideways,
    /// never upside down.
    public static func front(_ picture: RGBImage, upright: Bool = false) -> Found? {
        let (hit, share) = imprintPixels(picture)
        guard share > 0.00002 else { return nil }
        // The right way up gives a valid date, ideally with the apostrophe before the year, in the imprint years.
        var best: (found: Found, score: Int)?
        let turns = upright ? [0, 1, 3] : [0, 1, 2, 3]
        for reading in SevenSegment.read(mask: hit, width: picture.width, height: picture.height, orientations: turns) {
            // As read; or, when that isn't a likely date, with one faded digit taken as its nearest alternative.
            // Regroup only what already looks like an imprint: in groups, and nearly every digit read cleanly.
            let regroup = reading.text.contains(" ") && reading.exact >= reading.digits - 1
            let texts = ([reading.text] + reading.variants).flatMap { regroup ? [$0] + regrouped($0) : [$0] }
            for (k, text) in texts.enumerated() {
                guard let found = parse([text], source: .front) else { continue }
                let plausible = imprintYears.contains(yearOf(found.date))
                if k > 0 && (best.map { imprintYears.contains(yearOf($0.found.date)) } ?? false) { break }
                let score = rank(found) * 10 + (text.contains("'") ? 5 : 0) + reading.exact
                    + (plausible ? 8 : 0) - (k > 0 ? 3 : 0)
                if score > best?.score ?? -1 {
                    // Only a clean reading of every digit counts as certain.
                    let clean = found.certain && k == 0 && reading.exact == reading.digits
                    best = (Found(date: found.date, source: .front, text: text, certain: clean,
                                  region: reading.region, turns: reading.turns), score)
                }
            }
        }
        return best?.found
    }

    /// Where `found` was read, with some room around it, turned so it reads the right way up.
    public static func crop(of found: Found, in img: RGBImage) -> RGBImage? {
        guard let r = found.region else { return nil }
        let w = Double(img.width), h = Double(img.height)
        let rect = CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h)
        let pad = min(rect.width, rect.height) * 0.6 + 12
        return img.cropped(to: rect.insetBy(dx: -pad, dy: -pad)).rotated(clockwiseQuarterTurns: found.turns)
    }

    /// Dot-matrix print joined up and down only: its dots overlap sideways but sit ~1 mm apart vertically, so
    /// closing the vertical gaps makes solid characters without running neighbouring ones together.
    public static func closedVertically(_ img: RGBImage, length: Int = 31) -> CGImage? {
        let ci = CIImage(cgImage: img.cgImage())
        let closed = ci.clampedToExtent()
            .applyingFilter("CIMorphologyRectangleMinimum", parameters: ["inputWidth": 1, "inputHeight": length])
            .applyingFilter("CIMorphologyRectangleMaximum", parameters: ["inputWidth": 1, "inputHeight": length])
            .cropped(to: ci.extent)
        return CIContext().createCGImage(closed, from: ci.extent)
    }

    /// Five digits can't be split into pairs: "23 499" may be 23 4 '99 or 2 3 '499… Every split into day, month
    /// and a two-digit year, keeping the apostrophe before the year.
    static func regrouped(_ text: String) -> [String] {
        let digits = text.filter(\.isNumber)
        guard digits.count == 5 else { return [] }
        let d = Array(digits).map(String.init)
        let marked = text.contains("'")
        return [(2, 1), (1, 2), (2, 2)].map { a, b in
            let g1 = d[0..<a].joined(), g2 = d[a..<(a + b)].joined(), g3 = d[(a + b)...].joined()
            // Year first or last; an apostrophe marks it.
            return text.hasPrefix("'") ? "'\(g1) \(g2) \(g3)" : "\(g1) \(g2) \(marked ? "'" : "")\(g3)"
        }
    }

    /// The back as dark ink on white: faint stamps darkened, the paper maker's yellow watermark dropped,
    /// small gaps closed.
    public static func backInk(_ img: RGBImage) -> RGBImage {
        let w = img.width, h = img.height
        var level = [UInt8](repeating: 255, count: w * h)
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<(w * h) {
                let i = p * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if b + 25 < min(r, g) { continue }  // yellow watermark
                let v = min(r, g, b)
                level[p] = UInt8(v >= 232 ? 255 : v <= 182 ? 0 : (v - 182) * 255 / 50)
            }
        }
        // Darkest value nearby (joins dots ~1 mm apart at 600 dpi), first across, then down.
        let radius = 2  // at 600 dpi: closes small gaps without running letters together
        var across = level
        for y in 0..<h {
            for x in 0..<w {
                var m: UInt8 = 255
                for xx in max(0, x - radius)...min(w - 1, x + radius) { m = min(m, level[y * w + xx]) }
                across[y * w + x] = m
            }
        }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                var m: UInt8 = 255
                for yy in max(0, y - radius)...min(h - 1, y + radius) { m = min(m, across[yy * w + x]) }
                let o = (y * w + x) * 4
                out[o] = m; out[o + 1] = m; out[o + 2] = m
            }
        }
        return RGBImage(width: w, height: h, pixels: out)
    }

    /// Where the imprint colour is (dim LED red to bright orange).
    public static func imprintPixels(_ img: RGBImage) -> ([Bool], Double) {
        var hit = [Bool](repeating: false, count: img.width * img.height)
        var ink = 0
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<(img.width * img.height) {
                let i = p * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                let red = r >= 55 && r * 10 >= max(g, b) * 20
                let orange = r >= 170 && b * 100 <= r * 35 && g * 100 >= r * 30 && g * 100 <= r * 75
                let pale = r >= 150 && r - max(g, b) >= 30   // faded, or on a light wall
                let blended = r >= 100 && r - max(g, b) >= 40  // red over something light (a sweater, a stripe)
                if red || orange || pale || blended { hit[p] = true; ink += 1 }
            }
        }
        return (hit, Double(ink) / Double(img.width * img.height))
    }

    /// Printed or written dates on the back, in each orientation.
    public static func back(_ back: RGBImage) -> Found? {
        let ink = backInk(back)
        // Read every way up; a date read more than once wins over a one-off misreading.
        var all: [(found: Found, confidence: Float)] = []
        for turns in 0..<4 {
            let turned = ink.rotated(clockwiseQuarterTurns: turns)
            // As printed, and with dot-matrix print joined into strokes (the closing runs down the turned image,
            // so across the four turns it covers both directions).
            var images = [turned]
            // Printers space their dots differently (Kodak minilabs ~1 mm, others ~0.5 mm): close for both.
            for length in [13, 25] {
                if let cg = closedVertically(turned, length: length), let closed = try? RGBImage(cgImage: cg) { images.append(closed) }
            }
            for (line, box, confidence, upright) in images.flatMap({ recogniseLines($0, maxSide: 2400) }) {
                guard var found = parse([line], source: .back) else { continue }
                found.region = SevenSegment.unturned(box, turns: turns)
                // Text is read even when it's sideways or upside down; its corners say which way it runs.
                found.turns = (turns + upright) % 4
                all.append((found, confidence))
            }
        }
        // Text is sometimes read upside down too; the right way up is read with more confidence.
        let counts = Dictionary(grouping: all, by: { $0.found.date }).mapValues(\.count)
        return all.max { a, b in
            (rank(a.found), counts[a.found.date] ?? 0, a.confidence) < (rank(b.found), counts[b.found.date] ?? 0, b.confidence)
        }?.found
    }

    /// Lines of text and where they are (fractions of the image, top-left origin).
    /// The last value: clockwise quarter turns that make the line read the right way up.
    public static func recogniseLines(_ img: RGBImage, maxSide: Int) -> [(String, CGRect, Float, Int)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        // Backprints are small (2–3 mm on a 10 cm print); the default skips text under 1/32 of the height.
        req.minimumTextHeight = 0.008
        try? VNImageRequestHandler(cgImage: img.downscaled(maxSide: maxSide)).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let best = o.topCandidates(1).first else { return nil }
            let b = o.boundingBox  // Vision's origin is bottom-left
            var upright = 0
            if let q = try? best.boundingBox(for: best.string.startIndex..<best.string.endIndex) {
                // The direction the text runs, in image terms (y down).
                let dx = q.topRight.x - q.topLeft.x, dy = -(q.topRight.y - q.topLeft.y)
                upright = abs(dx) >= abs(dy) ? (dx >= 0 ? 0 : 2) : (dy > 0 ? 3 : 1)
            }
            return (best.string, CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height), best.confidence, upright)
        }
    }

    static func yearOf(_ d: PhotoDate) -> Int {
        switch d {
        case let .day(y, _, _), let .month(y, _), let .season(y, _), let .year(y): y
        case .unknown: 0
        }
    }

    /// Full dates beat months beat years; certain beats guessed.
    static func rank(_ f: Found) -> Int {
        let precision: Int
        switch f.date {
        case .day: precision = 3
        case .month, .season: precision = 2
        case .year: precision = 1
        case .unknown: precision = 0
        }
        return precision * 2 + (f.certain ? 1 : 0)
    }

    // MARK: Parsing text

    /// The best date in some lines of text, or nil.
    public static func parse(_ lines: [String], source: Source, dayFirst: Bool = localeIsDayFirst) -> Found? {
        var found: [Found] = []
        for raw in lines {
            let line = normalise(raw)
            found += threePart(line, raw: raw, source: source, dayFirst: dayFirst)
            if source == .back { found += twoPart(line, raw: raw) + monthName(raw) }
        }
        // Most precise first, then a year when such dates were printed.
        func score(_ f: Found) -> Int { rank(f) * 2 + (imprintYears.contains(yearOf(f.date)) ? 1 : 0) }
        return found.max { score($0) < score($1) }
    }

    /// Common misreadings of digits, unified apostrophes, frame numbers like "<16>" removed.
    static func normalise(_ s: String) -> String {
        var t = ""
        for ch in s {
            switch ch {
            case "O", "o", "D", "Q": t.append("0")
            case "I", "l", "|", "i", "!": t.append("1")
            case "Z", "z": t.append("2")
            case "S", "s": t.append("5")
            case "B": t.append("8")
            case "’", "‘", "`", "´", "ʼ", "′": t.append("'")
            default: t.append(ch)
            }
        }
        return t.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
    }

    public static let localeIsDayFirst: Bool = {
        let f = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "d.M"
        return (f.firstIndex(of: "d") ?? f.endIndex) < (f.firstIndex(of: "M") ?? f.endIndex)
    }()

    /// Years when cameras printed dates on photos and prints carried lab dates.
    static let imprintYears = 1975...2012

    /// Two-digit years on old prints: 70–99 are 19xx, 00–69 are 20xx.
    static func fullYear(_ y: Int) -> Int {
        if y >= 100 { return y }
        return y >= 70 ? 1900 + y : 2000 + y
    }

    static func valid(_ y: Int, _ m: Int, _ d: Int?) -> Bool {
        let year = Calendar.current.component(.year, from: Date())
        guard (1900...year).contains(y), (1...12).contains(m) else { return false }
        guard let d else { return true }
        return Calendar.current.date(from: DateComponents(year: y, month: m, day: d))
            .map { Calendar.current.component(.day, from: $0) == d } ?? false
    }

    /// "'92 11 24", "25 5 '90", "24.11.92", "11/24/1992".
    static func threePart(_ line: String, raw: String, source: Source, dayFirst: Bool) -> [Found] {
        let pattern = #"(?<![\d:\p{L}])('?)(\d{1,4})\s*([\s./\-])\s*('?)(\d{1,2})\s*([\s./\-])\s*('?)(\d{1,4})(?![\d:])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [Found] = []
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            func g(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            guard let a = Int(g(2)), let b = Int(g(5)), let c = Int(g(8)) else { continue }
            // Written dates on the back use one separator throughout ("24.11.92"); "P3 12/97" is a print code
            // and a month. Camera imprints use spaces.
            if source == .back && (g(3) != g(6) || g(3) == " ") { continue }
            let yearFirst = !g(1).isEmpty || a > 31 || g(2).count == 4
            let yearLast = !g(7).isEmpty || c > 31 || g(8).count == 4
            // Every order the numbers could be in, most likely first; only real dates count. When just one
            // is a real date ("08/30/04": no month 30) it's certain, otherwise the likeliest is a guess.
            var orders: [(y: Int, m: Int, d: Int)] = []
            if yearFirst && !yearLast {
                orders = [(a, b, c), (a, c, b)]  // year-month-day (the camera default), or year-day-month
            } else if yearLast && !yearFirst {
                orders = dayFirst ? [(c, b, a), (c, a, b)] : [(c, a, b), (c, b, a)]
            } else if !yearFirst && !yearLast {
                // Nothing marks the year (all two-digit): day-month-year, month-day-year or year-month-day.
                orders = (dayFirst ? [(c, b, a), (c, a, b)] : [(c, a, b), (c, b, a)]) + [(a, b, c)]
            }
            var dates: [PhotoDate] = []
            for o in orders {
                let y = fullYear(o.y)
                guard valid(y, o.m, o.d) else { continue }
                let date = PhotoDate.day(year: y, month: o.m, day: o.d)
                if !dates.contains(date) { dates.append(date) }
            }
            guard let first = dates.first else { continue }
            out.append(Found(date: first, source: source, text: raw, certain: dates.count == 1))
        }
        return out
    }

    /// "Juni 2001", "Dec '97", "Sommer 1999": a month name (or season) and a year.
    static func monthName(_ raw: String) -> [Found] {
        let pattern = #"(\p{L}{3,})\.?\s*['’]?\s*(\d{4}|\d{2})(?!\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [Found] = []
        for m in re.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            guard let nameRange = Range(m.range(at: 1), in: raw), let yearRange = Range(m.range(at: 2), in: raw),
                  let y = Int(raw[yearRange]) else { continue }
            let year = fullYear(y)
            // Dot-matrix print is often read one letter off ("JUMI", "JUNT"): the nearest month name if it's clear.
            let name = PhotoDate(year: String(year), month: String(raw[nameRange]), day: "") != nil
                ? String(raw[nameRange]) : nearestMonth(String(raw[nameRange])).map(String.init) ?? ""
            guard let date = PhotoDate(year: String(year), month: name, day: ""),
                  case .month = date else {
                if let date = PhotoDate(year: String(year), month: String(raw[nameRange]), day: ""), case .season = date {
                    out.append(Found(date: date, source: .back, text: raw, certain: true))
                }
                continue
            }
            out.append(Found(date: date, source: .back, text: raw, certain: true))
        }
        return out
    }

    /// Month names labs print (German, English, French, Dutch, Italian, Spanish and the Mac's own language).
    static let monthNames: [(String, Int)] = {
        var out: [(String, Int)] = []
        for id in ["de", "en", "fr", "nl", "it", "es", Locale.current.identifier] {
            let f = DateFormatter()
            f.locale = Locale(identifier: id)
            for symbols in [f.monthSymbols ?? [], f.shortMonthSymbols ?? []] {
                for (i, s) in symbols.enumerated() {
                    out.append((s.uppercased().folding(options: .diacriticInsensitive, locale: nil)
                        .trimmingCharacters(in: .punctuationCharacters), i + 1))
                }
            }
        }
        return out
    }()

    /// The month whose name is at most one letter away from `word` (4 letters or more), if one is clearly
    /// closest. Look-alike letters (M/N, I/L/T…) count as half a mistake, so "JUMI" is JUNI rather than JULI.
    static func nearestMonth(_ word: String) -> Int? {
        let w = word.uppercased().folding(options: .diacriticInsensitive, locale: nil)
        guard w.count >= 4 else { return nil }
        var best: [Int: Double] = [:]
        for (name, month) in monthNames where name.count >= 4 {
            let d = editDistance(w, name)
            if d <= 1 { best[month] = min(best[month] ?? d, d) }
        }
        let ranked = best.sorted { $0.value < $1.value }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1 && ranked[1].value == first.value { return nil }
        return first.key
    }

    static let lookAlike: Set<String> = ["MN", "NH", "IL", "IT", "LT", "I1", "L1", "O0", "UV", "EF", "PR", "CG", "OD", "BE"]

    static func editDistance(_ a: String, _ b: String) -> Double {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return Double(max(a.count, b.count)) }
        func swap(_ x: Character, _ y: Character) -> Double {
            if x == y { return 0 }
            return lookAlike.contains(String([x, y])) || lookAlike.contains(String([y, x])) ? 0.5 : 1
        }
        var row = (0...b.count).map(Double.init)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = Double(i)
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + swap(a[i - 1], b[j - 1]))
                prev = cur
            }
        }
        return row[b.count]
    }

    /// Month and year on a backprint: "06.00", "12/97", "03.04" (taken as month.year), "6/1997".
    static func twoPart(_ line: String, raw: String) -> [Found] {
        // Not part of a longer number or date ("24.11.92").
        let pattern = #"(?<!\d)(?<!\d[.,/])(\d{1,4})\s?[./']\s?(\d{2,4})(?!\d)(?![.,/]\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [Found] = []
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            func g(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            guard let a = Int(g(1)), let b = Int(g(2)) else { continue }
            var result: (y: Int, m: Int, certain: Bool)?
            if (1...12).contains(a) {
                // Month first is what labs print; only certain when the other number can't be a month.
                result = (b, a, b == 0 || b > 12 || g(2).count == 4)
            } else if (1...12).contains(b) && g(1).count != 1 {
                result = (a, b, true)
            }
            guard let r = result else { continue }
            let y = fullYear(r.y)
            guard valid(y, r.m, nil) else { continue }
            out.append(Found(date: .month(year: y, month: r.m), source: .back, text: raw, certain: r.certain))
        }
        return out
    }
}
