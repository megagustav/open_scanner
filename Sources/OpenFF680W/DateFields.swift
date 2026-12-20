import Pipeline
import SwiftUI

/// Day / Month / Year (in the order the system uses) with a calendar, and an optional time with a clock.
/// Sized so nothing is cut off: a year is 4 digits, a month can be a long name ("September", "Frühling"), a day 1–2 digits.
struct DateFields: View {
    @Binding var year: String
    @Binding var month: String
    @Binding var day: String
    @Binding var time: String
    /// True while one of the fields is being typed in (warnings wait until it's left).
    var editing: Binding<Bool>? = nil
    @FocusState private var focus: Part?
    @State private var showCalendar = false
    @State private var showClock = false

    enum Part { case day, month, year, time }

    /// The order of day, month and year in this Mac's date format.
    static let order: [Part] = {
        let f = DateFormatter.dateFormat(fromTemplate: "yMMMMd", options: 0, locale: .current) ?? "d MMMM y"
        func at(_ c: Character) -> Int { f.firstIndex(of: c).map { f.distance(from: f.startIndex, to: $0) } ?? 99 }
        return [(Part.day, at("d")), (.month, at("M")), (.year, at("y"))].sorted { $0.1 < $1.1 }.map(\.0)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(Self.order, id: \.self) { part in
                    switch part {
                    case .day: TextField("Day", text: $day, prompt: Text("Day")).frame(width: 38).focused($focus, equals: .day)
                    case .month: TextField("Month", text: $month, prompt: Text("Month")).frame(width: 84).focused($focus, equals: .month)
                    case .year: TextField("Year", text: $year, prompt: Text("Year")).frame(width: 52).focused($focus, equals: .year)
                    case .time: EmptyView()
                    }
                }
                Spacer(minLength: 0)
                if !(year + month + day).isEmpty {
                    ClearButton("Clear the date") { (year, month, day) = ("", "", "") }
                }
                Button("Choose a date", systemImage: "calendar") { showCalendar = true }
                    .popover(isPresented: $showCalendar, arrowEdge: .bottom) {
                        // The field on top makes it quick to jump years back; the calendar picks the day.
                        VStack(spacing: 8) {
                            DatePicker("Date", selection: pickedDate, displayedComponents: .date)
                                .datePickerStyle(.stepperField)
                            DatePicker("Date", selection: pickedDate, displayedComponents: .date)
                                .datePickerStyle(.graphical)
                        }
                        .labelsHidden().padding()
                    }
            }
            HStack(spacing: 8) {
                TextField("Time", text: $time, prompt: Text("Time")).frame(width: 52).focused($focus, equals: .time)
                Spacer(minLength: 0)
                if !time.isEmpty {
                    ClearButton("Clear the time") { time = "" }
                }
                Button("Choose a time", systemImage: "clock") { showClock = true }
                    .popover(isPresented: $showClock, arrowEdge: .bottom) {
                        DatePicker("Time", selection: pickedTime, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.graphical).labelsHidden().padding()
                    }
            }
        }
        .labelsHidden()
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .monospacedDigit()
        .onChange(of: focus) { editing?.wrappedValue = focus != nil }
    }

    /// The calendar shows the typed date (or today) and fills in all three fields.
    private var pickedDate: Binding<Date> {
        Binding(get: {
            let cal = Calendar.current
            switch PhotoDate(year: year, month: month, day: day) {
            case let .day(y, m, d)?: return cal.date(from: DateComponents(year: y, month: m, day: d)) ?? Date()
            case let .month(y, m)?: return cal.date(from: DateComponents(year: y, month: m, day: 1)) ?? Date()
            case let .season(y, s)?: return cal.date(from: DateComponents(year: y, month: s.middleMonth, day: 1)) ?? Date()
            case let .year(y)?: return cal.date(from: DateComponents(year: y, month: 1, day: 1)) ?? Date()
            default: return Date()
            }
        }, set: { date in
            let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
            year = String(c.year ?? 2000)
            month = monthName(c.month ?? 1)
            day = String(c.day ?? 1)
        })
    }

    private var pickedTime: Binding<Date> {
        Binding(get: {
            let t = PhotoTime(time) ?? PhotoTime(hour: 12)
            return Calendar.current.date(bySettingHour: t?.hour ?? 12, minute: t?.minute ?? 0, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            time = String(format: "%02d:%02d", c.hour ?? 12, c.minute ?? 0)
        })
    }
}

