import Foundation
import XCTest
@testable import HoneybaitCore

final class KeyLinksTests: XCTestCase {
    private let files = FileManager.default
    private var home = URL(fileURLWithPath: "/")
    private var ssh: String { home.path + "/.ssh" }
    private var folder: String { home.path + "/secrets" }
    private var monitored: Set<String> { [folder + "/id_ed25519", folder + "/id_rsa", folder + "/.env"] }

    override func setUpWithError() throws {
        home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(atPath: ssh, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try files.removeItem(at: home) }

    private func contents() throws -> [String] { try files.contentsOfDirectory(atPath: ssh).sorted() }

    func testMonitoredKeysGetLinksThatGoAwayWithThem() throws {
        // Given
        let key = folder + "/id_ed25519"
        // When
        let links = KeyLinks.update(home: home, folder: folder, monitored: monitored)
        let again = KeyLinks.update(home: home, folder: folder, monitored: monitored)
        // Then
        XCTAssertEqual(links, [key: ssh + "/id_ed25519_new", folder + "/id_rsa": ssh + "/id_rsa_new"])
        XCTAssertEqual(again, links)
        XCTAssertEqual(try contents(), ["id_ed25519_new", "id_rsa_new"])
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: ssh + "/id_ed25519_new"), key)
        // When
        let one = KeyLinks.update(home: home, folder: folder, monitored: [key])
        // Then
        XCTAssertEqual(one, [key: ssh + "/id_ed25519_new"])
        XCTAssertEqual(try contents(), ["id_ed25519_new"])
        // When
        let none = KeyLinks.update(home: home, folder: folder, monitored: [])
        // Then
        XCTAssertEqual(none, [:])
        XCTAssertEqual(try contents(), [])
    }

    func testTakenNamesStayUntouched() throws {
        // Given
        let own = Data("own key".utf8)
        for name in ["id_ed25519_new", "id_ed25519_work.pub"] {
            XCTAssertTrue(files.createFile(atPath: ssh + "/" + name, contents: own))
        }
        try files.createSymbolicLink(atPath: ssh + "/id_rsa_new", withDestinationPath: home.path + "/usb/id_rsa")
        let before = try contents()
        // When
        let links = KeyLinks.update(home: home, folder: folder, monitored: monitored)
        // Then
        XCTAssertEqual(Set(links.values), [ssh + "/id_ed25519_github", ssh + "/id_rsa_work"])
        // When
        _ = KeyLinks.update(home: home, folder: folder, monitored: [])
        // Then
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(files.contents(atPath: ssh + "/id_ed25519_new"), own)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: ssh + "/id_rsa_new"), home.path + "/usb/id_rsa")
    }

    func testNoLinksWhenEveryNameIsTaken() throws {
        // Given
        for ending in KeyLinks.endings {
            XCTAssertTrue(files.createFile(atPath: ssh + "/id_rsa" + ending, contents: Data()))
        }
        // When
        let links = KeyLinks.update(home: home, folder: folder, monitored: [folder + "/id_rsa"])
        // Then
        XCTAssertEqual(links, [:])
        XCTAssertEqual(try contents().count, KeyLinks.endings.count)
    }

    func testMissingOrLinkedFolderStaysAsItIs() throws {
        // Given
        let elsewhere = home.path + "/dotfiles"
        try files.moveItem(atPath: ssh, toPath: elsewhere)
        // When
        let missing = KeyLinks.update(home: home, folder: folder, monitored: monitored)
        // Then
        XCTAssertEqual(missing, [:])
        XCTAssertFalse(files.fileExists(atPath: ssh))
        // When
        try files.createSymbolicLink(atPath: ssh, withDestinationPath: elsewhere)
        let linked = KeyLinks.update(home: home, folder: folder, monitored: monitored)
        // Then
        XCTAssertEqual(linked, [:])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: elsewhere), [])
    }
}
