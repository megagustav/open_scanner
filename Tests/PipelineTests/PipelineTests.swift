import Foundation
import ImageIO
import Testing
@testable import Pipeline

/// Fixtures are cut from real FF-680W scans (600 dpi, JPEG 100):
/// - lines_strip / no_lines_strip: full-resolution strips across the width
/// - faces_*: whole photos scaled to 1000 px
/// - back_*: photo backs scaled to 1600 px
func fixture(_ name: String) throws -> RGBImage {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "jpg", subdirectory: "Fixtures"))
    return try RGBImage(data: Data(contentsOf: url))
}

@Suite struct LineFilterTests {
    @Test func findsTheScannerLines() throws {
        let r = LineFilter.detect(try fixture("lines_strip"))
        let spacing = try #require(r.spacing, "strength \(r.strength)")
        #expect((2.38...2.47).contains(spacing))
    }

    @Test func leavesLineFreeScansAlone() throws {
        let image = try fixture("no_lines_strip")
        let (out, r) = LineFilter.apply(image)
        #expect(r.spacing == nil)
        #expect(out.pixels == image.pixels)
    }

    @Test func removesTheLines() throws {
        let (out, before) = LineFilter.apply(try fixture("lines_strip"))
        #expect(before.spacing != nil)
        #expect(LineFilter.detect(out).spacing == nil)
    }
}

@Suite struct GeometryTests {
    func numbered(_ w: Int, _ h: Int) -> RGBImage {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { px[i * 4] = UInt8(i) }
        return RGBImage(width: w, height: h, pixels: px)
    }
    func red(_ img: RGBImage, _ x: Int, _ y: Int) -> UInt8 { img.pixels[(y * img.width + x) * 4] }

    @Test func trimRemovesEveryEdge() {
        let t = numbered(10, 8).trimmed(by: 2)
        #expect(t.width == 6 && t.height == 4)
        #expect(red(t, 0, 0) == UInt8(2 * 10 + 2))
    }

    @Test func rotationMovesTheTopLeftCorner() {
        let img = numbered(4, 3)  // top-left pixel is 0
        let cw = img.rotated(clockwiseQuarterTurns: 1)
        #expect(cw.width == 3 && cw.height == 4)
        #expect(red(cw, 2, 0) == 0)  // clockwise: top-left goes to top-right
        let half = img.rotated(clockwiseQuarterTurns: 2)
        #expect(red(half, 3, 2) == 0)
        let ccw = img.rotated(clockwiseQuarterTurns: 3)
        #expect(red(ccw, 0, 3) == 0)
        #expect(img.rotated(clockwiseQuarterTurns: 4).pixels == img.pixels)
    }
}

@Suite struct AnalysisTests {
    @Test func picksThePictureSide() throws {
        let back = try fixture("back_handwriting"), photo = try fixture("faces_sideways")
        #expect(SidePicker.pictureIndex(back, photo) == 1)
        #expect(SidePicker.pictureIndex(photo, back) == 0)
    }

    @Test func turnsASidewaysPhotoClockwise() throws {
        #expect(Orientation.quarterTurns(for: try fixture("faces_sideways")) == 1)
    }

    @Test func turnsAnUpsideDownPhoto() throws {
        #expect(Orientation.quarterTurns(for: try fixture("faces_upside_down")) == 2)
    }

    @Test func noFacesMeansUnsure() throws {
        #expect(Orientation.quarterTurns(for: try fixture("back_blank_agfa")) == nil)
    }
}

@Suite struct BackReaderTests {
    @Test func paperLogosAloneAreBlank() throws {
        #expect(BackReader.read(try fixture("back_blank_agfa")) == .blank)
    }

    // The writing says "Ste Maxime", diagonally in thick marker; readings vary slightly.
    @Test func readsHandwriting() throws {
        guard case let .suggestion(text, alternatives) = BackReader.read(try fixture("back_handwriting")) else {
            Issue.record("no suggestion")
            return
        }
        // "Ste Maxime" in thick marker: the first word must be right, "Maxim…" must be offered.
        #expect(text.hasPrefix("Ste"), "read: \(text)")
        #expect(([text] + alternatives).contains { $0.lowercased().contains("maxim") }, "read: \(text) / \(alternatives)")
    }
}

