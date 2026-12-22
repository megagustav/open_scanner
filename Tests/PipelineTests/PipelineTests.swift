import Foundation
import CoreText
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

    /// A Polaroid's back is a big black square: dark, but flat. The picture is the side with colour and detail.
    @Test func picksThePolaroidPicture() throws {
        let back = try fixture("polaroid_back"), front = try fixture("polaroid_front")
        #expect(SidePicker.pictureIndex(back, front) == 1)
        #expect(SidePicker.pictureIndex(front, back) == 0)
    }

    /// Old prints: a pink back is "colourful", a sepia picture isn't. The picture is the side that isn't paper.
    @Test func picksASepiaPictureOverATintedBack() {
        let w = 300, h = 200
        var pink = [UInt8](), sepia = [UInt8]()
        var seed: UInt32 = 7
        for y in 0..<h {
            for x in 0..<w {
                pink += [236, 204, 196, 255]
                // Light and dark sepia shapes, like a faded portrait.
                seed = seed &* 1_103_515_245 &+ 12_345
                let l = 60 + (x / 20 + y / 25) % 5 * 35 + Int(seed >> 28)
                sepia += [UInt8(min(255, l + 30)), UInt8(min(255, l + 12)), UInt8(l), 255]
            }
        }
        let back = RGBImage(width: w, height: h, pixels: pink), picture = RGBImage(width: w, height: h, pixels: sepia)
        #expect(SidePicker.pictureIndex(back, picture) == 1)
        #expect(SidePicker.pictureIndex(picture, back) == 0)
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
    /// What the lab printed next to the date isn't a caption; someone's writing is.
    @Test func skipsLabPrint() {
        #expect(BackReader.isLabPrint("NEG.NR 29"))
        #expect(BackReader.isLabPrint("05/96"))
        #expect(BackReader.isLabPrint("NEG. 27A =35= 14.01.04"))
        #expect(BackReader.isLabPrint("0009 013 N N N-2-100C-"))
        #expect(!BackReader.isLabPrint("Oma und Opa in Rom"))
        #expect(!BackReader.isLabPrint("Weihnachten 1996"))
        #expect(!BackReader.isLabPrint("Oma 12.5.96"))
        for code in ["NEG.NR. 00A", "MEG. NR. 00A", "Mr. SA", "Mr. 140", "Mir. 149", "Nr 29", "NEG. MR. 00A", "Nr. 28g", "Mr. 9g", "Dr. 10A"] {
            #expect(BackReader.isLabPrint(code), "\(code)")
        }
        #expect(!BackReader.isLabPrint("Mr. Smith"))
        #expect(!BackReader.isLabPrint("Mr. Bob"))
    }

    /// A lab's stamp or a logo's slogan goes as a whole; names and places written next to it stay.
    @Test func skipsPrintedBlocks() {
        func box(_ y: Double, _ h: Double = 0.03) -> CGRect { CGRect(x: 0.3, y: y, width: 0.4, height: h) }
        let stamp: [(String, CGRect)] = [
            ("HARRY PHOTO", box(0.80)), ("Place Victor Hugo", box(0.76)), ("Face au Port", box(0.72)),
            ("83120 SAINTE-MAXIME", box(0.68)), ("04.94.96.38.27", box(0.64)),
            ("Erika und Müller", CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.08)),
        ]
        #expect(BackReader.handwritten(stamp) == ["Erika und Müller"])
        let logo: [(String, CGRect)] = [
            ("DAS", box(0.60)), ("QUALITÄTS", box(0.57)), ("BILD", box(0.54)), ("MIT SORGFALT", box(0.51)),
            ("HERGESTELLT", box(0.48)), ("Haute Kœnigsbourg", CGRect(x: 0.05, y: 0.1, width: 0.6, height: 0.07)),
        ]
        #expect(BackReader.handwritten(logo) == ["Haute Kœnigsbourg"])
    }

    @Test func paperLogosAloneAreBlank() throws {
        #expect(BackReader.read(try fixture("back_blank_agfa")) == .blank)
    }

    // The writing says "Ste Maxime", diagonally in thick marker; readings vary slightly.
    @Test func readsHandwriting() throws {
        guard case let .suggestion(text, alternatives, _) = BackReader.read(try fixture("back_handwriting")) else {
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
        #expect(PhotoDate(year: "96", month: "05", day: "") == .month(year: 1996, month: 5))
        #expect(PhotoDate(year: "05", month: "", day: "") == .year(2005))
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
        #expect(m.allKeywords == ["date-approx", "date-month", "holiday", "scanned"])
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
        #expect(iptc[kCGImagePropertyIPTCKeywords] as? [String] == ["date-approx", "date-year", "holiday"])
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "1998:07:01 12:00:00")
    }

    @Test func locationIsWrittenAsGPS() throws {
        let image = try fixture("faces_sideways")
        let place = PhotoLocation(name: "Sainte-Maxime", latitude: 43.309, longitude: -6.636)
        let data = try Pipeline.encode(Pipeline.Prepared(picture: image), metadata: PhotoMetadata(date: .year(1998), location: place))
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        let gps = try #require(props[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        #expect(abs((gps[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 43.309) < 0.001)
        #expect(gps[kCGImagePropertyGPSLatitudeRef] as? String == "N")
        #expect(abs((gps[kCGImagePropertyGPSLongitude] as? Double ?? 0) - 6.636) < 0.001)
        #expect(gps[kCGImagePropertyGPSLongitudeRef] as? String == "W")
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

    /// A line that the scanner's straightening turned slightly (here 20 px over the height, about 1.7°).
    @Test func removesASlantedLine() throws {
        let img = try fixture("faces_upside_down")
        var out = img
        let x0 = img.width / 2 - 20
        for y in 0..<img.height {
            let x = x0 + Int((20 * Double(y) / Double(img.height)).rounded())
            for xx in x..<(x + 2) { for c in 0..<3 {
                let i = (y * img.width + xx) * 4 + c
                out.pixels[i] = UInt8(min(255, Int(out.pixels[i]) + 14))
            } }
        }
        #expect(StreakFilter.detect(out).allSatisfy { abs($0.x - x0) > 30 })  // the straight search can't see it
        let (fixed, found) = StreakFilter.apply(out)
        #expect(found.contains { abs($0.x - x0) <= 3 })
        // Along the line, what's left of the added brightness is small.
        var left = 0.0
        for y in stride(from: 0, to: img.height, by: 7) {
            let x = x0 + Int((20 * Double(y) / Double(img.height)).rounded())
            let i = (y * img.width + x) * 4
            left += Double(fixed.pixels[i]) - Double(img.pixels[i])
        }
        #expect(abs(left / Double(img.height / 7 + 1)) < 4)
    }
}

