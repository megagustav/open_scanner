// ospipe: run the processing chain on saved scans (no scanner needed).
//   ospipe SIDE_A.jpg [SIDE_B.jpg] OUTDIR [--date 1998-07] [--caption TEXT] [--no-back] [--raw | --no-rotate --no-line-filter --quality 80|90|100]
import Foundation
import ImageIO
import Pipeline

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
@MainActor func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

// ospipe --streaks FILE...: list the thin lines the line filter finds (straight and slanted), and the time it takes.
if args.first == "--streaks" {
    for path in args.dropFirst() {
        guard let data = FileManager.default.contents(atPath: path), let img = try? RGBImage(data: data) else { continue }
        let t = Date()
        let (_, found) = StreakFilter.apply(img)
        print(String(format: "%@  %dx%d  %.2f s  ", path, img.width, img.height, Date().timeIntervalSince(t)) + found.map { "x\($0.x) w\($0.width) s\(String(format: "%.1f", $0.strength))" }.joined(separator: ", "))
    }
    exit(0)
}

// ospipe --backtext FILE: what the back reader makes of the writing on a back (BACKLINES=1: every line).
// ospipe --parse TEXT...: what the back's date reader makes of a line of text.
if args.first == "--parse" {
    let source: DateDetector.Source = ProcessInfo.processInfo.environment["FRONT"] != nil ? .front : .back
    for t in args.dropFirst() { print(t, "→", DateDetector.parse([t], source: source).map { "\($0.date) certain \($0.certain)" } ?? "nil") }
    exit(0)
}

if args.first == "--tan" {
    for f in args.dropFirst() {
        let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: f)))
        print(URL(fileURLWithPath: f).lastPathComponent, String(format: "%.4f", DateDetector.tanShare(img)))
    }
    exit(0)
}

// ospipe --backink FILE: writes FILE.ink.png, the back as the date reader sees it.
if args.first == "--backink", args.count == 2 {
    let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[1])))
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1] + ".ink.png") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, DateDetector.backInk(img).cgImage(), nil); CGImageDestinationFinalize(d)
    exit(0)
}

if args.first == "--stickers" {
    for f in args.dropFirst() {
        let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: f)))
        print("==", URL(fileURLWithPath: f).lastPathComponent)
        _ = BackReader.withoutStickers(img)
    }
    exit(0)
}

if args.first == "--backtext", args.count == 2 {
    let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[1])))
    let side = Int(ProcessInfo.processInfo.environment["BACKSIDE"] ?? "") ?? 1200
    let result = BackReader.read(img, maxSide: side)
    print(result)
    if ProcessInfo.processInfo.environment["PROOF"] != nil, case let .suggestion(text, alts, _) = result {
        let sem = DispatchSemaphore(value: 0)
        Task.detached { print("proof:", await Proofreader.proofread(text, readings: alts) ?? "—"); sem.signal() }
        while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date() + 0.05) }
    }
    exit(0)
}

// ospipe --batchtext FILE…: every back read, names fixed across the notes, then proofread (as the app does).
if args.first == "--batchtext" {
    var notes: [(String, String, [String])] = []
    for f in args.dropFirst() {
        let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: f)))
        if case let .suggestion(text, alts, sure) = BackReader.read(img) {
            notes.append(((f as NSString).lastPathComponent, text, [text] + alts))
        }
    }
    for (i, (name, text, readings)) in notes.enumerated() {
        let others = CaptionCleanup.names(in: notes.enumerated().filter { $0.offset != i }.map(\.element.1))
        var out = text
        if !readings.isEmpty {
            let named = CaptionCleanup.harmonised(text, names: others)
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var proof: String?
            Task.detached { proof = await Proofreader.proofread(named, readings: readings); sem.signal() }
            while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date() + 0.05) }
            out = CaptionCleanup.harmonised(proof ?? named, names: others)
        }
        print("\(name)\n  read: \(text)\n  now:  \(out)")
    }
    exit(0)
}

