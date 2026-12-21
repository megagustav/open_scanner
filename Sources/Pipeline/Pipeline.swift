import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns the two scanned sides of one photo into a file ready for Photos.
///
/// Two stages, so the app can show results for review before anything is written:
/// 1. `prepare`: pick the picture side, remove lines, trim, rotate, read the back.
/// 2. `encode`: write the final HEIC or JPEG with the reviewed metadata.
public enum Pipeline {
    /// Optimised: lines removed, trimmed, turned upright, saved as HEIC.
    /// Raw: the scanner's JPEG 100 byte for byte; only metadata (and a rotation tag) is added.
    public enum Output: String, Sendable, CaseIterable {
        case optimised, raw
        public var fileExtension: String { self == .optimised ? "heic" : "jpg" }
    }

    public struct Options: Sendable {
        public var output = Output.optimised
        public var readBack = true
        /// Look for a date printed on the front (camera imprint) or back (lab print, written date).
        // Optimised output only:
        public var autoRotate = true
        /// Remove the scanner's fine horizontal lines (notch filter).
        public var removeLines = true
        /// HEIC quality: 80, 90 or 100 in the app.
        public var quality = 90
        public var trimMillimetres = 1.0
        public var dpi = 600.0
        /// Which scanned side is the picture (0 or 1), when the user has said; nil: decide from the images.
        public var pictureSide: Int?
        public init() {}
    }

    public enum Flag: String, Sendable, CaseIterable {
        case checkRotation = "check rotation"     // auto-rotate found no faces
        case reviewBackText = "review back text"  // a suggestion was read
        case backUnreadable = "back unreadable"   // ink, but nothing readable
        case feedAgain = "feed again"             // the scanner missed part of the photo
    }

    public struct Prepared: Sendable {
        /// The picture: lines removed, trimmed and turned upright (raw output: as scanned, turned for display).
        public let picture: RGBImage
        /// Raw output: the scanner's JPEG for the picture side, untouched.
        public let originalJPEG: Data?
        /// Raw output: the scanner's JPEG for the back, untouched.
        public let originalBackJPEG: Data?
        /// Clockwise quarter turns applied to `picture` so far.
        public let quarterTurns: Int
        public let back: RGBImage?
        public let backResult: BackReader.Result?
        public let lineSpacing: Double?
        public let flags: [Flag]
        public let seconds: Double
        /// Which scanned side (0 or 1) is the picture.
        public var pictureSide = 0

        public init(picture: RGBImage, originalJPEG: Data? = nil, originalBackJPEG: Data? = nil, quarterTurns: Int = 0, back: RGBImage? = nil, backResult: BackReader.Result? = nil,
                    lineSpacing: Double? = nil, flags: [Flag] = [], seconds: Double = 0) {
            self.picture = picture
            self.originalJPEG = originalJPEG
            self.originalBackJPEG = originalBackJPEG
            self.quarterTurns = quarterTurns
            self.back = back
            self.backResult = backResult
            self.lineSpacing = lineSpacing
            self.flags = flags
            self.seconds = seconds
        }

        /// The same photo turned a further `turns` × 90° clockwise (manual correction).
        public func rotated(clockwiseQuarterTurns turns: Int) -> Prepared {
            Prepared(picture: picture.rotated(clockwiseQuarterTurns: turns), originalJPEG: originalJPEG, originalBackJPEG: originalBackJPEG,
                     quarterTurns: (quarterTurns + turns) % 4,
                     back: back, backResult: backResult, lineSpacing: lineSpacing,
                     flags: flags.filter { $0 != .checkRotation }, seconds: seconds)
                .withPictureSide(pictureSide)
        }

        func withPictureSide(_ side: Int) -> Prepared {
            var p = self
            p.pictureSide = side
            return p
        }
    }

