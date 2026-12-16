import Pipeline
import SwiftUI

/// Edits several selected photos at once: rotation, date and time, caption, keywords.
/// Each section changes the photos only when its button is pressed, so nothing is overwritten by accident.
struct MultiInspector: View {
    @Bindable var session: ScanSession
    let items: [PhotoItem]

    @State private var year = ""
    @State private var month = ""
    @State private var day = ""
    @State private var time = ""
    @State private var caption = ""
    @State private var newKeywords = ""

    private var count: Int { items.count }
    private var ids: Set<PhotoItem.ID> { Set(items.map(\.id)) }
    private var thumbnails: [NSImage] { items.compactMap(\.thumbnail).prefix(6).map { $0 } }

    var body: some View {
        Form {
            Section {
                HStack(spacing: -18) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { i, thumb in
                        Image(nsImage: thumb).resizable().scaledToFit().frame(height: 70)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .shadow(radius: 2)
                            .rotationEffect(.degrees(Double(i % 3 - 1) * 4))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                HStack {
                    Text("\(count) photos selected").foregroundStyle(.secondary)
                    Spacer()
                    Button("Rotate Left", systemImage: "rotate.left") { session.rotate(ids, clockwiseQuarterTurns: 3) }
                    Button("Rotate Right", systemImage: "rotate.right") { session.rotate(ids, clockwiseQuarterTurns: 1) }
                    Button("Remove", systemImage: "trash", role: .destructive) { session.remove(ids) }
                }
                .labelStyle(.iconOnly)
            }

            Section("Date and time") {
                DateFields(year: $year, month: $month, day: $day, time: $time)
                let note = dateNote(date: PhotoDate(year: year, month: month, day: day), timeText: time)
                Text(note.text).font(.caption).foregroundStyle(note.isError ? .red : .secondary)
                HStack {
                    Button("Set for \(count) Photos") {
                        guard let date = PhotoDate(year: year, month: month, day: day) else { return }
                        for item in items { item.dateOverride = date; item.timeOverride = PhotoTime(time) }
                    }
                    .disabled(note.isError)
                    Button("Use Batch Date") {
                        for item in items { item.dateOverride = nil; item.timeOverride = nil }
                        load()
                    }
                    .disabled(items.allSatisfy { $0.dateOverride == nil })
                }
            }

            Section("Caption") {
                TextField("Caption", text: $caption, prompt: Text(mixedCaption ? "Different captions" : "Caption"), axis: .vertical)
                    .lineLimit(2...4).labelsHidden()
                HStack {
                    Button("Set for \(count) Photos") { for item in items { item.captionOverride = caption } }
                    Button("Use Batch Caption") {
                        for item in items { item.captionOverride = nil }
                        load()
                    }
                    .disabled(items.allSatisfy { $0.captionOverride == nil })
                }
                Text("Text read from a back is still added after the caption.").font(.caption).foregroundStyle(.secondary)
            }

            Section("Keywords") {
                let shared = sharedKeywords
                if !shared.isEmpty {
                    LabeledContent("On all \(count)", value: shared.joined(separator: ", "))
                }
                TextField("Keywords", text: $newKeywords, prompt: Text("Keywords to add, separated by commas")).labelsHidden()
                    .onSubmit(addKeywords)
                HStack {
                    Button("Add to \(count) Photos", action: addKeywords)
                        .disabled(ScanSession.keywordList(newKeywords).isEmpty)
                    Button("Clear Photo Keywords") { for item in items { item.extraKeywords = [] } }
                        .disabled(items.allSatisfy { $0.extraKeywords.isEmpty })
                }
                Text("Batch keywords are always added as well.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: ids) { load() }
    }

    /// Fill the fields with what the photos have in common.
    private func load() {
        let dates = Set(items.map { String(describing: $0.dateOverride) })
        if dates.count == 1, let first = items.first, first.dateOverride != nil {
            (year, month, day) = dateFieldTexts(first.dateOverride)
            let times = Set(items.map { $0.timeOverride?.text ?? "" })
            time = times.count == 1 ? (times.first ?? "") : ""
        } else {
            (year, month, day, time) = ("", "", "", "")
        }
        let captions = Set(items.map { $0.captionOverride ?? session.caption })
        caption = captions.count == 1 ? (captions.first ?? "") : ""
        newKeywords = ""
    }

    private var mixedCaption: Bool { Set(items.map { $0.captionOverride ?? session.caption }).count > 1 }

    private var sharedKeywords: [String] {
        guard let first = items.first else { return [] }
        return first.extraKeywords.filter { k in items.allSatisfy { $0.extraKeywords.contains(k) } }
    }

    private func addKeywords() {
        let add = ScanSession.keywordList(newKeywords)
        guard !add.isEmpty else { return }
        for item in items { for k in add where !item.extraKeywords.contains(k) { item.extraKeywords.append(k) } }
        newKeywords = ""
    }
}
