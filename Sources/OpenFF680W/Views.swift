import QuickLook
import Pipeline
import SwiftUI

struct ContentView: View {
    @Bindable var session: ScanSession
    @AppStorage(SettingKey.readBacks) private var readBacks = true
    @AppStorage(SettingKey.output) private var output = Pipeline.Output.optimised.rawValue

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                BatchPanel(session: session, readBacks: $readBacks)
                    .frame(minWidth: sideWidth, maxWidth: sideWidth, maxHeight: .infinity)
                PhotoGrid(session: session)
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                // Nothing to show details of until the first photo comes in.
                if !session.items.isEmpty {
                    Inspector(session: session)
                        .frame(minWidth: sideWidth, maxWidth: sideWidth, maxHeight: .infinity)
                }
            }
            StatusBar(session: session)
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
                        .help("Scan everything in the feeder (⌘N)")
                }
            }
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.addToPhotos()
                } label: {
                    Label(session.readyItems.isEmpty ? "Add to Photos" : "Add \(session.photosToAdd) to Photos",
                          systemImage: "photo.badge.plus")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(session.readyItems.isEmpty || session.isAdding || session.isScanning)
                .help("Add the reviewed photos to Photos (⌘↩)")
            }
        }
        .navigationTitle("OpenFF680W")
        .sheet(isPresented: $session.showSettings) {
            SettingsView { session.showSettings = false }
        }
    }
}

/// Both side columns have this width; only the photos in the middle resize with the window.
let sideWidth: CGFloat = 280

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
            } else if session.glassDirty && !session.isScanning {
                Label("The scanner reports dirt on its glass. That causes thin lines in scans.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("How to Clean") { session.showCleaningHelp = true }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $session.showCleaningHelp, arrowEdge: .top) { CleaningHelp() }
                Button("Dismiss") { session.glassDirty = false }.buttonStyle(.borderless)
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

/// Epson's usual steps for cleaning inside the scanner.
struct CleaningHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cleaning the scanner glass").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Turn the scanner off and unplug it.")
                Text("2. Open the cover with the release lever on the front.")
                Text("3. Wipe both glass strips (above and below the paper path) with a soft, lint-free cloth. "
                     + "If needed, put a little glass cleaner on the cloth, never on the glass.")
                Text("4. Wipe the rubber rollers too: dust on them ends up on the glass.")
                Text("5. Let everything dry, then close the cover.")
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("Until then, “Remove scan lines” in Settings takes most lines out.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 340)
    }
}

// MARK: Batch details

struct BatchPanel: View {
    @Bindable var session: ScanSession
    @State private var editingDate = false
    @Binding var readBacks: Bool
    @AppStorage(SettingKey.detectDates) private var detectDates = false

