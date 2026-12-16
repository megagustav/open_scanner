import CoreGraphics
import Foundation
import Vision

/// Which of the two scanned sides is the picture.
public enum SidePicker {
    /// Share of pixels that are neither paper-white nor grey (the earlier test; dark backs fool it).
    public static func pictureScore(_ image: RGBImage) -> Double {
        var count = 0, total = 0
        image.pixels.withUnsafeBufferPointer { px in
            // sample every 4th pixel in both directions; plenty for this
            for y in stride(from: 0, to: image.height, by: 4) {
                for x in stride(from: 0, to: image.width, by: 4) {
                    let i = (y * image.width + x) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                    let hi = max(r, g, b), lo = min(r, g, b)
                    if hi < 170 || hi - lo > 40 { count += 1 }
                    total += 1
                }
            }
        }
        return total > 0 ? Double(count) / Double(total) : 0
    }

    /// Share of the side that looks like a picture: colourful, or with detail (light and dark changing nearby).
    /// A Polaroid's back is a flat black square: dark, but neither colourful nor detailed, so it scores low.
    public static func detailScore(_ image: RGBImage) -> Double {
        var count = 0, total = 0
        let step = 4, reach = 8
        image.pixels.withUnsafeBufferPointer { px in
            func luma(_ x: Int, _ y: Int) -> Int {
                let i = (y * image.width + x) * 4
                return (Int(px[i]) * 3 + Int(px[i + 1]) * 6 + Int(px[i + 2])) / 10
            }
            for y in stride(from: 0, to: image.height - reach, by: step) {
                for x in stride(from: 0, to: image.width - reach, by: step) {
                    let i = (y * image.width + x) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                    let hi = max(r, g, b), lo = min(r, g, b)
                    let l = luma(x, y)
                    let detail = abs(l - luma(x + reach, y)) + abs(l - luma(x, y + reach))
                    if hi - lo > 40 || (hi < 170 && detail > 14) { count += 1 }
                    total += 1
                }
            }
        }
        return total > 0 ? Double(count) / Double(total) : 0
    }

    /// Index (0 or 1) of the side that holds the picture: the one with more colour and detail. Fed picture-side
    /// out as the FF-680W asks, the picture is the second side; that decides when the two are close.
    public static func pictureIndex(_ a: RGBImage, _ b: RGBImage) -> Int {
        let sa = detailScore(a), sb = detailScore(b)
        if abs(sa - sb) < 0.02 { return 1 }
        return sa > sb ? 0 : 1
    }
}

/// Turns the picture upright using the tilt of the faces in it.
public enum Orientation {
    /// Clockwise quarter turns needed (0–3), or nil when no faces were found.
    public static func quarterTurns(for image: RGBImage) -> Int? {
        let small = image.downscaled(maxSide: 1600)
        let req = VNDetectFaceRectanglesRequest()
        do { try VNImageRequestHandler(cgImage: small, orientation: .up).perform([req]) } catch { return nil }
        // Each face reports its roll; faces in one photo agree, so average them
        // (weighted by confidence) and snap to the nearest 90°.
        var sx = 0.0, sy = 0.0
        for face in req.results ?? [] {
            guard let roll = face.roll?.doubleValue else { continue }
            sx += cos(roll) * Double(face.confidence)
            sy += sin(roll) * Double(face.confidence)
        }
        guard sx != 0 || sy != 0 else { return nil }
        let degrees = atan2(sy, sx) * 180 / .pi
        // A face tilted +90° (rolled counter-clockwise) needs one clockwise turn.
        return ((Int((degrees / 90).rounded()) % 4) + 4) % 4
    }
}
