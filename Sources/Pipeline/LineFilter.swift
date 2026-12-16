import Foundation

/// Removes the FF-680W's fine horizontal scan lines.
///
/// The lines are one exact spacing (about 2.41–2.43 px at 600 dpi), so a narrow
/// notch filter run down each column removes them and leaves detail and grain.
/// The spacing is measured on every scan; if there is no clear pattern the image is unchanged.
public enum LineFilter {
    public struct Result: Sendable {
        /// Line spacing in pixels, if a clear pattern was found.
        public let spacing: Double?
        /// How far the pattern stands above the background noise.
        public let strength: Double
    }

    /// Q = 3 removed ~96% of the lines and kept ~92% of fine detail in testing.
    public static let defaultQ = 3.0
    /// Below this, no filtering (the pattern isn't clearly there).
    public static let minimumStrength = 10.0  // no lines ≈ 3–4, lines 23–95 (8 strips)

    /// Finds the line frequency: strongest peak between 2.05 and 4 px spacing.
    ///
    /// The row-mean profile is taken in `strips` vertical strips across the middle 80%
    /// of the width and their power spectra are averaged. The lines run across the
    /// whole width, picture content doesn't, so averaging steadies the noise floor
    /// and the peak stands out more reliably than in a single profile.
    public static func detect(_ image: RGBImage, strips: Int = 8) -> Result {
        let w = image.width, h = image.height
        guard h > 64, w > 10 * strips else { return Result(spacing: nil, strength: 0) }
        let x0 = w / 10, stripWidth = (w * 8 / 10) / strips
        var profiles = [[Double]](repeating: [Double](repeating: 0, count: h), count: strips)
        image.pixels.withUnsafeBufferPointer { px in
            for k in 0..<strips {
                let from = x0 + k * stripWidth
                for y in 0..<h {
                    var s = 0
                    for x in from..<(from + stripWidth) { s += Int(px[(y * w + x) * 4 + 1]) }  // green
                    profiles[k][y] = Double(s)
                }
                let mean = profiles[k].reduce(0, +) / Double(h)
                for y in 0..<h { profiles[k][y] -= mean }
            }
        }

        let freqs = Array(stride(from: 1.0 / 4.0, through: 1.0 / 2.05, by: 0.0002))
        var power = [Double](repeating: 0, count: freqs.count)
        power.withUnsafeMutableBufferPointer { pw in
            DispatchQueue.concurrentPerform(iterations: freqs.count) { i in
                let step = 2 * Double.pi * freqs[i]
                var total = 0.0
                for k in 0..<strips {
                    var re = 0.0, im = 0.0
                    for y in 0..<h { re += profiles[k][y] * cos(step * Double(y)); im += profiles[k][y] * sin(step * Double(y)) }
                    total += re * re + im * im
                }
                pw[i] = total / Double(strips)
            }
        }
        let best = power.indices.max { power[$0] < power[$1] }!
        let median = power.sorted()[power.count / 2]
        let strength = median > 0 ? power[best] / median : 0
        return Result(spacing: strength >= minimumStrength ? 1 / freqs[best] : nil, strength: strength)
    }

    /// Detects and removes the lines. Returns the image and what was found.
    public static func apply(_ image: RGBImage, q: Double = defaultQ) -> (RGBImage, Result) {
        let found = detect(image)
        guard let spacing = found.spacing else { return (image, found) }

        // Biquad notch, run forward then backward (zero phase: nothing shifts).
        let w0 = 2 * Double.pi / spacing, alpha = sin(w0) / (2 * q), c = cos(w0)
        let a0 = 1 + alpha
        let b0 = 1 / a0, b1 = -2 * c / a0, b2 = 1 / a0, a1 = -2 * c / a0, a2 = (1 - alpha) / a0

        let w = image.width, h = image.height, pad = 64
        var out = image.pixels
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                DispatchQueue.concurrentPerform(iterations: w) { x in
                    var s = [Double](repeating: 0, count: h + 2 * pad)
                    for ch in 0..<3 {
                        for y in 0..<h { s[y + pad] = Double(src[(y * w + x) * 4 + ch]) }
                        // pad with the edge value so the filter settles before the image starts
                        for i in 0..<pad { s[i] = s[pad]; s[h + pad + i] = s[h + pad - 1] }
                        for direction in [1, -1] {
                            let range = direction == 1 ? Array(0..<s.count) : Array((0..<s.count).reversed())
                            let start = s[range[0]]
                            var x1 = start, x2 = start, y1 = start, y2 = start
                            for i in range {
                                let x0 = s[i]
                                let y0 = b0 * x0 + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                                x2 = x1; x1 = x0; y2 = y1; y1 = y0
                                s[i] = y0
                            }
                        }
                        for y in 0..<h { dst[(y * w + x) * 4 + ch] = UInt8(max(0, min(255, s[y + pad].rounded()))) }
                    }
                }
            }
        }
        return (RGBImage(width: w, height: h, pixels: out), found)
    }
}
