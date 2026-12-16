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
            for (k, text) in ([reading.text] + reading.variants).enumerated() {
                guard let found = parse([text], source: .front) else { continue }
                let plausible = imprintYears.contains(yearOf(found.date))
                if k > 0 && (best.map { imprintYears.contains(yearOf($0.found.date)) } ?? false) { break }
                let score = rank(found) * 10 + (text.contains("'") ? 5 : 0) + reading.exact
                    + (plausible ? 8 : 0) - (k > 0 ? 3 : 0)
                if score > best?.score ?? -1 {
                    // Only a clean reading of every digit counts as certain.
                    let clean = found.certain && k == 0 && reading.exact == reading.digits
                    best = (Found(date: found.date, source: .front, text: text, certain: clean), score)
                }
            }
        }
        return best?.found
    }

    /// The back as dark ink on white: faint stamps darkened, the paper maker's yellow watermark dropped,
    /// and the dots of dot-matrix backprints joined into strokes.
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
        var all: [Found] = []
        for turns in 0..<4 {
            let lines = recognise(ink.rotated(clockwiseQuarterTurns: turns), maxSide: 2400, words: false)
            for line in lines { if let found = parse([line], source: .back) { all.append(found) } }
        }
        let counts = Dictionary(grouping: all, by: { $0.date }).mapValues(\.count)
        return all.max { (rank($0), counts[$0.date] ?? 0) < (rank($1), counts[$1.date] ?? 0) }
    }

    public static func recognise(_ img: RGBImage, maxSide: Int, words: Bool) -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        // Backprints are small (2–3 mm on a 10 cm print); the default skips text under 1/32 of the height.
        req.minimumTextHeight = 0.008
        try? VNImageRequestHandler(cgImage: img.downscaled(maxSide: maxSide)).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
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
        let pattern = #"(?<![\d:])('?)(\d{1,4})\s*[\s./\-]\s*('?)(\d{1,2})\s*[\s./\-]\s*('?)(\d{1,4})(?![\d:])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [Found] = []
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            func g(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            guard let a = Int(g(2)), let b = Int(g(4)), let c = Int(g(6)) else { continue }
            let yearFirst = !g(1).isEmpty || a > 31 || g(2).count == 4
            let yearLast = !g(5).isEmpty || c > 31 || g(6).count == 4
            var result: (y: Int, m: Int, d: Int, certain: Bool)?
            if yearFirst && !yearLast {
                // Year-month-day (the camera default); year-day-month only if the middle can't be a month.
                result = b <= 12 ? (a, b, c, true) : (a, c, b, true)
            } else if yearLast && !yearFirst {
                if a > 12 && b <= 12 { result = (c, b, a, true) }
                else if b > 12 && a <= 12 { result = (c, a, b, true) }
                else { result = dayFirst ? (c, b, a, false) : (c, a, b, false) }
            }
            guard let r = result else { continue }
            let y = fullYear(r.y)
            guard valid(y, r.m, r.d) else { continue }
            out.append(Found(date: .day(year: y, month: r.m, day: r.d), source: source, text: raw, certain: r.certain))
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
            guard let date = PhotoDate(year: String(year), month: String(raw[nameRange]), day: ""),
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
