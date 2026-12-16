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
    public static let minimumStrength = 1.5
    /// Share of the length where the column must differ the same way.
    public static let minimumConsistency = 0.65
    public static let maxWidth = 8

    public static func detect(_ img: RGBImage) -> [Streak] {
        let w = img.width, h = img.height
        guard w > 64, h > 64 else { return [] }
        let margin = w / 25
        var score = [Double](repeating: 0, count: w)
        var consistency = [Double](repeating: 0, count: w)
        img.pixels.withUnsafeBufferPointer { px in
            let rows = Array(stride(from: h / 20, to: h - h / 20, by: 4))
            for x in margin..<(w - margin) {
                var diffs = [Double]()
                diffs.reserveCapacity(rows.count)
                for y in rows {
                    func v(_ xx: Int) -> Double {
                        let i = (y * w + xx) * 4
                        return (Double(px[i]) + Double(px[i + 1]) + Double(px[i + 2])) / 3
                    }
                    diffs.append(v(x) - (v(x - 3) + v(x + 3)) / 2)
                }
                diffs.sort()
                let med = diffs[diffs.count / 2]
                score[x] = med
                consistency[x] = Double(diffs.filter { ($0 > 0) == (med > 0) && abs($0) > 0.5 }.count) / Double(diffs.count)
            }
        }
        // JPEG block pattern: the typical score for each column phase.
        var phase = [Double](repeating: 0, count: 16)
        for k in 0..<16 {
            let v = stride(from: margin + (k - margin % 16 + 16) % 16, to: w - margin, by: 16).map { score[$0] }.sorted()
            if !v.isEmpty { phase[k] = v[v.count / 2] }
        }
        var flagged = [Bool](repeating: false, count: w)
        for x in margin..<(w - margin) {
            let s = score[x] - phase[x % 16]
            if abs(s) >= minimumStrength && consistency[x] >= minimumConsistency { flagged[x] = true }
        }
        // Group neighbouring columns (a line and its JPEG ringing), keep narrow groups only.
        var streaks: [Streak] = []
        var x = margin
        while x < w - margin {
            guard flagged[x] else { x += 1; continue }
            var end = x
            while end + 1 < w - margin, flagged[end + 1] || (end + 2 < w - margin && flagged[end + 2]) { end += 1 }
            let width = end - x + 1
            if width <= maxWidth {
                let strength = (x...end).map { abs(score[$0] - phase[$0 % 16]) }.max() ?? 0
                streaks.append(Streak(x: x, width: width, strength: strength))
            }
            x = end + 1
        }
        return streaks
    }

    /// Fills each streak in from the clean columns either side (linear blend, every row).
    public static func apply(_ img: RGBImage) -> (RGBImage, [Streak]) {
        let streaks = detect(img)
        guard !streaks.isEmpty else { return (img, []) }
        var out = img
        let w = img.width
        out.pixels.withUnsafeMutableBufferPointer { px in
            for s in streaks {
                let left = max(0, s.x - 2), right = min(w - 1, s.x + s.width + 1)
                for y in 0..<img.height {
                    let row = y * w
                    for x in s.x..<(s.x + s.width) {
                        let t = Double(x - left) / Double(right - left)
                        for c in 0..<3 {
                            let a = Double(px[(row + left) * 4 + c]), b = Double(px[(row + right) * 4 + c])
                            px[(row + x) * 4 + c] = UInt8((a + (b - a) * t).rounded())
                        }
                    }
                }
            }
        }
        return (out, streaks)
    }
}