    public static func prepare(sideA: Data, sideB: Data?, options: Options = Options()) throws -> Prepared {
        let start = Date()
        var a = try RGBImage(data: sideA)
        var b = try sideB.map { try RGBImage(data: $0) }
        // The scanner missed the photo's edges and sent its whole page: the photo cut out of it.
        var missed = false
        if let found = ScanCrop.photo(in: a) { a = found.image; missed = missed || found.cut }
        if let side = b, let found = ScanCrop.photo(in: side) { b = found.image; missed = missed || found.cut }

        var pictureIndex = 0
        if let b { pictureIndex = options.pictureSide ?? SidePicker.pictureIndex(a, b) }
        let picture = pictureIndex == 0 ? a : b!
        let back = pictureIndex == 0 ? b : a
        let optimised = options.output == .optimised

        var flags: [Flag] = missed ? [.feedAgain] : []
        var turns = 0
        if optimised && options.autoRotate {
            if let t = Orientation.quarterTurns(for: picture) { turns = t } else { flags.append(.checkRotation) }
        }

        var processed = picture
        var spacing: Double?
        if optimised {
            if options.removeLines {
                // Thin lines along the feed (glass speck or print scratch), then the scanner's fine line pattern.
                let (unstreaked, _) = StreakFilter.apply(picture)
                let (filtered, found) = LineFilter.apply(unstreaked)
                processed = filtered
                spacing = found.spacing
            }
            let margin = Int((options.trimMillimetres / 25.4 * options.dpi).rounded())
            processed = processed.trimmed(by: margin).rotated(clockwiseQuarterTurns: turns)
        }

        var backResult: BackReader.Result?
        if options.readBack, let back {
            backResult = BackReader.read(back)
            switch backResult {
            case let .suggestion(_, _, sure): if !sure { flags.append(.reviewBackText) }
            case .unreadable: flags.append(.backUnreadable)
            default: break
            }
        }

        return Prepared(picture: processed, originalJPEG: optimised ? nil : (pictureIndex == 0 ? sideA : sideB),
                        originalBackJPEG: optimised ? nil : (pictureIndex == 0 ? sideB : sideA),
                        quarterTurns: turns, back: back, backResult: backResult,
                        lineSpacing: spacing, flags: flags, seconds: Date().timeIntervalSince(start))
            .withPictureSide(pictureIndex)
    }

    /// Dates printed on the photo: the front's imprint (when it was taken) first, then the back's
    /// (usually when it was printed). Separate from `prepare` so it can run while the next photo is scanned.
    public static func detectDates(_ prepared: Prepared, options: Options = Options()) -> [DateDetector.Found] {
        // The picture is the right way up when the faces told us which way that is.
        let upright = options.autoRotate && !prepared.flags.contains(.checkRotation)
        return DateDetector.ordered(front: DateDetector.front(prepared.picture, upright: upright),
                                    back: prepared.back.flatMap(DateDetector.back))
    }

    /// The file to add to Photos (HEIC for optimised, JPEG for raw; see `Output.fileExtension`).
    public static func encode(_ prepared: Prepared, metadata: PhotoMetadata, options: Options = Options(),
                              scanDate: Date = Date()) throws -> Data {
        let props = metadata.imageProperties(scanDate: scanDate)
        if options.output == .raw, let jpeg = prepared.originalJPEG {
            return try rawCopy(jpeg, props: props, quarterTurns: prepared.quarterTurns)
        }
        let out = NSMutableData()
        var heicProps = props
        heicProps[kCGImageDestinationLossyCompressionQuality] = Double(min(100, max(1, options.quality))) / 100
        guard let dst = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil)
        else { throw PipelineError.cannotEncode }
        CGImageDestinationAddImage(dst, prepared.picture.cgImage(), heicProps as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw PipelineError.cannotEncode }
        return out as Data
    }

    /// The back as its own photo file (as scanned, not turned), in the same format as the picture.
    public static func encodeBack(_ prepared: Prepared, metadata: PhotoMetadata, options: Options = Options(),
                                  scanDate: Date = Date()) throws -> Data? {
        guard let back = prepared.back else { return nil }
        return try encode(Prepared(picture: back, originalJPEG: prepared.originalBackJPEG), metadata: metadata,
                          options: options, scanDate: scanDate)
    }

    /// Copies the scanner's JPEG without re-compressing, adding metadata and a rotation tag.
    private static func rawCopy(_ jpeg: Data, props: [CFString: Any], quarterTurns: Int) throws -> Data {
        let orientation: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        // Metadata comes from the properties written onto a 1-pixel dummy image...
        let tmp = NSMutableData()
        guard let dummy = CGImageDestinationCreateWithData(tmp, UTType.jpeg.identifier as CFString, 1, nil),
              let one = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: RGBImage.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        else { throw PipelineError.cannotEncode }
        CGImageDestinationAddImage(dummy, one, props as CFDictionary)
        CGImageDestinationFinalize(dummy)
        guard let dummySource = CGImageSourceCreateWithData(tmp, nil),
              let dummyMeta = CGImageSourceCopyMetadataAtIndex(dummySource, 0, nil),
              let md = CGImageMetadataCreateMutableCopy(dummyMeta)
        else { throw PipelineError.cannotEncode }
        // ...plus the rotation. (ImageIO refuses kCGImageDestinationOrientation together with metadata.)
        CGImageMetadataRemoveTagWithPath(md, nil, "tiff:Orientation" as CFString)
        CGImageMetadataSetValueMatchingImageProperty(md, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation,
                                                    NSNumber(value: orientation[((quarterTurns % 4) + 4) % 4].rawValue))
        let out = NSMutableData()
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil),
              CGImageDestinationCopyImageSource(dst, src, [kCGImageDestinationMetadata: md,
                                                           kCGImageDestinationMergeMetadata: true] as CFDictionary, nil)
        else { throw PipelineError.cannotEncode }
        return out as Data
    }
}
