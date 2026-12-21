import Foundation

/// When the scanner doesn't find a photo's edges (a small print, say), it sends its whole page: the photo on the
/// grey backing, then white where it stopped reading. This finds the photo on that page.
public enum ScanCrop {
    /// The scanner's full width at 600 dpi is 8.5 in (5100 px); no photo it crops itself is that wide.
    static let fullWidth = 4900

    /// The photo on a full page, and whether it runs off the page's scanned part (its top or bottom was missed:
    /// feed it again). Nil when the scanner cropped the photo itself.
    public static func photo(in img: RGBImage) -> (image: RGBImage, cut: Bool)? {
        guard img.width >= fullWidth else { return nil }
        let step = 8
        let w = img.width / step, h = img.height / step
        var photo = [Bool](repeating: false, count: w * h)
        var scannedRows = 0  // rows before the white the scanner fills in where it stopped reading
        img.pixels.withUnsafeBufferPointer { px in
            for y in 0..<h {
                var white = 0
                for x in 0..<w {
                    let i = ((y * step) * img.width + x * step) * 4
                    let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                    if min(r, g, b) >= 252 { white += 1; continue }
                    // The backing: an even, mid grey.
                    let backing = max(r, g, b) - min(r, g, b) <= 25 && (r + g + b) / 3 >= 140 && (r + g + b) / 3 <= 205
                    photo[y * w + x] = !backing
                }
                if white * 10 < w * 9 { scannedRows = y + 1 }
            }
        }
        guard scannedRows > 0 else { return nil }
        // Rows and columns with a fair share of photo in them (not a speck of dust on the backing).
        let rows = (0..<scannedRows).filter { y in (0..<w).filter { photo[y * w + $0] }.count * 20 >= w }
        let cols = (0..<w).filter { x in (0..<scannedRows).filter { photo[$0 * w + x] }.count * 20 >= scannedRows }
        guard let top = rows.first, let bottom = rows.last, let left = cols.first, let right = cols.last,
              bottom > top + 10, right > left + 10 else { return nil }
        let rect = CGRect(x: left * step, y: top * step, width: (right - left + 1) * step, height: (bottom - top + 1) * step)
        let cut = top <= 1 || bottom >= scannedRows - 2
        return (img.cropped(to: rect), cut)
    }
}
