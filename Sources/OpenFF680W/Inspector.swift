import Pipeline
import QuickLook
import SwiftUI

struct Inspector: View {
    @Bindable var session: ScanSession

    var body: some View {
        if let item = session.selectedItems.first, session.selectedItems.count == 1, item.state == .processing {
            VStack(spacing: 8) {
                ProgressView()
                Text("Processing…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel("Details")
        } else if let item = session.selectedItems.first, session.selectedItems.count == 1 {
            ItemInspector(session: session, item: item)
        } else if session.selectedItems.count > 1 {
            MultiInspector(session: session, items: session.selectedItems)
        } else {
            Text("Select a photo to review it.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel("Details")
        }
    }
}

struct ItemInspector: View {
    @Bindable var session: ScanSession
    @Bindable var item: PhotoItem
    @State private var year = ""
    @State private var month = ""
    @State private var day = ""
    @State private var time = ""
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    /// The front or back preview, once clicked: then Space, ⌘C and dragging work on it.
    enum Side: Hashable { case front, back }
    @FocusState private var focused: Side?
    @State private var files: [Side: URL] = [:]

    /// A preview that can be selected like a file: click selects, Space opens Quick Look, ⌘C copies, drag exports.
    private func preview(_ image: NSImage, side: Side) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(focused == side ? Color.accentColor : .clear, lineWidth: 3))
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focused, equals: side)
            .onTapGesture { focused = side }
            .onKeyPress(.space) {
                quickLook(back: side == .back)
                return .handled
            }
            .onCopyCommand { [provider(side, image)] }
            .onDrag { provider(side, image) }
            .task(id: "\(item.id)-\(side)-\(item.prepared?.quarterTurns ?? 0)") {
                files[side] = await item.previewFile(back: side == .back)
            }
            .help("Click to select, then press Space to view, ⌘C to copy, or drag it out")
    }

    /// The full-size file when it's ready, otherwise the thumbnail.
    private func provider(_ side: Side, _ image: NSImage) -> NSItemProvider {
        if let url = files[side], let p = NSItemProvider(contentsOf: url) { return p }
        return NSItemProvider(object: image)
    }

    private func quickLook(back: Bool) {
        Task {
            guard let (first, all) = await session.quickLookFiles(startingAt: item, back: back) else { return }
            quickLookURLs = all
            quickLookURL = first
        }
    }

