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
                Toggle("Use batch date", isOn: Binding(
                    get: { item.dateOverride == nil },
                    set: { useBatch in
                        item.dateOverride = useBatch ? nil : (session.batchDate ?? .unknown)
                        item.timeOverride = useBatch ? nil : session.batchTime
                        loadDateFields()
                    }))
                if item.readingDate {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        NoteText("Reading the date printed on the photo…")
                    }
                }
                if let found = item.detectedDate, item.dateOverride == found.date {
                    HStack(alignment: .firstTextBaseline) {
                        NoteText((found.source == .front ? "Found on the front: " : "Found on the back: ") + "“\(found.text)”"
                                 + (found.certain ? "" : ". Not fully legible, or the order of day and month is a guess."))
                        if !item.dateChecked {
                            Spacer()
                            Button("Date Is Correct") { item.dateChecked = true }
                        }
                    }
                }
                if item.dateOverride != nil {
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
                Toggle("Use batch location", isOn: Binding(
                    get: { !item.ownLocation },
                    set: { useBatch in
                        item.ownLocation = !useBatch
                        item.locationOverride = useBatch ? nil : session.location
                    }))
                if item.ownLocation {
                    LocationField(location: $item.locationOverride)
                } else {
                    LocationField(location: .constant(session.location)).disabled(true)
                }
            }

            if item.settings.readBacks {
                Section {
                    PreviewBox(height: 150) {
                        if let back = item.backThumbnail {
                            preview(back, side: .back)
                        }
                    }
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
                    case nil: EmptyView()
                    }
                } header: {
                    SectionHeaderToggle(title: "Import Back of Photo", toggle: "Import back of photo", isOn: $item.importBack,
                                        help: "Also add the back to Photos, as its own photo")
                        .disabled(item.backThumbnail == nil)
                }
            }

            Section("Caption and Keywords") {
                // Shows the batch caption and keywords until this photo is given its own.
                CaptionKeywordFields(
                    caption: Binding(get: { item.captionOverride ?? session.caption },
                                     set: { item.captionOverride = $0 == session.caption ? nil : $0 }),
                    keywords: Binding(get: { session.keywordText(for: item) },
                                      set: { session.setKeywords($0, for: item) }),
                    captionPrompt: "Caption for this photo",
                    keywordsPrompt: "Keywords, separated by commas")
                if item.captionOverride != nil {
                    Button("Use Batch Caption") { item.captionOverride = nil }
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
        .panel("Details")
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .onAppear(perform: loadDateFields)
        .onChange(of: item.id) { loadDateFields(); focused = nil; files = [:] }
        // A printed date read in the background arrives after the panel is shown.
        .onChange(of: item.detectedDate?.date) { loadDateFields() }
    }

    private func loadDateFields() {
        (year, month, day) = dateFieldTexts(item.dateOverride)
        time = item.timeOverride?.text ?? ""
    }

    private func saveDateFields() {
        if let d = PhotoDate(year: year, month: month, day: day) {
            if d != item.dateOverride { item.dateChecked = true }  // typed by hand
            item.dateOverride = d
        }
        item.timeOverride = PhotoTime(time)
    }
}
