import XCTest
@testable import HoneybaitCore

final class HoneypotStatusTests: XCTestCase {
    func testStatusWaitsForTheMonitor() {
        // Given
        let pausedHelp = "Monitoring is paused. Resume to monitor this honeypot."
        let offHelp = "Turned off. Choose Turn Honeypot On to monitor it."
        // When
        let active = HoneypotPresentation.status(turnedOff: false, confirmed: true)
        let starting = HoneypotPresentation.status(turnedOff: false, confirmed: false)
        let turnedOff = HoneypotPresentation.status(turnedOff: true, confirmed: false)
        let paused = HoneypotPresentation.status(turnedOff: false, confirmed: true, monitoringPaused: true)
        let turnedOffWhilePaused = HoneypotPresentation.status(turnedOff: true, confirmed: true, monitoringPaused: true)
        // Then
        XCTAssertEqual(active.title, "Active")
        XCTAssertEqual(starting.title, "Starting…")
        XCTAssertEqual(turnedOff.title, "Inactive")
        XCTAssertEqual(paused.title, "Inactive")
        XCTAssertEqual(paused.symbol, "pause.circle")
        XCTAssertEqual(paused.help, pausedHelp)
        XCTAssertEqual(turnedOffWhilePaused.help, offHelp)
        XCTAssertNil(active.help)
    }
    func testSSHKeysComeFirstThenTypes() {
        // Given
        let names = ["notes.txt", ".env.production", "wallet-passwords-backup.txt", "server-private.key", "id_work",
                     "credentials", ".env", "wallet-keystore.backup.json", "id_ed25519", "Budget.txt"]
        let pots = names.map { Pot(id: $0, path: "/Users/example/secrets/" + $0, paused: false) }
        // When
        let ordered = HoneypotPresentation.ordered(pots).map(\.name)
        // Then
        XCTAssertEqual(ordered, ["id_ed25519", "id_work", "server-private.key", "wallet-keystore.backup.json",
                                 "wallet-passwords-backup.txt", ".env", ".env.production", "credentials", "Budget.txt", "notes.txt"])
    }
}
