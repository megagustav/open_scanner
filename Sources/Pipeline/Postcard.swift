import Foundation

/// A postcard's back: a printed line down the middle, the message on one side, the address and the stamp on the
/// other. Only the message is worth reading (not the postmark, the stamp's print or the address).
public enum Postcard {
    /// The message half of a postcard's back, or nil when the back isn't laid out like a postcard.
    public static func messageSide(_ back: RGBImage) -> RGBImage? {
        // The dividing line runs along the card's short side: down a landscape card, across a portrait one.
        let card = back.width >= back.height ? back : back.rotated(clockwiseQuarterTurns: 1)
        guard let x = divider(card) else { return nil }
        let w = card.width, h = card.height
        let left = CGRect(x: 0, y: 0, width: x, height: h), right = CGRect(x: x, y: 0, width: w - x, height: h)
        // The stamp sits in an outer corner of the address side.
        func stamp(_ half: CGRect, outer: Int) -> Double {
            let cw = Int(Double(w) * 0.2), ch = Int(Double(h) * 0.3)
            let x0 = outer == 0 ? Int(half.minX) : Int(half.maxX) - cw
            return max(colourful(card, CGRect(x: x0, y: 0, width: cw, height: ch)),
                       colourful(card, CGRect(x: x0, y: h - ch, width: cw, height: ch)))
        }
        let leftStamp = stamp(left, outer: 0), rightStamp = stamp(right, outer: 1)
        if ProcessInfo.processInfo.environment["POSTCARD"] != nil { print("stamps", leftStamp, rightStamp) }
        let margin = CGFloat(w) * 0.015
        if rightStamp >= 0.05, rightStamp >= 3 * leftStamp {
            return card.cropped(to: CGRect(x: 0, y: 0, width: CGFloat(x) - margin, height: CGFloat(h)))
        }
        if leftStamp >= 0.05, leftStamp >= 3 * rightStamp {
            return card.cropped(to: CGRect(x: CGFloat(x) + margin, y: 0, width: CGFloat(w - x) - margin, height: CGFloat(h)))
        }
        return nil
    }

    /// A thin printed line from top to bottom near the middle: the column with ink in most rows, while the
    /// columns a few millimetres either side have far less (handwriting never runs that straight that long).
    static func divider(_ img: RGBImage) -> Int? {
        let w = img.width, h = img.height
        guard w > 200, h > 200 else { return nil }
        let x0 = w * 3 / 10, x1 = w * 7 / 10
        // Per column: rows with ink in it or a few pixels to its left (a pale, thin, slightly slanted line).
        var dark = [Int](repeating: 0, count: w)
        var rows = 0
        img.pixels.withUnsafeBufferPointer { px in
            var ink = [Bool](repeating: false, count: w)
            for y in stride(from: h / 20, to: h - h / 20, by: 2) {
                rows += 1
                for x in x0..<x1 {
                    let i = (y * w + x) * 4
                    ink[x] = min(px[i], px[i + 1], px[i + 2]) < 230
                }
                var last = -100
                for x in x0..<x1 {
                    if ink[x] { last = x }
                    // Ink up to 6 px to the left of this column.
                    if x - last <= 6 { dark[x] += 1 }
                }
            }
        }
        guard rows > 0 else { return nil }
        func band(_ x: Int) -> Double { Double(dark[x]) / Double(rows) }
        guard let best = (x0..<x1).max(by: { band($0) < band($1) }) else { return nil }
        let off = w / 100
        let beside = max(band(max(x0, best - off)), band(min(x1 - 1, best + off)))
        if ProcessInfo.processInfo.environment["POSTCARD"] != nil { print("divider", best, w, band(best), beside) }
        guard band(best) >= 0.6 else { return nil }
        return beside * 2 < band(best) ? best : nil
    }

    /// Share of strongly coloured pixels (a stamp's picture), not ink or grey print.
    static func colourful(_ img: RGBImage, _ rect: CGRect) -> Double {
        let x0 = max(0, Int(rect.minX)), x1 = min(img.width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(img.height, Int(rect.maxY))
        guard x1 > x0, y1 > y0 else { return 0 }
        var hit = 0, total = 0
        img.pixels.withUnsafeBufferPointer { px in
            for y in stride(from: y0, to: y1, by: 3) {
                for x in stride(from: x0, to: x1, by: 3) {
                    let i = (y * img.width + x) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                    if max(r, g, b) - min(r, g, b) >= 50 { hit += 1 }
                    total += 1
                }
            }
        }
        return Double(hit) / Double(total)
    }
}
