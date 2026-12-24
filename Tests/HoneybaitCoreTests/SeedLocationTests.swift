import Foundation
import XCTest
@testable import HoneybaitCore

final class SeedLocationTests: XCTestCase, @unchecked Sendable {
    private func makeStore() throws -> Store {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return try Store(root: base.appendingPathComponent("store"), folder: base.appendingPathComponent("secrets"))
    }

    func testFolderNamesStartWithSecretsAndNeverRepeat() {
        // Given
        let names = Catalog.folderNames
        // When
        let first = Array(names.prefix(9))
        // Then
        XCTAssertEqual(first, ["secrets", "my-secrets", "my_secrets", "secrets-my", "secrets_my",
                               "my--secrets", "my__secrets", "secrets--my", "secrets__my"])
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(names.map(\.utf8.count).max(), 255)
    }

    func testUsedFolderStaysAfterRestart() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        func open() throws -> Store {
            try Store(root: base.appendingPathComponent("store"), folder: base.appendingPathComponent("secrets"))
        }
        do {
            // When
            let store = try open()
            try await store.seedDefaults()
            let same = try await store.use(folder: "secrets")
            let moved = try await store.use(folder: "my-secrets")
            let again = try await store.use(folder: "my-secrets")
            // Then
            XCTAssertFalse(same)
            XCTAssertTrue(moved)
            XCTAssertFalse(again)
        }
        // When
        let snapshot = try await open().snapshot()
        // Then
        let folder = base.appendingPathComponent("my-secrets").path
        XCTAssertEqual(snapshot.folder, folder)
        XCTAssertEqual(snapshot.pots.first?.path, folder + "/" + Catalog.names[0])
    }

    func testDefaultsReturnOnLaunchUnlessDeletedFromApp() async throws {
        // Given
        let store = try makeStore()
        try await store.seedDefaults()
        let files = try await store.files()
        try await store.rename(files[1].id, to: "renamed.old")
        try await store.deleteHoneypot(files[1].id)
        try await store.deleteHoneypot(files[2].id)
        // When
        try await store.seedDefaults()
        let after = try await store.files()
        let offered = try await store.recreatableCount()
        // Then
        XCTAssertEqual(after.map(\.name), Catalog.names.filter { ![files[1].name, files[2].name].contains($0) })
        XCTAssertEqual(offered, 2)
        // When
        try await store.recreateDefaults()
        let restored = try await store.files()
        let none = try await store.recreatableCount()
        // Then
        XCTAssertEqual(Set(restored.map(\.name)), Set(Catalog.names))
        XCTAssertEqual(none, 0)
    }

    func testRenamedDefaultIsNotAddedAgain() async throws {
        // Given
        let store = try makeStore()
        try await store.seedDefaults()
        let file = try await store.files()[0]
        try await store.rename(file.id, to: "id_ed25519-2.backup")
        // When
        try await store.seedDefaults()
        // Then
        let files = try await store.files()
        XCTAssertEqual(files.count, Catalog.names.count)
        XCTAssertEqual(files.first { $0.id == file.id }?.name, "id_ed25519-2.backup")
    }
}
