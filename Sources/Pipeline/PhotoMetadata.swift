import Foundation
import ImageIO

/// Northern-hemisphere seasons; a season date is the 15th of its middle month.
public enum Season: String, Sendable, CaseIterable {
    case spring, summer, autumn, winter

    /// Winter is taken as December–February *ending* in that year, so "Winter 1999" is 15 January 1999.
    public var middleMonth: Int {
        switch self {
        case .spring: 4
        case .summer: 7
        case .autumn: 10
        case .winter: 1
        }
    }

    /// Words accepted in the month field (English, German, French).
    static let names: [String: Season] = [
        "spring": .spring, "frühling": .spring, "frühjahr": .spring, "fruehling": .spring, "fruehjahr": .spring, "printemps": .spring,
        "summer": .summer, "sommer": .summer, "été": .summer, "ete": .summer,
        "autumn": .autumn, "fall": .autumn, "herbst": .autumn, "automne": .autumn,
        "winter": .winter, "hiver": .winter,
    ]
}

/// What is known about when a photo was taken.
public enum PhotoDate: Sendable, Equatable, Hashable {
    case day(year: Int, month: Int, day: Int)
    case month(year: Int, month: Int)
    case season(year: Int, Season)
    case year(Int)
    case unknown

    /// Parses "1998-07-15", "1998-07", "1998" or "" (unknown).
    public init?(_ text: String) {
        let parts = text.split(separator: "-").map { Int($0) }
        if text.isEmpty { self = .unknown; return }
        guard !parts.contains(nil) else { return nil }
        let n = parts.compactMap { $0 }
        switch n.count {
        case 1 where (1800...2100).contains(n[0]): self = .year(n[0])
        case 2 where (1...12).contains(n[1]): self = .month(year: n[0], month: n[1])
        case 3 where (1...12).contains(n[1]) && (1...31).contains(n[2]): self = .day(year: n[0], month: n[1], day: n[2])
        default: return nil
        }
    }

    /// From the three date fields. The month may be a number, a month name or abbreviation
    /// (English, German, French or the Mac's language: "Dec", "Dezember", "déc."), or a season ("Summer", "Sommer").
    /// Returns nil when the fields don't make a valid date; all empty is `.unknown`.
    public init?(year: String, month: String, day: String) {
        let (y, m, d) = (year.trimmingCharacters(in: .whitespaces), month.trimmingCharacters(in: .whitespaces),
                         day.trimmingCharacters(in: .whitespaces))
        if y.isEmpty && m.isEmpty && d.isEmpty { self = .unknown; return }
        guard var yy = Int(y) else { return nil }
        // Two digits, as written on old photos: "96" is 1996, "05" 2005 (up to this year, then the 1900s).
        if y.count == 2 {
            let now = Calendar.current.component(.year, from: Date())
            yy += yy <= now % 100 ? now / 100 * 100 : (now / 100 - 1) * 100
        }
        guard (1800...2100).contains(yy) else { return nil }
        if m.isEmpty {
            guard d.isEmpty else { return nil }
            self = .year(yy)
            return
        }
        switch PhotoDate.parseMonth(m) {
        case .season(let s)?:
            guard d.isEmpty else { return nil }
            self = .season(year: yy, s)
        case .month(let mm)?:
            if d.isEmpty { self = .month(year: yy, month: mm); return }
            guard let dd = Int(d), let days = Calendar(identifier: .gregorian)
                .range(of: .day, in: .month, for: DateComponents(calendar: Calendar(identifier: .gregorian), year: yy, month: mm).date!),
                days.contains(dd) else { return nil }
            self = .day(year: yy, month: mm, day: dd)
        case nil:
            return nil
        }
    }

    enum MonthField: Equatable { case month(Int), season(Season) }

    static func parseMonth(_ text: String) -> MonthField? {
        if let n = Int(text) { return (1...12).contains(n) ? .month(n) : nil }
        let key = normalise(text)
        guard key.count >= 3 else { return nil }
        if let s = Season.names.first(where: { normalise($0.key) == key })?.value { return .season(s) }
        // Full names and abbreviations; a prefix of 3+ letters of a full name also counts ("Sept", "Dez").
        for locale in ["en", "de", "fr", Locale.current.identifier] {
            let f = DateFormatter()
            f.locale = Locale(identifier: locale)
            for (i, names) in zip(f.monthSymbols.indices, zip(f.monthSymbols, f.shortMonthSymbols)) {
                let full = normalise(names.0), short = normalise(names.1)
                if key == full || key == short || full.hasPrefix(key) { return .month(i + 1) }
            }
        }
        return nil
    }

