import AppKit
import Foundation
import Pipeline

/// One scanned photo, from scanning through review to Photos.
@MainActor @Observable
final class PhotoItem: Identifiable {
    enum State: Equatable {
        case processing
        case ready
        case failed(String)
        case adding
        case added
    }

    let id: UUID
    /// Folder holding the scanner's JPEGs until the photo is added (survives a crash).
    let folder: URL
    let scanBatch: String
    let settings: ScanSettings
    /// The Next Scan panel as it was when this photo came in. Changing the panel later doesn't touch it.
    let batch: BatchValues

    var state: State = .processing
    var prepared: Pipeline.Prepared?
    var thumbnail: NSImage?
    var backThumbnail: NSImage?

    /// Text for the caption, from the back; prefilled with the suggestion.
    var backText = ""
    /// The text as read off the back (with learned fixes), to learn from what the user changes in it.
    var backSuggestion = ""
    /// A camera's day-and-time imprint ("18 17:31") with no month and year found for it.
    var imprintDayTime: DateCandidate?
    var backAlternatives: [String] = []
    var backResult: BackReader.Result?
    /// Set once the user has looked at (or edited) the back text.
    var backChecked = false
    /// Date for this photo only; nil means "use the batch date".
    var dateOverride: PhotoDate?
    /// A date found printed on the photo (and used as `dateOverride`).
    var detectedDate: DateDetector.Found?
    /// Most of the other photos in this scan date from this year, and this one's printed date is years off.
    var seriesYear: Int?
    /// The printed date was read with one digit off from the rest of the scan, and taken as the look-alike.
    var seriesNote: String?
    /// The date was filled in from the photos scanned before and after it (same month and year).
    var filledFromSeries = false
    /// Every date found (front first), each with a close-up of where it is.
    var dateCandidates: [DateCandidate] = []
    /// The printed date is still being read (in the background, while scanning goes on).
    var readingDate = false
    @ObservationIgnored var dateTask: Task<Void, Never>?
    /// The writing on the back is still being read (in the background).
    var readingBack = false
    @ObservationIgnored var backTask: Task<Void, Never>?
    /// The grid has shown (and faded in) the thumbnail.
    @ObservationIgnored var thumbnailShown = false
    /// False while a detected date had to be guessed and nobody has looked at it.
    var dateChecked = true
    /// Time for this photo; only used together with `dateOverride`.
    var timeOverride: PhotoTime?
    /// Caption for this photo instead of the batch caption; nil means "use the batch caption".
    var captionOverride: String?
    /// Keywords for this photo on top of the batch keywords.
    var extraKeywords: [String] = []
    /// Batch keywords taken off this photo.
    var removedKeywords: [String] = []
    /// True when this photo has its own location (`locationOverride`, which may be none) instead of the batch's.
    var ownLocation = false
    var locationOverride: PhotoLocation?
    /// Also add the back to Photos, as its own photo next to the front.
    var importBack = false
    /// The scanned side (0 or 1) the user said is the picture; nil: decided from the images.
    /// Kept in the scan's folder, so it survives a restart.
    var pictureSide: Int? {
        didSet {
            let file = folder.appendingPathComponent("picture-side.txt")
            if let pictureSide { try? String(pictureSide).write(to: file, atomically: true, encoding: .utf8) }
            else { try? FileManager.default.removeItem(at: file) }
        }
    }

    init(id: UUID = UUID(), folder: URL, scanBatch: String, settings: ScanSettings, batch: BatchValues? = nil) {
        self.id = id
        self.folder = folder
        self.scanBatch = scanBatch
        self.settings = settings
        // A new scan saves the panel's values next to its files; one from last time reads them back.
        let file = folder.appendingPathComponent("batch.json")
        if let batch {
            self.batch = batch
            try? JSONEncoder().encode(batch).write(to: file)
        } else {
            self.batch = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(BatchValues.self, from: $0) }
                ?? BatchValues()
        }
        // `didSet` doesn't run in init: read what was saved directly.
        let saved = try? String(contentsOf: folder.appendingPathComponent("picture-side.txt"), encoding: .utf8)
        _pictureSide = saved.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Back to how it was before processing, to process it again (with the sides the other way round).
    func reset() {
        state = .processing
        prepared = nil
        thumbnail = nil
        backThumbnail = nil
        backText = ""
        backAlternatives = []
        backResult = nil
        backChecked = false
        importBack = false
        if dateOverride != nil && dateOverride == detectedDate?.date { dateOverride = nil }
        detectedDate = nil
        dateCandidates = []
        seriesYear = nil
        seriesNote = nil
        filledFromSeries = false
        dateChecked = true
        thumbnailShown = false
    }

