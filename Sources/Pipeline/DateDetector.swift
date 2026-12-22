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
        public var date: PhotoDate
        public let source: Source
        /// The text it was read from.
        public var text: String
        /// False when the order of day/month/year had to be guessed (e.g. "03.04").
        public let certain: Bool
        /// Where it was read, as a fraction of the picture (front) or the back (top-left origin).
        public var region: CGRect?
        /// Clockwise quarter turns that make the region read the right way up.
        public var turns = 0
        /// The time of day, from a camera set to print the day and time ("18 17:31").
        public var time: PhotoTime?
        /// Such an imprint's day of the month, before the back's month and year are added (`date` is unknown).
        public var dayOfMonth: Int?
        /// Read from a digital camera's date-and-time stamp, with the year in full.
        public var isDigitalStamp = false
        /// The text reader's best confidence for this date (back only; Vision gives 0.3, 0.5 or 1).
        public var confidence: Float = 1

        public init(date: PhotoDate, source: Source, text: String, certain: Bool, region: CGRect? = nil, turns: Int = 0) {
            self.date = date
            self.source = source
            self.text = text
            self.certain = certain
            self.region = region
            self.turns = turns
        }
    }

    /// Both sides' dates, the one to use first. The front's (when it was taken) normally wins over the back's
    /// (when it was printed), but a photo can't be printed before it was taken, and years between the two
    /// usually mean the camera's clock was never set: then the back's, flagged for a check.
    public static func ordered(front: Found?, back: Found?) -> [Found] {
        // A camera set to day and time ("18 17:31") leaves out the month and year: the lab's back print has them.
        // Without a month and year on the back, the day and time are still kept, last (their date is unknown),
        // to complete a date typed in later.
        if let front, let day = front.dayOfMonth {
            return withDay(day, front, back: back).map { [$0] + (back.map { [$0] } ?? []) }
                ?? ordered(front: nil, back: back) + [front]
        }
        // Prints being scanned are old: a recent date is far more likely a misreading. Keep it, but for a check,
        // and behind a date from the years prints were made.
        func checked(_ f: Found?) -> Found? {
            guard let f, f.certain, !plausibleYears.contains(yearOf(f.date)) else { return f }
            var g = Found(date: f.date, source: f.source, text: f.text, certain: false)
            g.region = f.region
            g.turns = f.turns
            return g
        }
        let front = checked(front), back = checked(back)
        if let f = front, let b = back, !plausibleYears.contains(yearOf(f.date)), plausibleYears.contains(yearOf(b.date)) {
            return [b, f]
        }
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

    /// The back's month and year with the front's day and time: "18 17:31" and ".5'92" make 18 May 1992, 17:31.
    /// Sure when both readings are: every digit of the front read cleanly, the back's date read with full
    /// confidence. The lab printed the month it developed the film, rarely a month after the photo was taken:
    /// not worth a check each time.
    static func withDay(_ day: Int, _ front: Found, back: Found?) -> Found? {
        guard let back, plausibleYears.contains(yearOf(back.date)) else { return nil }
        let (y, m): (Int, Int)
        switch back.date {
        case let .month(by, bm), let .day(by, bm, _): (y, m) = (by, bm)
        default: return nil
        }
        guard valid(y, m, day) else { return nil }
        // A faint stamp read without full confidence ("4" or "5"?) is worth a look.
        var f = Found(date: .day(year: y, month: m, day: day), source: .front, text: front.text,
                      certain: front.certain && back.certain && back.confidence >= 1, region: front.region, turns: front.turns)
        f.time = front.time
        return f
    }

    /// A camera imprint of the day of the month and the time: "18 17:31", the colon often lost or read as an
    /// apostrophe when its lower dot is faint ("18 17 31", "18 17'31", "18 1731"). An apostrophe read clearly before
    /// a year is a date, though: see `scoredFront`.
    static func dayTime(_ text: String) -> (day: Int, time: PhotoTime)? {
        let pattern = #"^\s*(\d{1,2})\s+([01]?\d|2[0-3])\s*['.:]?\s*([0-5]\d)\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func g(_ i: Int) -> Int? { Range(match.range(at: i), in: text).flatMap { Int(text[$0]) } }
        guard let d = g(1), (1...31).contains(d), let h = g(2), let min = g(3),
              let time = PhotoTime(hour: h, minute: min) else { return nil }
        return (d, time)
    }

    // MARK: Reading images

    /// The camera's imprint on the front. Only orange/red light pixels are kept, so the picture itself can't be
    /// misread; then the digits are read in each orientation (portrait photos have them sideways).
    /// `upright`: the picture is known to be the right way up, so the imprint is level or (portrait shots) sideways,
    /// never upside down.
    public static func front(_ picture: RGBImage, upright: Bool = false) -> Found? {
        // A digital camera's yellow date-and-time stamp.
        if let stamped = digitalStamp(picture) { return stamped }
        let (hit, share) = imprintPixels(picture)
        let byColour = share > 0.00002
            ? scoredFront(SevenSegment.read(mask: hit, width: picture.width, height: picture.height), upright: upright) : nil
        if let byColour, byColour.found.certain { return byColour.found }
        // Over red wood, a skin tone or a busy pattern the colour alone doesn't stand out, and a faint digit
        // can drop out: look for what's clearly redder than its surroundings too, and keep the better reading.
        let contrast = imprintContrast(picture)
        let byContrast = scoredFront(SevenSegment.read(mask: contrast, width: picture.width, height: picture.height), upright: upright)
        return [byColour, byContrast].compactMap({ $0 }).max(by: { $0.score < $1.score })?.found
    }

    static func front(_ readings: [SevenSegment.Reading], upright: Bool) -> Found? {
        scoredFront(readings, upright: upright)?.found
    }

    static func scoredFront(_ readings: [SevenSegment.Reading], upright: Bool) -> (found: Found, score: Int)? {
        // The right way up gives a valid date, ideally with the apostrophe before the year, in the imprint years.
        var best: (found: Found, score: Int)?
        // Every way up: the camera may have been held upside down, so even an upright picture's imprint can be.
        // A low mark after a group is an apostrophe seen upside down: the other way up is the right one.
        let flipped = readings.filter(\.upsideDownApostrophe)
        for reading in readings {
            if reading.upsideDownApostrophe { continue }
            let opposite = flipped.contains { f in
                (f.turns + 2) % 4 == reading.turns && f.region.intersects(reading.region)
            }
            // As read; or, when that isn't a likely date, with one faded digit taken as its nearest alternative.
            // Regroup only what already looks like an imprint: in groups, and nearly every digit read cleanly.
            let regroup = reading.text.contains(" ") && reading.exact >= reading.digits - 1
            let texts = ([reading.text] + reading.variants).flatMap { regroup ? [$0] + regrouped($0) : [$0] }
            for (k, text) in texts.enumerated() {
                // A day and a time ("19 10:57", the colon lost or read as an apostrophe) competes with a date
                // read from the same digits: scored like a day in the imprint years, so "19 10 57" isn't taken
                // as 19 October 1957, nor "13 10 '17" as 2017. A date from those years wins a tie ("12 10 05").
                // Only from nearly clean readings, and the time only from an as-read one.
                // An apostrophe marks a year: a day and a time only when the digits make no date from the imprint
                // years, and only as read (a variant with one would make "9 5 '91" 9th, 05:31).
                let apostropheDate = text.contains("'")
                    && (k > 0 || parse([text], source: .front).map { imprintYears.contains(yearOf($0.date)) } ?? false)
                if reading.exact >= reading.digits - 1, !apostropheDate, let (day, time) = dayTime(text) {
                    let clean = k == 0 && reading.exact == reading.digits
                    let score = (6 + (clean ? 1 : 0)) * 10 + reading.exact + 8 - (k > 0 ? 3 : 0)
                        - (upright && reading.turns == 2 && !opposite ? 4 : 0)
                    if score > best?.score ?? -1 {
                        // `certain` here: every digit read cleanly (the date itself is still unknown).
                        var f = Found(date: .unknown, source: .front, text: text, certain: clean,
                                      region: reading.region, turns: reading.turns)
                        f.time = time
                        f.dayOfMonth = day
                        best = (f, score)
                    }
                }
                guard let found = parse([text], source: .front) else { continue }
                let plausible = imprintYears.contains(yearOf(found.date))
                // Digits that make a day and a time don't make a date from a year no imprint was printed in.
                if !plausible && dayTime(text) != nil { continue }
                if k > 0 && (best.map { imprintYears.contains(yearOf($0.found.date)) } ?? false) { break }
                let score = rank(found) * 10 + (text.contains("'") || opposite ? 5 : 0) + reading.exact
                    + (plausible ? 8 : 0) - (k > 0 ? 3 : 0)
                    // The picture's way up is the imprint's too, unless something says otherwise.
                    - (upright && reading.turns == 2 && !opposite ? 4 : 0)
                if score > best?.score ?? -1 {
                    // Only a clean reading of every digit counts as certain.
                    let clean = found.certain && k == 0 && reading.exact == reading.digits
                    best = (Found(date: found.date, source: .front, text: text, certain: clean,
                                  region: reading.region, turns: reading.turns), score)
                }
            }
        }
        return best
    }

    /// Where `found` was read, with some room around it, turned so it reads the right way up.
    public static func crop(of found: Found, in img: RGBImage) -> RGBImage? {
        guard let r = found.region else { return nil }
        let w = Double(img.width), h = Double(img.height)
        let rect = CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h)
        let pad = min(rect.width, rect.height) * 0.6 + 12
        let crop = img.cropped(to: rect.insetBy(dx: -pad, dy: -pad)).rotated(clockwiseQuarterTurns: found.turns)
        // A back's print can be faint; a camera's imprint glows already.
        return found.source == .back ? clearer(crop) : crop
    }

    /// Faint print made easy to check: the crop's darkest ink stretched to near black, its paper to white
    /// (a pale blue stamp on white paper spans only ~180–250).
    public static func clearer(_ img: RGBImage) -> RGBImage {
        var low = [Int](repeating: 0, count: 256), high = [Int](repeating: 0, count: 256)
        let n = img.width * img.height
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<n {
                let i = p * 4
                low[Int(min(px[i], px[i + 1], px[i + 2]))] += 1
                high[Int(max(px[i], px[i + 1], px[i + 2]))] += 1
            }
        }
        func percentile(_ hist: [Int], _ q: Double) -> Int {
            var seen = 0
            for v in 0..<256 { seen += hist[v]; if Double(seen) >= q * Double(n) { return v } }
            return 255
        }
        let lo = percentile(low, 0.01), hi = percentile(high, 0.6)
        guard hi - lo >= 20, hi - lo < 200 else { return img }
        var out = img.pixels
        for p in 0..<n {
            let i = p * 4
            for c in 0..<3 { out[i + c] = UInt8(max(0, min(255, (Int(img.pixels[i + c]) - lo) * 255 / (hi - lo)))) }
        }
        return RGBImage(width: img.width, height: img.height, pixels: out)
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
    /// Share of the back in the tan a paper maker's logo is printed in.
    public static func tanShare(_ img: RGBImage) -> Double {
        var tan = 0, total = 0
        img.pixels.withUnsafeBufferPointer { px in
            for p in stride(from: 0, to: img.width * img.height, by: 7) {
                let i = p * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if r - b > 25 && max(r, g) > 185 && b + 25 >= min(r, g) { tan += 1 }
                total += 1
            }
        }
        return total > 0 ? Double(tan) / Double(total) : 0
    }

    public static func backInk(_ img: RGBImage, dropTan: Bool = false, join radius: Int = 2) -> RGBImage {
        let w = img.width, h = img.height
        var level = [UInt8](repeating: 255, count: w * h)
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<(w * h) {
                let i = p * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if b + 25 < min(r, g) { continue }  // yellow watermark
                if dropTan && r - b > 25 && max(r, g) > 185 { continue }  // pale tan paper logo ("Kodak Royal")
                let v = min(r, g, b)
                level[p] = UInt8(v >= 232 ? 255 : v <= 182 ? 0 : (v - 182) * 255 / 50)
            }
        }
        // Darkest value nearby (joins dots ~1 mm apart at 600 dpi), first across, then down.
        // radius 2 at 600 dpi: closes small gaps without running letters together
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

    /// Pixels clearly redder than what's around them (within ~4 mm): imprint digits over a reddish background.
    /// Twice: the second time the surroundings leave out what the first found, so close-set digits don't
    /// raise their own background.
    public static func imprintContrast(_ img: RGBImage) -> [Bool] {
        let w = img.width / 2, h = img.height / 2  // half resolution is plenty
        var red = [Int32](repeating: 0, count: w * h)
        var bright = [Bool](repeating: false, count: w * h)
        img.pixels.withUnsafeBufferPointer { px in
            for y in 0..<h {
                for x in 0..<w {
                    let i = ((2 * y) * img.width + 2 * x) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                    red[y * w + x] = Int32(r - max(g, b))
                    bright[y * w + x] = r >= 120 && inBorder(x, y, w, h)  // (half resolution)
                }
            }
        }
        let radius = 24
        var found = [Bool](repeating: false, count: w * h)
        for _ in 0..<2 {
            // Integral images of the background's redness and how many pixels it has.
            var sum = [Int64](repeating: 0, count: (w + 1) * (h + 1)), count = [Int32](repeating: 0, count: (w + 1) * (h + 1))
            for y in 0..<h {
                var rs: Int64 = 0, rc: Int32 = 0
                for x in 0..<w where true {
                    if !found[y * w + x] { rs += Int64(red[y * w + x]); rc += 1 }
                    let o = (y + 1) * (w + 1) + x + 1
                    sum[o] = sum[o - w - 1] + rs
                    count[o] = count[o - w - 1] + rc
                }
            }
            var next = [Bool](repeating: false, count: w * h)
            for y in 0..<h {
                let y0 = max(0, y - radius), y1 = min(h, y + radius + 1)
                for x in 0..<w where bright[y * w + x] {
                    let x0 = max(0, x - radius), x1 = min(w, x + radius + 1)
                    let a = y1 * (w + 1) + x1, b = y0 * (w + 1) + x1, c = y1 * (w + 1) + x0, d = y0 * (w + 1) + x0
                    let n = count[a] - count[b] - count[c] + count[d]
                    guard n > 0 else { continue }
                    let mean = Double(sum[a] - sum[b] - sum[c] + sum[d]) / Double(n)
                    let v = Double(red[y * w + x])
                    next[y * w + x] = v >= 50 && v - mean >= 25
                }
            }
            found = next
        }
        var hit = [Bool](repeating: false, count: img.width * img.height)
        for y in 0..<(h * 2) {
            for x in 0..<(w * 2) where found[(y / 2) * w + x / 2] { hit[y * img.width + x] = true }
        }
        return hit
    }

    /// Cameras print the date near a corner of the frame: the edges, not the middle of the picture
    /// (where red sweaters and faces are).
    static func inBorder(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Bool {
        // Only a whole photo has a middle to skip (a crop around an imprint is all imprint).
        guard min(w, h) >= 600 else { return true }  // (at half resolution: 1200 px, 5 cm at 600 dpi)
        let dx = Double(min(x, w - 1 - x)) / Double(w), dy = Double(min(y, h - 1 - y)) / Double(h)
        return (dx < 0.45 && dy < 0.25) || (dx < 0.25 && dy < 0.45)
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
                if (red || orange || pale || blended) && inBorder(p % img.width / 2, p / img.width / 2, img.width / 2, img.height / 2) {
                    hit[p] = true; ink += 1
                }
            }
        }
        return (hit, Double(ink) / Double(img.width * img.height))
    }

    /// Printed or written dates on the back, in each orientation.
    public static func back(_ back: RGBImage) -> Found? {
        let ink = backInk(back)
        // Printers space their dots differently (Kodak minilabs ~1 mm, others ~0.5 mm): close for both first,
        // and only when that finds nothing, for the spacings in between and beyond.
        // Last, without tan: a paper maker's logo printed over the date ("Kodak Royal"). Some labs' ink is warm
        // grey too, so only when nothing else is read.
        let found = read(ink, closing: [13, 25]) ?? read(ink, closing: [9, 17], plain: false)
            ?? (tanShare(back) > 0.025 ? read(backInk(back, dropTan: true), closing: [13, 25]) : nil)
            ?? (blueShare(back) > 0.0003 ? blueStamp(back) : nil)
        return found
    }

    /// A pale blue lab stamp (":9'85:"), read twice. Joining its dots gives sturdy strokes but can close the
    /// gap in a 9's hook (read as 8); blurring keeps the gap but can lose a stroke elsewhere ("85" as "05").
    /// So the year from the joined ink, the month from the blurred one.
    static func blueStamp(_ back: RGBImage) -> Found? {
        let joined = read(blueInk(back, soft: false), closing: [13, 25], tiesToYear: true)
        let soft = read(blueInk(back, soft: true), closing: [])
        guard let joined else { return soft }
        guard let soft else { return joined }
        let year = yearOf(joined.date)
        if yearOf(soft.date) == year { return soft }
        switch soft.date {
        case let .day(_, month, _), let .month(_, month):
            var found = joined
            found.date = .month(year: year, month: month)
            return found
        default: return joined
        }
    }

    /// Share of the back in a lab stamp's pale cyan (":9'85:"), bluer than the paper and its grey logo.
    public static func blueShare(_ img: RGBImage) -> Double {
        var blue = 0, total = 0
        img.pixels.withUnsafeBufferPointer { px in
            for p in stride(from: 0, to: img.width * img.height, by: 7) {
                let i = p * 4
                if Int(px[i + 2]) - Int(px[i]) >= 30 { blue += 1 }
                total += 1
            }
        }
        return total > 0 ? Double(blue) / Double(total) : 0
    }

    /// The yellow date and time a digital camera stamps into its photos, as dark ink on white.
    public static func yellowInk(_ img: RGBImage) -> (RGBImage, Double) {
        var out = [UInt8](repeating: 255, count: img.width * img.height * 4)
        var hits = 0
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<(img.width * img.height) {
                // Stamped along an edge or in a corner, never in the middle (yellow clothes, a sunflower).
                let x = p % img.width, y = p / img.width
                guard x * 4 < img.width || x * 4 > img.width * 3 || y * 4 < img.height || y * 4 > img.height * 3 else { continue }
                let i = p * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                // Yellow to ochre (the stamp is muted printed over a dark scene): red and green up, blue well
                // below. Wood and sand pass too; only a full date read from it counts.
                if r >= 120, g >= 100, r - g <= 60, g - b >= 40, r - b >= 60 {
                    out[i] = 0; out[i + 1] = 0; out[i + 2] = 0
                    hits += 1
                }
            }
        }
        // A white margin (text at the very edge is read short, "007/03/14") and a slight blur that joins the
        // strokes the colour test leaves broken.
        let pad = 48, w = img.width + pad * 2, h = img.height + pad * 2
        var framed = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<img.height {
            let from = y * img.width * 4, to = ((y + pad) * w + pad) * 4
            framed.replaceSubrange(to..<(to + img.width * 4), with: out[from..<(from + img.width * 4)])
        }
        let plain = RGBImage(width: w, height: h, pixels: framed)
        let share = Double(hits) / Double(max(1, img.width * img.height))
        let ci = CIImage(cgImage: plain.cgImage())
        let soft = ci.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: ci.extent)
        guard let cg = CIContext().createCGImage(soft, from: ci.extent), let r = try? RGBImage(cgImage: cg) else { return (plain, share) }
        return (r, share)
    }

    /// A digital photo's stamped date and time, "2007/03/14 18:56", read every way up. Only a full
    /// four-digit year, month and day count (the type is clean, so a read is sure); the time comes along.
    public static func digitalStamp(_ picture: RGBImage) -> Found? {
        let (ink, share) = yellowInk(picture)
        if ProcessInfo.processInfo.environment["DATELINES"] != nil { print("yellow share", share) }
        guard share > 0.0002 else { return nil }
        let pattern = #"((?:19|20)\d\d)\s*[/.\-]\s*(\d{1,2})\s*[/.\-]\s*(\d{1,2})(?:\s+(\d{1,2})\s*[:.]\s*(\d\d))?"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        var all: [(Found, Float)] = []
        for turns in 0..<4 {
            for (raw, box, confidence, upright) in recogniseLines(ink.rotated(clockwiseQuarterTurns: turns), maxSide: 3000) {
                // Look-alikes in the stamp's font: O for 0, l and I for 1.
                let line = String(raw.map { "Oo".contains($0) ? "0" : "lI|".contains($0) ? "1" : $0 })
                if ProcessInfo.processInfo.environment["DATELINES"] != nil { print("stamp turn \(turns) \(confidence) \(line)") }
                guard let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
                func n(_ k: Int) -> Int? { Range(m.range(at: k), in: line).flatMap { Int(line[$0]) } }
                guard let y = n(1), let mo = n(2), let d = n(3), valid(y, mo, d),
                      y <= Calendar.current.component(.year, from: Date()) else { continue }
                // The box is in the padded image: back to the picture's own.
                let u = SevenSegment.unturned(box, turns: turns)
                let px = 48.0 / Double(picture.width), py = 48.0 / Double(picture.height)
                let region = CGRect(x: u.minX * (1 + 2 * px) - px, y: u.minY * (1 + 2 * py) - py,
                                    width: u.width * (1 + 2 * px), height: u.height * (1 + 2 * py))
                var f = Found(date: .day(year: y, month: mo, day: d), source: .front, text: line, certain: true,
                              region: region, turns: (turns + upright) % 4)
                f.isDigitalStamp = true
                if let h = n(4), let mi = n(5), h < 24, mi < 60 { f.time = PhotoTime(hour: h, minute: mi) }
                all.append((f, confidence))
            }
        }
        // Read upside down too: the most confident reading, with a time if one has it.
        return all.max { ($0.0.time != nil ? 1 : 0, $0.1) < ($1.0.time != nil ? 1 : 0, $1.1) }?.0
    }

    /// Only the bluish ink, by how much bluer than red it is: a pale stamp is barely darker than the paper,
    /// fainter than the paper maker's grey logo, but far bluer than either.
    public static func blueInk(_ img: RGBImage, soft: Bool) -> RGBImage {
        let (hi, lo) = soft ? (30, 8) : (35, 12)
        var out = [UInt8](repeating: 255, count: img.width * img.height * 4)
        img.pixels.withUnsafeBufferPointer { px in
            for p in 0..<(img.width * img.height) {
                let i = p * 4
                let d = Int(px[i + 2]) - Int(px[i])
                let v = UInt8(d >= hi ? 0 : d <= lo ? 255 : (hi - d) * 255 / (hi - lo))
                out[i] = v; out[i + 1] = v; out[i + 2] = v
            }
        }
        let plain = RGBImage(width: img.width, height: img.height, pixels: out)
        guard soft else { return backInk(plain) }
        let ci = CIImage(cgImage: plain.cgImage())
        let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: ci.extent)
        guard let cg = CIContext().createCGImage(blurred, from: ci.extent), let r = try? RGBImage(cgImage: cg) else { return plain }
        return r
    }

    /// The back's date, read every way up, as printed and with dot-matrix print joined into strokes.
    /// - tiesToYear: a month read about as often as another ("9'85", and its twin stamp faded to "8'85"): the year only.
    static func read(_ ink: RGBImage, closing lengths: [Int], plain: Bool = true, maxSide: Int = 2400, tiesToYear: Bool = false) -> Found? {
        // A date read more than once wins over a one-off misreading.
        var all: [(found: Found, confidence: Float)] = []
        for turns in 0..<4 {
            let turned = ink.rotated(clockwiseQuarterTurns: turns)
            // The closing runs down the turned image, so across the four turns it covers both directions.
            var images = plain ? [turned] : []
            for length in lengths {
                if let cg = closedVertically(turned, length: length), let closed = try? RGBImage(cgImage: cg) { images.append(closed) }
            }
            for (line, box, confidence, upright) in images.flatMap({ recogniseLines($0, maxSide: maxSide) }) {
                if ProcessInfo.processInfo.environment["DATELINES"] != nil {
                    print("turn \(turns) up \(upright) \(String(format: "%.2f", confidence)) \(line)")
                }
                guard var found = parse([line], source: .back) else { continue }
                found.region = SevenSegment.unturned(box, turns: turns)
                // Text is read even when it's sideways or upside down; its corners say which way it runs.
                found.turns = (turns + upright) % 4
                all.append((found, confidence))
            }
        }
        // Text is sometimes read upside down too; the right way up is read with more confidence.
        let counts = Dictionary(grouping: all, by: { $0.found.date }).mapValues(\.count)
        // Read one way up a date can look recent ("10.86" upside down as "98.01" or "01.2020"): an old one wins.
        func old(_ f: Found) -> Int { plausibleYears.contains(yearOf(f.date)) ? 1 : 0 }
        guard var best = all.max(by: { a, b in
            (old(a.found), rank(a.found), counts[a.found.date] ?? 0, a.confidence)
                < (old(b.found), rank(b.found), counts[b.found.date] ?? 0, b.confidence)
        })?.found else { return nil }
        // Joining dots only adds ink: it closes a 9's hook into a 0 or 8 (".12'90." read upright as ".12'00."),
        // never opens a 0 into a 9. The same date with an open digit where the best has a closed one is the print.
        if let open = all.first(where: { $0.confidence >= 0.5 && rank($0.found) == rank(best) && opened(best.date, $0.found.date) }) {
            best = open.found
        }
        best.confidence = all.filter { $0.found.date == best.date }.map(\.confidence).max() ?? 0
        // A handwritten date whose day reads differently each time ("July 11" as 1, 4 and 14): the month only.
        if !best.certain, case let .day(year, month, day) = best.date,
           all.contains(where: { if case let .day(y, m, d) = $0.found.date { return y == year && m == month && d != day }; return false }) {
            best.date = .month(year: year, month: month)
        }
        if tiesToYear {
            func month(_ d: PhotoDate) -> (Int, Int)? {
                switch d { case let .day(y, m, _), let .month(y, m): return (y, m); default: return nil }
            }
            if let (year, m) = month(best.date), counts.contains(where: { date, n in
                month(date).map { $0.0 == year && $0.1 != m } == true && n * 2 >= counts[best.date] ?? 0
                    && !opened(date, best.date)  // "8'85" is "9'85" closed up, not a rival
            }) {
                best.date = .year(year)
            }
        }
        return best
    }

    /// `b` is `a` with closed digits open again: each digit the same, or 0/8 in `a` where `b` has 9, 6 or 3.
    static func opened(_ a: PhotoDate, _ b: PhotoDate) -> Bool {
        func digits(_ d: PhotoDate) -> String? {
            switch d {
            // The year as printed: two digits ("'90" and "'00", not 1990 and 2000).
            case let .day(y, m, d): return String(format: "d%02d%02d%02d", y % 100, m, d)
            case let .month(y, m): return String(format: "m%02d%02d", y % 100, m)
            case let .year(y): return String(format: "y%02d", y % 100)
            default: return nil
            }
        }
        guard let x = digits(a), let y = digits(b), x.count == y.count, x != y else { return false }
        let opens: Set<String> = ["09", "06", "89", "86", "83"]
        return zip(x, y).allSatisfy { p, q in p == q || opens.contains("\(p)\(q)") }
    }

    /// Lines of text and where they are (fractions of the image, top-left origin).
    /// The last value: clockwise quarter turns that make the line read the right way up.
    /// - languages: read only in these (with the language model on), e.g. ["en-US"] for a note in English.
    public static func recogniseLines(_ img: RGBImage, maxSide: Int, languages: [String]? = nil) -> [(String, CGRect, Float, Int)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = languages != nil
        if let languages { req.recognitionLanguages = languages }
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
    /// Digits misread for one another (a faded segment, a smudged stamp).
    static let lookAlikeDigits: [Character: [Character]] = [
        "0": ["8", "6", "9"], "8": ["0", "3", "6", "9", "5"], "3": ["8", "9"], "5": ["6", "9", "3"],
        "6": ["5", "8", "0"], "9": ["5", "8", "3", "0"], "1": ["7"], "7": ["1"],
    ]

    /// The same text with one digit read as a look-alike, where that still gives a date: for when the
    /// rest of a scan says the date as read can't be right.
    public static func lookAlikes(of found: Found) -> [Found] {
        let chars = Array(found.text)
        var out: [Found] = []
        for (i, c) in chars.enumerated() {
            for alt in lookAlikeDigits[c] ?? [] {
                var v = chars
                v[i] = alt
                guard let f = parse([String(v)], source: found.source), !out.contains(where: { $0.date == f.date }) else { continue }
                out.append(Found(date: f.date, source: found.source, text: found.text, certain: false,
                                 region: found.region, turns: found.turns))
            }
        }
        return out
    }

    public static func parse(_ lines: [String], source: Source, dayFirst: Bool = localeIsDayFirst) -> Found? {
        var found: [Found] = []
        for raw in lines {
            let line = normalise(raw)
            found += threePart(line, raw: raw, source: source, dayFirst: dayFirst)
            if source == .back { found += twoPart(line, raw: raw) + dayMonthName(raw) + monthName(raw) + wholeYear(line, raw: raw) }
        }
        // A photo can't be from the future: "May 31, 1989" read as May 2031 is a misreading.
        found.removeAll { isFuture($0.date) }
        // Most precise first, then a year when such dates were printed.
        func score(_ f: Found) -> Int {
            (plausibleYears.contains(yearOf(f.date)) ? 100 : 0) + rank(f) * 2 + (imprintYears.contains(yearOf(f.date)) ? 1 : 0)
        }
        return found.max { score($0) < score($1) }
    }

    /// Common misreadings of digits, unified apostrophes, frame numbers like "<16>" removed.
    static func normalise(_ s: String) -> String {
        let digitLike: [Character: Character] = [
            "O": "0", "o": "0", "D": "0", "Q": "0", "I": "1", "l": "1", "|": "1", "i": "1", "!": "1",
            "Z": "2", "z": "2", "S": "5", "s": "5", "B": "8",
        ]
        let chars = Array(s)
        var t = ""
        for (k, ch) in chars.enumerated() {
            if let digit = digitLike[ch] {
                // Next to an ordinary letter it's a letter ("FB." is a frame code, not "F8."); among digits a digit.
                func wordy(_ j: Int) -> Bool { chars.indices.contains(j) && chars[j].isLetter && digitLike[chars[j]] == nil }
                t.append(wordy(k - 1) || wordy(k + 1) ? ch : digit)
                continue
            }
            switch ch {
            case "’", "‘", "`", "´", "ʼ", "′", "°", "º", "\"", "„", "“", "”": t.append("'")  // a stamp's apostrophe
            case "\\": t.append("/")
            default: t.append(ch)
            }
        }
        // Labs print "04.97<11A>": the bracket before the frame number is often read as a 4 ("04.97411A").
        let bracket = t.replacingOccurrences(of: #"(?<=\d\d[./]\d\d)4(?=\d{1,2}[A-Z]\b)"#, with: "<", options: .regularExpression)
        return bracket.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
    }

    public static let localeIsDayFirst: Bool = {
        let f = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "d.M"
        return (f.firstIndex(of: "d") ?? f.endIndex) < (f.firstIndex(of: "M") ?? f.endIndex)
    }()

    /// Years when cameras printed dates on photos and prints carried lab dates.
    static let imprintYears = 1975...2007
    /// Years the prints being scanned are likely from; later dates are more often misreadings.
    public static let plausibleYears = 1950...2007

    /// A year written on its own ("Kirmes 1987"): only one from the years prints were made.
    static func wholeYear(_ line: String, raw: String) -> [Found] {
        // Only a year on its own: next to other numbers it's part of a code ("SA098 GR08 2063-5", Kodak's).
        guard line.filter(\.isNumber).count == 4 else { return [] }
        guard let re = try? NSRegularExpression(pattern: #"(?<![\d.,/'\-])(19\d\d|20\d\d)(?![\d.,/'\-])"#) else { return [] }
        return re.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: line), let y = Int(line[r]), plausibleYears.contains(y) else { return nil }
            return Found(date: .year(y), source: .back, text: raw, certain: true)
        }
    }

    /// Two-digit years on old prints: 70–99 are 19xx, 00–69 are 20xx.
    static func fullYear(_ y: Int) -> Int {
        if y >= 100 { return y }
        return y >= 70 ? 1900 + y : 2000 + y
    }

    public static func valid(_ y: Int, _ m: Int, _ d: Int?) -> Bool {
        let year = Calendar.current.component(.year, from: Date())
        guard (1900...year).contains(y), (1...12).contains(m) else { return false }
        guard let d else { return true }
        return Calendar.current.date(from: DateComponents(year: y, month: m, day: d))
            .map { Calendar.current.component(.day, from: $0) == d } ?? false
    }

    /// "'92 11 24", "25 5 '90", "24.11.92", "11/24/1992".
    static func threePart(_ line: String, raw: String, source: Source, dayFirst: Bool) -> [Found] {
        // Not part of a longer chain of numbers: "04.94.96.38.27" is a phone number, not 4 April 1996. One
        // more number after it is fine ("08/30/04.23", the time's colon misread).
        // The year's apostrophe can stand in for the space before it ("9 5'91").
        let pattern = #"(?<![\d:\p{L}])(?<!\d[./\-])(?<!\d[./\-]\s)('?)(\d{1,4})\s*([\s./\-]|(?='))\s*('?)(\d{1,2})\s*([\s./\-]|(?='))\s*('?)(\d{1,4})(?![\d:])(?!\s?[./\-]\s?\d{1,2}\s?[./\-]\s?\d)"#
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
            // A camera imprints day-month-year or year-month-day ("9 5 '91" is 9 May); month first only when
            // nothing else is a date ("5 29 '89", an American setting). Either way the first that fits is sure.
            if source == .front {
                if yearFirst && !yearLast { orders = [(a, b, c), (a, c, b)] }
                else if yearLast && !yearFirst { orders = [(c, b, a), (c, a, b)] }
                else if !yearFirst && !yearLast { orders = [(c, b, a), (a, b, c), (c, a, b)] }
            } else if yearFirst && !yearLast {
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
            // Only ones and noughts ("1 1 01"): a paper's edge, scratches and specks read as digits, not a date.
            if raw.filter(\.isNumber).allSatisfy({ $0 == "0" || $0 == "1" }) { continue }
            // A front: sure when the camera's usual order fits; a back: when only one order does.
            let usualFits = orders.first.map { valid(fullYear($0.y), $0.m, $0.d) } ?? false
            let sure = source == .front && !(!yearFirst && !yearLast) ? usualFits || dates.count == 1 : dates.count == 1
            out.append(Found(date: first, source: source, text: raw, certain: sure))
        }
        return out
    }

    /// "Juni 2001", "Dec '97", "Sommer 1999": a month name (or season) and a year.
    static func monthName(_ raw: String) -> [Found] {
        // Not a day followed by the year ("May 31, 1989": 31 isn't the year).
        let pattern = #"(\p{L}{3,})\.?\s*['’]?\s*(\d{4}|\d{2})(?!\d)(?!\s*[,.]?\s*\d)"#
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

    /// A full written date with the month's name: "May 31, 1989", "May 31st 1989", "31. Mai 1989", "31 May '89".
    static func dayMonthName(_ raw: String) -> [Found] {
        let patterns = [
            // The day and the year are kept apart by a comma, a space or an apostrophe ("Juni 2001" is no day).
            (#"(\p{L}{3,})\.?\s+(\d{1,2})(?:st|nd|rd|th)?\.?(?:\s*,\s*|\s+|\s*['’]\s*)(\d{4}|19\s\d\d|\d{2})(?!\d)"#, monthFirst: true),
            (#"(?<!\d)(\d{1,2})\.?\s*(\p{L}{3,})\.?\s*,?\s*['’]?(\d{4}|\d{2})(?!\d)"#, monthFirst: false),
        ]
        var out: [Found] = []
        for (pattern, monthFirst) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for m in re.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
                func g(_ i: Int) -> String { Range(m.range(at: i), in: raw).map { String(raw[$0]) } ?? "" }
                let name = monthFirst ? g(1) : g(2), dayText = monthFirst ? g(2) : g(1)
                guard let d = Int(dayText), let y = Int(g(3).filter(\.isNumber)) else { continue }
                let year = fullYear(y)
                // Only a real month name (one letter off at most), not any word before a number.
                let exact = monthNames.first(where: { $0.0 == name.uppercased().folding(options: .diacriticInsensitive, locale: nil) })?.1
                    ?? nearestMonth(name)
                // A handwritten month further off ("Jeely", "Tuely" for July): only in a full date with a
                // four-digit year, and never sure.
                let written = exact == nil && g(3).filter(\.isNumber).count == 4 ? handwrittenMonth(name) : nil
                guard let month = exact ?? written, valid(year, month, 1) else { continue }
                if valid(year, month, d) {
                    out.append(Found(date: .day(year: year, month: month, day: d), source: .back, text: raw, certain: exact != nil))
                } else if g(3).filter(\.isNumber).count == 4 {
                    // No such day: a handwritten 3 read as 8 ("May 81,1989"), or the month alone. Never sure.
                    let three = dayText.count == 2 && dayText.first == "8" ? Int("3" + dayText.dropFirst()) : nil
                    let date: PhotoDate = three.map { valid(year, month, $0) } == true
                        ? .day(year: year, month: month, day: three!) : .month(year: year, month: month)
                    out.append(Found(date: date, source: .back, text: raw, certain: false))
                }
            }
        }
        // A day that can't be made out ("June 1?1987"): the month and year.
        if out.isEmpty, let re = try? NSRegularExpression(pattern: #"(\p{L}{3,})\.?\s+\d{0,2}\s*[?!]\s*,?\s*(19\d\d|20\d\d)(?!\d)"#),
           let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let nr = Range(m.range(at: 1), in: raw), let yr = Range(m.range(at: 2), in: raw), let year = Int(raw[yr]) {
            let name = String(raw[nr])
            if let month = monthNames.first(where: { $0.0 == name.uppercased() })?.1 ?? nearestMonth(name) ?? handwrittenMonth(name),
               valid(year, month, 1) {
                out.append(Found(date: .month(year: year, month: month), source: .back, text: raw, certain: false))
            }
        }
        return out
    }

    /// A line with its written dates taken out ("May 31,1989 -Home of the Wenks" → "Home of the Wenks"), for
    /// the caption when the date goes in its own field.
    public static func removingDates(_ line: String) -> String {
        let month = #"\p{L}{3,}\.?"#
        let patterns = [
            month + #"\s+\d{1,2}(?:st|nd|rd|th)?\.?(?:\s*,\s*|\s+|\s*['’]\s*)(?:\d{4}|19\s\d\d|\d{2})(?!\d)"#,  // May 31, 1989
            #"(?<!\d)\d{1,2}\.?\s*"# + month + #"\s*,?\s*['’]?(?:\d{4}|\d{2})(?!\d)"#,  // 31. Mai 1989
            #"(?<![\d.])\d{1,2}\s*([./\-])\s*\d{1,2}\s*\1\s*(?:\d{4}|\d{2})(?![\d.])"#,  // 24.11.92
            month + #"\s*['’]?\s*(?:19|20)\d\d(?!\d)"#,  // Juni 1999
            month + #"\s+\d{0,2}\s*[?!]\s*,?\s*(?:19|20)\d\d(?!\d)"#,  // June 1?1987
        ]
        var out = line
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let r = Range(m.range, in: out) else { continue }
                // Only real dates: a month's name, a valid day and month.
                let found = parse([String(out[r])], source: .back)
                guard let found, found.date != .unknown else { continue }
                if case .year = found.date { continue }
                out.replaceSubrange(r, with: " ")
            }
        }
        // Nothing taken out: the line as it was, its punctuation too.
        guard out != line else { return line.trimmingCharacters(in: .whitespaces) }
        let tidy = out.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return tidy.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—.").union(.whitespaces))
    }

    /// Later than today.
    static func isFuture(_ date: PhotoDate) -> Bool {
        let now = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let (y, m, d) = (now.year ?? 9999, now.month ?? 12, now.day ?? 31)
        switch date {
        case let .day(dy, dm, dd): return (dy, dm, dd) > (y, m, d)
        case let .month(dy, dm): return (dy, dm) > (y, m)
        case let .season(dy, _), let .year(dy): return dy > y
        case .unknown: return false
        }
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

    /// Letters handwriting makes look alike (J and T, u and ee, y and g), for months read off handwriting.
    static let handLookAlike: Set<String> = ["JT", "EU", "EL", "LY", "GY", "RU", "AU", "IL", "MN", "AO", "CE", "AE", "BR", "PR"]

    /// The month a handwritten word most likely is: look-alike letters cost half, and the nearest month has
    /// to win clearly.
    static func handwrittenMonth(_ word: String) -> Int? {
        let w = Array(word.uppercased().folding(options: .diacriticInsensitive, locale: nil))
        guard (3...9).contains(w.count), w.allSatisfy(\.isLetter) else { return nil }
        func cost(_ a: Character, _ b: Character) -> Double {
            a == b ? 0 : handLookAlike.contains(String([a, b]).sorted().map(String.init).joined()) ? 0.5 : 1
        }
        var scores: [Int: Double] = [:]
        for (name, month) in monthNames where name.count >= 3 {
            let n = Array(name)
            var prev = (0...n.count).map(Double.init)
            for i in 1...w.count {
                var cur = [Double(i)] + Array(repeating: 0, count: n.count)
                for j in 1...n.count {
                    cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost(w[i - 1], n[j - 1]))
                }
                prev = cur
            }
            scores[month] = min(scores[month] ?? .infinity, prev[n.count])
        }
        let ranked = scores.sorted { $0.value < $1.value }
        guard let first = ranked.first, first.value <= min(2.5, Double(w.count) / 2),
              ranked.count < 2 || ranked[1].value - first.value >= 1 else { return nil }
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
        // Kodak's exposure code ("2055.7/100.0", read as "2055. 7/10 0"): numbers, not a date.
        if line.range(of: #"\d\s?/\s?1\s?0\s?0"#, options: .regularExpression) != nil
            || line.range(of: #"\d{4}\s?[.,\-]\s?\d\s?/"#, options: .regularExpression) != nil { return [] }
        // Not part of a longer number or date ("24.11.92"), even with a stray space in it.
        let pattern = #"(?<!\d)(?<!\d[.,/\-])(?<!\d[.,/\-]\s)(\d{1,4})\s?([./'])\s?(\d{2,4})(?!\d)(?![.,/]\d)(?!\s\d)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [Found] = []
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            func g(_ i: Int) -> String { Range(m.range(at: i), in: line).map { String(line[$0]) } ?? "" }
            guard let a = Int(g(1)), let b = Int(g(3)) else { continue }
            // Labs print the month with two digits ("01/24") or the year with an apostrophe ("1'93"); a bare
            // "1/24" may be an index or a note: only a guess, below anything clearer on the photo.
            let bare = g(1).count == 1 && g(2) != "'" && g(3).count == 2
            // Written by hand, "4/22" is far more likely an index than a date: only one from the years prints
            // were made counts, and only as a guess.
            if bare && !plausibleYears.contains(fullYear(Int(g(3)) ?? 0)) { continue }
            var result: (y: Int, m: Int, certain: Bool)?
            if (1...12).contains(a) {
                // Month first is what labs print; only certain when the other number can't be a month.
                result = (b, a, b == 0 || b > 12 || g(3).count == 4)
            } else if (1...12).contains(b) && g(1).count != 1 {
                result = (a, b, true)
            }
            guard let r = result else { continue }
            let y = fullYear(r.y)
            guard valid(y, r.m, nil) else { continue }
            out.append(Found(date: .month(year: y, month: r.m), source: .back, text: raw, certain: r.certain && !bare))
        }
        return out
    }
}