// ospipe --backlines FILE: every line read on a back, plain and with dot-matrix print closed (debugging).
if args.first == "--backlines", args.count == 2 {
    let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[1])))
    let ink = DateDetector.backInk(img)
    for turns in 0..<4 {
        let turned = ink.rotated(clockwiseQuarterTurns: turns)
        print(turns, "plain ", DateDetector.recogniseLines(turned, maxSide: 2400).map(\.0))
        let lengths = (ProcessInfo.processInfo.environment["CLOSE"] ?? "25").split(separator: ",").compactMap { Int($0) }
        for len in lengths {
            if let cg = DateDetector.closedVertically(turned, length: len) {
                print(turns, "closed", len, DateDetector.recogniseLines(try RGBImage(cgImage: cg), maxSide: 2400).map(\.0))
            }
        }
    }
    exit(0)
}

// ospipe --sides A B: picture scores of the two sides of a scan (debugging).
if args.first == "--sides", args.count == 3 {
    let a = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[1])))
    let b = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[2])))
    print(URL(fileURLWithPath: args[1]).lastPathComponent,
          String(format: "old %.3f / %.3f   detail %.3f / %.3f", SidePicker.pictureScore(a), SidePicker.pictureScore(b),
                 SidePicker.detailScore(a), SidePicker.detailScore(b)),
          String(format: "  off-paper %.3f / %.3f", SidePicker.offPaperScore(a), SidePicker.offPaperScore(b)))
    exit(0)
}

// ospipe --imprint FILE: the 7-segment rows read on a front, every way up (debugging).
if args.first == "--imprint", args.count == 2 {
    let img = try RGBImage(data: try Data(contentsOf: URL(fileURLWithPath: args[1])))
    let (hit, share) = DateDetector.imprintPixels(img)
    print("imprint-coloured share", share)
    for r in SevenSegment.read(mask: hit, width: img.width, height: img.height) { print(r.turns, r.text, r.upsideDownApostrophe ? "LOW MARK" : "", "exact", r.exact, "of", r.digits, "variants:", r.variants) }
    let contrastMask = DateDetector.imprintContrast(img)
    if ProcessInfo.processInfo.environment["MASK"] != nil {
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        for i in 0..<(img.width * img.height) { let v: UInt8 = contrastMask[i] ? 255 : (hit[i] ? 90 : 0); px[i*4] = v; px[i*4+1] = v; px[i*4+2] = v; px[i*4+3] = 255 }
        let m = RGBImage(width: img.width, height: img.height, pixels: px)
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1] + ".mask.png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, m.cgImage(), nil); CGImageDestinationFinalize(d)
    }
    for r in SevenSegment.read(mask: contrastMask, width: img.width, height: img.height) {
        print("contrast", r.turns, r.text, r.upsideDownApostrophe ? "LOW MARK" : "", "exact", r.exact, "of", r.digits)
    }
    let front = DateDetector.front(img), back = DateDetector.back(img)
    print("front:", front as Any)
    print("back:", back as Any)
    // Crops of what was found, next to the file.
    for (name, f) in [("front", front), ("back", back)] {
        guard let f, let crop = DateDetector.crop(of: f, in: img) else { continue }
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1] + ".\(name).png") as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, crop.cgImage(), nil); CGImageDestinationFinalize(d)
    }
    exit(0)
}

// ospipe --dates FILE...: dates found printed on each image (front imprint and back), and the time it takes.
// ospipe --appdates SIDE_A SIDE_B: the dates the app finds, from the prepared picture and back, in its order.
if args.first == "--appdates", args.count == 3 {
    let a = try Data(contentsOf: URL(fileURLWithPath: args[1])), b = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    var options = Pipeline.Options()
    options.readBack = false
    let prepared = try Pipeline.prepare(sideA: a, sideB: b, options: options)
    for f in Pipeline.detectDates(prepared, options: options) {
        print(f.source, f.date, f.time.map { $0.text } ?? "", f.dayOfMonth.map { "day \($0)" } ?? "", "from “\(f.text)”", f.certain ? "" : "(guess)")
    }
    exit(0)
}