    func apply(_ p: Pipeline.Prepared) {
        let first = prepared == nil
        prepared = p
        thumbnail = NSImage(cgImage: p.picture.downscaled(maxSide: 600), size: .zero)
        guard first else { return }  // a manual rotation keeps the back and any edited text
        backThumbnail = p.back.map { NSImage(cgImage: $0.downscaled(maxSide: 900), size: .zero) }
        backResult = p.backResult
        if case let .suggestion(text, alternatives, sure)? = p.backResult {
            backText = text
            backSuggestion = text
            backAlternatives = alternatives
            if sure { backChecked = true }
        }
        state = .ready
    }

    func applyBack(_ result: BackReader.Result) {
        readingBack = false
        backResult = result
        if case let .suggestion(text, alternatives, sure) = result, !backChecked {
            backText = text
            backSuggestion = text
            backAlternatives = alternatives
            // Read clearly and the same way every time: nothing to check.
            if sure { backChecked = true }
        }
    }

    /// A date printed on the photo becomes its own date (the front's, when both sides have one),
    /// unless one was set for it meanwhile.
    func applyDetected(_ candidates: [DateCandidate]) {
        readingDate = false
        dateCandidates = candidates
        // A date from after prints like these were made (2024 from ":8'94", a '9 read as '0 or '2) isn't filled in:
        // it stays a candidate, one click away, and the photo shows "No date" until it's checked.
        // A digital camera's stamp ("2007/03/14 18:56") prints the whole year: any year up to now is fine.
        guard let found = candidates.first(where: { c in
            c.found.isDigitalStamp || (c.found.date.year.map { DateDetector.plausibleYears.contains($0) } ?? true)
        })?.found, dateOverride == nil else { return }
        use(found)
    }

    func use(_ found: DateDetector.Found) {
        // A camera's day-and-time imprint gives the time too; switching away from it takes that time off again.
        if found.time != nil || detectedDate?.time != nil { timeOverride = found.time }
        detectedDate = found
        dateOverride = found.date
        dateChecked = found.certain
    }

    /// Writes a full-size JPEG of the picture or the back for Quick Look, and returns its file.
    func previewFile(back: Bool) async -> URL? {
        guard let p = prepared, let image = back ? p.back : p.picture else { return nil }
        let url = folder.appendingPathComponent(back ? "preview-back.jpg" : "preview-front-\(p.quarterTurns).jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let ok = await Task.detached { () -> Bool in
            guard let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dst, image.cgImage(), [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(dst)
        }.value
        return ok ? url : nil
    }

    func rotate(clockwiseQuarterTurns turns: Int) {
        guard let p = prepared else { return }
        apply(p.rotated(clockwiseQuarterTurns: turns))
    }

    /// Things to look at before adding, shown as badges.
    func flags() -> [String] {
        let batchDate = batch.date ?? .unknown
        var f: [String] = []
        if let p = prepared, p.flags.contains(.feedAgain) { f.append("Part missed: feed again") }
        if let p = prepared, p.flags.contains(.checkRotation) { f.append("Check rotation") }
        if backResult == .unreadable && backText.isEmpty { f.append("Back unreadable") }
        if case .suggestion? = backResult, !backChecked { f.append("Check back text") }
        if (dateOverride ?? batchDate) == .unknown { f.append("No date") }
        if detectedDate != nil && dateOverride == detectedDate?.date && !dateChecked { f.append("Check date") }
        return f
    }
}

/// A date read on the photo, with a close-up of where it was read (turned to read the right way up).
struct DateCandidate: Identifiable {
    let id = UUID()
    let found: DateDetector.Found
    let crop: NSImage?
}

extension PhotoDate {
    var year: Int? {
        switch self {
        case .day(let y, _, _), .month(let y, _), .season(let y, _), .year(let y): y
        default: nil
        }
    }
}

/// What the Next Scan panel held: date, time, location, caption and keywords for the photos scanned with it.
struct BatchValues: Codable, Equatable, Sendable {
    var year = "", month = "", day = "", time = ""
    var location: PhotoLocation?
    var caption = ""
    var keywords = "scanned"

    var date: PhotoDate? { PhotoDate(year: year, month: month, day: day) }
    var photoTime: PhotoTime? { PhotoTime(time) }
    var timeValid: Bool { time.trimmingCharacters(in: .whitespaces).isEmpty || photoTime != nil }
    /// A real date was typed (not left empty, and not invalid).
    var hasDate: Bool { date.map { $0 != .unknown } ?? false }
}
