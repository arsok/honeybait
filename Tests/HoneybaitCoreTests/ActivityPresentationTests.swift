import XCTest
@testable import HoneybaitCore

final class ActivityPresentationTests: XCTestCase {
    func testFirstSelectionOpensInspectorAndTransientNilCannotCloseIt() {
        // Given
        var state = ActivityPresentation()
        // When
        state.select("first", currentExists: false)
        // Then
        XCTAssertEqual(state.selected, "first")
        XCTAssertTrue(state.inspector)
        // When
        let before = state
        state.select(nil, currentExists: true)
        // Then
        XCTAssertEqual(state, before)
    }
    func testChangingSelectionKeepsInspectorOpen() {
        // Given
        var state = ActivityPresentation()
        state.select("first", currentExists: false)
        // When
        state.select("second", currentExists: true)
        // Then
        XCTAssertEqual(state.selected, "second")
        XCTAssertTrue(state.inspector)
    }
    func testManualCloseStaysClosedUntilNewSelectionOrExplicitReveal() {
        // Given
        var state = ActivityPresentation()
        state.reveal("first")
        state.setInspector(false, currentExists: true)
        // When
        state.select("first", currentExists: true)
        // Then
        XCTAssertFalse(state.inspector)
        // When
        state.reveal("first")
        // Then
        XCTAssertTrue(state.inspector)
        // When
        state.setInspector(false, currentExists: true)
        state.select("second", currentExists: true)
        // Then
        XCTAssertTrue(state.inspector)
    }
    func testExpiredSelectionClosesInspectorWithoutStaleID() {
        // Given
        var state = ActivityPresentation()
        state.reveal("first")
        // When
        state.reconcile(currentExists: true)
        // Then
        XCTAssertTrue(state.inspector)
        // When
        state.reconcile(currentExists: false)
        // Then
        XCTAssertNil(state.selected)
        XCTAssertFalse(state.inspector)
        // When
        state.reveal("second")
        state.select(nil, currentExists: false)
        // Then
        XCTAssertNil(state.selected)
        XCTAssertFalse(state.inspector)
    }
    func testNoSelectionAndClear() {
        // Given
        var state = ActivityPresentation()
        // When
        state.setInspector(true, currentExists: false)
        // Then
        XCTAssertFalse(state.inspector)
        // When
        state.reveal("first")
        state.clear()
        // Then
        XCTAssertNil(state.selected)
        XCTAssertFalse(state.inspector)
    }
    func testEventFindsItsListedHoneypotByRecordThenByPath() {
        // Given
        func pot(_ id: String, _ path: String, paused: Bool = false) -> Pot { Pot(id: id, path: path, paused: paused) }
        let origin = Origin(executable: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", pid: 42,
                            pidVersion: nil, signingID: "com.apple.TextEdit", teamID: "", cdhash: "", platform: true, flags: 0)
        func event(_ fileID: String, _ path: String) -> Activity {
            Activity(id: "e-" + fileID, fileID: fileID, path: path, origin: origin,
                     first: .now, time: .now, count: 1, category: .unexpected)
        }
        let path = "/Users/me/secrets/wallet-private-key.export.txt"
        let renamed = pot("a", "/Users/me/secrets/renamed.txt")
        let placedAgain = pot("b", path)
        // When
        let byRecord = HoneypotPresentation.honeypot(for: event("a", path), in: [placedAgain, renamed])
        let byPath = HoneypotPresentation.honeypot(for: event("gone", path), in: [renamed, placedAgain])
        let pausedAtPath = HoneypotPresentation.honeypot(for: event("gone", path), in: [pot("p", path, paused: true)])
        let elsewhere = HoneypotPresentation.honeypot(for: event("gone", "/elsewhere.txt"), in: [renamed, placedAgain])
        // Then
        XCTAssertEqual(byRecord?.id, "a")
        XCTAssertEqual(byPath?.id, "b")
        XCTAssertEqual(pausedAtPath?.id, "p")
        XCTAssertNil(elsewhere)
    }
    func testOpenHistoryIsTheFilesUntrustedHistoryOnEveryRow() {
        // Given
        let origin = Origin(executable: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", pid: 42,
                            pidVersion: nil, signingID: "com.apple.TextEdit", teamID: "", cdhash: "", platform: true, flags: 0)
        let day: TimeInterval = 86_400
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ id: String, file: String = "a", path: String = "/s/wallet.txt", _ category: HoneybaitCore.Category,
                 first: TimeInterval, last: TimeInterval, count: Int = 1) -> Activity {
            Activity(id: id, fileID: file, path: path, origin: origin,
                     first: base.addingTimeInterval(first), time: base.addingTimeInterval(last), count: count, category: category)
        }
        let lastWeek = row("old", .unexpected, first: -7 * day, last: -7 * day + 1, count: 2)
        let system = row("mds", .background, first: -8 * day, last: 90)
        let trusted = row("trusted", .trusted, first: -9 * day, last: 100)
        let otherFile = row("other", file: "b", path: "/s/other.txt", .unexpected, first: -10 * day, last: -10 * day)
        let replaced = row("saved", file: "gone", .unexpected, first: -6 * day, last: -6 * day)
        let today = row("today", .unexpected, first: 60, last: 61)
        let older = row("older", .unexpected, first: -day, last: -day + 1, count: 3)
        let events = [today, system, trusted, older, replaced, lastWeek, otherFile]
        for selected in [today, older, lastWeek, replaced, system, trusted] {
            // When
            let history = OpenHistory(of: selected, in: events)
            // Then
            XCTAssertEqual(history.first, lastWeek.first)
            XCTAssertEqual(history.last, today.time)
            XCTAssertEqual(history.count, 1 + 3 + 1 + 2)
        }
        // Given
        let blocked = row("blocked", .blocked, first: 300, last: 301, count: 4)
        // When
        let blockedAlone = OpenHistory(of: blocked, in: events + [blocked])
        let withoutBlocked = OpenHistory(of: today, in: events + [blocked])
        // Then
        XCTAssertEqual(blockedAlone.count, 4)
        XCTAssertEqual(withoutBlocked.count, 7)
        // Given
        let new = row("new", .unexpected, first: 200, last: 201)
        let quiet = row("quiet", file: "c", path: "/s/quiet.txt", .background, first: 5, last: 6, count: 2)
        // When
        let notYetListed = OpenHistory(of: new, in: events)
        let alone = OpenHistory(of: quiet, in: events + [quiet])
        let other = OpenHistory(of: otherFile, in: events)
        // Then
        XCTAssertEqual(notYetListed.last, new.time)
        XCTAssertEqual(notYetListed.count, 8)
        XCTAssertEqual(alone.first, quiet.first)
        XCTAssertEqual(alone.last, quiet.time)
        XCTAssertEqual(alone.count, 2)
        XCTAssertEqual(other.count, 1)
    }
}
