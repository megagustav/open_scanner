import Pipeline
import SwiftUI

/// Edits several selected photos at once, laid out like the single-photo panel.
/// Changes are applied with "Set"; after that, "Revert" puts back what the photos had before.
struct MultiInspector: View {
    @Bindable var session: ScanSession
    let items: [PhotoItem]

    // Fields, and what they were filled with (to know when something changed).
    @State private var date = DateTexts()
    @State private var loadedDate = DateTexts()
    @State private var caption = ""
    @State private var keywords = ""
    @State private var loadedCaption = ""
    @State private var loadedKeywords = ""
    // What the photos had before the last Set, for Revert.
    @State private var place: PhotoLocation?
    @State private var loadedPlace: PhotoLocation?
    @State private var placeUndo: [PhotoItem.ID: (Bool, PhotoLocation?)]?
    @State private var dateUndo: [PhotoItem.ID: (PhotoDate?, PhotoTime?)]?
    @State private var textUndo: [PhotoItem.ID: (String?, [String], [String])]?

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
                DateFields(year: $date.year, month: $date.month, day: $date.day, time: $date.time)
                let note = dateStatus
                if note.isError || allEmpty { NoteText(note.text, isError: note.isError) }
                SetRevertButtons(count: count, canSet: date != loadedDate && !note.isError, canRevert: dateUndo != nil,
                                 set: setDate, revert: revertDate)
            }

            Section("Location") {
                LocationField(location: $place)
                if place == nil && loadedPlace == nil && !items.allSatisfy({ !$0.ownLocation }) {
                    NoteText("The photos have different locations.")
                }
                SetRevertButtons(count: count, canSet: place != loadedPlace, canRevert: placeUndo != nil,
                                 set: setPlace, revert: revertPlace)
            }

            Section("Caption and Keywords") {
                CaptionKeywordFields(caption: $caption, keywords: $keywords,
                                     captionPrompt: captionPrompt, keywordsPrompt: "More keywords, separated by commas")
                        SetRevertButtons(count: count, canSet: caption != loadedCaption || keywords != loadedKeywords,
                                 canRevert: textUndo != nil, set: setText, revert: revertText)
            }
        }
        .formStyle(.grouped)
        .panel("Details")
        .onAppear { load(); dateUndo = nil; textUndo = nil; placeUndo = nil }
        // Follow changes made in the Import column.
        .onChange(of: [session.year, session.month, session.day, session.time, session.caption, session.keywords]) { load() }
        .onChange(of: session.location) { load() }
        .onChange(of: ids) { load(); dateUndo = nil; textUndo = nil; placeUndo = nil }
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
        dateUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.dateOverride, $0.timeOverride)) })
        // Empty, or the same as the batch: the photos follow the batch date.
        let newDate = allEmpty || date == batchDateTexts ? nil : PhotoDate(year: date.year, month: date.month, day: date.day)
        for item in items {
            item.dateOverride = newDate
            item.timeOverride = newDate == nil ? nil : PhotoTime(date.time)
        }
        load()
    }

    private func revertDate() {
        guard let undo = dateUndo else { return }
        for item in items { if let (d, t) = undo[item.id] { item.dateOverride = d; item.timeOverride = t } }
        dateUndo = nil
        load()
    }

    // MARK: Location

    private func setPlace() {
        placeUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.ownLocation, $0.locationOverride)) })
        for item in items {
            item.ownLocation = place != nil
            item.locationOverride = place
        }
        load()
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

    private func setText() {
        textUndo = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ($0.captionOverride, $0.extraKeywords, $0.removedKeywords)) })
        let old = ScanSession.keywordList(loadedKeywords), new = ScanSession.keywordList(keywords)
        for item in items {
            if caption != loadedCaption { item.captionOverride = caption == session.caption ? nil : caption }
            var list = ScanSession.keywordList(session.keywordText(for: item))
            list.removeAll { old.contains($0) && !new.contains($0) }
            for k in new where !list.contains(k) { list.append(k) }
            session.setKeywords(list.joined(separator: ","), for: item)
        }
        load()
    }

    private func revertText() {
        guard let undo = textUndo else { return }
        for item in items {
            if let (c, k, removed) = undo[item.id] { item.captionOverride = c; item.extraKeywords = k; item.removedKeywords = removed }
        }
        textUndo = nil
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

/// "Set for N Photos" when something changed, and "Revert" after setting.
struct SetRevertButtons: View {
    let count: Int
    let canSet: Bool
    let canRevert: Bool
    let set: () -> Void
    let revert: () -> Void

    var body: some View {
        HStack {
            Button("Set for \(count) Photos", action: set).disabled(!canSet)
            Spacer()
            if canRevert { Button("Revert", action: revert) }
        }
    }
}
