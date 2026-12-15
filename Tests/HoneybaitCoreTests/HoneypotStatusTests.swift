import XCTest
import Foundation
@testable import HoneybaitCore
import CFileSafety

final class HoneypotStatusTests: XCTestCase {
    private func makeStore() throws -> (Store, URL, URL) {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let secrets = base.appendingPathComponent("secrets")
        return (try Store(root: base.appendingPathComponent("store"), seedDirectory: secrets), base, secrets)
    }

    func testReplacedHoneypotIsReleasedWithoutTouchingAnyFile() async throws {
        // Given
        let (store, base, secrets) = try makeStore()
        _ = try await store.bootstrap()
        let file = try await store.files()[0]
        let url = URL(fileURLWithPath: file.path), original = base.appendingPathComponent("original")
        let decoy = try Data(contentsOf: url)
        try FileManager.default.moveItem(at: url, to: original)
        let replacement = Data("edited".utf8)
        try replacement.write(to: url)
        // When
        let before = try await store.files()
        // Then
        XCTAssertEqual(before.first { $0.id == file.id }?.state, .replaced)
        // When
        let released = try await store.releaseReplaced()
        // Then
        XCTAssertEqual(released, 1)
        let remaining = try await store.files()
        XCTAssertFalse(remaining.contains { $0.id == file.id })
        XCTAssertEqual(remaining.count, Catalog.names.count - 1)
        XCTAssertFalse(remaining.contains { $0.state == .replaced })
        XCTAssertEqual(try Data(contentsOf: url), replacement)
        XCTAssertEqual(try Data(contentsOf: original), decoy)
        // When
        let issues = try await store.seedDefaults()
        // Then
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let alternative = try XCTUnwrap(Catalog.alternatives(for: file.name).first)
        let placed = try await store.files()
        XCTAssertTrue(placed.contains { $0.name == alternative && $0.state == .watching })
        XCTAssertEqual(placed.count, Catalog.names.count)
        XCTAssertEqual(try Data(contentsOf: url), replacement)
        XCTAssertEqual(try Data(contentsOf: original), decoy)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names).union([alternative]))
        let recreatable = try await store.recreatableCount()
        XCTAssertEqual(recreatable, 0)
    }

    func testRecreatePlacesDeletedDefaultsBesideUserFiles() async throws {
        // Given
        let (store, _, secrets) = try makeStore()
        _ = try await store.bootstrap()
        let files = try await store.files()
        let deleted = files[0], absent = files[1]
        try await store.deleteHoneypot(deleted.id)
        try FileManager.default.removeItem(atPath: absent.path)
        // When
        let deletedOnly = try await store.recreatableCount()
        _ = try await store.seedDefaults()
        let stillDeleted = try await store.files()
        // Then
        XCTAssertEqual(deletedOnly, 1)
        XCTAssertFalse(stillDeleted.contains { $0.path == deleted.path })
        // Given
        let mine = Data("my own file".utf8)
        try mine.write(to: URL(fileURLWithPath: deleted.path))
        // When
        let offered = try await store.recreatableCount()
        let issues = try await store.recreateDefaults()
        // Then
        XCTAssertEqual(offered, 1)
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: deleted.path)), mine)
        let alternative = try XCTUnwrap(Catalog.alternatives(for: deleted.name).first)
        let repaired = try await store.files()
        XCTAssertEqual(repaired.first { $0.id == absent.id }?.state, .watching)
        XCTAssertFalse(repaired.contains { $0.path == deleted.path })
        XCTAssertTrue(repaired.contains { $0.name == alternative && $0.state == .watching })
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names).union([alternative]))
        let none = try await store.recreatableCount()
        XCTAssertEqual(none, 0)
    }

    func testStagedObjectKeepsTheReplacedRecordForRecovery() async throws {
        // Given
        let (store, _, _) = try makeStore()
        _ = try await store.bootstrap()
        let file = try await store.files()[0]
        let url = URL(fileURLWithPath: file.path)
        try FileManager.default.removeItem(at: url)
        try Data("other".utf8).write(to: url)
        let stage = url.deletingLastPathComponent().appendingPathComponent(".honeybait-" + file.id)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        // When
        let released = try await store.releaseReplaced()
        // Then
        XCTAssertEqual(released, 0)
        let kept = try await store.files()
        XCTAssertTrue(kept.contains { $0.id == file.id })
        try FileManager.default.removeItem(at: stage)
    }

    func testStatusNeverShowsReplacedAndWaitsForTheMonitor() {
        // Given
        let unlisted: [FileState] = [.missing, .replaced, .unavailable]
        // When
        let active = HoneypotPresentation.status(.watching, confirmed: true)
        let starting = HoneypotPresentation.status(.watching, confirmed: false)
        let turnedOff = HoneypotPresentation.status(.paused, confirmed: false)
        let paused = HoneypotPresentation.status(.watching, confirmed: true, monitoringPaused: true)
        let turnedOffWhilePaused = HoneypotPresentation.status(.paused, confirmed: true, monitoringPaused: true)
        // Then
        XCTAssertEqual(active.title, "Active")
        XCTAssertEqual(starting.title, "Starting…")
        XCTAssertEqual(turnedOff.title, "Inactive")
        XCTAssertEqual(paused.title, "Inactive")
        XCTAssertEqual(paused.symbol, "pause.circle")
        XCTAssertEqual(paused.help, "Monitoring is paused. Resume to monitor this honeypot.")
        XCTAssertEqual(turnedOffWhilePaused.help, "Turned off. Choose Turn Honeypot On to monitor it.")
        XCTAssertNil(active.help)
        XCTAssertTrue(HoneypotPresentation.isListed(.watching))
        XCTAssertTrue(HoneypotPresentation.isListed(.paused))
        for state in unlisted {
            XCTAssertFalse(HoneypotPresentation.isListed(state))
        }
        for state in [FileState.watching, .paused] + unlisted {
            for confirmed in [true, false] {
                XCTAssertNotEqual(HoneypotPresentation.status(state, confirmed: confirmed).title, "Replaced")
            }
        }
    }

    func testDefaultsReturnOnLaunchUnlessDeletedFromApp() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("store"), secrets = base.appendingPathComponent("secrets")
        let files: [Pot]
        do {
            let store = try Store(root: root, seedDirectory: secrets)
            _ = try await store.bootstrap()
            files = try await store.files()
            let db = try Database(root.appendingPathComponent("honeybait.sqlite").path)
            try db.rows("DELETE FROM files WHERE id=?", [.text(files[0].id)])
            try FileManager.default.removeItem(atPath: files[0].path)
            try FileManager.default.removeItem(atPath: files[1].path)
            try await store.deleteHoneypot(files[2].id)
            // When
            let issues = try await store.seedDefaults()
            // Then
            XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
            let after = try await store.files()
            XCTAssertTrue(after.contains { $0.path == files[0].path && $0.state == .watching })
            XCTAssertTrue(after.contains { $0.id == files[1].id && $0.state == .watching })
            XCTAssertFalse(after.contains { $0.path == files[2].path })
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names).subtracting([files[2].name]))
        }
        // When
        let reopened = try Store(root: root, seedDirectory: secrets)
        _ = try await reopened.bootstrap(seed: false)
        _ = try await reopened.seedDefaults()
        let still = try await reopened.files()
        let offered = try await reopened.recreatableCount()
        // Then
        XCTAssertFalse(still.contains { $0.path == files[2].path })
        XCTAssertEqual(offered, 1)
        // When
        _ = try await reopened.recreateDefaults()
        // Then
        let restored = try await reopened.files()
        XCTAssertTrue(restored.contains { $0.path == files[2].path })
        let none = try await reopened.recreatableCount()
        XCTAssertEqual(none, 0)
    }

    private func identity(_ url: URL) throws -> honeybait_identity {
        var raw = honeybait_identity()
        XCTAssertEqual(honeybait_identity_at(url.deletingLastPathComponent().path, url.lastPathComponent, &raw), 0)
        return raw
    }

    func testUserFilesAtDefaultNamesGetFreeLegitimateNames() async throws {
        // Given
        let (store, _, secrets) = try makeStore()
        try FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: true)
        let env = secrets.appendingPathComponent(Catalog.names[10])
        let theirs = Data("an older file\n".utf8)
        try theirs.write(to: env)
        let firstChoice = secrets.appendingPathComponent(".env-new.backup")
        try theirs.write(to: firstChoice)
        let folder = secrets.appendingPathComponent(Catalog.names[1])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = secrets.appendingPathComponent(Catalog.names[2])
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent")
        let before = try identity(env)
        // When
        let issues = try await store.bootstrap()
        // Then
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let files = try await store.files()
        XCTAssertEqual(files.count, Catalog.names.count)
        XCTAssertTrue(files.allSatisfy { $0.state == .watching })
        let names = Set(files.map(\.name))
        XCTAssertTrue(names.contains(".env_new.backup"))
        XCTAssertTrue(names.contains("id_rsa_new.old"))
        XCTAssertTrue(names.contains("id_ecdsa_new.bak"))
        XCTAssertFalse(names.contains(Catalog.names[10]))
        XCTAssertEqual(try Data(contentsOf: env), theirs)
        XCTAssertEqual(honeybait_same(try identity(env), before), 1)
        XCTAssertEqual(try Data(contentsOf: firstChoice), theirs)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "/nonexistent")
        for name in names.subtracting(Catalog.names) {
            let canonical = try XCTUnwrap(Catalog.names.first { Catalog.alternatives(for: $0).contains(name) })
            XCTAssertEqual(name.filter(\.isNumber), canonical.filter(\.isNumber), name)
        }
        // When
        _ = try await store.seedDefaults()
        // Then
        let again = try await store.files()
        XCTAssertEqual(again, files)
    }

    func testOldHoneybaitDecoysAreWatchedAgainInPlace() async throws {
        // Given
        let (store, base, secrets) = try makeStore()
        _ = try await store.bootstrap()
        let original = try await store.files()
        let bytes = try original.map { try Data(contentsOf: URL(fileURLWithPath: $0.path)) }
        let db = try Database(base.appendingPathComponent("store/honeybait.sqlite").path)
        try db.rows("DELETE FROM files")
        // When
        let empty = try await store.files()
        let issues = try await store.seedDefaults()
        // Then
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let taken = try await store.files()
        XCTAssertEqual(taken.count, Catalog.names.count)
        XCTAssertTrue(taken.allSatisfy { $0.state == .watching })
        for (file, content) in zip(original, bytes) {
            let again = try XCTUnwrap(taken.first { $0.path == file.path })
            XCTAssertEqual(again.key, file.key, file.name)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file.path)), content)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: secrets.path)), Set(Catalog.names))
    }

    func testWithoutHistoryOnlyDistinctiveDecoysAreTakenBack() async throws {
        // Given
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let secrets = base.appendingPathComponent("secrets")
        let original: [Pot]
        do {
            let old = try Store(root: base.appendingPathComponent("old"), seedDirectory: secrets)
            _ = try await old.bootstrap()
            original = try await old.files()
        }
        let generic: Set<String> = [Catalog.names[6], Catalog.names[8], Catalog.names[9], Catalog.names[11], Catalog.names[12]]
        // When
        let store = try Store(root: base.appendingPathComponent("new"), seedDirectory: secrets)
        let issues = try await store.bootstrap()
        // Then
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let files = try await store.files()
        XCTAssertEqual(files.count, Catalog.names.count)
        for file in original {
            let content = try Data(contentsOf: URL(fileURLWithPath: file.path))
            let kind = Catalog.provenance(of: content, for: file.name)
            XCTAssertNotNil(kind, file.name)
            if generic.contains(file.name) {
                XCTAssertEqual(kind, .generic)
                XCTAssertFalse(files.contains { $0.path == file.path }, file.name)
                let alternative = try XCTUnwrap(Catalog.alternatives(for: file.name).first)
                XCTAssertTrue(files.contains { $0.name == alternative }, file.name)
            } else {
                XCTAssertEqual(kind, .distinctive)
                XCTAssertEqual(files.first { $0.path == file.path }?.key, file.key, file.name)
            }
        }
    }

    func testLookalikesAreNeverTakenOver() async throws {
        // Given
        let (store, base, _) = try makeStore()
        _ = try await store.bootstrap()
        let files = try await store.files()
        let db = try Database(base.appendingPathComponent("store/honeybait.sqlite").path)
        try db.rows("DELETE FROM files")
        let fm = FileManager.default
        let readable = URL(fileURLWithPath: files[0].path)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: readable.path)
        let edited = URL(fileURLWithPath: files[3].path)
        var bytes = try Data(contentsOf: edited); bytes[bytes.count / 2] ^= 1
        try fm.removeItem(at: edited)
        XCTAssertTrue(fm.createFile(atPath: edited.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
        let linked = URL(fileURLWithPath: files[4].path)
        try fm.linkItem(at: linked, to: base.appendingPathComponent("second-link"))
        let symlinked = URL(fileURLWithPath: files[5].path)
        try fm.moveItem(at: symlinked, to: base.appendingPathComponent("target"))
        try fm.createSymbolicLink(at: symlinked, withDestinationURL: base.appendingPathComponent("target"))
        let grown = URL(fileURLWithPath: files[7].path)
        let handle = try FileHandle(forWritingTo: grown); try handle.seekToEnd(); try handle.write(contentsOf: Data("x".utf8)); try handle.close()
        let snapshots = try [readable, edited, linked, grown].map { try Data(contentsOf: $0) }
        // When
        let issues = try await store.seedDefaults()
        // Then
        XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
        let after = try await store.files()
        for index in [0, 3, 4, 5, 7] {
            let name = Catalog.names.first { files[index].name == $0 }!
            XCTAssertFalse(after.contains { $0.path == files[index].path }, name)
            XCTAssertTrue(after.contains { $0.name == Catalog.alternatives(for: name)[0] }, name)
        }
        XCTAssertEqual(try [readable, edited, linked, grown].map { try Data(contentsOf: $0) }, snapshots)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: symlinked.path), base.appendingPathComponent("target").path)
        XCTAssertEqual(after.count, Catalog.names.count)
    }

    func testEveryTemplateIsRecognisedAndAlternativesHaveNoNumbers() throws {
        // Given
        let phrase = try Catalog.content(Catalog.names[11], token: "")
        var words = String(decoding: phrase, as: UTF8.self).dropLast().split(separator: " ").map(String.init)
        let last = try XCTUnwrap(RecoveryPhrase.words.firstIndex(of: words[11]))
        words[11] = RecoveryPhrase.words[last ^ 1]
        let brokenChecksum = Data((words.joined(separator: " ") + "\n").utf8)
        for name in Catalog.names {
            // When
            let bytes = try Catalog.content(name, token: UUID().uuidString)
            var changed = bytes; changed.append(contentsOf: Data(" ".utf8))
            let alternatives = Catalog.alternatives(for: name)
            // Then
            XCTAssertNotNil(Catalog.provenance(of: bytes, for: name), name)
            XCTAssertNil(Catalog.provenance(of: changed, for: name), name)
            XCTAssertNil(Catalog.provenance(of: bytes, for: Catalog.names.first { $0 != name }!), name)
            XCTAssertGreaterThanOrEqual(alternatives.count, 20, name)
            XCTAssertEqual(Set(alternatives).count, alternatives.count, name)
            for alternative in alternatives {
                XCTAssertEqual(alternative.filter(\.isNumber), name.filter(\.isNumber), alternative)
                XCTAssertFalse(alternative.contains("/"))
            }
        }
        // When
        let env = Catalog.alternatives(for: ".env.backup"), rsa = Catalog.alternatives(for: "id_rsa.old")
        let login = Catalog.alternatives(for: "Login Data.backup.sqlite")
        let wallet = Catalog.alternatives(for: "wallet-private-key.export.txt")
        let brokenProvenance = Catalog.provenance(of: brokenChecksum, for: Catalog.names[11])
        // Then
        XCTAssertEqual(Array(env.prefix(4)), [".env-new.backup", ".env_new.backup", ".env-temp.backup", ".env_temp.backup"])
        XCTAssertEqual(rsa.first, "id_rsa_new.old")
        XCTAssertFalse(rsa.contains("id_rsa_old.old"))
        XCTAssertEqual(login.first, "Login Data new.backup.sqlite")
        XCTAssertEqual(wallet.first, "wallet-private-key-new.export.txt")
        XCTAssertNil(brokenProvenance)
    }
}
