import Foundation
import XCTest
@testable import honeybaitcore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private struct Source {
    var pid: Int32 = 50
    var version: UInt32? = 2
    var hash = String(repeating: "a", count: 40)
    var path = "/Applications/Reader.app/Contents/MacOS/Reader"
    var signer = "org.example.reader", team = "EXAMPLETEA", platform = false
    var cs: UInt32 = 1
    func event(_ file: Pot, _ flags: Int32 = 1, at time: Date = .now, alias: String? = nil) -> OpenRecord {
        OpenRecord(key: file.key, openedPath: alias ?? file.path,
                   origin: Origin(executable: path, pid: pid, pidVersion: version, signingID: signer,
                       teamID: team, cdhash: hash, platform: platform, flags: cs), flags: flags, time: time)
    }
}
final class StoreTests: XCTestCase, @unchecked Sendable {
    private func root() throws -> URL {
        let r = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: r) }
        return r
    }
    private func open(_ root: URL, system: Set<SystemIdentity> = [],
                      verifySigner: (@Sendable (Origin) -> Bool)? = nil) async throws -> Store {
        let store = try Store(root: root, systemIdentities: system, seedDirectory: root.appendingPathComponent("secrets"),
                              verifySigner: verifySigner)
        let failures = try await store.bootstrap()
        XCTAssertEqual(failures, [])
        return store
    }
    func testClearActivityKeepsFilesAndTrustAndRejectsOldQueuedEvents() async throws {
        // Given
        let r = try root(), t = Date.now.addingTimeInterval(1)
        var other = Source(); other.hash = String(repeating: "b", count: 40)
        do {
            let s = try await open(r), file = try await s.files()[0]
            let first = try await s.record(Source().event(file, at: t))!
            let second = try await s.record(other.event(file, at: t))!
            try await s.trust(event: first.activity.id)
            let before = try await s.snapshot()
            // When
            try await s.clearActivity(now: t.addingTimeInterval(1))
            let after = try await s.snapshot()
            let notify = try await s.shouldNotify(second.activity)
            let late = try await s.record(other.event(file, at: t.addingTimeInterval(0.5)))
            // Then
            XCTAssertTrue(after.events.isEmpty)
            XCTAssertEqual(after.pots, before.pots)
            XCTAssertEqual(after.rules, before.rules)
            XCTAssertEqual(after.paused, before.paused)
            XCTAssertFalse(notify)
            XCTAssertNil(late)
        }
        // When
        let restarted = try await open(r), file = try await restarted.files()[0]
        let stale = try await restarted.record(other.event(file, at: t.addingTimeInterval(0.9)))
        let fresh = try await restarted.record(other.event(file, at: t.addingTimeInterval(2)))
        let snapshot = try await restarted.snapshot()
        // Then
        XCTAssertNil(stale)
        XCTAssertEqual(fresh?.notify, true)
        XCTAssertEqual(snapshot.events.count, 1)
    }
    func testOpenFindsItsHoneypotByIdentityValueNotSavedText() async throws {
        // Given
        let r = try root(), file: Pot
        do { let s = try await open(r); file = try await s.files()[0] }
        let k = file.key
        let reordered = "{ \"seconds\": \(k.seconds), \"owner\": \(k.owner), \"nanos\": \(k.nanos), \"inode\": \(k.inode) }"
        do {
            let db = try Database(r.appendingPathComponent("honeybait.sqlite").path)
            try db.rows("UPDATE files SET identity=? WHERE id=?", [.text(reordered), .text(file.id)])
        }
        // When
        let s = try await open(r)
        let recorded = try await s.record(Source().event(file, at: Date.now.addingTimeInterval(1)))
        // Then
        XCTAssertEqual(recorded?.activity.fileID, file.id)
        XCTAssertEqual(recorded?.notify, true)
    }
    func testAlertsAfterEveryHoneypotChange() async throws {
        // Given
        let r = try root(), elsewhere = r.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        var t = Date.now.addingTimeInterval(1), pid: Int32 = 100
        func opened(_ s: Store, _ file: Pot) async throws -> Recorded? {
            t = t.addingTimeInterval(20); pid += 1
            var source = Source(); source.pid = pid
            return try await s.record(source.event(file, at: t))
        }
        let renamed: Pot, recreated: Pot
        do {
            let s = try await open(r)
            let seeded = try await s.files()[0]
            // When
            let seededAlert = try await opened(s, seeded)
            let added = try await s.add(template: Catalog.names[0], url: elsewhere.appendingPathComponent("keys.pem"))
            let addedAlert = try await opened(s, added)
            try await s.rename(added.id, to: "renamed.pem")
            let afterRename = try await s.files()
            renamed = try XCTUnwrap(afterRename.first { $0.id == added.id })
            let renamedAlert = try await opened(s, renamed)
            // Then
            XCTAssertEqual(seededAlert?.notify, true)
            XCTAssertEqual(addedAlert?.notify, true)
            XCTAssertEqual(renamed.key, added.key)
            XCTAssertEqual(renamed.name, "renamed.pem")
            XCTAssertEqual(renamedAlert?.notify, true)
            // When
            try await s.setWatching(renamed.id, active: false)
            let offAlert = try await opened(s, renamed)
            try await s.setWatching(renamed.id, active: true)
            let onAlert = try await opened(s, renamed)
            try await s.setPaused(true)
            let pausedAlert = try await opened(s, renamed)
            try await s.setPaused(false)
            let resumedAlert = try await opened(s, renamed)
            // Then
            XCTAssertNil(offAlert)
            XCTAssertEqual(onAlert?.notify, true)
            XCTAssertNil(pausedAlert)
            XCTAssertEqual(resumedAlert?.notify, true)
            // When
            try await s.deleteHoneypot(seeded.id)
            let deletedAlert = try await opened(s, seeded)
            let issues = try await s.recreateDefaults()
            let afterRecreate = try await s.files()
            recreated = try XCTUnwrap(afterRecreate.first { $0.name == seeded.name })
            let recreatedAlert = try await opened(s, recreated)
            // Then
            XCTAssertNil(deletedAlert)
            XCTAssertEqual(issues, [])
            XCTAssertEqual(recreatedAlert?.notify, true)
        }
        // When
        let s = try await open(r)
        let renamedAgain = try await opened(s, renamed)
        let recreatedAgain = try await opened(s, recreated)
        // Then
        XCTAssertEqual(renamedAgain?.notify, true)
        XCTAssertEqual(recreatedAgain?.notify, true)
    }
    func testCleanSeedAndTombstoneAcrossRestart() async throws {
        // Given
        let r = try root()
        do {
            // When
            let s = try await open(r)
            let files = try await s.files()
            let paths = try FileManager.default.contentsOfDirectory(atPath: s.seedDirectory.path)
            let sqlite = files.first { $0.name.hasSuffix("sqlite") }!
            // Then
            XCTAssertEqual(files.count, 15); XCTAssertEqual(Set(files.map(\.name)), Set(Catalog.names))
            XCTAssertEqual(Set(paths), Set(Catalog.names))
            XCTAssertTrue(try Data(contentsOf: URL(fileURLWithPath: sqlite.path)).starts(with: Data("SQLite format 3\0".utf8)))
            for f in files {
                let attrs = try FileManager.default.attributesOfItem(atPath: f.path)
                XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            }
            // When
            let file = files[0]
            try await s.deleteHoneypot(file.id)
        }
        let next = try await open(r)
        let files = try await next.files()
        // Then
        XCTAssertEqual(files.count, 14)
    }
    func testAtMostFiftyHoneypotsAreOn() async throws {
        // Given
        let r = try root(), s = try await open(r)
        let folder = r.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var added: [Pot] = []
        var refusal: String?
        // When
        for n in 0...Store.activeLimit {
            do { added.append(try await s.add(template: Catalog.names[0], url: folder.appendingPathComponent("pot-\(n).backup"))) }
            catch { refusal = error.localizedDescription; break }
        }
        let on = try await s.files().filter { !$0.paused }.count
        // Then
        XCTAssertEqual(Store.activeLimit, 50)
        XCTAssertEqual(on, Store.activeLimit)
        XCTAssertEqual(refusal, "You can monitor up to 50 honeypots at once. Turn one off to add another.")
        // When
        let first = try XCTUnwrap(added.first)
        try await s.setWatching(first.id, active: false)
        _ = try await s.add(template: Catalog.names[0], url: folder.appendingPathComponent("after-off.backup"))
        // Then
        do { try await s.setWatching(first.id, active: true); XCTFail("Expected the limit") } catch {}
    }
    func testExclusiveConflictAndSymlink() async throws {
        // Given
        let r = try root(), s = try await open(r)
        let url = r.appendingPathComponent("private.txt"), bytes = Data("original".utf8)
        try bytes.write(to: url)
        let link = r.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        // When
        for target in [url, link] {
            do { _ = try await s.add(template: Catalog.names[0], url: target); XCTFail("Expected conflict") } catch {}
        }
        // Then
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
    func testReplacementRenameAliasAndHistoryPreserved() async throws {
        // Given
        let r = try root(), store = try await open(r), file = try await store.files()[0]
        let url = URL(fileURLWithPath: file.path), alias = r.appendingPathComponent("hardlink")
        try FileManager.default.linkItem(at: url, to: alias)
        // When
        let observed = try await store.record(Source().event(file, alias: alias.path))
        try FileManager.default.moveItem(at: url, to: r.appendingPathComponent("moved"))
        let missing = try await store.record(Source().event(file))
        let other = Data("keep this replacement".utf8); try other.write(to: url)
        try await store.setWatching(file.id, active: false)
        let suppressed = try await store.record(Source().event(file))
        try await store.deleteHoneypot(file.id)
        let list = try await store.snapshot()
        // Then
        XCTAssertEqual(observed?.activity.openedPath, alias.path)
        XCTAssertNil(missing)
        XCTAssertNil(suppressed)
        XCTAssertEqual(try Data(contentsOf: url), other)
        XCTAssertEqual(list.events.count, 1)
    }
    func testEditorRereadJoinsItsRowButNeverAcrossResume() async throws {
        // Given
        let s = try await open(root()), file = try await s.files()[0], t = Date.now
        let source = Source()
        // When
        let first = try await s.record(source.event(file, at: t))
        let reread = try await s.record(source.event(file, at: t.addingTimeInterval(2.5)))
        let again = try await s.record(source.event(file, at: t.addingTimeInterval(11)))
        let later = try await s.record(source.event(file, at: t.addingTimeInterval(22)))
        try await s.setPaused(true, now: t.addingTimeInterval(23)); try await s.setPaused(false, now: t.addingTimeInterval(24))
        let resumed = try await s.record(source.event(file, at: t.addingTimeInterval(25)))
        try await s.setWatching(file.id, active: false, now: t.addingTimeInterval(26))
        try await s.setWatching(file.id, active: true, now: t.addingTimeInterval(27))
        let rewatched = try await s.record(source.event(file, at: t.addingTimeInterval(28)))
        let list = try await s.snapshot()
        // Then
        XCTAssertEqual(first?.notify, true); XCTAssertEqual(reread?.activity.count, 2); XCTAssertEqual(reread?.notify, false)
        XCTAssertEqual(again?.activity.count, 3); XCTAssertEqual(again?.notify, false)
        XCTAssertEqual(later?.activity.count, 1); XCTAssertEqual(later?.notify, true)
        XCTAssertEqual(resumed?.activity.count, 1); XCTAssertEqual(resumed?.notify, true)
        XCTAssertEqual(rewatched?.activity.count, 1); XCTAssertEqual(rewatched?.notify, true)
        XCTAssertEqual(list.events.count, 4)
    }
    func testReadBitsPausesQueuedOldOpenAndRepeatInstance() async throws {
        // Given
        let s = try await open(root()), file = try await s.files()[0], t = Date.now
        var source = Source()
        // When
        let writeOnly = try await s.record(source.event(file, 2, at: t))
        let first = try await s.record(source.event(file, at: t))
        let repeatOpen = try await s.record(source.event(file, 3, at: t.addingTimeInterval(0.3)))
        source.version = 3
        let reused = try await s.record(source.event(file, at: t.addingTimeInterval(0.5)))
        try await s.setWatching(file.id, active: false, now: t.addingTimeInterval(1))
        let stopped = try await s.record(source.event(file, at: t.addingTimeInterval(2)))
        try await s.setPaused(true, now: t.addingTimeInterval(2)); try await s.setWatching(file.id, active: true, now: t.addingTimeInterval(3))
        let global = try await s.record(source.event(file, at: t.addingTimeInterval(4)))
        try await s.setPaused(false, now: t.addingTimeInterval(5))
        let late = try await s.record(source.event(file, at: t.addingTimeInterval(4)))
        let resumed = try await s.record(source.event(file, at: t.addingTimeInterval(6)))
        // Then
        XCTAssertNil(writeOnly)
        XCTAssertEqual(first?.notify, true); XCTAssertEqual(repeatOpen?.activity.count, 2); XCTAssertEqual(repeatOpen?.notify, false)
        XCTAssertEqual(reused?.activity.count, 1)
        XCTAssertNil(stopped)
        XCTAssertNil(global)
        XCTAssertNil(late)
        XCTAssertEqual(resumed?.notify, true)
    }
    func testTrustPersistsAcrossPIDsButChangesInvalidateIt() async throws {
        // Given
        let r = try root()
        var source = Source()
        do {
            let s = try await open(r), file = try await s.files()[0]
            let first = try await s.record(source.event(file))!
            // When
            try await s.trust(event: first.activity.id)
            let stillNotify = try await s.shouldNotify(first.activity)
            // Then
            XCTAssertFalse(stillNotify)
        }
        // When
        let s = try await open(r), file = try await s.files()[0]
        source.pid = 995; source.version = 64
        let trusted = try await s.record(source.event(file))
        source.hash = String(repeating: "b", count: 40)
        let changed = try await s.record(source.event(file))
        source.cs = 3
        let adhoc = try await s.record(source.event(file))!
        // Then
        XCTAssertEqual(trusted?.activity.category, .trusted); XCTAssertEqual(trusted?.notify, false)
        XCTAssertEqual(changed?.notify, true)
        XCTAssertNil(adhoc.activity.origin.trustKey)
        let observedKey = try XCTUnwrap(adhoc.activity.origin.ruleKey)
        XCTAssertTrue(observedKey.hasPrefix("4#path"))
        XCTAssertTrue(observedKey.contains(String(repeating: "b", count: 40)))
        // When
        try await s.trust(event: adhoc.activity.id)
        let rules = try await s.snapshot().rules
        source.pid = 996
        let observedAgain = try await s.record(source.event(file))
        source.cs = 1; source.pid = 997
        let verifiedB = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(Set(rules.map(\.id)).count, 2)
        XCTAssertTrue(rules.contains { $0.id == observedKey })
        XCTAssertEqual(observedAgain?.activity.category, .trusted)
        XCTAssertEqual(verifiedB?.activity.category, .unexpected)
        // When
        for rule in rules { try await s.revoke(rule.id) }
        source.cs = 1; source.hash = String(repeating: "a", count: 40); source.pid = 998
        let revoked = try await s.record(source.event(file))
        source.cs = 3; source.hash = String(repeating: "b", count: 40); source.pid = 999
        let observedRevoked = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(revoked?.activity.category, .unexpected)
        XCTAssertEqual(observedRevoked?.activity.category, .unexpected)
    }
    func testTrustFollowsSignedUpdatesOfTheSameApp() async throws {
        // Given
        let r = try root()
        let update = String(repeating: "b", count: 40), forged = String(repeating: "c", count: 40)
        let checked = LockedOrigins()
        let verify: @Sendable (Origin) -> Bool = { origin in
            checked.append(origin)
            return origin.cdhash == update
        }
        var source = Source()
        do {
            let s = try await open(r, verifySigner: verify), file = try await s.files()[0]
            let first = try await s.record(source.event(file))!
            // When
            try await s.trust(event: first.activity.id)
            let rules = try await s.snapshot().rules
            // Then
            XCTAssertEqual(rules.map(\.id), [first.activity.origin.signerKey])
            XCTAssertEqual(first.activity.origin.signerKey, "6#signer4#team10#EXAMPLETEA18#org.example.reader6#Reader")
        }
        // When
        let s = try await open(r, verifySigner: verify), file = try await s.files()[0]
        source.pid = 60
        let same = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(same?.activity.category, .trusted)
        XCTAssertTrue(checked.all.isEmpty)
        // When
        source.hash = update; source.pid = 61
        let updated = try await s.record(source.event(file))
        source.pid = 62
        let again = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(updated?.activity.category, .trusted)
        XCTAssertEqual(again?.activity.category, .trusted)
        XCTAssertEqual(checked.all.map(\.cdhash), [update])
        // When
        source.path = "/Users/Shared/Reader.app/Contents/MacOS/Reader"; source.pid = 63
        let moved = try await s.record(source.event(file))
        source.hash = forged; source.pid = 64
        let unconfirmed = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(moved?.activity.category, .trusted)
        XCTAssertEqual(unconfirmed?.notify, true)
        // Given
        source.hash = update
        for change in 0..<3 {
            var other = source; other.pid = 70 + Int32(change)
            if change == 0 { other.team = "OTHERTEAM1" }
            if change == 1 { other.signer = "org.example.other" }
            if change == 2 { other.path = "/Applications/Reader.app/Contents/MacOS/Helper" }
            // When
            let alert = try await s.record(other.event(file))
            // Then
            XCTAssertEqual(alert?.notify, true)
        }
        // When
        source.cs = 3; source.pid = 80
        let adhoc = try await s.record(source.event(file))
        for rule in try await s.snapshot().rules { try await s.revoke(rule.id) }
        source.cs = 1; source.pid = 81
        let revoked = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(adhoc?.notify, true)
        XCTAssertEqual(revoked?.notify, true)
    }
    func testQuickLookExcludedOnlyForVerifiedIdentity() async throws {
        // Given
        let path = "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent"
        let identity = SystemIdentity(executable: path, signingID: "com.apple.quicklook.ThumbnailsAgent", cdhash: String(repeating: "a", count: 40))
        let r = try root()
        var source = Source()
        source.path = path; source.signer = identity.signingID; source.platform = true; source.team = ""
        do {
            let old = try await open(r)
            let file = try await old.files()[0]
            let recorded = try await old.record(source.event(file))
            XCTAssertNotNil(recorded)
        }
        var variants = [Source]()
        var impostor = source; impostor.path = "/tmp/com.apple.quicklook.ThumbnailsAgent"; variants.append(impostor)
        impostor = source; impostor.hash = String(repeating: "b", count: 40); variants.append(impostor)
        impostor = source; impostor.platform = false; variants.append(impostor)
        // When
        let s = try await open(r, system: [identity])
        let file = try await s.files()[0]
        let excluded = try await s.record(source.event(file))
        let history = try await s.snapshot()
        // Then
        XCTAssertNil(excluded)
        XCTAssertTrue(history.events.isEmpty)
        XCTAssertEqual(Category.background.displayName, "System event")
        XCTAssertEqual(Category(rawValue: "System process"), .background)
        XCTAssertEqual(Category.unexpected.displayName, "Unexpected access")
        XCTAssertEqual(Category(rawValue: "Unexpected open"), .unexpected)
        for variant in variants {
            // When
            let recorded = try await s.record(variant.event(file))
            // Then
            XCTAssertEqual(recorded?.activity.category, .unexpected)
            XCTAssertEqual(recorded?.notify, true)
        }
    }
    func testTextThumbnailExtensionExcludedOnlyForVerifiedIdentity() async throws {
        // Given
        let path = "/System/Library/ExtensionKit/Extensions/TextThumbnailExtension.appex/Contents/MacOS/TextThumbnailExtension"
        let identity = SystemIdentity(executable: path, signingID: "com.apple.quicklook.thumbnail.TextExtension", cdhash: String(repeating: "a", count: 40))
        let s = try await open(try root(), system: [identity])
        let file = try await s.files()[0]
        var source = Source()
        source.path = path; source.signer = identity.signingID; source.platform = true; source.team = ""
        var variants = [Source]()
        var impostor = source; impostor.path = "/tmp/TextThumbnailExtension"; variants.append(impostor)
        impostor = source; impostor.hash = String(repeating: "b", count: 40); variants.append(impostor)
        impostor = source; impostor.platform = false; variants.append(impostor)
        // When
        let excluded = try await s.record(source.event(file))
        let history = try await s.snapshot()
        // Then
        XCTAssertNil(excluded)
        XCTAssertTrue(history.events.isEmpty)
        for variant in variants {
            // When
            let recorded = try await s.record(variant.event(file))
            // Then
            XCTAssertEqual(recorded?.activity.category, .unexpected)
            XCTAssertEqual(recorded?.notify, true)
        }
    }
    func testScopedPlatformExclusionAndUnknownPIDVersion() async throws {
        // Given
        let identity = SystemIdentity(executable: "/usr/sbin/filecoordinationd", signingID: "fixture.apple.signer", cdhash: String(repeating: "a", count: 40))
        let s = try await open(root(), system: [identity]), file = try await s.files()[0]
        var source = Source()
        source.path = "/usr/sbin/filecoordinationd"; source.signer = identity.signingID
        source.platform = true; source.team = ""; source.version = nil
        // When
        let system = try await s.record(source.event(file))
        source.path = "/tmp/filecoordinationd"
        let mimic = try await s.record(source.event(file))
        let repeatUnknown = try await s.record(source.event(file))
        // Then
        XCTAssertEqual(system?.activity.category, .background); XCTAssertEqual(system?.notify, false)
        XCTAssertEqual(mimic?.notify, true)
        XCTAssertEqual(repeatUnknown?.activity.count, 1)
    }
    func testVerifiedFinderIsSilentButLookalikesAndEditorsAlert() async throws {
        // Given
        let path = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        let identity = SystemIdentity(executable: path, signingID: "com.apple.finder", cdhash: String(repeating: "a", count: 40))
        let s = try await open(root(), system: [identity]), file = try await s.files()[0]
        var finder = Source()
        finder.path = path; finder.signer = identity.signingID; finder.platform = true; finder.team = ""
        // When
        let observed = try await s.record(finder.event(file))
        // Then
        XCTAssertEqual(observed?.activity.category, .background)
        XCTAssertEqual(observed?.notify, false)
        if let activity = observed?.activity {
            let notify = try await s.shouldNotify(activity)
            XCTAssertFalse(notify)
        }
        // When
        var impersonator = finder
        impersonator.path = "/tmp/Finder"
        let wrongPath = try await s.record(impersonator.event(file))
        impersonator = finder; impersonator.hash = String(repeating: "b", count: 40)
        let wrongHash = try await s.record(impersonator.event(file))
        impersonator = finder; impersonator.platform = false
        let nonPlatform = try await s.record(impersonator.event(file))
        var editor = Source()
        editor.path = "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit"
        editor.signer = "com.apple.TextEdit"; editor.platform = true; editor.team = ""
        let actualOpen = try await s.record(editor.event(file))
        // Then
        XCTAssertEqual(wrongPath?.notify, true)
        XCTAssertEqual(wrongHash?.notify, true)
        XCTAssertEqual(nonPlatform?.notify, true)
        XCTAssertEqual(actualOpen?.activity.category, .unexpected)
        XCTAssertEqual(actualOpen?.notify, true)
    }
    func testSystemReaderUpdatedWhileRunningIsVerifiedAgain() async throws {
        // Given
        final class Reads: @unchecked Sendable {
            private let lock = NSLock(); private var count = 0
            func next() { lock.lock(); count += 1; lock.unlock() }
            var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        }
        let path = "/usr/sbin/filecoordinationd"
        let launched = SystemIdentity(executable: path, signingID: "com.apple.filecoordinationd", cdhash: String(repeating: "a", count: 40))
        let installed = SystemIdentity(executable: path, signingID: launched.signingID, cdhash: String(repeating: "c", count: 40))
        let reads = Reads()
        let r = try root()
        let s = try Store(root: r, systemIdentities: [launched], seedDirectory: r.appendingPathComponent("secrets"),
                          refreshSystemIdentities: { reads.next(); return [installed] })
        _ = try await s.bootstrap()
        let file = try await s.files()[0]
        var reader = Source()
        reader.path = path; reader.signer = launched.signingID; reader.platform = true; reader.team = ""
        reader.hash = installed.cdhash
        // When
        let updated = try await s.record(reader.event(file))
        // Then
        XCTAssertEqual(updated?.activity.category, .background)
        XCTAssertEqual(updated?.notify, false)
        XCTAssertEqual(reads.value, 1)
        // When
        reader.hash = String(repeating: "d", count: 40)
        let other = try await s.record(reader.event(file))
        // Then
        XCTAssertEqual(other?.activity.category, .unexpected)
        XCTAssertEqual(other?.notify, true)
        XCTAssertEqual(reads.value, 1)
        // When
        reader.platform = false; reader.hash = String(repeating: "e", count: 40)
        _ = try await s.record(reader.event(file, at: .now.addingTimeInterval(5)))
        // Then
        XCTAssertEqual(reads.value, 1)
    }
    func testCoreServicesUIAgentRequiresExactVerifiedIdentity() async throws {
        // Given
        let path = "/System/Library/CoreServices/CoreServicesUIAgent.app/Contents/MacOS/CoreServicesUIAgent"
        let identity = SystemIdentity(executable: path, signingID: "com.apple.coreservices.uiagent", cdhash: String(repeating: "a", count: 40))
        let s = try await open(root(), system: [identity]), file = try await s.files()[0]
        var agent = Source()
        agent.path = path; agent.signer = identity.signingID; agent.platform = true; agent.team = ""
        var variants = [Source]()
        var impostor = agent; impostor.path = "/tmp/CoreServicesUIAgent"; variants.append(impostor)
        impostor = agent; impostor.hash = String(repeating: "b", count: 40); variants.append(impostor)
        impostor = agent; impostor.signer = "org.example.other"; variants.append(impostor)
        impostor = agent; impostor.platform = false; variants.append(impostor)
        // When
        let event = try await s.record(agent.event(file))
        // Then
        XCTAssertEqual(event?.activity.category, .background)
        XCTAssertEqual(event?.notify, false)
        for variant in variants {
            // When
            let result = try await s.record(variant.event(file))
            // Then
            XCTAssertEqual(result?.activity.category, .unexpected)
            XCTAssertEqual(result?.notify, true)
        }
    }
    func testDeliveryReplayDoesNotDuplicateTheOpen() async throws {
        // Given
        let s = try await open(root()), file = try await s.files()[0]
        let packet = Source().event(file)
        // When
        let first = try await s.record(packet)
        let replay = try await s.record(packet)
        let snapshot = try await s.snapshot()
        // Then
        XCTAssertEqual(first?.activity.count, 1); XCTAssertNil(replay)
        XCTAssertEqual(snapshot.events.count, 1); XCTAssertEqual(snapshot.events[0].count, 1)
    }
    func testSecondWriterAndPersistedPauses() async throws {
        // Given
        let r = try root()
        let id: String
        do {
            let s = try await open(r)
            // When
            let f = try await s.files()[0]; id = f.id
            try await s.setWatching(id, active: false); try await s.setPaused(true)
            // Then
            do { _ = try Store(root: r, seedDirectory: r.appendingPathComponent("secrets")); XCTFail("A second writer should fail") } catch {}
        }
        // When
        let s = try await open(r), snap = try await s.snapshot()
        // Then
        XCTAssertTrue(snap.paused); XCTAssertEqual(snap.pots.first { $0.id == id }?.state, .paused)
    }
    func testMissingHoneypotCountsTowardNothingAndFreesASlot() async throws {
        // Given
        let r = try root(), s = try await open(r)
        let folder = r.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var added: [Pot] = []
        for n in 0..<(Store.activeLimit - Catalog.names.count) {
            added.append(try await s.add(template: Catalog.names[0], url: folder.appendingPathComponent("pot-\(n).backup")))
        }
        do { _ = try await s.add(template: Catalog.names[0], url: folder.appendingPathComponent("over.backup")); XCTFail("Expected the limit") } catch {}
        // When
        try FileManager.default.removeItem(atPath: try XCTUnwrap(added.first).path)
        // Then
        _ = try await s.add(template: Catalog.names[0], url: folder.appendingPathComponent("after-missing.backup"))
    }
    func testRemovedHoneypotIsRecordedOnceAndPlacedAgain() async throws {
        // Given
        let r = try root(), s = try await open(r), file = try await s.files()[0]
        try FileManager.default.removeItem(atPath: file.path)
        // When
        _ = try await s.seedDefaults(recordTamper: true)
        let first = await s.takeTamper()
        // Then
        XCTAssertEqual(first.map(\.category), [.removed])
        XCTAssertEqual(first.first?.path, file.path)
        XCTAssertEqual(first.first?.origin, Origin.unknown)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let notify = try await s.shouldNotify(try XCTUnwrap(first.first))
        XCTAssertTrue(notify)
        // When
        _ = try await s.seedDefaults(recordTamper: true)
        let again = await s.takeTamper()
        let events = try await s.snapshot().events
        // Then
        XCTAssertEqual(again, [])
        XCTAssertEqual(events.filter { $0.category == .removed }.count, 1)
        // When
        try FileManager.default.removeItem(atPath: file.path)
        _ = try await s.seedDefaults(recordTamper: true)
        let second = await s.takeTamper()
        // Then
        XCTAssertEqual(second.count, 1)
    }
    func testReplacedHoneypotIsRecordedAndTheReplacementKept() async throws {
        // Given
        let r = try root(), s = try await open(r), file = try await s.files()[0]
        let other = Data("someone else's file".utf8)
        try FileManager.default.removeItem(atPath: file.path)
        try other.write(to: URL(fileURLWithPath: file.path))
        // When
        try await s.releaseReplaced(recordTamper: true)
        let found = await s.takeTamper()
        // Then
        XCTAssertEqual(found.map(\.category), [.replaced])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file.path)), other)
        let pots = try await s.files()
        XCTAssertFalse(pots.contains { $0.id == file.id })
    }
    func testNoTamperRecordWhenPausedTurnedOffOrNotAsked() async throws {
        // Given
        let r = try root(), s = try await open(r), files = try await s.files()
        // When
        try FileManager.default.removeItem(atPath: files[0].path)
        _ = try await s.seedDefaults()
        try await s.setWatching(files[1].id, active: false)
        try FileManager.default.removeItem(atPath: files[1].path)
        _ = try await s.seedDefaults(recordTamper: true)
        try await s.setPaused(true)
        try FileManager.default.removeItem(atPath: files[2].path)
        _ = try await s.repairHoneypots(recordTamper: true)
        let none = await s.takeTamper()
        let events = try await s.snapshot().events
        // Then
        XCTAssertEqual(none, [])
        XCTAssertTrue(events.isEmpty)
    }
    func testDeletingAHoneypotNeverRecordsTamper() async throws {
        // Given
        let r = try root(), s = try await open(r), file = try await s.files()[0]
        // When
        try await s.deleteHoneypot(file.id)
        _ = try await s.seedDefaults(recordTamper: true)
        try await s.releaseReplaced(recordTamper: true)
        let none = await s.takeTamper()
        // Then
        XCTAssertEqual(none, [])
    }
    func testNewDatabaseCarriesTheSchemaVersionAndANewerOneIsRefused() async throws {
        // Given
        let r = try root()
        _ = try await open(r)
        let path = r.appendingPathComponent("honeybait.sqlite").path
        let db = try Database(path)
        // When
        let version = try db.rows("PRAGMA user_version").first?.integer("user_version")
        // Then
        XCTAssertEqual(version, SQL.version)
        // When
        try db.exec("PRAGMA user_version=\(SQL.version + 1)")
        // Then
        do { _ = try await open(r); XCTFail("Expected refusal") }
        catch { XCTAssertEqual(error.localizedDescription, "This honeybait is older than its data. Install the latest honeybait.") }
    }
    func testRowsReadInTheirColumnTypes() async throws {
        // Given
        let db = try Database(try root().appendingPathComponent("typed.sqlite").path)
        try db.exec("CREATE TABLE t (a TEXT, b INTEGER, c REAL, d TEXT)")
        try db.rows("INSERT INTO t VALUES(?,?,?,?)", [.text("x"), .int(7), .number(1.5), .null])
        for _ in 0..<2 {
            // When
            let row = try XCTUnwrap(try db.rows("SELECT a,b,c,d FROM t").first)
            // Then
            XCTAssertEqual(try row.text("a"), "x")
            XCTAssertEqual(try row.integer("b"), 7)
            XCTAssertEqual(try row.real("c"), 1.5)
            XCTAssertNil(row.optionalText("d"))
            XCTAssertThrowsError(try row.text("d"))
            XCTAssertThrowsError(try row.integer("a"))
        }
    }
}

private final class LockedOrigins: @unchecked Sendable {
    private let lock = NSLock()
    private var items = [Origin]()
    func append(_ origin: Origin) { lock.lock(); items.append(origin); lock.unlock() }
    var all: [Origin] { lock.lock(); defer { lock.unlock() }; return items }
}
