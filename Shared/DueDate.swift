import Foundation

/// Kalendertag ohne Uhrzeit ("yyyy-MM-dd"). Google Tasks speichert nur das Datum.
struct DayDate: Hashable, Comparable, Codable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year; self.month = month; self.day = day
    }

    /// Aus "yyyy-MM-dd" oder einem RFC-3339-Zeitstempel ("2026-12-01T00:00:00.000Z").
    init?(string: String) {
        let parts = string.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    init(date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!)
    }

    init?(components c: DateComponents) {
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        self.init(year: y, month: m, day: d)
    }

    static var today: DayDate { DayDate(date: Date()) }

    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Format, das die Google Tasks API für `due` erwartet (Uhrzeit wird von Google verworfen).
    var googleRFC3339: String { description + "T00:00:00.000Z" }

    func date(minutes: Int? = nil, calendar: Calendar = .current) -> Date {
        var c = DateComponents(year: year, month: month, day: day)
        if let minutes { c.hour = minutes / 60; c.minute = minutes % 60 } else { c.hour = 0 }
        return calendar.date(from: c) ?? Date()
    }

    func adding(days: Int, calendar: Calendar = .current) -> DayDate {
        DayDate(date: calendar.date(byAdding: .day, value: days, to: date(calendar: calendar))!, calendar: calendar)
    }

    static func < (a: DayDate, b: DayDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

enum RFC3339 {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        return withFraction.date(from: s) ?? plain.date(from: s)
    }

    static func string(_ d: Date) -> String { withFraction.string(from: d) }
}

extension Int {
    /// Minuten seit Mitternacht als "HH:mm".
    var timeOfDayString: String { String(format: "%02d:%02d", self / 60, self % 60) }
}
