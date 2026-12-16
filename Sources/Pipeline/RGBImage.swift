import CoreGraphics
import Foundation
import ImageIO

/// 8-bit RGB pixels (stored as RGBX, 4 bytes per pixel), sRGB.
public struct RGBImage: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Decodes a JPEG (or any ImageIO format). The scanner's JPEGs carry no profile and are sRGB.
    public init(data: Data) throws {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw PipelineError.cannotDecode }
        try self.init(cgImage: img)
    }

    public init(cgImage img: CGImage) throws {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: RGBImage.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw PipelineError.cannotDecode }
        self.init(width: w, height: h, pixels: px)
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public func cgImage() -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: RGBImage.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Removes `margin` pixels from every side.
    /// The pixels inside `rect` (clamped to the image).
    public func cropped(to rect: CGRect) -> RGBImage {
        let x0 = max(0, Int(rect.minX)), y0 = max(0, Int(rect.minY))
        let x1 = min(width, Int(rect.maxX.rounded(.up))), y1 = min(height, Int(rect.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return RGBImage(width: 1, height: 1, pixels: [255, 255, 255, 255]) }
        var out = [UInt8](); out.reserveCapacity((x1 - x0) * (y1 - y0) * 4)
        for y in y0..<y1 { out += pixels[((y * width + x0) * 4)..<((y * width + x1) * 4)] }
        return RGBImage(width: x1 - x0, height: y1 - y0, pixels: out)
    }

    public func trimmed(by margin: Int) -> RGBImage {
        guard margin > 0, width > 2 * margin, height > 2 * margin else { return self }
        let w = width - 2 * margin, h = height - 2 * margin
        var out = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let s = ((y + margin) * width + margin) * 4
                    dst.baseAddress!.advanced(by: y * w * 4).update(from: src.baseAddress!.advanced(by: s), count: w * 4)
                }
            }
        }
        return RGBImage(width: w, height: h, pixels: out)
    }

    /// Rotates clockwise by `quarterTurns` × 90°.
    public func rotated(clockwiseQuarterTurns quarterTurns: Int) -> RGBImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        if turns == 0 { return self }
        let (w, h) = turns == 2 ? (width, height) : (height, width)
        var out = [UInt32](repeating: 0, count: w * h)
        pixels.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt32.self)
            out.withUnsafeMutableBufferPointer { dst in
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    for x in 0..<width {
                        let (nx, ny): (Int, Int)
                        switch turns {
                        case 1: (nx, ny) = (height - 1 - y, x)
                        case 2: (nx, ny) = (width - 1 - x, height - 1 - y)
                        default: (nx, ny) = (y, width - 1 - x)
                        }
                        dst[ny * w + nx] = src[y * width + x]
                    }
                }
            }
        }
        let bytes = out.withUnsafeBytes { Array($0) }
        return RGBImage(width: w, height: h, pixels: bytes)
    }

    /// A smaller copy for analysis (faces, text); keeps aspect ratio.
    public func downscaled(maxSide: Int) -> CGImage {
        let img = cgImage()
        let scale = min(1, Double(maxSide) / Double(max(width, height)))
        if scale >= 1 { return img }
        let w = Int(Double(width) * scale), h = Int(Double(height) * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: RGBImage.sRGB,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }
}

public enum PipelineError: Error {
    case cannotDecode
    case cannotEncode
}