@Suite struct DateDetectorTests {
    func parse(_ text: String, _ source: DateDetector.Source, dayFirst: Bool = true) -> DateDetector.Found? {
        DateDetector.parse([text], source: source, dayFirst: dayFirst)
    }

    @Test func readsCameraImprints() {
        #expect(parse("'92 11 24", .front)?.date == .day(year: 1992, month: 11, day: 24))
        #expect(parse("25 5 '90", .front)?.date == .day(year: 1990, month: 5, day: 25))
        #expect(parse("’98 7 3", .front)?.date == .day(year: 1998, month: 7, day: 3))
        #expect(parse("'92 11 24", .front)?.certain == true)
        // Year last, both small: a camera's day-month-year, whatever the Mac's order; month first only when
        // nothing else fits (an American setting).
        #expect(parse("3 7 '95", .front, dayFirst: true)?.date == .day(year: 1995, month: 7, day: 3))
        #expect(parse("3 7 '95", .front, dayFirst: false)?.date == .day(year: 1995, month: 7, day: 3))
        #expect(parse("3 7 '95", .front)?.certain == true)
        #expect(parse("9 5'91", .front)?.date == .day(year: 1991, month: 5, day: 9))
        #expect(parse("5 29 '89", .front)?.date == .day(year: 1989, month: 5, day: 29))
        // A colon makes a time, not a date.
        #expect(parse("23 4:19", .front) == nil)
        // Lines and specks read as digits: no date.
        #expect(parse("1 1 01", .back) == nil)
        #expect(parse("1.1.01", .back) == nil)
        // Misread 7-segment digits.
        #expect(parse("'9Z 11 Z4", .front)?.date == .day(year: 1992, month: 11, day: 24))
        #expect(parse("no date here", .front) == nil)
    }