@Suite struct EncodeTests {
    @Test func lowerQualityMeansSmallerFiles() throws {
        let prepared = Pipeline.Prepared(picture: try fixture("faces_sideways"))
        var options = Pipeline.Options()
        options.quality = 100
        let big = try Pipeline.encode(prepared, metadata: PhotoMetadata(), options: options)
        options.quality = 80
        let small = try Pipeline.encode(prepared, metadata: PhotoMetadata(), options: options)
        #expect(small.count < big.count)
    }

    @Test func rawKeepsTheScannerPixelsAndAddsMetadata() throws {
        let url = try #require(Bundle.module.url(forResource: "faces_sideways", withExtension: "jpg", subdirectory: "Fixtures"))
        let jpeg = try Data(contentsOf: url)
        var options = Pipeline.Options()
        options.output = .raw
        let prepared = try Pipeline.prepare(sideA: jpeg, sideB: nil, options: options)
        let data = try Pipeline.encode(prepared.rotated(clockwiseQuarterTurns: 1),
                                       metadata: PhotoMetadata(date: .year(1998), caption: "raw"), options: options)
        #expect(data.starts(with: [0xFF, 0xD8]))
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyOrientation] as? Int == 6)  // turn 90° clockwise to view
        let iptc = try #require(props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
        #expect(iptc[kCGImagePropertyIPTCCaptionAbstract] as? String == "raw")
        // same pixels as the scanner's file: decode both and compare
        let original = try RGBImage(data: jpeg), copy = try RGBImage(cgImage: CGImageSourceCreateImageAtIndex(src, 0, nil)!)
        #expect(original.pixels == copy.pixels)
    }

    @Test func manualRotationClearsTheRotationFlag() throws {
        let p = Pipeline.Prepared(picture: try fixture("faces_sideways"), flags: [.checkRotation])
        let r = p.rotated(clockwiseQuarterTurns: 1)
        #expect(r.picture.width == p.picture.height)
        #expect(r.quarterTurns == 1)
        #expect(r.flags.isEmpty)
    }
}

@Suite struct MetadataTests {
    @Test func parsesPartialDates() {
        #expect(PhotoDate("1998-07-20") == .day(year: 1998, month: 7, day: 20))
        #expect(PhotoDate("1998-07") == .month(year: 1998, month: 7))
        #expect(PhotoDate("1998") == .year(1998))
        #expect(PhotoDate("") == .unknown)
        #expect(PhotoDate("1998-13") == nil)
        #expect(PhotoDate("July") == nil)
    }

    @Test func acceptsMonthNamesAndSeasons() {
        #expect(PhotoDate(year: "1999", month: "Dec", day: "") == .month(year: 1999, month: 12))
        #expect(PhotoDate(year: "1999", month: "December", day: "24") == .day(year: 1999, month: 12, day: 24))
        #expect(PhotoDate(year: "1999", month: "Dez.", day: "") == .month(year: 1999, month: 12))
        #expect(PhotoDate(year: "1999", month: "März", day: "") == .month(year: 1999, month: 3))
        #expect(PhotoDate(year: "1999", month: "déc", day: "") == .month(year: 1999, month: 12))
        #expect(PhotoDate(year: "1999", month: "Sept", day: "") == .month(year: 1999, month: 9))
        #expect(PhotoDate(year: "1999", month: "7", day: "") == .month(year: 1999, month: 7))
        #expect(PhotoDate(year: "1999", month: "Sommer", day: "") == .season(year: 1999, .summer))
        #expect(PhotoDate(year: "1999", month: "fall", day: "") == .season(year: 1999, .autumn))
        #expect(PhotoDate(year: "1999", month: "Summer", day: "3") == nil)   // no day with a season
        #expect(PhotoDate(year: "1999", month: "Feb", day: "30") == nil)
        #expect(PhotoDate(year: "1999", month: "Ju", day: "") == nil)        // too short to tell June from July
        #expect(PhotoDate(year: "", month: "", day: "") == .unknown)
        #expect(PhotoDate(year: "x", month: "", day: "") == nil)
    }

