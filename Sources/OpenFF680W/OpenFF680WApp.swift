import SwiftUI

@main
struct OpenFF680WApp: App {
    @State private var session = ScanSession()

    init() {
        SettingKey.registerDefaults()
    }

    var body: some Scene {
        Window("OpenFF680W", id: "main") {
            ContentView(session: session)
                .frame(minWidth: 1000, minHeight: 600)
                .task {
                    session.loadPending()
                    session.warmUpTextRecognition()
                }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { session.showSettings = true }
                    .keyboardShortcut(",")
            }
            // File: scanning, adding to Photos and the scans' files.
            CommandGroup(replacing: .newItem) {
                let ids = session.selection
                let ready = session.readyItems.filter { ids.contains($0.id) }
                Button("Scan") { session.scan() }
                    .keyboardShortcut("n")
                    .disabled(session.isScanning)
                Button("Stop Scanning") { session.cancelScan() }
                    .keyboardShortcut(".")
                    .disabled(!session.isScanning)
                Divider()
                Button(session.readyItems.isEmpty ? "Add to Photos" : "Add \(session.photosToAdd) to Photos") {
                    session.addToPhotos()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session.readyItems.isEmpty || session.isAdding || session.isScanning)
                Button(ready.count > 1 ? "Add \(ready.count) Selected to Photos" : "Add Selected to Photos") {
                    session.addToPhotos(ids)
                }
                .disabled(ready.isEmpty || session.isAdding || session.isScanning)
                Divider()
                Button("Show in Finder") { session.revealInFinder(ids) }
                    .disabled(session.items.filter { ids.contains($0.id) && $0.state != .added }.isEmpty)
                Divider()
                // No shortcut: ⌘⌫ deletes text in the fields. In the grid, Delete removes the selection.
                Button(ids.count > 1 ? "Remove \(ids.count) Photos" : "Remove") { session.remove(ids) }
                    .disabled(ids.isEmpty)
                Button("Clear Added Photos") { session.clearAdded() }
                    .disabled(!session.items.contains { $0.state == .added })
            }
            ImageMenu(session: session)
        }
    }
}

/// The Image menu: what changes the selected photos themselves.
struct ImageMenu: Commands {
    @Bindable var session: ScanSession

    var body: some Commands {
        CommandMenu("Image") {
            let ids = session.selection
            let ready = session.readyItems.filter { ids.contains($0.id) }
            let backs = ready.filter { $0.backThumbnail != nil }
            // As in Photos: ⌘R counterclockwise, ⌥⌘R clockwise.
            Button("Rotate Left") { session.rotate(ids, clockwiseQuarterTurns: 3) }
                .keyboardShortcut("r")
                .disabled(ready.isEmpty)
            Button("Rotate Right") { session.rotate(ids, clockwiseQuarterTurns: 1) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(ready.isEmpty)
            Button("Swap Front and Back") { session.swapSides(ids) }
                .disabled(backs.isEmpty)
        }
    }
}
