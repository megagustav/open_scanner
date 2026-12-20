import Pipeline
import SwiftUI

/// Edits several selected photos at once, laid out like the single-photo panel.
/// Changes apply as they're typed; "Revert" then puts back what the photos had before.
struct MultiInspector: View {
    @Bindable var session: ScanSession
    let items: [PhotoItem]

    // Fields, and what they were filled with (to know when something changed).
    @State private var date = DateTexts()
    @State private var editingDate = false
    @State private var loadedDate = DateTexts()
    @State private var caption = ""
    @State private var keywords = ""
    @State private var loadedCaption = ""
    @State private var loadedKeywords = ""
    // What the photos had before the first change, for Revert.
    @State private var place: PhotoLocation?
    @State private var loadedPlace: PhotoLocation?
    @State private var placeUndo: [PhotoItem.ID: (Bool, PhotoLocation?)]?
    @State private var dateUndo: [PhotoItem.ID: (PhotoDate?, PhotoTime?)]?
    @State private var captionUndo: [PhotoItem.ID: String?]?
    @State private var keywordsUndo: [PhotoItem.ID: ([String], [String])]?

    struct DateTexts: Equatable { var year = "", month = "", day = "", time = "" }

    private var count: Int { items.count }
    private var ids: Set<PhotoItem.ID> { Set(items.map(\.id)) }

    var body: some View {
        Form {
            Section("\(count) photos selected") {
                PreviewBox {
                    HStack(spacing: -24) {
                        ForEach(Array(items.compactMap(\.thumbnail).prefix(6).enumerated()), id: \.offset) { i, thumb in
                            Image(nsImage: thumb).resizable().scaledToFit().frame(maxHeight: 110)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                                .shadow(radius: 2)
                                .rotationEffect(.degrees(Double(i % 3 - 1) * 4))
                        }
                    }
                    .padding(.horizontal, 20)
                }
                PhotoActions(rotate: { session.rotate(ids, clockwiseQuarterTurns: $0) }, remove: { session.remove(ids) })
            }

            Section("Date and Time") {
                DateFields(year: $date.year, month: $date.month, day: $date.day, time: $date.time, editing: $editingDate)
                let note = dateStatus
                if (note.isError && !editingDate) || allEmpty { NoteText(note.text, isError: note.isError) }
                if dateUndo != nil { RevertButton(action: revertDate) }
            }

            Section("Location") {
                LocationField(location: $place)
                    .id(ids)  // a fresh field for each selection
                if place == nil && loadedPlace == nil && !items.allSatisfy({ !$0.ownLocation }) {
                    NoteText("The photos have different locations.")
                }
                if placeUndo != nil { RevertButton(action: revertPlace) }
            }

            Section("Caption") {
                CaptionField(caption: $caption, prompt: captionPrompt)
                if captionUndo != nil { RevertButton(action: revertCaption) }
            }
            Section("Keywords") {
                KeywordsField(keywords: $keywords, prompt: "More keywords, separated by commas")
                if keywordsUndo != nil { RevertButton(action: revertKeywords) }
            }
        }
        .formStyle(.grouped)
        .panel("Details")
        .onAppear { load(); forgetUndo() }
        // Follow changes made in the Next Scan column.
        .onChange(of: [session.year, session.month, session.day, session.time, session.caption, session.keywords]) { load() }
        .onChange(of: session.location) { load() }
        .onChange(of: ids) { load(); forgetUndo() }
        // Typing applies to all the selected photos.
        .onChange(of: date) { if date != loadedDate && !dateStatus.isError { setDate() } }
        .onChange(of: place) { if place != loadedPlace { setPlace() } }
        .onChange(of: caption) { if caption != loadedCaption { setCaption() } }
        .onChange(of: keywords) { if keywords != loadedKeywords { setKeywords() } }
    }

    // MARK: Date

    private var allEmpty: Bool { date == DateTexts() }

    private var batchDateTexts: DateTexts {
        DateTexts(year: session.year, month: session.month, day: session.day, time: session.time)
    }

    private var dateStatus: (text: String, isError: Bool) {
        if allEmpty {
            if items.allSatisfy({ $0.dateOverride == nil }) { return ("Using the batch date.", false) }
            if loadedDate == DateTexts() { return ("The photos have different dates. Type one to give them all the same.", false) }
            return ("Empty: the photos go back to the batch date.", false)
        }
        return dateNote(date: PhotoDate(year: date.year, month: date.month, day: date.day), timeText: date.time)
    }