/// What the date fields will save, in words; `isError` when the fields can't be used.
func dateNote(date: PhotoDate?, timeText: String) -> (text: String, isError: Bool) {
    let hasTime = !timeText.trimmingCharacters(in: .whitespaces).isEmpty
    let time = PhotoTime(timeText)
    if hasTime && time == nil { return ("The time isn't valid. Use for example 14:30.", true) }
    let at = time.map { ", \($0.text)" } ?? ""
    switch date {
    case nil: return ("Enter a year; a month or season (\"7\", \"Dec\", \"Sommer\"); and a day if you know it.", true)
    case .unknown?: return (hasTime ? "No date, so the time isn't used. Photos are flagged for review."
                                    : "No date: photos are flagged for review.", false)
    case .year(let y)?: return ("Saved as 1 July \(y)\(at), marked approximate.", false)
    case let .month(y, m)?: return ("Saved as 15 \(monthName(m)) \(y)\(at), marked approximate.", false)
    case let .season(y, season)?:
        return ("\(season.rawValue.capitalized) \(y): saved as 15 \(monthName(season.middleMonth)) \(y)\(at), marked approximate.", false)
    case let .day(y, m, d)?: return ("\(d) \(monthName(m)) \(y)\(at)", false)
    }
}

/// The fields' text for a stored date.
func dateFieldTexts(_ date: PhotoDate?) -> (year: String, month: String, day: String) {
    switch date {
    case let .day(y, m, d)?: (String(y), String(m), String(d))
    case let .month(y, m)?: (String(y), String(m), "")
    case let .season(y, s)?: (String(y), s.rawValue.capitalized, "")
    case let .year(y)?: (String(y), "", "")
    default: ("", "", "")
    }
}

func monthName(_ m: Int) -> String { DateFormatter().monthSymbols[max(0, min(11, m - 1))] }

// MARK: Shared panel parts (left column, single photo, several photos)

/// Caption over keywords, the same in all three panels.
struct CaptionField: View {
    @Binding var caption: String
    var prompt: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            TextField("Caption", text: $caption, prompt: Text(prompt), axis: .vertical)
                .lineLimit(2...4).labelsHidden()
            if !caption.isEmpty { ClearButton("Clear the caption") { caption = "" } }
        }
    }
}

struct KeywordsField: View {
    @Binding var keywords: String
    var prompt: String

    var body: some View {
        HStack(spacing: 6) {
            TextField("Keywords", text: $keywords, prompt: Text(prompt)).labelsHidden()
            if !keywords.isEmpty { ClearButton("Clear the keywords") { keywords = "" } }
        }
    }
}

/// The grey ⓧ at the end of a field that empties it. Hidden while the field is disabled.
struct ClearButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        if isEnabled {
            Button(title, systemImage: "xmark.circle.fill", action: action)
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                .help(title)
        }
    }
}

/// A small grey (or red) explanation under fields.
struct NoteText: View {
    let text: String
    var isError = false
    init(_ text: String, isError: Bool = false) { self.text = text; self.isError = isError }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(isError ? .red : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A section title with a small switch on the right.
struct SectionHeaderToggle: View {
    let title: String
    let toggle: String
    @Binding var isOn: Bool
    var help = ""
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(toggle, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden().help(help)
        }
    }
}

/// The picture area at the top of the inspector. Always the same height, so the buttons below don't move
/// between portrait and landscape photos.
struct PreviewBox<Content: View>: View {
    var height: CGFloat = 230
    @ViewBuilder var content: Content
    var body: some View {
        content.frame(maxWidth: .infinity).frame(height: height)
    }
}

/// Rotate and remove, below the preview.
struct PhotoActions: View {
    let rotate: (Int) -> Void
    let remove: () -> Void
    var body: some View {
        HStack {
            Button("Rotate Left", systemImage: "rotate.left") { rotate(3) }
            Button("Rotate Right", systemImage: "rotate.right") { rotate(1) }
            Spacer()
            Button("Remove", systemImage: "trash", role: .destructive, action: remove)
        }
        .labelStyle(.iconOnly)
    }
}

extension View {
    /// A side column: its title above the grouped form.
    func panel(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3.weight(.semibold))
                .padding(.horizontal, 20).padding(.top, 14)
            self
        }
    }
}
