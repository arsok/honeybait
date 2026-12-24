import XCTest
import Foundation
@testable import HoneybaitCore

final class BlockedAccessTests: XCTestCase {
    private let folder = "/Users/a/secrets"
    private let sandbox = "/System/Library/Extensions/Sandbox.kext/Contents/MacOS/Sandbox"

    private func entry(_ message: String, pid: Int = 0, image: String = "/kernel", sender: String? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["processID": pid, "processImagePath": image,
                                                    "senderImagePath": sender ?? sandbox, "eventMessage": message] as [String: Any])
    }

    func testLinesArriveWholeAndAnOversizedOneIsDropped() {
        // Given
        var lines = Lines(limit: 8)
        var found = [Data]()
        // When
        for byte in ("one\n" + String(repeating: "x", count: 20) + "\n12345678\n\nrest").utf8 {
            lines.feed(Data([byte])) { found.append($0) }
        }
        // Then
        XCTAssertEqual(found, [Data("one".utf8), Data("12345678".utf8), Data()])
    }

    func testReadsTheProcessAndTheFileFromTheKernelsLine() throws {
        // Given
        let files = ["id_rsa.old", "Login Data.backup.sqlite"]
        let spaced = "System Policy: Google Chrome (GPU)(812) deny(1) file-read-data /Users/a/secrets/Login Data.backup.sqlite"
        let whole = "System Policy: ls(77) deny(1) file-read-data /Users/a/secrets"
        let deleted = "System Policy: rm(78) deny(1) file-write-unlink /Users/a/secrets/id_rsa.old"
        // When
        let file = BlockedAccess.parse(try entry(spaced), folder: folder, files: files)
        let listing = BlockedAccess.parse(try entry(whole), folder: folder, files: files)
        let delete = BlockedAccess.parse(try entry(deleted), folder: folder, files: files)
        // Then
        XCTAssertEqual(file?.process?.name, "Google Chrome (GPU)")
        XCTAssertEqual(file?.process?.pid, 812)
        XCTAssertEqual(file?.file, "Login Data.backup.sqlite")
        XCTAssertEqual(listing?.process?.name, "ls")
        XCTAssertEqual(listing?.file, "")
        XCTAssertEqual(delete?.process?.name, "rm")
        XCTAssertEqual(delete?.file, "id_rsa.old")
    }

    func testIgnoresOtherSendersPathsAndOperations() throws {
        // Given
        let line = "System Policy: cat(42) deny(1) file-read-data /Users/a/secrets/id_rsa.old"
        let others = [try entry(line, pid: 42), try entry(line, image: "/tmp/kernel"), try entry(line, sender: "/tmp/Sandbox"),
                      try entry("note " + line), try entry(line + ".txt"),
                      try entry(line.replacingOccurrences(of: "read-data", with: "read-metadata")),
                      try entry(line.replacingOccurrences(of: "/Users/a", with: "/Volumes/Users/a")),
                      Data("Filtering the log data".utf8)]
        for other in others {
            // When
            let read = BlockedAccess.parse(other, folder: folder, files: ["id_rsa.old"])
            // Then
            XCTAssertNil(read, String(decoding: other, as: UTF8.self))
        }
    }

    func testAmbiguousLineNamesNoProcess() throws {
        // Given
        let copied = "System Policy: cat(42) deny(1) file-read-data /tmp/x(9) deny(1) file-read-data /Users/a/secrets/id_rsa.old"
        let noPID = "System Policy: cat deny(1) file-read-data /Users/a/secrets/id_rsa.old"
        for message in [copied, noPID] {
            // When
            let read = BlockedAccess.parse(try entry(message), folder: folder, files: ["id_rsa.old"])
            // Then
            XCTAssertEqual(read, BlockedAccess(process: nil, file: "id_rsa.old"))
        }
    }

    func testPredicateEscapesTheFolder() {
        // Given
        let odd = "/Users/a\"b\\c/secrets"
        // When
        let predicate = BlockedAccess.predicate(folder: odd)
        // Then
        XCTAssertTrue(predicate.contains(#"file-read-data /Users/a\"b\\c/secrets""#), predicate)
    }
}