    var body: some View {
        Form {
            Section {
                PreviewBox {
                    if let thumb = item.thumbnail {
                        preview(thumb, side: .front)
                    }
                }
                PhotoActions(rotate: { item.rotate(clockwiseQuarterTurns: $0) }, remove: { session.remove([item.id]) })
                    .disabled(item.state != .ready)
                let flags = item.flags(batchDate: session.batchDate ?? .unknown)
                if !flags.isEmpty {
                    Label(flags.joined(separator: " · "), systemImage: "flag.fill").foregroundStyle(.orange).font(.caption)
                }
            }

            Section("Date and Time") {
                // With Autodetect on, each photo shows the date found on it (or the batch date) directly.
                if !item.settings.detectDates {
                Toggle("Use batch date", isOn: Binding(
                    get: { item.dateOverride == nil },
                    set: { useBatch in
                        item.dateOverride = useBatch ? nil : (session.batchDate ?? .unknown)
                        item.timeOverride = useBatch ? nil : session.batchTime
                        loadDateFields()
                    }))
                }
                if item.readingDate {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        NoteText("Reading the date printed on the photo…")
                    }
                }
                if !item.dateCandidates.isEmpty {
                    DateCandidates(item: item) { loadDateFields() }
                } else if item.settings.detectDates && !item.readingDate {
                    DateSuggestions(session: session, item: item) { loadDateFields() }
                }
                if let usual = item.seriesYear, item.dateOverride == item.detectedDate?.date {
                    NoteText("Most of the other photos in this scan are from \(String(usual)).")
                } else if let note = item.seriesNote, item.dateOverride == item.detectedDate?.date {
                    NoteText(note)
                }
                if item.dateOverride != nil || item.settings.detectDates {
                    DateFields(year: $year, month: $month, day: $day, time: $time)
                        .onChange(of: [year, month, day, time]) { saveDateFields() }
                    let note = dateNote(date: PhotoDate(year: year, month: month, day: day), timeText: time)
                    if note.isError { NoteText(note.text, isError: true) }
                } else {
                    // The batch date, shown but not editable here.
                    DateFields(year: .constant(session.year), month: .constant(session.month),
                               day: .constant(session.day), time: .constant(session.time))
                        .disabled(true)
                }
            }

            Section("Location") {
                // Without a batch location there's nothing to choose between: the field is the photo's own.
                if session.location != nil {
                    Toggle("Use batch location", isOn: Binding(
                        get: { !item.ownLocation },
                        set: { useBatch in
                            item.ownLocation = !useBatch
                            item.locationOverride = useBatch ? nil : session.location
                        }))
                }
                if item.ownLocation || session.location == nil {
                    LocationField(location: Binding(
                        get: { item.locationOverride },
                        set: { item.locationOverride = $0; item.ownLocation = $0 != nil }))
                    .id(item.id)  // a fresh field for each photo: nothing typed carries over
                } else {
                    LocationField(location: .constant(session.location)).disabled(true)
                }
            }

            if item.backThumbnail != nil {
                Section {
                    PreviewBox(height: 150) {
                        if let back = item.backThumbnail {
                            preview(back, side: .back)
                        }
                    }
                    if item.settings.readBacks {
                    // Only the user's own edits count as checked (not the suggestion being filled in).
                    TextField("Text from the back", text: Binding(
                        get: { item.backText },
                        set: { item.backText = $0; item.backChecked = true }),
                              prompt: Text("Text from the back"), axis: .vertical)
                        .lineLimit(1...4).labelsHidden()
                    if !item.backAlternatives.isEmpty {
                        HStack {
                            Text("Also read:").font(.caption).foregroundStyle(.secondary)
                            ForEach(item.backAlternatives, id: \.self) { alt in
                                Button(alt) { item.backText = alt; item.backChecked = true }.buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                    switch item.backResult {
                    case .blank?: NoteText("Nothing written on the back.")
                    case .unreadable?: NoteText("Writing found, but it couldn't be read. Type it in, or leave it empty.")
                    case .suggestion?:
                        if !item.backChecked { Button("Text is correct") { item.backChecked = true } }
                    case nil:
                        if item.readingBack {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                NoteText("Reading the writing on the back…")
                            }
                        }
                    }
                    }
                } header: {
                    SectionHeaderToggle(title: "Import Back of Photo", toggle: "Import back of photo", isOn: $item.importBack,
                                        help: "Also add the back to Photos, as its own photo")
                        .disabled(item.backThumbnail == nil)
                }
            }

            // Show the batch caption and keywords until this photo is given its own.
            Section("Caption") {
                CaptionField(caption: Binding(get: { item.captionOverride ?? session.caption },
                                              set: { item.captionOverride = $0 == session.caption ? nil : $0 }),
                             prompt: "Caption for this photo")
                if item.captionOverride != nil {
                    Button("Use Batch Caption") { item.captionOverride = nil }
                }
            }
            Section("Keywords") {
                KeywordsField(keywords: Binding(get: { session.keywordText(for: item) },
                                                set: { session.setKeywords($0, for: item) }),
                              prompt: "Keywords, separated by commas")
                // Keywords the app adds by itself (the fields above already show the rest).
                let typed = Set(ScanSession.keywordList(session.keywordText(for: item)))
                let automatic = session.metadata(for: item).allKeywords.filter { !typed.contains($0) }
                if !automatic.isEmpty { NoteText("Also tagged " + automatic.joined(separator: ", ")) }
            }

        }
        .formStyle(.grouped)
        .panel("Details")
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .onAppear(perform: loadDateFields)
        .onChange(of: item.id) { loadDateFields(); focused = nil; files = [:] }
        // A printed date read in the background arrives after the panel is shown.
        .onChange(of: item.detectedDate?.date) { loadDateFields() }
        .onChange(of: item.dateCandidates.count) { loadDateFields() }
        // Showing the batch date: follow changes to it.
        .onChange(of: [session.year, session.month, session.day, session.time]) {
            if item.dateOverride == nil { loadDateFields() }
        }
    }

    private func loadDateFields() {
        if item.dateOverride == nil && item.settings.detectDates {
            (year, month, day, time) = (session.year, session.month, session.day, session.time)
        } else {
            (year, month, day) = dateFieldTexts(item.dateOverride)
            time = item.timeOverride?.text ?? ""
        }
        // Looking at the photo with its date close-up is the check.
        if !item.dateCandidates.isEmpty { item.dateChecked = true }
    }

    private func saveDateFields() {
        // Still showing the batch date: nothing of its own to save.
        if item.dateOverride == nil
            && (year, month, day, time) == (session.year, session.month, session.day, session.time) { return }
        if let d = PhotoDate(year: year, month: month, day: day) {
            if d != item.dateOverride { item.dateChecked = true }  // typed by hand
            item.dateOverride = d
        }
        item.timeOverride = PhotoTime(time)
    }
}

/// No date was read on this photo: the dates of the other photos in the same scan, to pick with one click.
/// Never filled in by itself (a photo in the same pile may well be from another roll).
struct DateSuggestions: View {
    @Bindable var session: ScanSession
    @Bindable var item: PhotoItem
    var changed: () -> Void

