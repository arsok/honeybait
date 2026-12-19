import XCTest
@testable import HoneybaitCore

final class AlertWordingTests: XCTestCase {
    private func event(_ category: HoneybaitCore.Category, origin: Origin) -> Activity {
        Activity(id: "e", fileID: "f", path: "/Users/a/secrets/aws-credentials.txt",
                 openedPath: "/Users/a/secrets/aws-credentials.txt", origin: origin,
                 first: .now, time: .now, count: 1, category: category)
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
        let process = AlertWording.process(e)
        let note = AlertWording.tamperNote(.unexpected, placedAgain: true)
        // Then
        XCTAssertEqual(title, "Unexpected honeypot access")
        XCTAssertEqual(notification, "A monitored file was opened for reading. Open Activity for details.")
        XCTAssertEqual(callout, "cat opened aws-credentials.txt.")
        XCTAssertEqual(process, "cat")
        XCTAssertNil(note)
    }

    func testRemovalAndReplacementSayNoProcessIsKnown() {
        // Given
        let removed = event(.removed, origin: .unknown), replaced = event(.replaced, origin: .unknown)
        // When
        let removedTitle = AlertWording.title(.removed), replacedTitle = AlertWording.title(.replaced)
        let removedCallout = AlertWording.callout(removed), replacedCallout = AlertWording.callout(replaced)
        let removedNotification = AlertWording.notification(.removed)
        let replacedNotification = AlertWording.notification(.replaced)
        let removedProcess = AlertWording.process(removed), replacedProcess = AlertWording.process(replaced)
        let placedAgainNote = AlertWording.tamperNote(.removed, placedAgain: true)
        let removedNote = AlertWording.tamperNote(.removed, placedAgain: false)
        let replacedNote = AlertWording.tamperNote(.replaced, placedAgain: false)
        // Then
        XCTAssertEqual(removedTitle, "Honeypot removed")
        XCTAssertEqual(replacedTitle, "Honeypot replaced")
        XCTAssertEqual(removedCallout, "A process deleted or moved aws-credentials.txt.")
        XCTAssertEqual(replacedCallout, "A process replaced aws-credentials.txt.")
        XCTAssertEqual(removedNotification, "A process deleted or moved a honeypot. Open Activity for details.")
        XCTAssertEqual(replacedNotification, "A process replaced a honeypot with another file. Open Activity for details.")
        XCTAssertEqual(removedProcess, "Unknown")
        XCTAssertEqual(replacedProcess, "Unknown")
        XCTAssertEqual(placedAgainNote, "honeybait can't tell which process did this. It placed the honeypot again.")
        XCTAssertEqual(removedNote, "honeybait can't tell which process did this.")
        XCTAssertEqual(replacedNote, "honeybait can't tell which process did this. It left the new file alone.")
    }

    func testOnlyUnexpectedAccessAndTamperAlert() {
        // Given
        let alerting: [HoneybaitCore.Category] = [.unexpected, .removed, .replaced]
        let quiet: [HoneybaitCore.Category] = [.trusted, .background]
        // When
        let alerts = alerting.map(\.alerts), silences = quiet.map(\.alerts)
        let removedName = Category.removed.displayName, unexpectedName = Category.unexpected.displayName
        // Then
        XCTAssertEqual(alerts, [true, true, true])
        XCTAssertEqual(silences, [false, false])
        XCTAssertEqual(removedName, "Honeypot removed")
        XCTAssertEqual(unexpectedName, "Unexpected access")
    }
}

final class HoneypotFolderLineTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/a", isDirectory: true)

    func testDefaultFolderShowsNoLine() {
        // Given
        let secrets = Catalog.defaultDirectory(home: home)
        // When
        let line = HoneypotPresentation.folderLine("/Users/a/secrets/aws.txt", defaultFolder: secrets, home: home)
        // Then
        XCTAssertNil(line)
    }

    func testOtherFoldersShowWithATilde() {
        // Given
        let secrets = Catalog.defaultDirectory(home: home)
        func line(_ path: String) -> String? { HoneypotPresentation.folderLine(path, defaultFolder: secrets, home: home) }
        // When
        let nested = line("/Users/a/Documents/keys/old.pem")
        let atHome = line("/Users/a/old.pem")
        let volume = line("/Volumes/USB/key.pem")
        let sibling = line("/Users/ab/key.pem")
        // Then
        XCTAssertEqual(nested, "~/Documents/keys")
        XCTAssertEqual(atHome, "~")
        XCTAssertEqual(volume, "/Volumes/USB")
        XCTAssertEqual(sibling, "/Users/ab")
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
        XCTAssertEqual(EmptyActivityWording.title, "No unexpected honeypot access")
        XCTAssertEqual(manySteps,
                       ["honeybait placed 4 fake secret files on this Mac;",
                        "Nothing you use should ever open them;",
                        "If a process does, you get an alert and see it here."])
        XCTAssertEqual(oneStep,
                       ["honeybait placed 1 fake secret file on this Mac;",
                        "Nothing you use should ever open it;",
                        "If a process does, you get an alert and see it here."])
        XCTAssertEqual(EmptyActivityWording.test, "Test Alert")
        XCTAssertEqual(EmptyActivityWording.testing, "Testing…")
    }
}
