import AppKit
import Foundation
import Photos
import Pipeline
import Scanner
import CoreTransferable
import UniformTypeIdentifiers

/// Processes one photo at a time; the pipeline already uses all cores inside each step.
actor Processor {
    func prepare(folder: URL, options: Pipeline.Options) throws -> Pipeline.Prepared {
        let a = try Data(contentsOf: folder.appendingPathComponent("side-a.jpg"))
        let b = try? Data(contentsOf: folder.appendingPathComponent("side-b.jpg"))
        return try Pipeline.prepare(sideA: a, sideB: b, options: options)
    }
}

/// Everything in the window: batch details, scanned photos, scanning and importing.
@MainActor @Observable
final class ScanSession {
    // Batch details (apply to every photo unless a photo has its own date).
    var year = ""
    var month = ""
    var day = ""
    var time = ""
    var location: PhotoLocation?
    var caption = ""
    var keywords = ""

    var items: [PhotoItem] = []
    var selection: Set<PhotoItem.ID> = []
    var isScanning = false
    var isAdding = false
    var showSettings = false
    /// A short note in the footer; it clears itself after a few seconds.
    var message: String? {
        didSet {
            guard let shown = message else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                if self?.message == shown { self?.message = nil }
            }
        }
    }
    /// Stays in the footer until dismissed.
    var error: String?
    /// The scanner reported dirt on its glass after the last scan.
    var glassDirty = false
    var showCleaningHelp = false

    private var scanner: FastFotoScanner?
    private let processor = Processor()

    /// Scans waiting to be added; kept on disk so a crash or quit loses nothing.
    static let pendingFolder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OpenFF680W/pending", isDirectory: true)
    }()

    // MARK: Batch date

    /// nil when the fields don't make a valid date.
    var batchDate: PhotoDate? { PhotoDate(year: year, month: month, day: day) }
    /// The batch time, if one was typed and it is valid.
    var batchTime: PhotoTime? { PhotoTime(time) }
    /// False when something was typed in the time field that isn't a time.
    var batchTimeValid: Bool { time.trimmingCharacters(in: .whitespaces).isEmpty || batchTime != nil }

    var selectedItems: [PhotoItem] { items.filter { selection.contains($0.id) } }
    /// Photos for Quick Look and where to start: the selection if several are selected, otherwise every photo.
    func quickLookFiles(startingAt start: PhotoItem, back: Bool = false) async -> (URL, [URL])? {
        let pool = selection.count > 1 && selection.contains(start.id) ? selectedItems : items
        let list = back ? [start] : pool.filter { $0.prepared != nil }
        // Write the preview files in parallel; most are already on disk after the first time.
        let urls = await withTaskGroup(of: (Int, URL?).self) { group in
            for (i, item) in list.enumerated() { group.addTask { (i, await item.previewFile(back: back)) } }
            var found = [URL?](repeating: nil, count: list.count)
            for await (i, u) in group { found[i] = u }
            return found
        }
        guard let i = list.firstIndex(where: { $0.id == start.id }), let first = urls[i] else { return nil }
        return (first, urls.compactMap { $0 })
    }

    /// Shows the scanner's original files for these photos in Finder.
    func revealInFinder(_ ids: Set<PhotoItem.ID>) {
        let files = items.filter { ids.contains($0.id) }
            .map { $0.folder.appendingPathComponent("side-a.jpg") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    /// Where a shift-click range starts.
    var selectionAnchor: PhotoItem.ID?

    func rotate(_ ids: Set<PhotoItem.ID>, clockwiseQuarterTurns turns: Int) {
        for item in items where ids.contains(item.id) && item.state == .ready { item.rotate(clockwiseQuarterTurns: turns) }
    }

    /// A photo's keywords as shown in its panel: the batch's (unless taken off) and its own.
    func keywordText(for item: PhotoItem) -> String {
        let batch = Self.keywordList(keywords).filter { !item.removedKeywords.contains($0) }
        return (batch + item.extraKeywords.filter { !batch.contains($0) }).joined(separator: ", ")
    }

    /// Sets a photo's keywords from its panel: batch keywords left out are taken off, others are its own.
    func setKeywords(_ text: String, for item: PhotoItem) {
        let typed = Self.keywordList(text), batch = Self.keywordList(keywords)
        item.removedKeywords = batch.filter { !typed.contains($0) }
        item.extraKeywords = typed.filter { !batch.contains($0) }
    }

    /// Splits "a, b,c" into keywords.
    static func keywordList(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// Photos the scanner has started pulling in that haven't arrived yet (shown as placeholders).
    var incoming = 0
    var readyItems: [PhotoItem] { items.filter { $0.state == .ready } }
    /// Photos that "Add to Photos" will create: each ready photo, plus its back where "Import back" is on.
    var photosToAdd: Int { readyItems.reduce(0) { $0 + 1 + ($1.importBack && $1.backThumbnail != nil ? 1 : 0) } }

    // MARK: Scanning

    func scan() {
        guard !isScanning else { return }
        error = nil
        isScanning = true
        message = nil
        let settings = ScanSettings.current()
        let batch = "scan-" + Self.batchStamp.string(from: Date())

        // Only these @Sendable hand-offs cross from the scanning thread to the window.
        let deliver: @Sendable ([ScannedSide]) -> Void = { [weak self] sides in
            Task { @MainActor in self?.received(sides, batch: batch, settings: settings) }
        }
        let attach: @Sendable (FastFotoScanner?) -> Void = { [weak self] s in
            Task { @MainActor in self?.scanner = s }
        }
        let finish: @Sendable ((any Error)?) -> Void = { [weak self] e in
            Task { @MainActor in self?.finishScan(error: e) }
        }
        let coming: @Sendable (Int) -> Void = { [weak self] delta in
            Task { @MainActor in self.map { $0.incoming = max(0, $0.incoming + delta) } }
        }
        let glass: @Sendable (Bool) -> Void = { [weak self] dirty in
            Task { @MainActor in self?.glassDirty = dirty }
        }

        Task.detached(priority: .userInitiated) {
            do {
                let scanner = try FastFotoScanner()
                attach(scanner)
                defer { attach(nil) }
                if scanner.paperLoaded == false { throw ScannerError.noPaper }

                var sides: [Int: [ScannedSide]] = [:]
                try scanner.scan(jpegQuality: 100, duplex: true, skewCorrection: settings.scannerSkewCorrection,
                                 onStart: { _ in coming(1) }) { side in
                    sides[side.sheet, default: []].append(side)
                    guard sides[side.sheet]!.count == 2 else { return }
                    deliver(sides.removeValue(forKey: side.sheet)!)
                }
                // A single side left over (should not happen with duplex) still gets processed.
                for (_, rest) in sides { deliver(rest) }
                finish(nil)
                // Asked after the scan, as Epson's own app does; dirt shows up as lines along the feed.
                if let dirty = scanner.glassIsDirty { glass(dirty) }
            } catch {
                finish(error)
            }
        }
    }

    func cancelScan() {
        scanner?.cancel()
        message = "Cancelling…"
    }

    private func finishScan(error: (any Error)?) {
        isScanning = false
        incoming = 0
        scanner = nil
        switch error {
        case nil: message = nil
        case ScannerError.cancelled?: message = "Scan cancelled."
        case let e as ScannerError: self.error = e.description; message = nil
        case let e?: self.error = e.localizedDescription; message = nil
        }
    }

    private func received(_ sides: [ScannedSide], batch: String, settings: ScanSettings) {
        let id = UUID()
        let folder = Self.pendingFolder.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (i, side) in sides.enumerated() {
                try side.jpeg.write(to: folder.appendingPathComponent(i == 0 ? "side-a.jpg" : "side-b.jpg"))
            }
            try batch.write(to: folder.appendingPathComponent("batch.txt"), atomically: true, encoding: .utf8)
        } catch {
            self.error = "Could not save the scan: \(error.localizedDescription)"
            return
        }
        let item = PhotoItem(id: id, folder: folder, scanBatch: batch, settings: settings)
        incoming = max(0, incoming - 1)  // its placeholder becomes the photo's own
        items.append(item)
        process(item)
    }

    /// The picture was taken for the back (or the other way round): process it again with the sides swapped.
    func swapSides(_ ids: Set<PhotoItem.ID>) {
        for item in items where ids.contains(item.id) && item.state == .ready {
            guard let current = item.prepared?.pictureSide, item.prepared?.back != nil else { continue }
            item.pictureSide = 1 - current
            item.reset()
            process(item)
        }
    }

    private func process(_ item: PhotoItem) {
        var options = item.settings.pipelineOptions
        options.pictureSide = item.pictureSide
        let folder = item.folder
        Task {
            do {
                let p = try await processor.prepare(folder: folder, options: options)
                item.apply(p)
                if item.settings.detectDates { readDate(item, p, options: options) }
                if item.settings.readBacks, let back = p.back { readBack(item, back) }
            } catch {
                item.state = .failed("Could not process this photo.")
            }
        }
    }

    /// Reads a printed date off to the side: the next photo is prepared meanwhile, and several photos'
    /// dates are read at once on separate cores.
    private func readDate(_ item: PhotoItem, _ p: Pipeline.Prepared, options: Pipeline.Options) {
        item.readingDate = true
        item.dateTask = Task {
            let found = await Task.detached(priority: .utility) { () -> [(DateDetector.Found, CGImage?)] in
                Pipeline.detectDates(p, options: options).map { f in
                    let source = f.source == .front ? p.picture : p.back
                    return (f, source.flatMap { DateDetector.crop(of: f, in: $0) }.map { $0.downscaled(maxSide: 600) })
                }
            }.value
            item.applyDetected(found.map { f, crop in
                DateCandidate(found: f, crop: crop.map { NSImage(cgImage: $0, size: .zero) })
            })
            checkSeries(item.scanBatch)
        }
    }

    /// A photo whose printed date is years off from the rest of its scan (a camera clock never set, say)
    /// is flagged for checking, with the year most of the others have.
    private func checkSeries(_ batch: String) {
        let dated = items.filter { $0.scanBatch == batch && $0.detectedDate != nil && $0.dateOverride == $0.detectedDate?.date }
        let years = dated.compactMap { $0.dateOverride?.year }.sorted()
        guard years.count >= 4 else { return }
        let usual = years[years.count / 2]
        // Only a clear series counts: most photos within a year of each other.
        guard years.filter({ abs($0 - usual) <= 1 }).count * 4 >= years.count * 3 else { return }
        for item in dated {
            guard let year = item.dateOverride?.year, let found = item.detectedDate else { continue }
            let odd = abs(year - usual) > 2
            // One digit misread (a faded segment, a smudged 8 read as 0): the look-alike that fits the series.
            if odd, let fix = DateDetector.lookAlikes(of: found).first(where: { ($0.date.year).map { abs($0 - usual) <= 1 } ?? false }) {
                item.use(fix)
                item.seriesNote = "Read as \(String(year)); taken as \(String(fix.date.year ?? usual)) like the other photos in this scan."
                item.seriesYear = nil
                continue
            }
            if odd && item.seriesYear == nil { item.dateChecked = false }
            item.seriesYear = odd ? usual : nil
        }
    }

    /// Reads the writing on the back off to the side, like the date.
    private func readBack(_ item: PhotoItem, _ back: RGBImage) {
        item.readingBack = true
        item.backTask = Task {
            let result = await Task.detached(priority: .utility) { BackReader.read(back) }.value
            item.applyBack(result)
        }
    }

    /// Reloads scans that were not added before the app quit.
    func loadPending() {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: Self.pendingFolder, includingPropertiesForKeys: [.creationDateKey])
        else { return }
        let sorted = folders.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a < b
        }
        for folder in sorted where fm.fileExists(atPath: folder.appendingPathComponent("side-a.jpg").path) {
            let batch = (try? String(contentsOf: folder.appendingPathComponent("batch.txt"), encoding: .utf8)) ?? "scan"
            let item = PhotoItem(id: UUID(uuidString: folder.lastPathComponent) ?? UUID(), folder: folder,
                                 scanBatch: batch, settings: .current())
            items.append(item)
            process(item)
        }
        if !items.isEmpty { message = "\(items.count) scans from last time are back for review." }
    }

    /// Text recognition needs about a minute of one-time setup in a newly installed app; do it quietly now.
    func warmUpTextRecognition() {
        Task.detached(priority: .background) {
            var px = [UInt8](repeating: 255, count: 64 * 64 * 4)
            for i in stride(from: 0, to: px.count, by: 37) { px[i] = 0 }
            _ = BackReader.read(RGBImage(width: 64, height: 64, pixels: px), angleStep: 360)
        }
    }

    // MARK: Editing

    func remove(_ ids: Set<PhotoItem.ID>) {
        for item in items where ids.contains(item.id) && item.state != .adding {
            try? FileManager.default.removeItem(at: item.folder)
        }
        items.removeAll { ids.contains($0.id) && $0.state != .adding }
        selection.subtract(ids)
    }

    func clearAdded() {
        items.removeAll { $0.state == .added }
    }

    // MARK: Adding to Photos

    func metadata(for item: PhotoItem) -> PhotoMetadata {
        let date = item.dateOverride ?? batchDate ?? .unknown
        let when = item.dateOverride != nil ? item.timeOverride : batchTime
        let text = [item.captionOverride ?? caption, item.backText].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let batch = Self.keywordList(keywords).filter { !item.removedKeywords.contains($0) }
        return PhotoMetadata(date: date, time: when, location: item.ownLocation ? item.locationOverride : location,
                             caption: text.joined(separator: " — "),
                             keywords: batch + item.extraKeywords + [item.scanBatch])
    }

    /// Adds the ready photos to Photos: all of them, or only `ids`.
    func addToPhotos(_ ids: Set<PhotoItem.ID>? = nil) {
        let toAdd = readyItems.filter { ids?.contains($0.id) ?? true }
        guard !toAdd.isEmpty, !isAdding else { return }
        guard batchDate != nil else { error = "The batch date isn't valid. Use year, year + month, or a full date."; return }
        guard batchTimeValid else { error = "The batch time isn't valid. Use for example 14:30, or leave it empty."; return }
        isAdding = true
        error = nil
        Task {
            defer { isAdding = false }
            guard await PhotosImporter.requestAccess() else {
                error = "OpenFF680W may not add to Photos. Allow it in System Settings → Privacy & Security → Photos."
                return
            }
            var added = 0
            for item in toAdd {
                guard let prepared = item.prepared else { continue }
                item.state = .adding
                await item.dateTask?.value  // a printed date or caption still being read goes in too
                await item.backTask?.value
                let meta = metadata(for: item)
                let options = item.settings.pipelineOptions
                do {
                    let data = try await Task.detached { try Pipeline.encode(prepared, metadata: meta, options: options) }.value
                    let file = item.folder.appendingPathComponent("photo." + options.output.fileExtension)
                    try data.write(to: file)
                    try await PhotosImporter.add(file)
                    if item.importBack {
                        var backMeta = meta
                        backMeta.keywords.append("photo-back")
                        backMeta.title = "Back"
                        if let backData = try await Task.detached(operation: {
                            try Pipeline.encodeBack(prepared, metadata: backMeta, options: options)
                        }).value {
                            let backFile = item.folder.appendingPathComponent("back." + options.output.fileExtension)
                            try backData.write(to: backFile)
                            try await PhotosImporter.add(backFile)
                            added += 1
                        }
                    }
                    item.state = .added
                    try? FileManager.default.removeItem(at: item.folder)
                    added += 1
                } catch {
                    item.state = .ready
                    self.error = "Could not add a photo: \(error.localizedDescription)"
                    break
                }
            }
            message = added == 1 ? "Added 1 photo to Photos." : "Added \(added) photos to Photos."
        }
    }

    private static let batchStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return f
    }()
}

