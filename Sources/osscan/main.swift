// osscan: command-line test tool for the FF-680W.
//   osscan status               is the scanner there, is a photo loaded?
//   osscan scan FOLDER [--simplex] [--no-skew] [--fast] [--quality N]
import Foundation
import Scanner

let start = Date()
func say(_ s: String) {
    print(String(format: "[%6.2fs] ", Date().timeIntervalSince(start)) + s)
    fflush(stdout)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, ["status", "scan"].contains(command), command == "status" || args.count >= 2 else {
    print("usage: osscan status | osscan scan FOLDER [--simplex] [--no-skew] [--fast] [--quality N]")
    exit(2)
}

do {
    let scanner = try FastFotoScanner()
    let paper = scanner.paperLoaded
    say("scanner open, photo in feeder: " + (paper.map { $0 ? "yes" : "no" } ?? "unknown"))
    if command == "status" { exit(0) }

    let folder = URL(fileURLWithPath: args[1], isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let duplex = !args.contains("--simplex")
    let quality = args.firstIndex(of: "--quality").flatMap { Int(args[$0 + 1]) } ?? 100

    // Ctrl-C cancels the scan cleanly instead of leaving the scanner mid-session.
    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    // @Sendable: runs on a background queue, so it must not inherit the main actor.
    sigint.setEventHandler { @Sendable [scanner] in
        fputs("cancelling…\n", stderr)
        scanner.cancel()
    }
    sigint.resume()

    var count = 0
    try scanner.scan(jpegQuality: quality, duplex: duplex, skewCorrection: !args.contains("--no-skew"), highSpeed: args.contains("--fast")) { side in
        let name = String(format: "photo%02d_%@_%dx%d.jpg", side.sheet + 1, side.isBack ? "b" : "a", side.width, side.height)
        do {
            try side.jpeg.write(to: folder.appendingPathComponent(name))
            say("wrote \(name) (\(side.jpeg.count / 1024) KB)")
        } catch {
            say("could not write \(name): \(error)")
        }
        count += 1
    }
    say("done: \(count) sides")
    say("glass: " + (scanner.glassIsDirty.map { $0 ? "dirty" : "clean" } ?? "unknown")
        + ", dirt check sensitivity: " + (scanner.glassDirtSensitivity.map { ["off", "low", "normal"][min(2, $0)] } ?? "unknown"))
} catch let err as ScannerError {
    say("error: \(err)")
    exit(1)
} catch {
    say("error: \(error)")
    exit(1)
}
