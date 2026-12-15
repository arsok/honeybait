import Foundation
import XCTest
@testable import HoneybaitCore

final class SeedLocationTests: XCTestCase, @unchecked Sendable {
    func testDeferredSeedAndCollision() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("store"), secrets = base.appendingPathComponent("secrets")
        let store = try Store(root: root, seedDirectory: secrets)
        // When
        let issues = try await store.bootstrap(seed: false)
        // Then
        XCTAssertTrue(issues.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secrets.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("honeybait").path))
        let before = try await store.files()
        XCTAssertTrue(before.isEmpty)
        // Given
        try FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: false)
        let existing = secrets.appendingPathComponent(Catalog.names[0])
        try Data("existing".utf8).write(to: existing)
        // When
        let seeded = try await store.seedDefaults()
        // Then
        XCTAssertTrue(seeded.isEmpty)
        let files = try await store.files()
        XCTAssertEqual(files.count, Catalog.names.count)
        XCTAssertEqual(Set(files.map(\.name)), Set(Catalog.names.dropFirst()).union(["id_ed25519_new.backup"]))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names).union(["id_ed25519_new.backup"]))
        XCTAssertTrue(files.allSatisfy { URL(fileURLWithPath: $0.path).deletingLastPathComponent().path == secrets.path })
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing".utf8))
        // When
        let again = try await store.seedDefaults()
        // Then
        XCTAssertTrue(again.isEmpty)
        let unchanged = try await store.files()
        XCTAssertEqual(files, unchanged)
    }

    func testExistingInstallRemainsUnchanged() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("store"), secrets = base.appendingPathComponent("secrets")
        let original: [Pot]
        do {
            let old = try Store(root: root, seedDirectory: root.appendingPathComponent("honeybait"))
            let failures = try await old.bootstrap()
            XCTAssertTrue(failures.isEmpty)
            original = try await old.files()
        }
        // When
        let store = try Store(root: root, seedDirectory: secrets)
        let recovery = try await store.bootstrap(seed: false)
        let seeded = try await store.seedDefaults()
        let after = try await store.files()
        // Then
        XCTAssertTrue(recovery.isEmpty)
        XCTAssertTrue(seeded.isEmpty)
        XCTAssertEqual(after, original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secrets.path))
        XCTAssertTrue(original.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testManualAddDoesNotOverwriteExistingFile() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("store"), secrets = base.appendingPathComponent("secrets")
        let store = try Store(root: root, seedDirectory: secrets)
        try await store.prepareSeedDirectory()
        let path = secrets.appendingPathComponent(Catalog.names[0])
        let original = Data("existing contents".utf8)
        try original.write(to: path)
        do {
            // When
            _ = try await store.add(template: Catalog.names[0], url: path)
            XCTFail("An existing file must never be overwritten or adopted")
        } catch {
            // Then
            XCTAssertEqual(try Data(contentsOf: path), original)
        }
        let files = try await store.files()
        XCTAssertTrue(files.isEmpty)
    }
    func testRepairPlacesAMissingDefaultAgainButNotADeletedOne() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let secrets = base.appendingPathComponent("secrets")
        let store = try Store(root: base.appendingPathComponent("store"), seedDirectory: secrets)
        _ = try await store.bootstrap()
        let third = try await store.files()[2]
        try FileManager.default.removeItem(at: URL(fileURLWithPath: third.path))
        // When
        let issues = try await store.repairHoneypots()
        // Then
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let repaired = try await store.files()
        XCTAssertEqual(Set(repaired.map(\.name)), Set(Catalog.names))
        XCTAssertTrue(repaired.allSatisfy { $0.state == .watching })
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names))
        // When
        try await store.deleteHoneypot(third.id)
        _ = try await store.repairHoneypots()
        _ = try await store.seedDefaults()
        // Then
        let after = try await store.files()
        XCTAssertFalse(after.contains { $0.id == third.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: third.path))
    }

    func testExplicitCustomRenameSurvivesRepair() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let secrets = base.appendingPathComponent("secrets")
        let store = try Store(root: base.appendingPathComponent("store"), seedDirectory: secrets)
        _ = try await store.bootstrap()
        let file = try await store.files()[0]
        try await store.rename(file.id, to: "id_ed25519-2.backup")
        // When
        _ = try await store.repairHoneypots()
        // Then
        let files = try await store.files()
        XCTAssertEqual(files.first { $0.id == file.id }?.name, "id_ed25519-2.backup")
    }

}
