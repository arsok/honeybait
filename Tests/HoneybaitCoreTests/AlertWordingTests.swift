import XCTest
@testable import HoneybaitCore

final class AlertWordingTests: XCTestCase {
    private func event(_ category: HoneybaitCore.Category, origin: Origin) -> Activity {
        Activity(id: "e", fileID: "f", path: "/Users/a/secrets/aws-credentials.txt",
                 origin: origin, first: .now, time: .now, count: 1, category: category)
    }
    private let cat = Origin(executable: "/bin/cat", pid: 7, pidVersion: nil, signingID: "com.apple.cat",
                             teamID: "", cdhash: "ab", platform: true, flags: 0)

    func testUnexpectedAccessNamesTheProcessInTheCalloutOnly() {
        // Given
        let e = event(.unexpected, origin: cat)
        // When
        let title = AlertWording.title(.unexpected)
        let notification = AlertWording.notification(.unexpected)
        let callout = AlertWording.callout(e)
        // Then
        XCTAssertEqual(title, "Unexpected honeypot access")
        XCTAssertEqual(notification, "A monitored file was opened for reading. Open Activity for details.")
        XCTAssertEqual(callout, "cat opened aws-credentials.txt.")
    }

    func testBlockedAccessSaysMacOSStoppedIt() {
        // Given
        let named = event(.blocked, origin: cat), unnamed = event(.blocked, origin: .unknown)
        // When
        let title = AlertWording.title(.blocked)
        let notification = AlertWording.notification(.blocked)
        let callout = AlertWording.callout(named), namelessCallout = AlertWording.callout(unnamed)
        // Then
        XCTAssertEqual(title, "macOS blocked honeypot access")
        XCTAssertEqual(notification, "macOS stopped a process from accessing a monitored file. Open Activity for details.")
        XCTAssertEqual(callout, "macOS stopped cat from accessing aws-credentials.txt.")
        XCTAssertEqual(namelessCallout, "macOS stopped a process from accessing aws-credentials.txt.")
    }

    func testAttemptsSayWhatTheProcessTried() {
        // Given
        let named = event(.delete, origin: cat), unnamed = event(.rename, origin: .unknown)
        // When
        let title = AlertWording.title(.delete)
        let notification = AlertWording.notification(.change)
        let callout = AlertWording.callout(named), namelessCallout = AlertWording.callout(unnamed)
        // Then
        XCTAssertEqual(title, "Attempt to delete a honeypot")
        XCTAssertEqual(notification, "A process tried to change a monitored file. Open Activity for details.")
        XCTAssertEqual(callout, "cat tried to delete aws-credentials.txt.")
        XCTAssertEqual(namelessCallout, "A process tried to rename aws-credentials.txt.")
    }

    func testOnlyExpectedProcessesAndListingsStaySilent() {
        // Given
        let alerting: [HoneybaitCore.Category] = [.unexpected, .blocked, .change, .rename, .delete]
        let quiet: [HoneybaitCore.Category] = [.trusted, .background, .listing]
        // When
        let alerts = alerting.map(\.alerts), silences = quiet.map(\.alerts)
        let blockedName = HoneybaitCore.Category.blocked.displayName, unexpectedName = HoneybaitCore.Category.unexpected.displayName
        // Then
        XCTAssertEqual(alerts, [true, true, true, true, true])
        XCTAssertEqual(silences, [false, false, false])
        XCTAssertEqual(blockedName, "Blocked access")
        XCTAssertEqual(unexpectedName, "Unexpected access")
    }
}

final class EmptyActivityWordingTests: XCTestCase {
    func testSaysHowHoneybaitWorks() {
        // Given
        let many = 4, one = 1
        // When
        let manySteps = EmptyActivityWording.steps(monitored: many)
        let oneStep = EmptyActivityWording.steps(monitored: one)
        // Then
        XCTAssertEqual(manySteps,
                       ["honeybait placed 4 fake secret files on this Mac;",
                        "Nothing you use should ever open them;",
                        "If a process does, you get an alert and see it here."])
        XCTAssertEqual(oneStep,
                       ["honeybait placed 1 fake secret file on this Mac;",
                        "Nothing you use should ever open it;",
                        "If a process does, you get an alert and see it here."])
    }
}
