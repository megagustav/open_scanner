import Foundation

/// Finds and removes thin straight lines that run the whole length of a scan in the feed direction
/// (columns of the scanner's image): a speck on the scanner glass, or a fine scratch on the print.
///
/// A column counts as a streak when, along most of its length, it is consistently lighter or darker than
/// the pixels 3 columns either side. JPEG's own 16-pixel block pattern is measured and ignored.
/// Streak columns (runs of at most `maxWidth`) are filled in from the columns beside them; at 600 dpi
/// that is invisible, so a false alarm does no harm.
///
/// When the scanner straightens a crooked photo, it turns the line with it: the line then runs slightly
/// slanted. `slantedCandidates` finds those, and the image is sheared row by row (whole pixels, so nothing is
/// resampled) until the line is straight, cleaned the same way, and sheared back.
public enum StreakFilter {
    public struct Streak: Equatable, Sendable {
        public let x: Int        // first column
        public let width: Int
        public let strength: Double
    }

    /// Smallest consistent difference (0–255 levels) that counts.
    public static let minimumStrength = 2.0
    /// Share of the length where the column must differ the same way.
    public static let minimumConsistency = 0.6
    /// Columns next to a found line join it when they differ the same way at least this much.
    public static let neighbourStrength = 0.8
    public static let maxWidth = 12
    /// A streak itself is at most this wide (wider is picture detail).
    public static let maxCoreWidth = 3

