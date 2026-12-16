import Foundation

/// Finds and removes thin straight lines that run the whole length of a scan in the feed direction
/// (columns of the scanner's image): a speck on the scanner glass, or a fine scratch on the print.
///
/// A column counts as a streak when, along most of its length, it is consistently lighter or darker than
/// the pixels 3 columns either side. JPEG's own 16-pixel block pattern is measured and ignored.
/// Streak columns (runs of at most `maxWidth`) are filled in from the columns beside them; at 600 dpi
/// that is invisible, so a false alarm does no harm.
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
        let streaks = detect(img)
        guard !streaks.isEmpty else { return (img, []) }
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
        return (out, streaks)
    }
}
