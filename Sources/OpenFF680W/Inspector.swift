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
    @State private var editingDate = false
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
                let flags = item.flags()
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
                        item.dateOverride = useBatch ? nil : (item.batch.date ?? .unknown)
                        item.timeOverride = useBatch ? nil : item.batch.photoTime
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
                }
                if let c = item.imprintDayTime, let day = c.found.dayOfMonth {
                    let typed = !year.isEmpty && !month.isEmpty
                    let months = session.dayTimeMonths(item.scanBatch)
                        .filter { DateDetector.valid($0.year, $0.month, day) }.prefix(3)
                    DayTimeImprint(candidate: c, day: day, canUse: typed,
                                   months: typed ? [] : months.map { ($0.year, $0.month) },
                                   inUse: day == Int(self.day) && (c.found.time?.text ?? "") == time) { picked in
                        if let picked { (year, month) = (String(picked.year), String(picked.month)) }
                        self.day = String(day)
                        if let t = c.found.time { time = t.text }
                    }
                }
                if item.settings.detectDates && !item.readingDate {
                    DateSuggestions(session: session, item: item) { loadDateFields() }
                }
                if let usual = item.seriesYear, item.dateOverride == item.detectedDate?.date {
                    NoteText("Most of the other photos in this scan are from \(String(usual)).")
                } else if let note = item.seriesNote, item.dateOverride == item.detectedDate?.date {
                    NoteText(note)
                }
                if item.dateOverride != nil || item.settings.detectDates {
                    DateFields(year: $year, month: $month, day: $day, time: $time, editing: $editingDate)
                        .onChange(of: [year, month, day, time]) { saveDateFields() }
                    let note = dateNote(date: PhotoDate(year: year, month: month, day: day), timeText: time)
                    if note.isError && !editingDate { NoteText(note.text, isError: true) }
                } else {
                    // The batch date, shown but not editable here.
                    DateFields(year: .constant(item.batch.year), month: .constant(item.batch.month),
                               day: .constant(item.batch.day), time: .constant(item.batch.time))
                        .disabled(true)
                }
            }

            Section("Location") {
                // Without a batch location there's nothing to choose between: the field is the photo's own.
                if item.batch.location != nil {
                    Toggle("Use batch location", isOn: Binding(
                        get: { !item.ownLocation },
                        set: { useBatch in
                            item.ownLocation = !useBatch
                            item.locationOverride = useBatch ? nil : item.batch.location
                        }))
                }
                if item.ownLocation || item.batch.location == nil {
                    LocationField(location: Binding(
                        get: { item.locationOverride },
                        set: { item.locationOverride = $0; item.ownLocation = $0 != nil }))
                    .id(item.id)  // a fresh field for each photo: nothing typed carries over
                } else {
                    LocationField(location: .constant(item.batch.location)).disabled(true)
                }
            }

            if item.backThumbnail != nil {
                Section {
                    PreviewBox(height: 150) {
                        if let back = item.backThumbnail {
                            preview(back, side: .back)
                        }
                    }
                } header: {
                    SectionHeaderToggle(title: "Import Back of Photo", toggle: "Import back of photo", isOn: $item.importBack,
                                        help: "Also add the back to Photos, as its own photo")
                        .disabled(item.backThumbnail == nil)
                }
            }

            // One caption: the scan's caption and what's written on the back, as it goes to Photos. Typing in it
            // makes it this photo's own.
            Section("Caption") {
                CaptionField(caption: Binding(get: { fullCaption },
                                              set: { new in
                                                  guard new != fullCaption else { return }
                                                  item.captionOverride = new
                                                  item.backText = ""
                                                  item.backChecked = true
                                              }),
                             prompt: "Caption for this photo")
                if item.settings.readBacks { BackReading(item: item) }
                if item.captionOverride != nil {
                    Button(item.backSuggestion.isEmpty ? "Use Batch Caption" : "Undo Changes") {
                        item.captionOverride = nil
                        item.backText = item.backSuggestion
                    }
                }
            }
            Section("Keywords") {
                KeywordsField(keywords: Binding(get: { session.keywordText(for: item) },
                                                set: { session.setKeywords($0, for: item) }),
                              prompt: "Keywords, separated by commas")
                // Keywords the app adds by itself (the fields above already show the rest).
                let typed = Set(ScanSession.keywordList(session.keywordText(for: item)))
                let automatic = session.metadata(for: item).allKeywords.filter { !typed.contains($0) }
                if !automatic.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        NoteText("Added by the app:")
                        AutoTags(tags: automatic)
                    }
                }
            }

        }
        .formStyle(.grouped)
        .panel("Details")
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .onAppear(perform: loadDateFields)
        .onChange(of: item.id) { old, _ in
            // Leaving a photo: learn from what was fixed in its text from the back.
            if let previous = session.items.first(where: { $0.id == old }) { session.learnCorrections(from: previous) }
            loadDateFields(); focused = nil; files = [:]
        }
        // A printed date read in the background arrives after the panel is shown.
        .onChange(of: item.detectedDate?.date) { loadDateFields() }
        .onChange(of: item.dateCandidates.count) { loadDateFields() }
    }

    /// The caption as it goes to Photos: the scan's (or this photo's own), then what's written on the back.
    private var fullCaption: String {
        [item.captionOverride ?? item.batch.caption, item.backText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private func loadDateFields() {
        if item.dateOverride == nil && item.settings.detectDates {
            (year, month, day, time) = (item.batch.year, item.batch.month, item.batch.day, item.batch.time)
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
            && (year, month, day, time) == (item.batch.year, item.batch.month, item.batch.day, item.batch.time) { return }
        if let d = PhotoDate(year: year, month: month, day: day) {
            if d != item.dateOverride { item.dateChecked = true }  // typed by hand
            item.dateOverride = d
        }
        item.timeOverride = PhotoTime(time)
    }
}

/// For a photo without a sure date: the dates many other photos in this scan share, to use with one click.
/// Only dates read for certain or typed in count, and only ones a good part of the scan has (a stack of prints
/// from one roll), or that the photos scanned just before and after this one agree on. Never filled in by itself.
struct DateSuggestions: View {
    @Bindable var session: ScanSession
    @Bindable var item: PhotoItem
    var changed: () -> Void

    var body: some View {
        let dates = suggestions
        if !dates.isEmpty && needsOne(dates.map(\.date)) {
            VStack(alignment: .leading, spacing: 4) {
                NoteText(dates.count == 1 ? "Date of many photos in this scan:" : "Dates of many photos in this scan:")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { buttons(dates) }
                    VStack(alignment: .leading, spacing: 4) { buttons(dates) }
                }
            }
        }
    }

    /// Shown while the photo has no sure date of its own, and after one was picked here.
    private func needsOne(_ dates: [PhotoDate]) -> Bool {
        guard let current = item.dateOverride, current != .unknown else { return true }
        if item.seriesYear != nil { return true }
        if let found = item.detectedDate, found.date == current { return !found.certain }
        return dates.contains(current)
    }

    @ViewBuilder private func buttons(_ dates: [(date: PhotoDate, count: Int)]) -> some View {
        ForEach(dates, id: \.date) { s in
            Button {
                item.dateOverride = s.date
                item.dateChecked = true
                changed()
            } label: {
                Text("\(label(s.date))  ") + Text("\(s.count)").foregroundStyle(.secondary)
            }
            .buttonStyle(.bordered).controlSize(.small).monospacedDigit()
            .tint(item.dateOverride == s.date ? .accentColor : nil)
            .help(s.count == 1 ? "On 1 other photo" : "On \(s.count) other photos in this scan")
        }
    }

    /// At most two dates, the one shared by the photos either side of this one first.
    private var suggestions: [(date: PhotoDate, count: Int)] {
        let scan = session.items.filter { $0.scanBatch == item.scanBatch }
        func trusted(_ other: PhotoItem) -> PhotoDate? {
            guard other.id != item.id, let d = other.dateOverride, d != .unknown,
                  d != other.detectedDate?.date || other.detectedDate?.certain == true,
                  other.seriesYear == nil,
                  let year = d.year, DateDetector.plausibleYears.contains(year) else { return nil }
            return d
        }
        var counts: [PhotoDate: Int] = [:]
        for other in scan { if let d = trusted(other) { counts[d, default: 0] += 1 } }
        let total = counts.values.reduce(0, +)
        var out = counts.filter { $0.value >= 3 && $0.value * 5 >= total }
            .map { (date: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
        // The nearest dated photos scanned before and after this one, when they agree: likely the same roll.
        if let i = scan.firstIndex(where: { $0.id == item.id }) {
            let before = scan[..<i].reversed().lazy.compactMap(trusted).first
            let after = scan[(i + 1)...].lazy.compactMap(trusted).first
            if let before, before == after {
                out.removeAll { $0.date == before }
                out.insert((before, counts[before] ?? 2), at: 0)
            }
        }
        return Array(out.prefix(2))
    }

    /// "16 Oct 1996", "Oct 1996", "Summer 1996", "1996".
    private func label(_ date: PhotoDate) -> String {
        let months = DateFormatter().shortMonthSymbols ?? []
        func m(_ n: Int) -> String { months.indices.contains(n - 1) ? months[n - 1] : String(n) }
        switch date {
        case let .day(y, mo, d): return "\(d) \(m(mo)) \(y)"
        case let .month(y, mo): return "\(m(mo)) \(y)"
        case let .season(y, s): return "\(s.rawValue.capitalized) \(y)"
        case let .year(y): return String(y)
        case .unknown: return ""
        }
    }
}

/// The front's day-and-time imprint when no month and year were found: its picture, and a button that adds the
/// day and time to the month and year typed in, or to a month other photos in the scan with such an imprint have.
struct DayTimeImprint: View {
    let candidate: DateCandidate
    let day: Int
    let canUse: Bool
    /// Months other photos in this scan with the same kind of imprint have, when nothing's typed yet.
    let months: [(year: Int, month: Int)]
    let inUse: Bool
    let use: ((year: Int, month: Int)?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let crop = candidate.crop {
                Image(nsImage: crop).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 64)
                    .background(Color.black.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            let when = "day \(day)" + (candidate.found.time.map { ", \($0.text)" } ?? "")
            if inUse {
                NoteText("The front's \(when) is used.")
            } else if canUse {
                Button("Add the Front's Day and Time (\(when))") { use(nil) }
            } else if !months.isEmpty {
                NoteText("The front shows only \(when). Other photos in this scan with this kind of imprint are from:")
                ForEach(Array(months.enumerated()), id: \.offset) { _, m in
                    let name = DateFormatter().monthSymbols[max(0, min(11, m.month - 1))]
                    Button("\(day) \(name) \(String(m.year))" + (candidate.found.time.map { ", \($0.text)" } ?? "")) { use(m) }
                }
            } else {
                NoteText("The front shows only \(when). Type the month and year to add them.")
            }
        }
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

/// Under the caption: how reading the back went, other readings to pick from, and "Text is correct".
struct BackReading: View {
    @Bindable var item: PhotoItem

    var body: some View {
        if item.readingBack {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                NoteText("Reading the writing on the back…")
            }
        }
        switch item.backResult {
        case .unreadable?: NoteText("Writing found on the back, but it couldn't be read. Type it in, or leave it empty.")
        case .suggestion?:
            if !item.backAlternatives.isEmpty && item.captionOverride == nil {
                VStack(alignment: .leading, spacing: 6) {
                    NoteText("Also read on the back:")
                    ForEach(item.backAlternatives, id: \.self) { alt in
                        Button { item.backText = alt; item.backChecked = true } label: {
                            Text(alt).font(.caption).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.link)
                        .help("Use this reading")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !item.backChecked {
                HStack {
                    NoteText("Read from the back: check it against the picture above.")
                    Spacer()
                    Button("Text is correct") { item.backChecked = true }
                }
            }
        default: EmptyView()
        }
    }
}