    private func setDate() {
        if dateUndo == nil { dateUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.dateOverride, $0.timeOverride)) }) }
        // Empty, or the same as the batch: the photos follow the batch date.
        let newDate = allEmpty || date == batchDateTexts ? nil : PhotoDate(year: date.year, month: date.month, day: date.day)
        for item in items {
            item.dateOverride = newDate
            item.timeOverride = newDate == nil ? nil : PhotoTime(date.time)
        }
        loadedDate = date  // keep the fields as typed
    }

    private func revertDate() {
        guard let undo = dateUndo else { return }
        for item in items { if let (d, t) = undo[item.id] { item.dateOverride = d; item.timeOverride = t } }
        dateUndo = nil
        load()
    }

    // MARK: Location

    private func setPlace() {
        if placeUndo == nil {
            placeUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.ownLocation, $0.locationOverride)) })
        }
        for item in items {
            item.ownLocation = place != nil
            item.locationOverride = place
        }
        loadedPlace = place
    }

    private func revertPlace() {
        guard let undo = placeUndo else { return }
        for item in items { if let (own, loc) = undo[item.id] { item.ownLocation = own; item.locationOverride = loc } }
        placeUndo = nil
        load()
    }

    // MARK: Caption and keywords

    private var captionPrompt: String {
        let captions = Set(items.map { $0.captionOverride ?? session.caption })
        if captions.count > 1 { return "Different captions" }
        return session.caption.isEmpty ? "Caption for these photos" : session.caption
    }

    private func forgetUndo() { dateUndo = nil; placeUndo = nil; captionUndo = nil; keywordsUndo = nil }

    private func setCaption() {
        if captionUndo == nil { captionUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.captionOverride) }) }
        for item in items { item.captionOverride = caption == session.caption ? nil : caption }
        loadedCaption = caption
    }

    private func revertCaption() {
        guard let undo = captionUndo else { return }
        for item in items { if let c = undo[item.id] { item.captionOverride = c } }
        captionUndo = nil
        load()
    }

    private func setKeywords() {
        if keywordsUndo == nil {
            keywordsUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.extraKeywords, $0.removedKeywords)) })
        }
        let old = ScanSession.keywordList(loadedKeywords), new = ScanSession.keywordList(keywords)
        for item in items {
            var list = ScanSession.keywordList(session.keywordText(for: item))
            list.removeAll { old.contains($0) && !new.contains($0) }
            for k in new where !list.contains(k) { list.append(k) }
            session.setKeywords(list.joined(separator: ","), for: item)
        }
        loadedKeywords = keywords
    }

    private func revertKeywords() {
        guard let undo = keywordsUndo else { return }
        for item in items { if let (k, removed) = undo[item.id] { item.extraKeywords = k; item.removedKeywords = removed } }
        keywordsUndo = nil
        load()
    }

    /// Fill the fields with what all the photos have in common.
    private func load() {
        if items.allSatisfy({ $0.dateOverride == nil }) {
            date = batchDateTexts
        } else if let first = items.first,
           items.allSatisfy({ $0.dateOverride == first.dateOverride && $0.timeOverride == first.timeOverride }) {
            let t = dateFieldTexts(first.dateOverride)
            date = DateTexts(year: t.year, month: t.month, day: t.day, time: first.timeOverride?.text ?? "")
        } else {
            date = DateTexts()
        }
        loadedDate = date
        let places = Set(items.map { $0.ownLocation ? $0.locationOverride : session.location })
        place = places.count == 1 ? (places.first ?? nil) : nil
        loadedPlace = place
        let captions = Set(items.map { $0.captionOverride ?? session.caption })
        caption = captions.count == 1 ? (captions.first ?? "") : ""
        loadedCaption = caption
        let lists = items.map { ScanSession.keywordList(session.keywordText(for: $0)) }
        let shared = lists.first?.filter { k in lists.allSatisfy { $0.contains(k) } } ?? []
        keywords = shared.joined(separator: ", ")
        loadedKeywords = keywords
    }
}

/// Shown once a change has been applied: puts back what the photos had before.
struct RevertButton: View {
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Revert", action: action)
        }
    }
}
