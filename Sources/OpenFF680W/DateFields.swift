import Pipeline
import SwiftUI

/// Year / Month / Day on one row and an optional time below, sized so nothing is cut off:
/// the year is always 4 digits, a month can be a long name ("September", "Frühling"), a day is 1–2 digits.
struct DateFields: View {
    @Binding var year: String
    @Binding var month: String
    @Binding var day: String
    @Binding var time: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Year", text: $year, prompt: Text("Year")).frame(width: 54)
                TextField("Month", text: $month, prompt: Text("Month")).frame(width: 100)
                TextField("Day", text: $day, prompt: Text("Day")).frame(width: 38)
            }
            HStack(spacing: 8) {
                TextField("Time", text: $time, prompt: Text("Time")).frame(width: 54)
                Text("if known, e.g. 14:30").font(.caption).foregroundStyle(.secondary)
            }
        }
        .labelsHidden()
        .monospacedDigit()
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