if args.first == "--dates" {
    for path in args.dropFirst() {
        guard let data = FileManager.default.contents(atPath: path), let img = try? RGBImage(data: data) else { continue }
        let t = Date()
        let front = DateDetector.front(img), back = DateDetector.back(img)
        func show(_ f: DateDetector.Found?) -> String { f.map { "\($0.date)\($0.time.map { " " + $0.text } ?? "")\($0.dayOfMonth.map { " day \($0)" } ?? "") from “\($0.text)”\($0.certain ? "" : " (guess)")" } ?? "—" }
        print(String(format: "%@  %.2f s  front: %@  back: %@", path, Date().timeIntervalSince(t), show(front), show(back)))
        // The preview the app shows for the back's date.
        if let out = ProcessInfo.processInfo.environment["DATECROP"], let back, let crop = DateDetector.crop(of: back, in: img),
           let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, crop.cgImage(), nil)
            CGImageDestinationFinalize(dest)
        }
    }
    exit(0)
}

var options = Pipeline.Options()
let dateText = option("--date") ?? ""
let caption = option("--caption") ?? ""
options.readBack = !flag("--no-back")
options.autoRotate = !flag("--no-rotate")
options.removeLines = !flag("--no-line-filter")
if flag("--raw") { options.output = .raw }
if let q = option("--quality").flatMap(Int.init) { options.quality = q }
guard (2...3).contains(args.count), let date = PhotoDate(dateText) else {
    print("usage: ospipe SIDE_A.jpg [SIDE_B.jpg] OUTDIR [--date YYYY[-MM[-DD]]] [--caption TEXT] [--no-back] [--raw | --no-rotate --no-line-filter --quality N]")
    exit(2)
}
let outDir = URL(fileURLWithPath: args.last!, isDirectory: true)

do {
    let a = try Data(contentsOf: URL(fileURLWithPath: args[0]))
    let b = args.count == 3 ? try Data(contentsOf: URL(fileURLWithPath: args[1])) : nil
    let prepared = try Pipeline.prepare(sideA: a, sideB: b, options: options)

    print(String(format: "processed in %.2f s", prepared.seconds))
    print("lines:    " + (prepared.lineSpacing.map { String(format: "removed, spacing %.3f px", $0) } ?? "none found / skipped"))
    print("rotation: \(prepared.quarterTurns * 90)° clockwise")
    switch prepared.backResult {
    case .blank?: print("back:     blank")
    case .unreadable?: print("back:     ink, but unreadable")
    case let .suggestion(text, alts, _)?: print("back:     \"\(text)\"" + (alts.isEmpty ? "" : "  (also: \(alts.joined(separator: ", ")))"))
    case nil: print("back:     not read")
    }
    let flags = prepared.flags.map(\.rawValue) + (date == .unknown ? ["no date"] : [])
    print("flags:    " + (flags.isEmpty ? "none" : flags.joined(separator: ", ")))

    // Use the suggestion as-is here; the app lets you review it first.
    var fullCaption = caption
    if case let .suggestion(text, _, _)? = prepared.backResult {
        fullCaption = [caption, text].filter { !$0.isEmpty }.joined(separator: " — ")
    }
    let metadata = PhotoMetadata(date: date, caption: fullCaption, keywords: ["scanned"])
    let data = try Pipeline.encode(prepared, metadata: metadata, options: options)
    let ext = options.output.fileExtension
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let name = URL(fileURLWithPath: args[0]).deletingPathExtension().lastPathComponent + "." + ext
    try data.write(to: outDir.appendingPathComponent(name))
    print("wrote:    \(name), \(data.count / 1024) KB, keywords: \(metadata.allKeywords.joined(separator: ", "))")
} catch {
    print("error: \(error)")
    exit(1)
}