/// Add-only access: this app can add to the library but never see or delete anything in it.
enum PhotosImporter {
    static func requestAccess() async -> Bool {
        await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized
    }

    /// Adds a file. Its caption, keywords and date come from the file's own metadata.
    static func add(_ file: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            // Photos takes the file into its library; the app's scan folder is deleted right after.
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: options)
        }
    }
}

/// A photo dragged out of the grid: the same file, with the same date, caption and keywords, as Add to Photos makes.
/// It is only written when it is dropped somewhere.
struct DraggedPhoto: Transferable, Identifiable {
    let id: UUID
    let prepared: Pipeline.Prepared
    let metadata: PhotoMetadata
    let options: Pipeline.Options
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { photo in
            let data = try Pipeline.encode(photo.prepared, metadata: photo.metadata, options: photo.options)
            try data.write(to: photo.file)
            return SentTransferredFile(photo.file)
        }
    }
}

extension ScanSession {
    func dragged(_ id: PhotoItem.ID) -> DraggedPhoto? {
        guard let item = items.first(where: { $0.id == id }), let prepared = item.prepared else { return nil }
        let options = item.settings.pipelineOptions
        let name = "Scan \(item.scanBatch) \(items.firstIndex { $0.id == id }.map { $0 + 1 } ?? 0)"
        return DraggedPhoto(id: id, prepared: prepared, metadata: metadata(for: item), options: options,
                            file: item.folder.appendingPathComponent(name + "." + options.output.fileExtension))
    }
}