    @MainActor @Test func proofreadingIsChecked() {
        // The proofreader's changes are checked: no marks, numbers or possessives lost, nothing made up.
        #expect(Proofreader.checked("Katie Santori years old at Catherman home", against: "Katie (?) Santori-4 yeers old at Catherman's home", readings: [])
                == "Katie (?) Santori-4 years old at Catherman's home")
        #expect(Proofreader.checked("Dorothy and Jack", against: "Dorothy and Jaj", readings: []) == "Dorothy and Jaj")
        #expect(Proofreader.checked("on top of Conyngham Mountain", against: "on top of Conyngham Mauntron", readings: []) == "on top of Conyngham Mountain")
        // Letters fixed, punctuation where the writer put it.
        #expect(Proofreader.checked("von den Rissen aus. Obestiel gut Ende", against: "von den Risses aus Obestiel. gut. Ende", readings: [])
                == "von den Rissen aus Obestiel. gut. Ende")
    }

    @Test func foreignLettersInANote() {
        // Cyrillic look-alikes and accents German doesn't use: misreadings of German handwriting.
        #expect(CaptionCleanup.latinLetters("Ich bin dann mal länger hần und mạl schön bei Euch") == "Ich bin dann mal länger han und mal schön bei Euch")
        #expect(CaptionCleanup.latinLetters("Еia") == "Eia")
    }

    @Test func closedDigitsOpen() {
        // Joined dots close a 9 into a 0 or 8; the reading with the 9 is the print.
        #expect(DateDetector.opened(.month(year: 2000, month: 12), .month(year: 1990, month: 12)))
        #expect(DateDetector.opened(.month(year: 1985, month: 8), .month(year: 1985, month: 9)))
        #expect(!DateDetector.opened(.month(year: 1990, month: 12), .month(year: 2000, month: 12)))
        #expect(!DateDetector.opened(.month(year: 1985, month: 7), .month(year: 1985, month: 9)))
    }

    @Test func faintDateCropMadeClearer() {
        // Pale blue on white: stretched so the ink is dark.
        var px = [UInt8](repeating: 250, count: 100 * 100 * 4)
        for i in 0..<(30 * 100) { px[i * 4] = 180; px[i * 4 + 1] = 215; px[i * 4 + 2] = 235 }
        let clear = DateDetector.clearer(RGBImage(width: 100, height: 100, pixels: px))
        #expect(clear.pixels[0] < 20)
        #expect(clear.pixels[(99 * 100 + 99) * 4] == 255)
    }

    @Test func photoOnAFullPage() {
        // The scanner missed a small photo's edges: its whole width, grey backing, white where it stopped reading.
        let w = 5100, h = 1200
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<800 { for x in 0..<w {
            let i = (y * w + x) * 4
            let inPhoto = x >= 1800 && x < 3300 && y < 700
            px[i] = inPhoto ? 90 : 168; px[i + 1] = inPhoto ? 70 : 176; px[i + 2] = inPhoto ? 60 : 182
        } }
        let found = ScanCrop.photo(in: RGBImage(width: w, height: h, pixels: px))
        #expect(found.map { abs($0.image.width - 1500) <= 16 && abs($0.image.height - 700) <= 16 } == true)
        #expect(found?.cut == true)  // it starts at the page's top edge: its top was missed
        // A photo the scanner cropped itself is left alone.
        #expect(ScanCrop.photo(in: RGBImage(width: 1500, height: 1000, pixels: [UInt8](repeating: 128, count: 1500 * 1000 * 4))) == nil)
    }

    @Test func postcardMessageSide() {
        // A printed line down the card, a green stamp top right: the message is the left part.
        let w = 1200, h = 800
        var px = [UInt8](repeating: 255, count: w * h * 4)
        func paint(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) { let i = (y * w + x) * 4; px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2 }
        for y in 0..<h { paint(700, y, (180, 190, 225)); paint(701, y, (180, 190, 225)) }
        for y in 40..<220 { for x in 1000..<1160 { paint(x, y, (90, 170, 60)) } }
        let card = RGBImage(width: w, height: h, pixels: px)
        let message = Postcard.messageSide(card)
        #expect(message.map { $0.width < 700 && $0.width > 650 && $0.height == h } == true)
        // An ordinary photo back: no line, no stamp.
        #expect(Postcard.messageSide(RGBImage(width: w, height: h, pixels: [UInt8](repeating: 255, count: w * h * 4))) == nil)
    }

    @Test func readsBackprints() throws {
        #expect(parse("06.00 < 1 > P3", .back)?.date == .month(year: 2000, month: 6))
        #expect(parse("06.00 < 1 > P3", .back)?.certain == true)
        #expect(parse("12/97", .back)?.date == .month(year: 1997, month: 12))
        #expect(parse("<16> 03.05 NNN", .back)?.date == .month(year: 2005, month: 3))
        #expect(parse("<16> 03.05 NNN", .back)?.certain == false)   // could be May 2003
        #expect(parse("24.11.92", .back)?.date == .day(year: 1992, month: 11, day: 24))
        #expect(parse("DSC_4882.Jpe 08/30/04.23", .back)?.date == .day(year: 2004, month: 8, day: 30))
        #expect(parse("14:30", .back) == nil)
        #expect(parse("Juni 2001", .back)?.date == .month(year: 2001, month: 6))
        // Dot-matrix month names read a letter off; a print code before a month/year isn't a day.
        #expect(parse("JUMI 2002 NEG (33 ) P4", .back)?.date == .month(year: 2002, month: 6))
        #expect(parse("F3 12/97", .back)?.date == .month(year: 1997, month: 12))
        // Only one order is a real date: month/day/year, certain.
        let us = parse("DSC_4847.jpg 08/30/04 23:16", .back)
        #expect(us?.date == .day(year: 2004, month: 8, day: 30))
        #expect(us?.certain == true)
        // A smudged stamp's 8 read as 0, a faded 9 as 5: the look-alikes include the real date.
        let stamp = try #require(parse("2°03", .back))
        #expect(DateDetector.lookAlikes(of: stamp).contains { $0.date == .month(year: 1983, month: 2) })
        let faded = try #require(parse("11 10 '95", .front))
        #expect(DateDetector.lookAlikes(of: faded).contains { $0.date == .day(year: 1999, month: 10, day: 11) })
        // A bare "1/24" by hand is likely an index: a guess only when it gives a year prints were made in.
        #expect(parse("1/24", .back) == nil)
        #expect(parse("4/22", .back) == nil)
        #expect(parse("5/86", .back)?.certain == false)
        // A camera set to day and time: the back's month and year complete it, as a guess to check.
        let dt = try #require(DateDetector.dayTime("18 17 31"))
        #expect(dt.day == 18 && dt.time == PhotoTime(hour: 17, minute: 31))
        #expect(DateDetector.dayTime("18 1731")?.time == PhotoTime(hour: 17, minute: 31))
        #expect(DateDetector.dayTime("18 25 31") == nil)
        var front = DateDetector.Found(date: .unknown, source: .front, text: "18 17 31", certain: true)
        front.dayOfMonth = 18
        front.time = PhotoTime(hour: 17, minute: 31)
        let back = try #require(parse(".5'92.", .back))
        let both = DateDetector.ordered(front: front, back: back)
        #expect(both.first?.date == .day(year: 1992, month: 5, day: 18))
        #expect(both.first?.time == PhotoTime(hour: 17, minute: 31))
        #expect(both.first?.certain == true)
        // A month and year that had to be guessed stay a guess.
        let guessed = DateDetector.ordered(front: front, back: try #require(parse("5/86", .back)))
        #expect(guessed.first?.date == .day(year: 1986, month: 5, day: 18))
        #expect(guessed.first?.certain == false)
        #expect(DateDetector.ordered(front: front, back: nil) == [front])
        // A written date with the month's name, not May 2031; and nothing from the future.
        #expect(parse("May 31,1989 -Home of the wenks", .back)?.date == .day(year: 1989, month: 5, day: 31))
        #expect(parse("31. Mai 1989", .back)?.date == .day(year: 1989, month: 5, day: 31))
        #expect(parse("Dec 12th '86", .back)?.date == .day(year: 1986, month: 12, day: 12))
        #expect(parse("Mai 2031", .back) == nil)
        #expect(parse("Juni 1999", .back)?.date == .month(year: 1999, month: 6))
        // The date goes in its field, not the caption; lines without one keep their punctuation.
        #expect(DateDetector.removingDates("May 31,1989 -Home of the Wenks") == "Home of the Wenks")
        #expect(DateDetector.removingDates("Oma 24.11.92") == "Oma")
        #expect(DateDetector.removingDates("in Hessen, West Germany.") == "in Hessen, West Germany.")
        #expect(DateDetector.removingDates("Kirmes 1987") == "Kirmes 1987")  // a year alone stays
        // Names the language model split are joined again; a split at a capital stays.
        #expect(BackReader.rejoined("Shirley Cather man", as: "Shirley Catherman") == "Shirley Catherman")
        #expect(BackReader.rejoined("Elisabeth Meykranz", as: "ElisabethMeykranz") == "Elisabeth Meykranz")
        // Caption tidying: bullets, the paper's watermark scraps, all capitals.
        #expect(CaptionCleanup.tidy("• Paul and Ruth in the home. URI ded dad pox ACTI 'URE") == "Paul and Ruth in the home.")
        #expect(CaptionCleanup.tidy("Catherman's porch, Conyngham, Pa + D ored soded BOOM") == "Catherman's porch, Conyngham, Pa")
        #expect(CaptionCleanup.tidy("in the Reisenweavers dining room. Pennsylvania jeded NUF ONE NUFACTURE") == "in the Reisenweavers dining room. Pennsylvania")
        #expect(CaptionCleanup.tidy("Ellen Wenk, Irene, USA trip") == "Ellen Wenk, Irene, USA trip")
        #expect(CaptionCleanup.tidy("in Conyngham, TURE DA Pennsylvania") == "in Conyngham, Pennsylvania")
        #expect(CaptionCleanup.sentenceCase("HOME OF THE WENKS. OUR FIRST DAY") == "Home of the wenks. Our first day")
        // Names that recur in the batch fix near-misses, and words split in two.
        let names = CaptionCleanup.names(in: ["Ellen and Erika Wenk", "Erika Wenk in Frankfurt", "from Frankfurt, Erika"])
        #expect(CaptionCleanup.harmonised("Ellen Menk met Erik a at Frank furt Airport", names: names)
                == "Ellen Wenk met Erika at Frankfurt Airport")
        #expect(CaptionCleanup.harmonised("where Ellen and Erika Went met us", names: ["Wenk": 9, "Went": 2, "Erika": 4, "Ellen": 9])
                == "where Ellen and Erika Wenk met us")
        #expect(CaptionCleanup.harmonised("in Relsenweaver's home", names: ["Reisenweaver": 2]) == "in Reisenweaver's home")
        // Handwritten months, an unreadable day, a 3 read as 8.
        #expect(DateDetector.parse(["Jeely 4, 1987"], source: .back)?.date == .day(year: 1987, month: 7, day: 4))
        #expect(DateDetector.parse(["Jeely 4, 1987"], source: .back)?.certain == false)
        #expect(DateDetector.parse(["Peter 12, 1987"], source: .back) == nil)
        #expect(DateDetector.parse(["June 1?1987"], source: .back)?.date == .month(year: 1987, month: 6))
        #expect(DateDetector.parse(["May 81,1989"], source: .back)?.date == .day(year: 1989, month: 5, day: 31))
        #expect(DateDetector.removingDates("Trely 12, 19 87 George Meikrantz") == "George Meikrantz")
        // A "+" by hand is read as a lone "t".
        #expect(BackReader.plusSigns("their mother t grandmother") == "their mother + grandmother")
        // Fixes the user made are learned, and applied to later backs with their punctuation.
        let fixes = CaptionCorrections.learn(read: "Elisabeth Meykranz Wenk, Wie Benhasel, Hessen", kept: "Elisabeth Meykranz Wenk, Weißenhasel, Hessen")
        #expect(fixes == ["Wie Benhasel": "Weißenhasel"])
        #expect(CaptionCorrections.apply("in Wie Benhasel, West Germany", fixes) == "in Weißenhasel, West Germany")
        #expect(CaptionCorrections.learn(read: "mother t grandmother", kept: "mother + grandmother") == ["t": "+"])
        // A rewrite isn't a correction.
        #expect(CaptionCorrections.learn(read: "Home of the Wenks", kept: "Our first house in Hessen").isEmpty)
        // A phone number's pairs aren't a date; a date with a stamp's number after it still is.
        #expect(parse("04.94.96.38.27", .back) == nil)
        #expect(parse("Tel. 04 94 96 38 27", .back) == nil)
        #expect(parse("24.11.92", .back)?.date == .day(year: 1992, month: 11, day: 24))
        #expect(parse("DSC_4882.Jpe 08/30/04.23", .back)?.date == .day(year: 2004, month: 8, day: 30))
        // A year written on its own counts; one outside the years prints were made doesn't.
        #expect(parse("Kirmes 1987", .back)?.date == .year(1987))
        // A lab's bracket read as a 4 or a backslash, a frame code before the date.
        #expect(parse("04.97411A )", .back)?.date == .month(year: 1997, month: 4))
        #expect(parse("04\\97< 6A>", .back)?.date == .month(year: 1997, month: 4))
        #expect(parse("FB. 08.99", .back)?.date == .month(year: 1999, month: 8))
        #expect(parse("Kirmes 2031", .back) == nil)
        #expect(parse("GR08 2003", .back) == nil)
        #expect(parse("SA098 GR08 2003", .back) == nil)
        // Recent dates go behind old ones, and are flagged.
        let recent = DateDetector.Found(date: .month(year: 2020, month: 1), source: .front, text: "", certain: true)
        let old = DateDetector.Found(date: .month(year: 1986, month: 10), source: .back, text: "", certain: true)
        #expect(DateDetector.ordered(front: recent, back: old).first?.date == old.date)
        #expect(DateDetector.ordered(front: recent, back: nil).first?.certain == false)
        #expect(parse("2'83", .back)?.date == .month(year: 1983, month: 2))
        // Kodak's exposure code is no date, however it's split up.
        for code in ["2055.7/100.0", "2055. 7/10 0", "2055.7/10", "SA098 GR08 2055.7/100", "7/100.0", "2079-0/100-8"] {
            #expect(parse(code, .back) == nil, "\(code)")
        }
        // A dot-matrix backprint with a negative code before it.
        #expect(parse("9 +SC- 14.01.04", .back)?.date == .day(year: 2004, month: 1, day: 14))
        // Several orders work: the usual one here (day first), flagged.
        #expect(parse("03/04/05", .back)?.date == .day(year: 2005, month: 4, day: 3))
        #expect(parse("03/04/05", .back)?.certain == false)
        #expect(parse("P3 06.00", .back)?.date == .month(year: 2000, month: 6))
        #expect(parse("Dec '97", .back)?.date == .month(year: 1997, month: 12))
        #expect(parse(":11'93.", .back)?.date == .month(year: 1993, month: 11))
        // Old prints: '26 is far more likely 1992 read upside down than 2026, and two-digit years from 70 are 19xx.
        #expect(parse("'85 3 4", .front)?.date == .day(year: 1985, month: 3, day: 4))
    }

    /// Draws text onto a photo, as a camera imprint (orange, bottom right) or a backprint (dark, on white).
    func drawn(_ text: String, on img: RGBImage, colour: CGColor, size: CGFloat, at point: CGPoint) throws -> RGBImage {
        let cg = img.cgImage()
        let ctx = try #require(CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: colour] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs)!)
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        return try RGBImage(cgImage: try #require(ctx.makeImage()))
    }

    /// A digital camera's ochre date-and-time stamp running up the edge of a dark picture: the date and the time.
    @Test func readsADigitalStamp() throws {
        let dark = RGBImage(width: 1400, height: 1000, pixels: [UInt8](repeating: 0, count: 1400 * 1000 * 4).enumerated()
            .map { $0.offset % 4 == 3 ? 255 : [45, 50, 70][$0.offset % 4] })
        let stamped = try drawn("2007/03/14 18:56", on: dark, colour: CGColor(srgbRed: 0.68, green: 0.56, blue: 0.3, alpha: 1),
                                size: 34, at: CGPoint(x: 1000, y: 60))
        // Turned a quarter so the stamp runs up the side, as on a portrait print scanned sideways.
        let found = try #require(DateDetector.front(stamped.rotated(clockwiseQuarterTurns: 1)))
        #expect(found.date == .day(year: 2007, month: 3, day: 14))
        #expect(found.time == PhotoTime(hour: 18, minute: 56))
        #expect(found.certain && found.isDigitalStamp)
        // Yellow in the middle of a picture (a sunflower, a raincoat) is never read.
        let middle = try drawn("2007/03/14 18:56", on: dark, colour: CGColor(srgbRed: 0.68, green: 0.56, blue: 0.3, alpha: 1),
                               size: 34, at: CGPoint(x: 450, y: 490))
        #expect(DateDetector.digitalStamp(middle) == nil)
    }

    /// Real scans: a faded pink imprint on a light wall and a red one on a dark background, both upside down
    /// (the photos went in upside down).
    @Test func readsRealImprints() throws {
        let pale = try #require(DateDetector.front(try fixture("imprint_pale_upside_down")))
        #expect(pale.date == .day(year: 1992, month: 11, day: 24))
        let red = try #require(DateDetector.front(try fixture("imprint_red_upside_down")))
        #expect(red.date == .day(year: 1992, month: 11, day: 22))
        #expect(red.certain)
        // The last digit sits on a light stripe (a sweater behind), which pales its red.
        let striped = try #require(DateDetector.front(try fixture("imprint_on_stripe_upside_down")))
        #expect(striped.date == .day(year: 1992, month: 11, day: 22))
        // A photo without an imprint.
        #expect(DateDetector.front(try fixture("faces_sideways")) == nil)
        // Pale orange over a zebra blanket and red over orange wood: only clearly redder than what's around.
        #expect(DateDetector.front(try fixture("imprint_on_zebra_upside_down"))?.date == .day(year: 1989, month: 5, day: 29))
        #expect(DateDetector.front(try fixture("imprint_on_wood_upside_down"))?.date == .day(year: 1989, month: 5, day: 31))
        // The apostrophe touches the 9; upside down it's a comma touching the 6 (which way up is right),
        // even when the picture is upright and the camera was held upside down.
        let turned = try #require(DateDetector.front(try fixture("imprint_camera_upside_down"), upright: true))
        #expect(turned.date == .day(year: 1998, month: 3, day: 26))
    }

    /// A Kodak dot-matrix backprint, "<3> 03.04" (upside down): month.year, so March 2004, with the order a guess.
    /// Dots further apart than Kodak's, "B 10.04" upside down: read by the second pass.
    @Test func readsASparseDotMatrixBackprint() throws {
        let found = try #require(DateDetector.back(try fixture("back_dot_matrix_sparse")))
        #expect(found.date == .month(year: 2004, month: 10))
    }

    @Test func readsADotMatrixBackprint() throws {
        let found = try #require(DateDetector.back(try fixture("back_dot_matrix_upside_down")))
        #expect(found.date == .month(year: 2004, month: 3))
        #expect(found.region != nil)
    }

    /// A camera clock that was never set: the front can't be later than the print, or years before it.
    @Test func distrustsAnImpossibleImprint() {
        let front = DateDetector.Found(date: .day(year: 1989, month: 4, day: 23), source: .front, text: "23 4 '89", certain: true)
        let back = DateDetector.Found(date: .month(year: 1997, month: 12), source: .back, text: "12/97", certain: true)
        let order = DateDetector.ordered(front: front, back: back)
        #expect(order.first?.date == back.date)
        #expect(order.first?.certain == false)
        let recent = DateDetector.Found(date: .day(year: 1997, month: 11, day: 2), source: .front, text: "'97 11 2", certain: true)
        #expect(DateDetector.ordered(front: recent, back: back).first?.date == recent.date)
    }

    /// A faint blue lab stamp, month'year.
    @Test func readsAStampedMonth() throws {
        #expect(DateDetector.back(try fixture("back_stamp_month_year"))?.date == .month(year: 1993, month: 1))
    }

    @Test func findsABackprintUpsideDown() throws {
        // A 15 × 10 cm print at 600 dpi has its backprint about 2.5 mm (60 px) tall.
        let white = RGBImage(width: 3000, height: 2000, pixels: [UInt8](repeating: 255, count: 3000 * 2000 * 4))
        let printed = try drawn("06.00 < 1 > P3  N 0123", on: white, colour: CGColor(gray: 0.3, alpha: 1),
                                size: 60, at: CGPoint(x: 120, y: 80))
        let found = DateDetector.back(printed.rotated(clockwiseQuarterTurns: 2))
        #expect(found?.date == .month(year: 2000, month: 6))
        #expect(found?.source == .back)
    }
}
