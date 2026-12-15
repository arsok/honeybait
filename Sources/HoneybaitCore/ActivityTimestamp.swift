import Foundation

/// Keeps the Time column narrow so all four columns fit; the inspector shows the full date.
public enum ActivityTimestamp {
    public static func compact(_ date: Date, now: Date = .now, locale: Locale = .autoupdatingCurrent,
                               calendar: Calendar = .autoupdatingCurrent,
                               timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .month(.abbreviated)
            .day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) {
            style = style.year()
        }
        return date.formatted(style.hour().minute().second())
    }
}
