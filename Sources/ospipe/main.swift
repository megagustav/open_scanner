// ospipe: run the processing chain on saved scans (no scanner needed).
//   ospipe SIDE_A.jpg [SIDE_B.jpg] OUTDIR [--date 1998-07] [--caption TEXT] [--no-back] [--raw | --no-rotate --no-line-filter --quality 80|90|100]
import Foundation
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
    case let .suggestion(text, alts)?: print("back:     \"\(text)\"" + (alts.isEmpty ? "" : "  (also: \(alts.joined(separator: ", ")))"))
    case nil: print("back:     not read")
    }
    let flags = prepared.flags.map(\.rawValue) + (date == .unknown ? ["no date"] : [])
    print("flags:    " + (flags.isEmpty ? "none" : flags.joined(separator: ", ")))

    // Use the suggestion as-is here; the app lets you review it first.
    var fullCaption = caption
    if case let .suggestion(text, _)? = prepared.backResult {
        fullCaption = [caption, text].filter { !$0.isEmpty }.joined(separator: " — ")
    }
    let metadata = PhotoMetadata(date: date, caption: fullCaption)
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