    /// Scores every column twice: against all rows, and against rows with dark surroundings only
    /// (a light line disappears on white). The stronger of the two counts.
    static func columnScores(_ img: RGBImage, margin: Int) -> (score: [Double], consistency: [Double]) {
        let w = img.width, h = img.height
        var score = [Double](repeating: 0, count: w)
        var consistency = [Double](repeating: 0, count: w)
        let rows = Array(stride(from: h / 20, to: h - h / 20, by: 3))
        img.pixels.withUnsafeBufferPointer { px in
            for x in margin..<(w - margin) {
                var all = [Double](), dark = [Double]()
                all.reserveCapacity(rows.count)
                for y in rows {
                    func v(_ xx: Int) -> Double {
                        let i = (y * w + xx) * 4
                        return (Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2])) / 3
                    }
                    // Only where both sides match: an edge in the picture is not a streak.
                    let l = v(x - 3), r = v(x + 3)
                    guard abs(l - r) < 6 else { continue }
                    let side = (l + r) / 2
                    let d = v(x) - side
                    all.append(d)
                    if side < 150 { dark.append(d) }
                }
                for d in [all, dark] where d.count >= rows.count / 3 {
                    let sorted = d.sorted()
                    let med = sorted[sorted.count / 2]
                    if abs(med) > abs(score[x]) {
                        score[x] = med
                        consistency[x] = Double(d.filter { ($0 > 0) == (med > 0) && abs($0) > 0.5 }.count) / Double(d.count)
                    }
                }
            }
        }
        return (score, consistency)
    }

    public static func detect(_ img: RGBImage) -> [Streak] {
        let w = img.width, h = img.height
        guard w > 64, h > 64 else { return [] }
        let margin = w / 25
        var (score, consistency) = columnScores(img, margin: margin)
        // JPEG block pattern: the typical score for each column phase, taken off every column.
        var phase = [Double](repeating: 0, count: 16)
        for k in 0..<16 {
            let v = stride(from: margin + (k - margin % 16 + 16) % 16, to: w - margin, by: 16).map { score[$0] }.sorted()
            if !v.isEmpty { phase[k] = v[v.count / 2] }
        }
        for x in margin..<(w - margin) { score[x] -= phase[x % 16] }

        // Seeds: clear, consistent columns. Then grow each seed over fainter neighbours.
        var streaks: [Streak] = []
        var x = margin
        while x < w - margin {
            guard abs(score[x]) >= minimumStrength && consistency[x] >= minimumConsistency else { x += 1; continue }
            var start = x, end = x
            while start - 1 >= margin, abs(score[start - 1]) >= neighbourStrength { start -= 1 }
            while end + 1 < w - margin, abs(score[end + 1]) >= neighbourStrength
                    || (end + 2 < w - margin && abs(score[end + 2]) >= minimumStrength && consistency[end + 2] >= minimumConsistency) {
                end += 1
            }
            if end - start + 1 <= maxWidth {
                // The measurement itself makes an opposite "echo" 3 columns either side; keep the line's core:
                // the run around the strongest column that differs the same way.
                let peak = (start...end).max { abs(score[$0]) < abs(score[$1]) }!
                let sign = score[peak] > 0
                var c0 = peak, c1 = peak
                while c0 - 1 >= start, (score[c0 - 1] > 0) == sign, abs(score[c0 - 1]) >= neighbourStrength { c0 -= 1 }
                while c1 + 1 <= end, (score[c1 + 1] > 0) == sign, abs(score[c1 + 1]) >= neighbourStrength { c1 += 1 }
                if c1 - c0 + 1 <= maxCoreWidth {
                    streaks.append(Streak(x: c0, width: c1 - c0 + 1, strength: abs(score[peak])))
                }
            }
            x = end + 1
        }
        return streaks
    }

    /// Takes the line's own offset off its columns, keeping all detail: each line column is compared with the
    /// clean columns either side (2 px outside the line), per colour and per brightness band, and the typical
    /// difference for that band is subtracted.
    public static func apply(_ img: RGBImage) -> (RGBImage, [Streak]) {
        let straight = detect(img)
        var out = remove(straight, from: img)
        var found = straight
        let h = Double(img.height)
        for c in slantedCandidates(out) {
            // Work on a strip around the line. Fine-tune the slope (quarter pixels over the height): the right
            // one gives the narrowest, strongest line.
            let x0 = max(0, c.x - stripHalfWidth), width = min(img.width - x0, 2 * stripHalfWidth)
            var best: (slope: Double, strip: RGBImage, streaks: [Streak], score: Double)?
            for delta in [-0.5, -0.25, 0, 0.25, 0.5] {
                let slope = c.slope + delta / h
                let strip = shear(out, slope: slope, from: x0, width: width)
                // Many more paths are searched than for straight lines, so a slanted line must be clearer.
                let streaks = detect(strip).filter { abs($0.x + x0 - c.x) <= 4 && $0.strength >= slantedMinimumStrength }
                guard let s = streaks.max(by: { $0.strength < $1.strength }) else { continue }
                let score = s.strength / Double(s.width)
                if score > best?.score ?? 0 { best = (slope, strip, streaks, score) }
            }
            guard let best else { continue }
            out = unshear(remove(best.streaks, from: best.strip), into: out, slope: best.slope, from: x0)
            found += best.streaks.map { Streak(x: $0.x + x0, width: $0.width, strength: $0.strength) }
        }
        return (out, found)
    }

    static let stripHalfWidth = 64
    static let slantedMinimumStrength = 3.0

    /// Steepest slant looked for, in columns per row (about 3°; the scanner corrects small skews only).
    static let maxSlope = 0.05

    /// Possible slanted lines: a line search (Hough) over a cheap per-pixel "thin line" response.
    /// Returns the column where each line starts (row 0) and its slope; detect() confirms them afterwards.
    static func slantedCandidates(_ img: RGBImage) -> [(x: Int, slope: Double)] {
        let w = img.width, h = img.height
        guard w > 64, h > 256 else { return [] }
        // Response averaged over blocks of rows: lighter or darker than both sides, where both sides match.
        let block = 16, step = 4
        let blocks = h / block
        var profile = [Float](repeating: 0, count: blocks * w)
        img.pixels.withUnsafeBufferPointer { px in
            for b in 0..<blocks {
                for y in stride(from: b * block, to: b * block + block, by: step) {
                    let row = y * w
                    for x in 3..<(w - 3) {
                        func v(_ xx: Int) -> Float {
                            let i = (row + xx) * 4
                            return (Float(px[i]) + Float(px[i + 1]) + Float(px[i + 2])) / 3
                        }
                        let l = v(x - 3), r = v(x + 3)
                        guard abs(l - r) < 6 else { continue }
                        profile[b * w + x] += max(-8, min(8, v(x) - (l + r) / 2)) / Float(block / step)
                    }
                }
            }
        }
        // Sum along every slanted path; slopes 1 px apart over the height, leaving out near-vertical ones
        // (the straight search covers those).
        let margin = w / 25
        let maxShift = Int(maxSlope * Double(h))
        var best: [(x: Int, slope: Double, mean: Float)] = []
        profile.withUnsafeBufferPointer { p in
            var acc = [Float](repeating: 0, count: w)
            var count = [Float](repeating: 0, count: w)
            for half in (-2 * maxShift)...(2 * maxShift) where abs(half) >= 6 {
                let slope = Double(half) / 2 / Double(h)
                for i in 0..<w { acc[i] = 0; count[i] = 0 }
                for b in 0..<blocks {
                    let shift = Int((slope * Double(b * block + block / 2)).rounded())
                    let lo = max(margin, margin - shift), hi = min(w - margin, w - margin - shift)
                    guard lo < hi else { continue }
                    let base = b * w + shift
                    for x in lo..<hi { acc[x] += p[base + x]; count[x] += 1 }
                }
                for x in margin..<(w - margin) where count[x] >= Float(blocks) * 0.8 {
                    let mean = acc[x] / count[x]
                    if abs(mean) >= 1.2 { best.append((x, slope, mean)) }
                }
            }
        }
        // Strongest first; one candidate per line (neighbouring columns and slopes are the same line).
        var picked: [(x: Int, slope: Double, mean: Float)] = []
        for c in best.sorted(by: { abs($0.mean) > abs($1.mean) }) {
            if picked.count >= 4 { break }
            if picked.contains(where: { abs($0.x - c.x) <= 8 && abs($0.slope - c.slope) * Double(h) <= 8 }) { continue }
            picked.append(c)
        }
        return picked.map { ($0.x, $0.slope) }
    }

    /// A strip of `width` columns starting at `x0`, with row y moved left by slope·y, so a line along that
    /// slope becomes a column. Outside the picture: edge pixels.
    static func shear(_ img: RGBImage, slope: Double, from x0: Int, width: Int) -> RGBImage {
        let w = img.width, h = img.height
        var out = [UInt8](repeating: 0, count: width * h * 4)
        img.pixels.withUnsafeBufferPointer { src in
            for y in 0..<h {
                let shift = Int((slope * Double(y)).rounded())
                for x in 0..<width {
                    let sx = max(0, min(w - 1, x0 + x + shift))
                    for c in 0..<4 { out[(y * width + x) * 4 + c] = src[(y * w + sx) * 4 + c] }
                }
            }
        }
        return RGBImage(width: width, height: h, pixels: out)
    }

    /// Writes a sheared strip back where it came from (only pixels that came from the picture).
    static func unshear(_ strip: RGBImage, into original: RGBImage, slope: Double, from x0: Int) -> RGBImage {
        let w = original.width, h = original.height, width = strip.width
        var out = original
        out.pixels.withUnsafeMutableBufferPointer { dst in
            for y in 0..<h {
                let shift = Int((slope * Double(y)).rounded())
                for x in 0..<width {
                    let ox = x0 + x + shift
                    guard ox >= 0, ox < w else { continue }
                    for c in 0..<4 { dst[(y * w + ox) * 4 + c] = strip.pixels[(y * width + x) * 4 + c] }
                }
            }
        }
        return out
    }

    static func remove(_ streaks: [Streak], from img: RGBImage) -> RGBImage {
        guard !streaks.isEmpty else { return img }
        var out = img
        let w = img.width, h = img.height
        let bands = 8
        out.pixels.withUnsafeMutableBufferPointer { px in
            for s in streaks {
                // One extra column either side catches the line's soft edge; a clean column measures ~0 and stays.
                let left = s.x - 4, right = s.x + s.width + 3
                guard left >= 0, right < w else { continue }
                for x in (s.x - 1)...(s.x + s.width) {
                    let t = Double(x - left) / Double(right - left)
                    func reference(_ row: Int, _ c: Int) -> Double {
                        let a = Double(px[(row + left) * 4 + c]), b = Double(px[(row + right) * 4 + c])
                        return a + (b - a) * t
                    }
                    func band(_ row: Int) -> Int {
                        let luma = (reference(row, 0) + reference(row, 1) + reference(row, 2)) / 3
                        return min(bands - 1, Int(luma) * bands / 256)
                    }
                    // Typical difference per brightness band and colour.
                    var diffs = [[[Double]]](repeating: [[], [], []], count: bands)
                    for y in stride(from: 0, to: h, by: 2) {
                        let row = y * w, b = band(row)
                        for c in 0..<3 { diffs[b][c].append(Double(px[(row + x) * 4 + c]) - reference(row, c)) }
                    }
                    var offset = [[Double]](repeating: [0, 0, 0], count: bands)
                    for b in 0..<bands where diffs[b][0].count >= 40 {
                        for c in 0..<3 { let d = diffs[b][c].sorted(); offset[b][c] = d[d.count / 2] }
                    }
                    for y in 0..<h {
                        let row = y * w, b = band(row)
                        for c in 0..<3 {
                            let i = (row + x) * 4 + c
                            px[i] = UInt8(max(0, min(255, (Double(px[i]) - offset[b][c]).rounded())))
                        }
                    }
                }
            }
        }
        return out
    }
}