    var body: some View {
        let dates = suggestions
        if !dates.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                NoteText("No date found on this photo. Other photos in this scan:")
                FlowRow(spacing: 6) {
                    ForEach(dates, id: \.date) { s in
                        let inUse = item.dateOverride == s.date
                        Button {
                            item.dateOverride = s.date
                            item.dateChecked = true
                            changed()
                        } label: {
                            Text(s.date.shortLabel).monospacedDigit()
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .tint(inUse ? .accentColor : nil)
                        .help(s.count == 1 ? "On 1 other photo" : "On \(s.count) other photos")
                    }
                }
            }
        }
    }

    /// Distinct dates of the other photos in this scan, most common first.
    private var suggestions: [(date: PhotoDate, count: Int)] {
        var counts: [PhotoDate: Int] = [:]
        for other in session.items where other.id != item.id && other.scanBatch == item.scanBatch {
            // Only dates to trust: read for certain, or entered by hand; never a guess (an index like "4/22").
            guard let d = other.dateOverride, d != .unknown,
                  d != other.detectedDate?.date || other.detectedDate?.certain == true,
                  let year = d.year, DateDetector.plausibleYears.contains(year) else { continue }
            counts[d, default: 0] += 1
        }
        return counts.map { (date: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.date.shortLabel < $1.date.shortLabel }
            .prefix(6).map { $0 }
    }
}

/// Lays buttons out in rows, wrapping to the next row when full.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [(items: [Int], width: CGFloat, y: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, y: CGFloat, height: CGFloat)] = []
        var items: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !items.isEmpty && x + size.width > width {
                rows.append((items, x - spacing, y, height))
                y += height + spacing
                items = []; x = 0; height = 0
            }
            items.append(i); x += size.width + spacing; height = max(height, size.height)
        }
        if !items.isEmpty { rows.append((items, x - spacing, y, height)) }
        return rows
    }
}

/// Close-ups of the dates printed on the photo, to check against the fields. With dates on both sides,
/// clicking one uses it.
struct DateCandidates: View {
    @Bindable var item: PhotoItem
    var changed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(item.dateCandidates) { c in
                let inUse = item.dateOverride == c.found.date
                Button {
                    item.use(c.found)
                    changed()
                } label: {
                    ZStack(alignment: .topLeading) {
                        if let crop = c.crop {
                            Image(nsImage: crop).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 64)
                        } else {
                            Text(c.found.text).frame(maxWidth: .infinity, minHeight: 40)
                        }
                        if item.dateCandidates.count > 1 {
                            Text(c.found.source == .front ? "Front" : "Back")
                                .font(.caption2).padding(.horizontal, 4).padding(.vertical, 1)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 3))
                                .padding(4)
                        }
                    }
                    .background(c.found.source == .front ? Color.black.opacity(0.85) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(inUse && item.dateCandidates.count > 1 ? Color.accentColor : .clear, lineWidth: 2))
                    .opacity(inUse || item.dateCandidates.count == 1 ? 1 : 0.6)
                }
                .buttonStyle(.plain)
                .disabled(item.dateCandidates.count == 1)
                .help(c.found.source == .front ? "Printed on the front" : "Printed on the back")
            }
        }
    }
}