    /// Lower case, no dots, no accents ("Déc." → "dec", "März" → "marz").
    static func normalise(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive], locale: nil).filter { $0.isLetter }
    }

    /// The full date written to the file, at 12:00 local time.
    /// Month only → the 15th; season → the 15th of its middle month; year only → 1 July; unknown → the scan date.
    public func filled(scanDate: Date = Date()) -> DateComponents {
        switch self {
        case let .day(y, m, d): DateComponents(year: y, month: m, day: d, hour: 12)
        case let .month(y, m): DateComponents(year: y, month: m, day: 15, hour: 12)
        case let .season(y, s): DateComponents(year: y, month: s.middleMonth, day: 15, hour: 12)
        case let .year(y): DateComponents(year: y, month: 7, day: 1, hour: 12)
        case .unknown:
            Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: scanDate)
        }
    }

    public var keywords: [String] {
        switch self {
        case .day: []
        case .month: ["date-approx", "date-month"]
        case let .season(_, s): ["date-approx", "date-season", s.rawValue]
        case .year: ["date-approx", "date-year"]
        case .unknown: ["date-unknown"]
        }
    }

    /// EXIF format, "YYYY:MM:DD HH:MM:SS", read by Photos as local time.
    /// A known `time` replaces 12:00 (ignored when the date is unknown: then it's the scan time).
    public func exifString(scanDate: Date = Date(), time: PhotoTime? = nil) -> String {
        var c = filled(scanDate: scanDate)
        if let time, self != .unknown { c.hour = time.hour; c.minute = time.minute; c.second = 0 }
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", c.year!, c.month!, c.day!, c.hour ?? 12, c.minute ?? 0, c.second ?? 0)
    }
}

/// Time of day a photo was taken, if known (from the photo's own date stamp, for example).
public struct PhotoTime: Sendable, Equatable {
    public let hour: Int
    public let minute: Int

    public init?(hour: Int, minute: Int = 0) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// Parses "14:30", "14.30", "1430", "14", "9", and "2 pm" / "2:30pm". Empty text is nil.
    public init?(_ text: String) {
        var t = text.lowercased().replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }
        var pm: Bool?
        if t.hasSuffix("pm") { pm = true; t.removeLast(2) } else if t.hasSuffix("am") { pm = false; t.removeLast(2) }
        if t.hasSuffix("h") || t.hasSuffix("uhr") { t = String(t.prefix { $0.isNumber || $0 == ":" || $0 == "." }) }
        let parts = t.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        var h: Int?, m = 0
        switch parts.count {
        case 1 where parts[0].count <= 2: h = Int(parts[0])
        case 1 where parts[0].count == 4: h = Int(parts[0].prefix(2)); m = Int(parts[0].suffix(2)) ?? -1
        case 2 where parts[1].count == 2: h = Int(parts[0]); m = Int(parts[1]) ?? -1
        default: return nil
        }
        guard var hour = h else { return nil }
        if let pm {
            guard (1...12).contains(hour) else { return nil }
            hour = pm ? (hour % 12) + 12 : hour % 12
        }
        self.init(hour: hour, minute: m)
    }

    /// "14:30"
    public var text: String { String(format: "%02d:%02d", hour, minute) }
}

/// Where a photo was taken: a place name (for showing) and its coordinates (written as GPS).
public struct PhotoLocation: Sendable, Equatable, Hashable, Codable {
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name; self.latitude = latitude; self.longitude = longitude
    }

    var gpsProperties: [CFString: Any] {
        [kCGImagePropertyGPSLatitude: abs(latitude), kCGImagePropertyGPSLatitudeRef: latitude >= 0 ? "N" : "S",
         kCGImagePropertyGPSLongitude: abs(longitude), kCGImagePropertyGPSLongitudeRef: longitude >= 0 ? "E" : "W"]
    }
}

/// Text that goes into the file for Photos to pick up on import
/// (tested: add-only PhotoKit keeps IPTC caption, keywords, title and EXIF date).
public struct PhotoMetadata: Sendable, Equatable {
    public var date: PhotoDate
    public var caption: String
    public var keywords: [String]
    public var title: String?
    /// Used with any known date; without one the scan time is written anyway.
    public var time: PhotoTime?
    /// Written as EXIF GPS, which Photos shows on its map.
    public var location: PhotoLocation?

    public init(date: PhotoDate = .unknown, time: PhotoTime? = nil, location: PhotoLocation? = nil,
                caption: String = "", keywords: [String] = [], title: String? = nil) {
        self.date = date
        self.time = time
        self.location = location
        self.caption = caption
        self.keywords = keywords
        self.title = title
    }

    /// Keywords as written: always `scanned`, plus the date keywords, plus the caller's, without repeats.
    public var allKeywords: [String] {
        var seen = Set<String>()
        return (["scanned"] + date.keywords + keywords).filter { seen.insert($0).inserted }
    }

    /// ImageIO properties: IPTC caption/keywords/title (mirrored to XMP by ImageIO) and EXIF date.
    func imageProperties(scanDate: Date = Date()) -> [CFString: Any] {
        var iptc: [CFString: Any] = [kCGImagePropertyIPTCKeywords: allKeywords]
        if !caption.isEmpty { iptc[kCGImagePropertyIPTCCaptionAbstract] = caption }
        if let title, !title.isEmpty { iptc[kCGImagePropertyIPTCObjectName] = title }
        let exifDate = date.exifString(scanDate: scanDate, time: time)
        var tiff: [CFString: Any] = [kCGImagePropertyTIFFSoftware: "open_scanner"]
        if !caption.isEmpty { tiff[kCGImagePropertyTIFFImageDescription] = caption }
        if let location {
            iptc[kCGImagePropertyIPTCSubLocation] = location.name
        }
        var props: [CFString: Any] = [
            kCGImagePropertyIPTCDictionary: iptc,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: exifDate,
                kCGImagePropertyExifDateTimeDigitized: exifDate,
            ],
            kCGImagePropertyTIFFDictionary: tiff,
        ]
        if let location { props[kCGImagePropertyGPSDictionary] = location.gpsProperties }
        return props
    }
}
