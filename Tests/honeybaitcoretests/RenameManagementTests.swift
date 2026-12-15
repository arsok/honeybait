import Foundation
import XCTest
@testable import honeybaitcore

final class RenameManagementTests: XCTestCase, @unchecked Sendable {
    func testRenameAndDeletePreserveHistoryAndSeed() async throws {
        // Given
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalID: String
        do {
            let store = try Store(root: root, seedDirectory: root.appendingPathComponent("secrets"))
            let failures = try await store.bootstrap()
            XCTAssertTrue(failures.isEmpty)
            let file = try await store.files()[0]
            originalID = file.id
            let origin = Origin(executable: "/test/reader", pid: 50, pidVersion: 2, signingID: "example.reader", teamID: "EXAMPLETEA", cdhash: String(repeating: "a", count: 40), platform: false, flags: 1)
            let event = try await store.record(OpenRecord(key: file.key, openedPath: file.path, origin: origin, flags: 1, time: .now))
            XCTAssertNotNil(event)
            let bytes = try Data(contentsOf: URL(fileURLWithPath: file.path))
            // When
            try await store.rename(file.id, to: "renamed.txt")
            // Then
            let snapshot = try await store.snapshot()
            let renamed = try XCTUnwrap(snapshot.pots.first { $0.id == file.id })
            XCTAssertEqual(renamed.key, file.key)
            XCTAssertEqual(renamed.name, "renamed.txt")
            XCTAssertEqual(renamed.state, .watching)
            XCTAssertEqual(snapshot.events.first?.path, file.path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: renamed.path)), bytes)
            // When
            let next = try await store.record(OpenRecord(key: renamed.key, openedPath: renamed.path, origin: origin, flags: 1, time: .now))
            // Then
            XCTAssertEqual(next?.activity.fileID, originalID)
            // When
            try await store.deleteHoneypot(renamed.id)
            // Then
            let after = try await store.snapshot()
            XCTAssertFalse(after.pots.contains { $0.id == originalID })
            XCTAssertEqual(after.events.count, 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
        }
        // When
        let reopened = try Store(root: root, seedDirectory: root.appendingPathComponent("secrets"))
        let failures = try await reopened.bootstrap()
        // Then
        XCTAssertTrue(failures.isEmpty)
        let snapshot = try await reopened.snapshot()
        XCTAssertEqual(snapshot.pots.count, 14)
        XCTAssertEqual(snapshot.events.count, 2)
    }

    func testRenameRejectsReplacementAndDeletePreservesIt() async throws {
        // Given
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(root: root, seedDirectory: root.appendingPathComponent("secrets"))
        _ = try await store.bootstrap()
        let files = try await store.files()
        let file = files[0], other = files[1]
        let bytes = try Data(contentsOf: URL(fileURLWithPath: other.path))
        // When
        do { try await store.rename(file.id, to: other.name); XCTFail("Expected collision") } catch {}
        // Then
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: other.path)), bytes)
        // Given
        let url = URL(fileURLWithPath: file.path)
        try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("moved"))
        try Data("replacement".utf8).write(to: url)
        // When
        do { try await store.rename(file.id, to: "new.txt"); XCTFail("Expected identity rejection") } catch {}
        try await store.deleteHoneypot(file.id)
        // Then
        let remaining = try await store.files()
        XCTAssertFalse(remaining.contains { $0.id == file.id })
        XCTAssertEqual(try Data(contentsOf: url), Data("replacement".utf8))
    }
}
