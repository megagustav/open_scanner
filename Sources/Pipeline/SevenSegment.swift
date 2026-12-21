import CoreGraphics
import Foundation

/// Reads camera date imprints: 7-segment digits (usually slanted), with an apostrophe before the year.
/// General text recognition misreads these (a "1" is two separate strokes), so the segments are checked directly.
public enum SevenSegment {
    /// A row of digits read from the mask, e.g. "'92 11 22", for each way up it could be.
    public struct Reading {
        public let text: String
        public let digits: Int
        public let exact: Int
        /// The same with one faded digit read as its nearest alternative (a 9 missing a segment reads as 3).
        public var variants: [String] = []
        /// Where the row is, as a fraction of the image (top-left origin), and the clockwise quarter turns
        /// that make it read the right way up.
        public var region = CGRect.zero
        public var turns = 0
        /// A small mark low down just after a digit: the apostrophe of an imprint read upside down.
        public var upsideDownApostrophe = false
    }

    /// `r` (fractions of an image turned `turns` × 90° clockwise) in the image before it was turned.
    public static func unturned(_ r: CGRect, turns: Int) -> CGRect {
        switch turns % 4 {
        case 1: CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        case 2: CGRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height)
        case 3: CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        default: r
        }
    }

    /// `mask`: true where the imprint colour is (full resolution).
    /// `orientations`: clockwise quarter turns to try (an upright photo: 0, or sideways for portrait shots).
    public static func read(mask: [Bool], width: Int, height: Int, orientations: [Int] = [0, 1, 2, 3]) -> [Reading] {
        // Half resolution is plenty and 4× faster.
        let w = width / 2, h = height / 2
        var small = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = (2 * y) * width + 2 * x
                small[y * w + x] = mask[i] || mask[i + 1] || mask[i + width] || mask[i + width + 1]
            }
        }
        var readings: [Reading] = []
        for turns in orientations {
            let (grid, gw, gh) = rotate(small, w, h, turns)
            readings += readRows(grid, gw, gh).map { r in
                var r = r
                r.region = unturned(r.region, turns: turns)
                r.turns = turns
                return r
            }
        }
        return readings
    }

    static func rotate(_ g: [Bool], _ w: Int, _ h: Int, _ turns: Int) -> ([Bool], Int, Int) {
        switch turns % 4 {
        case 1:  // clockwise
            var o = [Bool](repeating: false, count: w * h)
            for y in 0..<h { for x in 0..<w { o[x * h + (h - 1 - y)] = g[y * w + x] } }
            return (o, h, w)
        case 2:
            return (g.reversed(), w, h)
        case 3:
            var o = [Bool](repeating: false, count: w * h)
            for y in 0..<h { for x in 0..<w { o[(w - 1 - x) * h + y] = g[y * w + x] } }
            return (o, h, w)
        default:
            return (g, w, h)
        }
    }

    struct Box {
        var x0, y0, x1, y1: Int
        var width: Int { x1 - x0 + 1 }
        var height: Int { y1 - y0 + 1 }
        var midY: Double { Double(y0 + y1) / 2 }
    }

    static func readRows(_ g: [Bool], _ w: Int, _ h: Int) -> [Reading] {
        // Join the segments of a digit (more up and down than sideways, so neighbouring digits stay apart).
        // Sizes at 600 dpi, half resolution: segments up to ~0.5 mm apart, digits 1–5 mm tall.
        let rx = 1, ry = 4
        let joined = dilate(g, w, h, rx: rx, ry: ry)
        // Boxes of the joined shapes, shrunk back to the digit's own pixels.
        let boxes = stacked(components(joined, w, h)).compactMap { tight($0, g, w) }

        // Digit-sized shapes: 1–6% of the photo's short side tall (at half resolution).
        let minH = 10, maxH = 64
        let digits = boxes.filter { $0.height >= minH && $0.height <= maxH && $0.width <= $0.height * 6 / 5 }
            .sorted { $0.x0 < $1.x0 }
        let marks = boxes.filter { $0.height < maxH / 2 }

        // Rows: similar height, level, close together.
        var rows: [[Box]] = []
        for d in digits {
            if let r = rows.firstIndex(where: { row in
                let last = row.last!
                let ratio = Double(d.height) / Double(last.height)
                // Faded segments make some digits shorter: allow some difference, but they must line up.
                return ratio > 0.6 && ratio < 1.67 && abs(d.midY - last.midY) < Double(max(d.height, last.height)) * 0.3
                    && d.x0 - last.x1 < last.height * 2 && d.x0 > last.x0
            }) {
                rows[r].append(d)
            } else {
                rows.append([d])
            }
        }

        var out: [Reading] = []
        for var row in rows where row.count >= 4 && row.count <= 10 {
            // The digits are usually slanted: use the slant that makes the most of them clean digits.
            var best: (text: String, exact: Int, score: Double)?
            var bestOptions: [(index: String.Index?, alternatives: [Int])] = []
            var lowMark = false
            let wide = row.filter { $0.width * 10 >= $0.height * 4 }.map(\.width).sorted()
            let cell = wide.isEmpty ? row[0].height * 6 / 10 : wide[wide.count / 2]
            // An apostrophe printed close to its digit joins it: a digit clearly wider than the others with only a
            // small mark high up on its left is the apostrophe and the digit. The same mark low on the right is
            // an apostrophe seen upside down.
            var tickBefore = [Bool](repeating: false, count: row.count)
            for (i, d) in row.enumerated() where d.width * 100 > cell * 115 {
                func lit(_ xs: ClosedRange<Int>) -> [Int] {
                    xs.flatMap { x in (d.y0...d.y1).filter { g[$0 * w + x] } }
                }
                // Without the extra strip, a clean digit (at some slant): the strip held a mark.
                func cleanWithout(_ b: Box) -> Bool {
                    (0...7).contains { decode(g, w, b, slant: Double($0) * 0.05, cell: cell)?.1 == 0 }
                }
                let extra = d.width - cell
                let left = lit(d.x0...(d.x0 + extra - 1)), right = lit((d.x1 - extra + 1)...d.x1)
                // Which side holds the mark: the strip that's mostly high up (an apostrophe, left) or mostly low
                // down (one seen upside down, right).
                let mid = Double(d.y0) + Double(d.height) * 0.5
                let highShare = left.isEmpty ? 0 : Double(left.filter { Double($0) < mid }.count) / Double(left.count)
                let lowShare = right.isEmpty ? 0 : Double(right.filter { Double($0) > mid }.count) / Double(right.count)
                var narrower = d
                if highShare >= lowShare, highShare > 0.6 {
                    narrower.x0 += extra
                    if cleanWithout(narrower) { tickBefore[i] = true; row[i] = narrower }
                } else if lowShare > 0.6 {
                    narrower.x1 -= extra
                    if cleanWithout(narrower) { lowMark = true; row[i] = narrower }
                }
            }
            for step in 0...7 {
                let slant = Double(step) * 0.05
                var text = "", exact = 0, score = 0.0
                var options: [(index: String.Index?, alternatives: [Int])] = []
                // Group breaks: steps between digits clearly longer than usual. Measured on left and right edges
                // (a 1 sits at one side of its cell), taking the shorter.
                let steps = (1..<row.count).map { min(row[$0].x0 - row[$0 - 1].x0, row[$0].x1 - row[$0 - 1].x1) }
                let usual = steps.sorted()[steps.count / 3]
                // Six digits are always three pairs (year, month, day in some order).
                func breakBefore(_ i: Int) -> Bool {
                    row.count == 6 ? i == 2 || i == 4 : Double(steps[i - 1]) > Double(usual) * 1.35
                }
                for (i, d) in row.enumerated() {
                    if i > 0, breakBefore(i) { text += " " }
                    // An apostrophe: a small mark high up, just before this digit (the year's: a date). A colon:
                    // that mark with a second one below it (a time). Distinctly different, so kept apart.
                    let before = i > 0 ? row[i - 1].x1 : d.x0 - d.height
                    let high = marks.contains(where: { m in
                        m.height * 2 < d.height && m.x0 >= before && m.x1 <= d.x0 + d.width / 4 && Double(m.y1) < Double(d.y0) + Double(d.height) * 0.45
                            && m.y0 >= d.y0 - d.height / 4
                    })
                    let low = marks.contains(where: { m in
                        m.height * 2 < d.height && m.x0 >= before && m.x1 <= d.x0 + d.width / 4
                            && Double(m.y0) > Double(d.y0) + Double(d.height) * 0.5 && m.y1 <= d.y1 + d.height / 8
                    })
                    if high && low && !tickBefore[i] { text += ":" } else if high || tickBefore[i] { text += "'" }
                    guard let (digit, distance) = decode(g, w, d, slant: slant, cell: cell) else { text += "?"; continue }
                    let at = text.endIndex
                    text += String(digit)
                    let alternatives = nearby(g, w, d, slant: slant, cell: cell).filter { $0 != digit }
                    if !alternatives.isEmpty { options.append((at, alternatives)) }
                    if distance == 0 { exact += 1; score += 1 } else { score += 0.5 }
                }
                if score > best?.score ?? -1 {
                    best = (text, exact, score)
                    lowMark = lowMark || row.indices.contains { i in
                        let d = row[i]
                        let next = i + 1 < row.count ? row[i + 1].x0 : d.x1 + d.height
                        return marks.contains { m in
                            m.height * 2 < d.height && m.x0 >= d.x1 - d.width / 4 && m.x1 <= next
                                && Double(m.y0) > Double(d.y0) + Double(d.height) * 0.55 && m.y1 <= d.y1 + d.height / 4
                        }
                    }
                    bestOptions = options
                }
            }
            if let best {
                var reading = Reading(text: best.text, digits: row.count, exact: best.exact)
                reading.upsideDownApostrophe = lowMark && !best.text.contains("'")
                let x0 = row.map(\.x0).min()!, x1 = row.map(\.x1).max()!
                let y0 = row.map(\.y0).min()!, y1 = row.map(\.y1).max()!
                reading.region = CGRect(x: Double(x0) / Double(w), y: Double(y0) / Double(h),
                                        width: Double(x1 - x0 + 1) / Double(w), height: Double(y1 - y0 + 1) / Double(h))
                for o in bestOptions {
                    guard let at = o.index else { continue }
                    for alt in o.alternatives {
                        var v = best.text
                        v.replaceSubrange(at...at, with: String(alt))
                        reading.variants.append(v)
                    }
                }
                out.append(reading)
            }
        }
        return out
    }

    /// Segments a–g (top, upper right, lower right, bottom, lower left, upper left, middle).
    static let patterns: [(Int, [Bool])] = [
        (1, [false, true, true, false, false, false, false]),
        (1, [false, false, false, false, true, true, false]),
        (0, [true, true, true, true, true, true, false]),
        (2, [true, true, false, true, true, false, true]),
        (3, [true, true, true, true, false, false, true]),
        (4, [false, true, true, false, false, true, true]),
        (5, [true, false, true, true, false, true, true]),
        (6, [true, false, true, true, true, true, true]),
        (6, [false, false, true, true, true, true, true]),
        (7, [true, true, true, false, false, false, false]),
        (7, [true, true, true, false, false, true, false]),
        (8, [true, true, true, true, true, true, true]),
        (9, [true, true, true, true, false, true, true]),
        (9, [true, true, true, false, false, true, true]),
    ]

    /// `cell`: the usual width of a digit in this row. A narrow shape is read inside a cell of that width
    /// (a 1 only lights one side of its cell; a faded digit can look narrow too).
    static func decode(_ g: [Bool], _ w: Int, _ b: Box, slant: Double, cell: Int) -> (Int, Int)? {
        if b.width * 10 < cell * 7 {
            let right = Box(x0: max(0, b.x1 - cell + 1), y0: b.y0, x1: b.x1, y1: b.y1)
            let left = Box(x0: b.x0, y0: b.y0, x1: min(w - 1, b.x0 + cell - 1), y1: b.y1)
            let tries = [decodeCell(g, w, right, slant: slant), decodeCell(g, w, left, slant: slant)].compactMap { $0 }
            return tries.min { $0.1 < $1.1 } ?? (b.width * 5 < b.height * 2 ? (1, 1) : nil)
        }
        return decodeCell(g, w, b, slant: slant)
    }

    /// Digits one segment away from what's seen (a faded segment, or a speck).
    static func nearby(_ g: [Bool], _ w: Int, _ b: Box, slant: Double, cell: Int) -> [Int] {
        guard let on = segments(g, w, b.width * 10 < cell * 7
                                ? Box(x0: max(0, b.x1 - cell + 1), y0: b.y0, x1: b.x1, y1: b.y1) : b, slant: slant) else { return [] }
        return Array(Set(patterns.filter { p in zip(p.1, on).filter { $0 != $1 }.count == 1 }.map(\.0))).sorted()
    }

    static func decodeCell(_ g: [Bool], _ w: Int, _ b: Box, slant: Double) -> (Int, Int)? {
        guard let on = segments(g, w, b, slant: slant) else { return nil }
        let ranked = patterns.map { p in (p.0, zip(p.1, on).filter { $0 != $1 }.count) }.sorted { $0.1 < $1.1 }
        guard let first = ranked.first, first.1 <= 1 else { return nil }
        // Two different digits equally close: can't tell.
        if ranked.count > 1, ranked[1].1 == first.1, ranked[1].0 != first.0 { return nil }
        return first
    }

    /// Which of the 7 segments are lit.
    static func segments(_ g: [Bool], _ w: Int, _ b: Box, slant: Double) -> [Bool]? {
        let H = Double(b.height)
        let wd = max(H * 0.3, Double(b.width) - slant * H)
        func ink(_ u: Double, _ v: Double, _ du: Double, _ dv: Double) -> Double {
            var hit = 0, all = 0
            var vv = v - dv
            while vv <= v + dv {
                var uu = u - du
                while uu <= u + du {
                    let x = Int(Double(b.x0) + uu * wd + slant * (1 - vv) * H)
                    let y = Int(Double(b.y0) + vv * H)
                    if x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1 {
                        all += 1
                        if g[y * w + x] { hit += 1 }
                    }
                    uu += 0.05
                }
                vv += 0.03
            }
            return all == 0 ? 0 : Double(hit) / Double(all)
        }
        let level = [
            ink(0.5, 0.07, 0.2, 0.05), ink(0.85, 0.28, 0.1, 0.1), ink(0.85, 0.72, 0.1, 0.1), ink(0.5, 0.93, 0.2, 0.05),
            ink(0.15, 0.72, 0.1, 0.1), ink(0.15, 0.28, 0.1, 0.1), ink(0.5, 0.5, 0.2, 0.05),
        ]
        // Segments are lit or not; compare with the digit's own brightest segments (imprints fade unevenly).
        let top = level.max() ?? 0
        let on = level.map { $0 > max(0.12, top * 0.4) }
        return on
    }

    static func dilate(_ g: [Bool], _ w: Int, _ h: Int, rx: Int, ry: Int) -> [Bool] {
        var a = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w where g[y * w + x] {
                for xx in max(0, x - rx)...min(w - 1, x + rx) { a[y * w + xx] = true }
            }
        }
        var b = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w where a[y * w + x] {
                for yy in max(0, y - ry)...min(h - 1, y + ry) { b[yy * w + x] = true }
            }
        }
        return b
    }

    static func tight(_ b: Box, _ g: [Bool], _ w: Int) -> Box? {
        var t: Box?
        for y in b.y0...b.y1 {
            for x in b.x0...b.x1 where g[y * w + x] {
                if t == nil { t = Box(x0: x, y0: y, x1: x, y1: y) }
                t!.x0 = min(t!.x0, x); t!.x1 = max(t!.x1, x); t!.y0 = min(t!.y0, y); t!.y1 = max(t!.y1, y)
            }
        }
        return t
    }

    /// Pieces of one digit (segments that didn't join) sit above each other: merge them.
    static func stacked(_ input: [Box]) -> [Box] {
        var boxes = input
        var merged = true
        while merged {
            merged = false
            outer: for i in boxes.indices {
                for j in boxes.indices where j > i {
                    let a = boxes[i], b = boxes[j]
                    let overlap = min(a.x1, b.x1) - max(a.x0, b.x0) + 1
                    let gap = max(a.y0, b.y0) - min(a.y1, b.y1) - 1
                    let tall = max(a.height, b.height)
                    if overlap * 2 >= min(a.width, b.width) && gap <= tall / 4 && a.height + b.height + gap <= tall * 5 / 2 {
                        boxes[i] = Box(x0: min(a.x0, b.x0), y0: min(a.y0, b.y0), x1: max(a.x1, b.x1), y1: max(a.y1, b.y1))
                        boxes.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        return boxes
    }

    /// Bounding boxes of connected shapes.
    static func components(_ g: [Bool], _ w: Int, _ h: Int) -> [Box] {
        var seen = [Bool](repeating: false, count: w * h)
        var boxes: [Box] = []
        var stack: [Int] = []
        for start in 0..<(w * h) where g[start] && !seen[start] {
            var box = Box(x0: start % w, y0: start / w, x1: start % w, y1: start / w)
            seen[start] = true
            stack.append(start)
            var count = 0
            while let p = stack.popLast() {
                count += 1
                let x = p % w, y = p / w
                box.x0 = min(box.x0, x); box.x1 = max(box.x1, x); box.y0 = min(box.y0, y); box.y1 = max(box.y1, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                    let n = ny * w + nx
                    if g[n] && !seen[n] { seen[n] = true; stack.append(n) }
                }
            }
            if count >= 4 { boxes.append(box) }
        }
        return boxes
    }
}
