import QuickLook
import Pipeline
import SwiftUI

struct ContentView: View {
    @Bindable var session: ScanSession
    @AppStorage(SettingKey.readBacks) private var readBacks = true
    @AppStorage(SettingKey.output) private var output = Pipeline.Output.optimised.rawValue

    var body: some View {
        HSplitView {
            BatchPanel(session: session, readBacks: $readBacks)
                .frame(minWidth: 240, idealWidth: 260, maxWidth: 320, maxHeight: .infinity)
            PhotoGrid(session: session)
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            Inspector(session: session)
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 480, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if session.isScanning {
                    Button { session.cancelScan() } label: {
                        Label("Cancel", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                } else {
                    Button { session.scan() } label: {
                        Label("Scan", systemImage: "scanner").labelStyle(.titleAndIcon)
                    }
                        .prominentToolbarButton()
                        .keyboardShortcut("r")
                        .help("Scan everything in the feeder (⌘R)")
                }
            }
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.addToPhotos()
                } label: {
                    Label(session.readyItems.isEmpty ? "Add to Photos" : "Add \(session.readyItems.count) to Photos",
                          systemImage: "photo.badge.plus")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(session.readyItems.isEmpty || session.isAdding || session.isScanning)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .safeAreaInset(edge: .bottom) { StatusBar(session: session) }
        .navigationTitle("OpenFF680W")
        .sheet(isPresented: $session.showSettings) {
            SettingsView { session.showSettings = false }
        }
    }
}

struct StatusBar: View {
    @Bindable var session: ScanSession
    @AppStorage("thumbnailSize") private var size = ThumbnailSizeSlider.standard

    var body: some View {
        VStack(spacing: 0) {
        Divider()
        HStack(spacing: 10) {
            if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Button("Dismiss") { session.error = nil }.buttonStyle(.borderless)
            } else if session.isScanning || session.isAdding {
                ProgressView().controlSize(.small)
                Text(session.isAdding ? "Adding to Photos…" : (session.message ?? "Scanning…")).foregroundStyle(.secondary)
            } else if let message = session.message {
                Text(message).foregroundStyle(.secondary)
            }
            Spacer()
            if !session.items.isEmpty {
                ThumbnailSizeSlider(size: $size)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 40)
        }
        .background(.bar)
    }
}

// MARK: Batch details

struct BatchPanel: View {
    @Bindable var session: ScanSession
    @Binding var readBacks: Bool

    var body: some View {
        Form {
            Section("Date") {
                HStack {
                    TextField("Year", text: $session.year, prompt: Text("Year")).frame(width: 64)
                    TextField("Month", text: $session.month, prompt: Text("Month")).frame(width: 52)
                    TextField("Day", text: $session.day, prompt: Text("Day")).frame(width: 44)
                }
                .labelsHidden()
                Text(dateNote).font(.caption).foregroundStyle(session.batchDate == nil ? .red : .secondary)
            }
            Section("Description") {
                TextField("Caption for every photo", text: $session.caption, prompt: Text("Caption for every photo"), axis: .vertical)
                    .lineLimit(2...4).labelsHidden()
                TextField("Keywords, separated by commas", text: $session.keywords, prompt: Text("Keywords, separated by commas")).labelsHidden()
            }
            Section {
                Toggle("Read backs", isOn: $readBacks)
                Text("Reads handwriting on the back into the caption. Off is a little faster.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            // macOS puts the cursor in the first field (Year) when the window opens, which hides its hint.
            // Start with nothing selected; a click into a field works as usual.
            try? await Task.sleep(for: .milliseconds(150))
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    private var dateNote: String {
        switch session.batchDate {
        case nil: "Enter a year; a month or season (\"7\", \"Dec\", \"Sommer\"); and a day if you know it."
        case .unknown?: "No date: photos are flagged for review."
        case .year(let y)?: "Saved as 1 July \(y), marked approximate."
        case let .month(y, m)?: "Saved as 15 \(monthName(m)) \(y), marked approximate."
        case let .season(y, season)?: "\(season.rawValue.capitalized) \(y): saved as 15 \(monthName(season.middleMonth)) \(y), marked approximate."
        case let .day(y, m, d)?: "\(d) \(monthName(m)) \(y)"
        }
    }
}

func monthName(_ m: Int) -> String { DateFormatter().monthSymbols[max(0, min(11, m - 1))] }

// MARK: Grid

struct PhotoGrid: View {
    @Bindable var session: ScanSession
    @AppStorage("thumbnailSize") private var size = ThumbnailSizeSlider.standard
    @State private var pinchStart: Double?

    var body: some View {
        if session.items.isEmpty {
            ContentUnavailableView("No scans yet", systemImage: "photo.stack",
                                   description: Text("Put photos in the feeder, face down, and press Scan."))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 14)], spacing: 14) {
                    ForEach(session.items) { item in
                        PhotoCell(item: item, flags: item.flags(batchDate: session.batchDate ?? .unknown),
                                  selected: session.selection.contains(item.id), size: size)
                            .onTapGesture { select(item) }
                    }
                }
                .padding(14)
            }
            .gesture(MagnifyGesture()
                .onChanged { g in
                    let start = pinchStart ?? size
                    pinchStart = start
                    size = min(ThumbnailSizeSlider.range.upperBound, max(ThumbnailSizeSlider.range.lowerBound, start * g.magnification))
                }
                .onEnded { _ in pinchStart = nil })
            .onDeleteCommand { session.remove(session.selection) }
            .contextMenu {
                if session.items.contains(where: { $0.state == .added }) {
                    Button("Clear Added Photos") { session.clearAdded() }
                }
            }
        }
    }

    private func select(_ item: PhotoItem) {
        if NSEvent.modifierFlags.contains(.command) {
            if session.selection.contains(item.id) { session.selection.remove(item.id) } else { session.selection.insert(item.id) }
        } else {
            session.selection = [item.id]
        }
    }
}

struct PhotoCell: View {
    let item: PhotoItem
    let flags: [String]
    let selected: Bool
    var size: Double = 170

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let thumb = item.thumbnail {
                    Image(nsImage: thumb).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.accentColor : .clear, lineWidth: 3))
                } else if case .failed(let why) = item.state {
                    Label(why, systemImage: "xmark.octagon").font(.caption).padding()
                } else {
                    ProgressView()
                }
                if item.state == .added {
                    Image(systemName: "checkmark.circle.fill").font(.largeTitle)
                        .foregroundStyle(.white, .green).shadow(radius: 3)
                } else if item.state == .adding {
                    ProgressView()
                }
            }
            .frame(height: size * 0.85)
            .contentShape(Rectangle())
            .opacity(item.state == .added ? 0.6 : 1)

            if item.state == .ready && !flags.isEmpty {
                Text(flags.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.center)
            } else if item.state == .ready {
                Text(item.backText.isEmpty ? "Ready" : item.backText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: Review

struct Inspector: View {
    @Bindable var session: ScanSession

    var body: some View {
        if let item = session.selectedItems.first, session.selectedItems.count == 1, item.state == .processing {
            VStack(spacing: 8) {
                ProgressView()
                Text("Processing…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let item = session.selectedItems.first, session.selectedItems.count == 1 {
            ItemInspector(session: session, item: item)
        } else if session.selectedItems.count > 1 {
            VStack(spacing: 12) {
                Text("\(session.selectedItems.count) photos selected").foregroundStyle(.secondary)
                Button("Remove", role: .destructive) { session.remove(session.selection) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("Select a photo to review it.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ItemInspector: View {
    @Bindable var session: ScanSession
    @Bindable var item: PhotoItem
    @State private var year = ""
    @State private var month = ""
    @State private var day = ""
    @State private var quickLookURL: URL?

    private func quickLook(back: Bool) {
        Task { quickLookURL = await item.previewFile(back: back) }
    }

    var body: some View {
        Form {
            Section {
                if let thumb = item.thumbnail {
                    Image(nsImage: thumb).resizable().scaledToFit().frame(maxHeight: 260)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { quickLook(back: false) }
                        .help("Click to view full size")
                }
                HStack {
                    Button("Rotate Left", systemImage: "rotate.left") { item.rotate(clockwiseQuarterTurns: 3) }
                    Button("Rotate Right", systemImage: "rotate.right") { item.rotate(clockwiseQuarterTurns: 1) }
                    Spacer()
                    Button("Remove", systemImage: "trash", role: .destructive) { session.remove([item.id]) }
                }
                .labelStyle(.iconOnly)
                .disabled(item.state != .ready)
                let flags = item.flags(batchDate: session.batchDate ?? .unknown)
                if !flags.isEmpty {
                    Label(flags.joined(separator: " · "), systemImage: "flag.fill").foregroundStyle(.orange).font(.caption)
                }
            }

            if item.backThumbnail != nil || item.settings.readBacks {
                Section {
                    if let back = item.backThumbnail {
                        Image(nsImage: back).resizable().scaledToFit().frame(maxHeight: 200)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture { quickLook(back: true) }
                            .help("Click to view full size")
                    }
                } header: {
                    HStack {
                        Text("Back")
                        Spacer()
                        Toggle("Import back", isOn: $item.importBack)
                            .toggleStyle(.switch).controlSize(.mini).font(.caption)
                            .disabled(item.backThumbnail == nil)
                            .help("Also add the back to Photos, as its own photo")
                    }
                }
                if item.settings.readBacks {
                Section {
                    // Only the user's own edits count as checked (not the suggestion being filled in).
                    TextField("Text from the back", text: Binding(
                        get: { item.backText },
                        set: { item.backText = $0; item.backChecked = true }),
                              prompt: Text("Text from the back"), axis: .vertical)
                        .lineLimit(1...4)
                    if !item.backAlternatives.isEmpty {
                        HStack {
                            Text("Also read:").font(.caption).foregroundStyle(.secondary)
                            ForEach(item.backAlternatives, id: \.self) { alt in
                                Button(alt) { item.backText = alt; item.backChecked = true }.buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                    switch item.backResult {
                    case .blank?: Text("Nothing written on the back.").font(.caption).foregroundStyle(.secondary)
                    case .unreadable?: Text("Writing found, but it couldn't be read. Type it in, or leave it empty.")
                        .font(.caption).foregroundStyle(.secondary)
                    case .suggestion?:
                        if !item.backChecked {
                            Button("Text is correct") { item.backChecked = true }
                        }
                    case nil: EmptyView()
                    }
                }
                }
            }

            Section("Date for this photo") {
                Toggle("Use batch date", isOn: Binding(
                    get: { item.dateOverride == nil },
                    set: { useBatch in
                        item.dateOverride = useBatch ? nil : (session.batchDate ?? .unknown)
                        loadDateFields()
                    }))
                if item.dateOverride != nil {
                    HStack {
                        TextField("Year", text: $year, prompt: Text("Year")).frame(width: 64)
                        TextField("Month", text: $month, prompt: Text("Month")).frame(width: 52)
                        TextField("Day", text: $day, prompt: Text("Day")).frame(width: 44)
                    }
                    .labelsHidden()
                    .onChange(of: [year, month, day]) { saveDateFields() }
                }
            }

            Section("Will be saved with") {
                let meta = session.metadata(for: item)
                LabeledContent("Caption", value: meta.caption.isEmpty ? "—" : meta.caption)
                LabeledContent("Keywords", value: meta.allKeywords.joined(separator: ", "))
                if item.importBack {
                    LabeledContent("Back", value: "Added as a second photo (keyword photo-back)")
                }
            }
        }
        .formStyle(.grouped)
        .quickLookPreview($quickLookURL)
        .onAppear(perform: loadDateFields)
        .onChange(of: item.id) { loadDateFields() }
    }

    private func loadDateFields() {
        switch item.dateOverride {
        case let .day(y, m, d)?: (year, month, day) = (String(y), String(m), String(d))
        case let .month(y, m)?: (year, month, day) = (String(y), String(m), "")
        case let .season(y, s)?: (year, month, day) = (String(y), s.rawValue.capitalized, "")
        case let .year(y)?: (year, month, day) = (String(y), "", "")
        default: (year, month, day) = ("", "", "")
        }
    }

    private func saveDateFields() {
        if let d = PhotoDate(year: year, month: month, day: day) { item.dateOverride = d }
    }
}

extension View {
    /// A filled button in the system accent colour, also inside the toolbar.
    @ViewBuilder func prominentToolbarButton() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent).tint(.accentColor)
        } else {
            self.buttonStyle(.borderedProminent).tint(.accentColor)
        }
    }
}

/// Photos-style thumbnail size control.
struct ThumbnailSizeSlider: View {
    static let range = 100.0...420.0
    static let standard = 170.0
    @Binding var size: Double

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo").font(.caption2).foregroundStyle(.secondary)
            Slider(value: $size, in: Self.range).frame(width: 120).controlSize(.small)
            Image(systemName: "photo").font(.body).foregroundStyle(.secondary)
        }
        .help("Thumbnail size (or pinch)")
    }
}