    var body: some View {
        Form {
            Section {
                DateFields(year: $session.year, month: $session.month, day: $session.day, time: $session.time,
                           editing: $editingDate)
                let note = dateNote(date: session.batchDate, timeText: session.time)
                if note.isError && !editingDate { NoteText(note.text, isError: true) }
            } header: {
                AutoHeader(title: "Date and Time", auto: detectDates && !session.hasTypedDate,
                           help: "Dates printed on a photo (front or back) are read and used instead")
            }
            Section("Location") {
                LocationField(location: $session.location)
            }
            Section {
                CaptionField(caption: $session.caption, prompt: "Caption for every photo")
            } header: {
                AutoHeader(title: "Caption", auto: readBacks,
                           help: "What's written on the back is added to each photo's caption")
            }
            Section("Keywords") {
                KeywordsField(keywords: $session.keywords, prompt: "Keywords, separated by commas")
                NoteText("Photos without a full date are also tagged "
                         + "date-unknown or date-approx, to find them in Photos later.")
            }
        }
        .formStyle(.grouped)
        .panel("Next Scan")
        .task {
            // macOS puts the cursor in the first field (Year) when the window opens, which hides its hint.
            // Start with nothing selected; a click into a field works as usual.
            try? await Task.sleep(for: .milliseconds(150))
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
}

// MARK: Grid

struct PhotoGrid: View {
    @Bindable var session: ScanSession
    @AppStorage("thumbnailSize") private var size = ThumbnailSizeSlider.standard
    @State private var pinchStart: Double?
    /// Cell frames in the grid, for drag selection.
    @State private var frames: [PhotoItem.ID: CGRect] = [:]
    @State private var dragRect: CGRect?
    @State private var selectionBeforeDrag: Set<PhotoItem.ID> = []
    @FocusState private var gridFocused: Bool
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    /// The photo the arrow keys move from (the anchor stays put while ⇧ extends the selection).
    @State private var cursor: PhotoItem.ID?
    @State private var scrollTarget: PhotoItem.ID?
    @State private var gridWidth: Double = 0
    /// The part of the grid on screen, so the arrow keys only scroll when the next photo is out of view.
    @State private var visible: CGRect = .zero

    var body: some View {
        if session.items.isEmpty {
            ContentUnavailableView("No scans yet", systemImage: "photo.stack",
                                   description: Text("Put photos in the feeder and press Scan."))
        } else {
            ScrollViewReader { scroller in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 14)], spacing: 14) {
                    ForEach(session.items) { item in
                        PhotoCell(item: item, flags: item.flags(),
                                  selected: session.selection.contains(item.id), active: gridFocused, size: size)
                            .onTapGesture { select(item) }
                            .contextMenu { menu(for: item) }
                            .photoDrag(item.id, session: session)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("grid")) } action: { frames[item.id] = $0 }
                            .id(item.id)
                    }
                    // Being pulled in by the scanner: a placeholder until both sides arrive.
                    ForEach(0..<session.incoming, id: \.self) { _ in IncomingCell(size: size) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture { session.selection = []; session.selectionAnchor = nil; gridFocused = true }
                .simultaneousGesture(dragSelection)
                .overlay(alignment: .topLeading) {
                    if let r = dragRect {
                        Rectangle().fill(Color.accentColor.opacity(0.15))
                            .overlay(Rectangle().stroke(Color.accentColor.opacity(0.8), lineWidth: 1))
                            .frame(width: r.width, height: r.height)
                            .offset(x: r.minX, y: r.minY)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(.named("grid"))
            }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { gridWidth = $0 }
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { visible = $1 }
            // Only the arrow keys scroll (a click is on a photo already on screen), and only as far as needed.
            .onChange(of: scrollTarget) {
                guard let id = scrollTarget else { return }
                scrollTarget = nil
                guard let frame = frames[id], !visible.contains(frame) else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    scroller.scrollTo(id, anchor: frame.midY < visible.midY ? .top : .bottom)
                }
            }
            .photoDragContainer(session: session)
            .gesture(MagnifyGesture()
                .onChanged { g in
                    let start = pinchStart ?? size
                    pinchStart = start
                    size = min(ThumbnailSizeSlider.range.upperBound, max(ThumbnailSizeSlider.range.lowerBound, start * g.magnification))
                }
                .onEnded { _ in pinchStart = nil })
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(.space) {
                quickLook()
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                move(press.key, extend: press.modifiers.contains(.shift), toEnd: press.modifiers.contains(.option))
                return .handled
            }
            .quickLookPreview($quickLookURL, in: quickLookURLs)
            // Stepping through Quick Look with the arrow keys moves the selection along, so closing it leaves the
            // last photo shown selected (within a selection of several, the selection stays and the anchor moves).
            .onChange(of: quickLookURL) { _, url in
                guard let folder = url?.deletingLastPathComponent().standardizedFileURL.path,
                      let shown = session.items.first(where: { $0.folder.standardizedFileURL.path == folder }) else { return }
                if session.selection.count <= 1 { session.selection = [shown.id] }
                session.selectionAnchor = shown.id
            }
            .onDeleteCommand { session.remove(session.selection) }
            .contextMenu {
                if session.items.contains(where: { $0.state == .added }) {
                    Button("Clear Added Photos") { session.clearAdded() }
                }
            }
            }
        }
    }

    /// Photos per row, as the adaptive grid lays them out.
    private var columns: Int {
        max(1, Int((gridWidth - 28 + 14) / (size + 14)))
    }

    /// Arrow keys: move to the next photo (up and down: a row). ⌥: to the start or end of the row
    /// (up and down: the first or last photo). ⇧: extend the selection from where it started.
    private func move(_ key: KeyEquivalent, extend: Bool, toEnd: Bool) {
        let items = session.items
        guard !items.isEmpty else { return }
        let from = [cursor, session.selectionAnchor].compactMap { $0 }.first { session.selection.contains($0) }
            ?? session.selectedItems.last?.id
        guard let from, let i = items.firstIndex(where: { $0.id == from }) else {
            // Nothing selected yet: start at the first photo.
            session.selection = [items[0].id]; session.selectionAnchor = items[0].id; cursor = items[0].id
            scrollTarget = items[0].id
            return
        }
        let n = columns, rowStart = i - i % n
        let target: Int
        switch (key, toEnd) {
        case (.leftArrow, false): target = i - 1
        case (.rightArrow, false): target = i + 1
        case (.upArrow, false): target = i - n
        // Down into a shorter last row: its last photo.
        case (.downArrow, false): target = rowStart + n < items.count ? min(i + n, items.count - 1) : i + n
        case (.leftArrow, true): target = rowStart
        case (.rightArrow, true): target = min(items.count - 1, rowStart + n - 1)
        case (.upArrow, true): target = 0
        default: target = items.count - 1
        }
        // Past the first or last row: stay put (left and right stop at the ends too).
        guard target >= 0, target < items.count else { return }
        let to = items[target].id
        cursor = to
        scrollTarget = to
        if extend, let anchor = session.selectionAnchor, let a = items.firstIndex(where: { $0.id == anchor }) {
            session.selection = Set(items[min(a, target)...max(a, target)].map(\.id))
        } else {
            session.selection = [to]
            session.selectionAnchor = to
        }
    }

    /// Click: select one. ⌘-click: add or remove one. ⇧-click: select everything from the last click to here.
    /// Space: Quick Look of the selected photos (arrow keys step through them).
    private func quickLook(_ start: PhotoItem? = nil) {
        let anchor = session.items.first { $0.id == session.selectionAnchor && session.selection.contains($0.id) }
        guard let item = start ?? anchor ?? session.selectedItems.first else { return }
        Task {
            guard let (first, all) = await session.quickLookFiles(startingAt: item) else { return }
            quickLookURLs = all
            quickLookURL = first
        }
    }

    /// Right-click acts on the selection if the photo is part of it, otherwise on that photo alone.
    @ViewBuilder private func menu(for item: PhotoItem) -> some View {
        let ids = session.selection.contains(item.id) ? session.selection : [item.id]
        let ready = session.readyItems.filter { ids.contains($0.id) }
        let onDisk = session.items.filter { ids.contains($0.id) && $0.state != .added }
        Button("Quick Look") { quickLook(item) }
            .disabled(item.prepared == nil)
        Divider()
        Button(ready.count == 1 ? "Add to Photos" : "Add \(ready.count) to Photos") { session.addToPhotos(ids) }
            .disabled(ready.isEmpty || session.isAdding || session.isScanning)
        Button("Show in Finder") { session.revealInFinder(ids) }
            .disabled(onDisk.isEmpty)
        Button(ready.count == 1 ? "Swap Front and Back" : "Swap Front and Back of \(ready.count) Photos") {
            session.swapSides(ids)
        }
        .disabled(ready.filter { $0.backThumbnail != nil }.isEmpty)
        Divider()
        Button("Rotate Left") { session.rotate(ids, clockwiseQuarterTurns: 3) }.disabled(ready.isEmpty)
        Button("Rotate Right") { session.rotate(ids, clockwiseQuarterTurns: 1) }.disabled(ready.isEmpty)
        Divider()
        Button(ids.count == 1 ? "Remove" : "Remove \(ids.count) Photos", role: .destructive) { session.remove(ids) }
    }

    private func select(_ item: PhotoItem) {
        gridFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = session.selectionAnchor,
           let a = session.items.firstIndex(where: { $0.id == anchor }),
           let b = session.items.firstIndex(where: { $0.id == item.id }) {
            let range = Set(session.items[min(a, b)...max(a, b)].map(\.id))
            session.selection = flags.contains(.command) ? session.selection.union(range) : range
            cursor = item.id
            return
        }
        if flags.contains(.command) {
            if session.selection.contains(item.id) { session.selection.remove(item.id) } else { session.selection.insert(item.id) }
        } else {
            session.selection = [item.id]
        }
        session.selectionAnchor = item.id
        cursor = item.id
    }

    /// Drag a rectangle to select the photos it touches (with ⌘ or ⇧: add to the selection).
    private var dragSelection: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("grid"))
            .onChanged { g in
                // A drag that starts on a photo moves the photo(s) out; only empty space draws a rectangle.
                if dragRect == nil, frames.values.contains(where: { $0.contains(g.startLocation) }) { return }
                if dragRect == nil {
                    let flags = NSEvent.modifierFlags
                    selectionBeforeDrag = flags.contains(.command) || flags.contains(.shift) ? session.selection : []
                }
                let r = CGRect(x: min(g.startLocation.x, g.location.x), y: min(g.startLocation.y, g.location.y),
                               width: abs(g.location.x - g.startLocation.x), height: abs(g.location.y - g.startLocation.y))
                dragRect = r
                let hit = Set(frames.filter { $0.value.intersects(r) }.map(\.key))
                session.selection = selectionBeforeDrag.union(hit)
            }
            .onEnded { _ in dragRect = nil }
    }
}