    @Test func parsesTimes() {
        #expect(PhotoTime("14:30") == PhotoTime(hour: 14, minute: 30))
        #expect(PhotoTime("14.30") == PhotoTime(hour: 14, minute: 30))
        #expect(PhotoTime("1430") == PhotoTime(hour: 14, minute: 30))
        #expect(PhotoTime("9") == PhotoTime(hour: 9))
        #expect(PhotoTime("2 pm") == PhotoTime(hour: 14))
        #expect(PhotoTime("12am") == PhotoTime(hour: 0))
        #expect(PhotoTime("14 Uhr") == PhotoTime(hour: 14))
        #expect(PhotoTime("25:00") == nil)
        #expect(PhotoTime("") == nil)
        #expect(PhotoTime("noon") == nil)
    }

    @Test func timeReplacesNoon() {
        let t = PhotoTime(hour: 18, minute: 5)
        #expect(PhotoDate.day(year: 1998, month: 7, day: 20).exifString(time: t) == "1998:07:20 18:05:00")
        #expect(PhotoDate.month(year: 1998, month: 7).exifString(time: t) == "1998:07:15 18:05:00")
    }

    @Test func seasonsUseTheMiddleMonth() {
        #expect(PhotoDate.season(year: 1999, .summer).exifString() == "1999:07:15 12:00:00")
        #expect(PhotoDate.season(year: 1999, .winter).exifString() == "1999:01:15 12:00:00")
        #expect(PhotoDate.season(year: 1999, .summer).keywords == ["date-approx", "date-season", "summer"])
    }

    @Test func fillsPartialDatesAtNoon() {
        #expect(PhotoDate.month(year: 1998, month: 7).exifString() == "1998:07:15 12:00:00")
        #expect(PhotoDate.year(1998).exifString() == "1998:07:01 12:00:00")
        #expect(PhotoDate.day(year: 1998, month: 7, day: 20).exifString() == "1998:07:20 12:00:00")
    }

    @Test func keywordsAreMergedWithoutRepeats() {
        let m = PhotoMetadata(date: .month(year: 1998, month: 7), keywords: ["holiday", "scanned"])
        #expect(m.allKeywords == ["scanned", "date-approx", "date-month", "holiday"])
    }

    @Test func heicCarriesCaptionKeywordsAndDate() throws {
        let image = try fixture("faces_sideways")
        let meta = PhotoMetadata(date: .year(1998), caption: "Ste Maxime, Sommer (äöü)", keywords: ["holiday"])
        let data = try Pipeline.encode(Pipeline.Prepared(picture: image), metadata: meta)
        #expect(Array(data[4..<8]) == Array("ftyp".utf8))  // HEIC container
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        let iptc = try #require(props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])
        let exif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(iptc[kCGImagePropertyIPTCCaptionAbstract] as? String == "Ste Maxime, Sommer (äöü)")
        #expect(iptc[kCGImagePropertyIPTCKeywords] as? [String] == ["scanned", "date-approx", "date-year", "holiday"])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "1998:07:01 12:00:00")
    }
}

@Suite struct StreakFilterTests {
    /// Adds a light 2-pixel line down the whole image, like the one on the hugging-boys scan.
    func withStreak(_ img: RGBImage, at x0: Int, by amount: Int) -> RGBImage {
        var out = img
        for y in 0..<img.height {
            for x in x0..<(x0 + 2) {
                for c in 0..<3 {
                    let i = (y * img.width + x) * 4 + c
                    out.pixels[i] = UInt8(min(255, Int(out.pixels[i]) + amount))
                }
            }
        }
        return out
    }

    @Test func findsAndRemovesAThinLine() throws {
        let clean = try fixture("faces_sideways")
        let x = clean.width / 2 + 5
        let streaked = withStreak(clean, at: x, by: 8)
        let found = StreakFilter.detect(streaked)
        #expect(found.contains { $0.x <= x && x < $0.x + $0.width }, "found: \(found)")
        let (fixed, _) = StreakFilter.apply(streaked)
        #expect(StreakFilter.detect(fixed).allSatisfy { !($0.x <= x && x < $0.x + $0.width) })
    }

    @Test func leavesACleanPhotoAlone() throws {
        #expect(StreakFilter.detect(try fixture("faces_upside_down")).count <= 1)
    }
}
