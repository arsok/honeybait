import Foundation
import XCTest
@testable import HoneybaitCore

final class RenameManagementTests: XCTestCase, @unchecked Sendable {
    func testRenameAndDeletePreserveHistoryAndSeed() async throws {
        // Given
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalID: String
        do {
            let store = try Store(root: root, folder: root.appendingPathComponent("secrets"))
            try await store.seedDefaults()
            let file = try await store.files()[0]
            originalID = file.id
            let origin = Origin(executable: "/test/reader", pid: 50, pidVersion: 2, signingID: "example.reader", teamID: "EXAMPLETEA", cdhash: String(repeating: "a", count: 40), platform: false, flags: 1)
            let event = try await store.record(AccessRecord(honeypot: file.id, origin: origin, time: .now))
            XCTAssertNotNil(event)
            let contents = try await store.decoys().first { $0.id == file.id }?.contents
            // When
            try await store.rename(file.id, to: "renamed.txt")
            // Then
            let snapshot = try await store.snapshot()
            let renamed = try XCTUnwrap(snapshot.pots.first { $0.id == file.id })
            XCTAssertEqual(renamed.name, "renamed.txt")
            XCTAssertFalse(renamed.paused)
            XCTAssertEqual(snapshot.events.first?.path, file.path)
            let served = try await store.decoys().first { $0.name == "renamed.txt" }
            XCTAssertNotNil(contents)
            XCTAssertEqual(served?.contents, contents)
            // When
            let next = try await store.record(AccessRecord(honeypot: renamed.id, origin: origin, time: .now))
            // Then
            XCTAssertEqual(next?.activity.fileID, originalID)
            // When
            try await store.deleteHoneypot(renamed.id)
            // Then
            let after = try await store.snapshot()
            XCTAssertFalse(after.pots.contains { $0.id == originalID })
            XCTAssertEqual(after.events.count, 2)
        }
        // When
        let reopened = try Store(root: root, folder: root.appendingPathComponent("secrets"))
        try await reopened.seedDefaults()
        // Then
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(snapshot.pots.count, 14)
        XCTAssertEqual(snapshot.events.count, 2)
    }
}