struct PhotoCell: View {
    let item: PhotoItem
    let flags: [String]
    let selected: Bool
    /// Whether the grid has focus: when another part of the window does, the selection shows in grey (as in Finder).
    var active = true
    var size: Double = 170
    /// The thumbnail fades in the first time it's shown (not again when scrolled back into view).
    @State private var revealed = false
    private var isFailed: Bool { if case .failed = item.state { true } else { false } }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                // Until the picture is ready: a grey square the size of a print's short side, so the grid doesn't
                // jump. Gone the moment the picture comes (it then fades in on its own): fading both at once let
                // the square show through the half-faded picture.
                if !isFailed && item.thumbnail == nil {
                    RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                        .frame(width: size * 0.85 * 2 / 3, height: size * 0.85 * 2 / 3)
                        .overlay { ProgressView().controlSize(.small) }
                        .transition(.identity)
                }
                if let thumb = item.thumbnail {
                    Image(nsImage: thumb).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .saturation(item.state == .added ? 0.25 : 1)
                        .opacity((item.state == .added ? 0.45 : 1) * (revealed || item.thumbnailShown ? 1 : 0))
                        .animation(.easeIn(duration: 0.6), value: item.state == .added)
                        .padding(3)
                        .onAppear {
                            guard !item.thumbnailShown else { return }
                            item.thumbnailShown = true
                            withAnimation(.easeInOut(duration: 0.45)) { revealed = true }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? (active ? Color.accentColor : Color.secondary.opacity(0.6)) : .clear, lineWidth: 3))
                } else if case .failed(let why) = item.state {
                    Label(why, systemImage: "xmark.octagon").font(.caption).padding()
                }
                // The back goes to Photos too (a drawing, say): a second card peeking out.
                if item.importBack && item.state != .added {
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .font(.caption).padding(4)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                        .help("The back is added to Photos too")
                }
                if item.state == .added {
                    Image(systemName: "checkmark.circle.fill").font(.largeTitle)
                        .foregroundStyle(.white, .green).shadow(radius: 3)
                        .transition(.opacity.animation(.easeIn(duration: 0.4)))
                } else if item.state == .adding {
                    ProgressView()
                }
            }
            .frame(height: size * 0.85)
            .contentShape(Rectangle())
            // Processed again (front and back swapped): fade in again from the placeholder.
            .onChange(of: item.thumbnail == nil) { _, cleared in if cleared { revealed = false } }

            // Always two lines tall, so the grid doesn't jump as captions change (while adding to Photos, say).
            // A ZStack with something always in it: an empty Group would drop its frame, and the cell, shorter
            // while it's processed, would sit lower in its row until the caption came.
            ZStack(alignment: .top) {
            Color.clear
            if item.state == .added {
                // the check mark says it
            } else if (item.state == .ready || item.state == .adding) && !flags.isEmpty {
                Text(flags.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.center)
            } else if item.state == .ready || item.state == .adding {
                Text(item.backText.isEmpty ? "Ready" : item.backText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 26, alignment: .top)
        }
    }
}

