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
        }
    }
}
