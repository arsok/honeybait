import XCTest
@testable import HoneybaitCore

final class ActivityTimestampTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }
    private let event = Date(timeIntervalSince1970: 1_795_698_005)

    private func compact(_ date: Date, now: Date, locale: String) -> String {
        ActivityTimestamp.compact(date, now: now, locale: Locale(identifier: locale),
                                  calendar: calendar, timeZone: utc)
    }

    func testCurrentYearOmitsYearAndKeepsSeconds() {
        // Given
        let now = event.addingTimeInterval(3600)
        // When
        let us = compact(event, now: now, locale: "en_US")
        let gb = compact(event, now: now, locale: "en_GB")
        // Then
        XCTAssertTrue(us.contains("Nov"), us)
        XCTAssertTrue(us.contains("26"), us)
        XCTAssertTrue(us.contains("1:00:05"), us)
        XCTAssertFalse(us.contains("2026"), us)
        XCTAssertTrue(gb.contains("13:00:05"), gb)
        XCTAssertFalse(gb.contains("2026"), gb)
    }

    func testOtherYearIncludesYear() {
        // Given
        let nextYear = event.addingTimeInterval(86_400 * 60)
        // When
        let text = compact(event, now: nextYear, locale: "en_GB")
        // Then
        XCTAssertTrue(text.contains("2026"), text)
        XCTAssertTrue(text.contains("13:00:05"), text)
    }

    func testCompactIsShorterThanTheInspectorFormat() {
        // Given
        let now = event.addingTimeInterval(60)
        for locale in ["en_US", "en_GB", "de_DE", "ru_RU"] {
            var full = Date.FormatStyle(date: .abbreviated, time: .standard, locale: Locale(identifier: locale),
                                        calendar: calendar, timeZone: utc)
            full.timeZone = utc
            // When
            let compactText = compact(event, now: now, locale: locale)
            let fullText = event.formatted(full)
            // Then
            XCTAssertLessThan(compactText.count, fullText.count, "\(locale): \(compactText) vs \(fullText)")
            XCTAssertLessThanOrEqual(compactText.count, 20, "\(locale): \(compactText)")
        }
    }
}