/// A photo the scanner is pulling in: the same grey square a photo shows while it's processed.
struct IncomingCell: View {
    var size: Double

    var body: some View {
        // Laid out like a photo's cell (picture area, then the caption line), so the square sits where the
        // pictures sit, centred in the picture area, not lower down in the row.
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                .frame(width: size * 0.85 * 2 / 3, height: size * 0.85 * 2 / 3)
                .overlay { ProgressView().controlSize(.small) }
                .frame(maxWidth: .infinity)
                .frame(height: size * 0.85)
            Color.clear.frame(height: 26)
        }
        .transition(.opacity)
    }
}

extension View {
    /// A filled button in the system accent colour, also inside the toolbar.
    @ViewBuilder func prominentToolbarButton() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent).tint(.accentColor)
        } else {
            self.buttonStyle(.borderedProminent).tint(.accentColor)
        }
        #else
        self.buttonStyle(.borderedProminent).tint(.accentColor)
        #endif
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

// The drag-container APIs are only in the macOS 26 SDK (Swift 6.2, Xcode 26); `#if compiler(>=6.2)` keeps them
// out of builds with an older SDK, such as the macOS 15 Command Line Tools, where a drag takes one photo.
extension View {
    /// Drag a photo out of the grid; on macOS 26 a drag takes the whole selection along.
    @ViewBuilder func photoDrag(_ id: PhotoItem.ID, session: ScanSession) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self.draggable(containerItemID: id)
        } else {
            if let photo = session.dragged(id) { self.draggable(photo) } else { self }
        }
        #else
        if let photo = session.dragged(id) { self.draggable(photo) } else { self }
        #endif
    }

    @ViewBuilder func photoDragContainer(session: ScanSession) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            self.dragContainer(for: DraggedPhoto.self) { ids in
                // Dragging a selected photo takes the selection; any other photo goes alone.
                let all = ids.contains(where: session.selection.contains) ? Array(session.selection) + ids : ids
                var seen = Set<UUID>()
                return session.items.map(\.id).filter { all.contains($0) && seen.insert($0).inserted }
                    .compactMap { session.dragged($0) }
            }
            .dragContainerSelection(Array(session.selection))
        } else {
            self
        }
        #else
        self
        #endif
    }
}
