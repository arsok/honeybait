import Foundation
import XCTest
@testable import HoneybaitCore

private struct Source {
    var pid: Int32 = 50
    var version: UInt32? = 2
    var hash = String(repeating: "a", count: 40)
    var path = "/Applications/Reader.app/Contents/MacOS/Reader"
    var signer = "org.example.reader", team = "EXAMPLETEA", platform = false
    var cs: UInt32 = 1
    var origin: Origin {
        Origin(executable: path, pid: pid, pidVersion: version, signingID: signer,
               teamID: team, cdhash: hash, platform: platform, flags: cs)
    }
    func event(_ file: Pot, _ action: AccessRecord.Action = .open, blocked: Bool = false, at time: Date = .now) -> AccessRecord {
        AccessRecord(honeypot: file.id, origin: origin, action: action, blocked: blocked, time: time)
    }
    func listing(at time: Date = .now) -> AccessRecord {
        AccessRecord(honeypot: nil, origin: origin, blocked: true, time: time)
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
        let store = try Store(root: root, folder: root.appendingPathComponent("secrets"), verifySigner: verifySigner)
        await store.use(systemIdentities: system)
        try await store.seedDefaults()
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
    func testAlertsAfterEveryHoneypotChange() async throws {
        // Given
        let r = try root()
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
            let added = try await s.add(template: Catalog.names[0], name: "keys.pem")
            let addedAlert = try await opened(s, added)
            try await s.rename(added.id, to: "renamed.pem")
            let afterRename = try await s.files()
            renamed = try XCTUnwrap(afterRename.first { $0.id == added.id })
            let renamedAlert = try await opened(s, renamed)
            // Then
            XCTAssertEqual(seededAlert?.notify, true)
            XCTAssertEqual(addedAlert?.notify, true)
            XCTAssertEqual(renamed.name, "renamed.pem")
            XCTAssertEqual(renamedAlert?.notify, true)
            // When
            try await s.setActive(renamed.id, false)
            let offAlert = try await opened(s, renamed)
            try await s.setActive(renamed.id, true)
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
            try await s.recreateDefaults()
            let afterRecreate = try await s.files()
            recreated = try XCTUnwrap(afterRecreate.first { $0.name == seeded.name })
            let recreatedAlert = try await opened(s, recreated)
            // Then
            XCTAssertNil(deletedAlert)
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
            let decoys = try await s.decoys()
            let sqlite = try XCTUnwrap(decoys.first { $0.name.hasSuffix("sqlite") })
            let folder = try await s.snapshot().folder
            // Then
            XCTAssertEqual(files.count, 15); XCTAssertEqual(Set(files.map(\.name)), Set(Catalog.names))
            XCTAssertEqual(decoys.map(\.id), files.map(\.id))
            XCTAssertTrue(sqlite.contents.starts(with: Data("SQLite format 3\0".utf8)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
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
        let s = try await open(root())
        var added: [Pot] = []
        var refusal: String?
        // When
        for n in 0...Store.activeLimit {
            do { added.append(try await s.add(template: Catalog.names[0], name: "pot-\(n).backup")) }
            catch { refusal = error.localizedDescription; break }
        }
        let on = try await s.files().filter { !$0.paused }.count
        // Then
        XCTAssertEqual(Store.activeLimit, 50)
        XCTAssertEqual(on, Store.activeLimit)
        XCTAssertEqual(refusal, "You can monitor up to 50 honeypots at once. Turn one off to add another.")
        // When
        let first = try XCTUnwrap(added.first)
        try await s.setActive(first.id, false)
        _ = try await s.add(template: Catalog.names[0], name: "after-off.backup")
        // Then
        do { try await s.setActive(first.id, true); XCTFail("Expected the limit") } catch {}
    }
    func testTakenAndInvalidNamesAreRefused() async throws {
        // Given
        let s = try await open(root()), before = try await s.files()
        let invalid = ["", ".", "..", "a/b", "a\0b", String(repeating: "a", count: 256)]
        for name in [before[0].name] + invalid {
            // When
            do { _ = try await s.add(template: Catalog.names[0], name: name); XCTFail(name) } catch {}
            do { try await s.rename(before[1].id, to: name); XCTFail(name) } catch {}
        }
        // Then
        let after = try await s.files()
        XCTAssertEqual(after, before)
    }
    func testOnlyMonitoredHoneypotsAreServedWithTheSameContents() async throws {
        // Given
        let r = try root(), served: [Decoy], off: Pot
        do {
            let s = try await open(r)
            off = try await s.files()[0]
            // When
            try await s.setActive(off.id, false)
            served = try await s.decoys()
        }
        let s = try await open(r)
        let again = try await s.decoys()
        // Then
        XCTAssertEqual(served.count, Catalog.names.count - 1)
        XCTAssertFalse(served.contains { $0.id == off.id })
        XCTAssertEqual(again, served)
    }
    func testBlockedReadAlertsOnlyForAnUnexpectedProcess() async throws {
        // Given
        let s = try await open(root()), files = try await s.files(), t = Date.now
        var other = Source(); other.path = "/tmp/other"; other.hash = String(repeating: "b", count: 40)
        let nameless = AccessRecord(honeypot: files[0].id, origin: Origin(name: "other", pid: 9), blocked: true, time: t)
        // When
        let blocked = try await s.record(other.event(files[0], blocked: true, at: t))
        let withoutPath = try await s.record(nameless)
        let opened = try await s.record(Source().event(files[1], at: t))
        try await s.trust(event: try XCTUnwrap(opened).activity.id)
        let trusted = try await s.record(Source().event(files[0], blocked: true, at: t))
        // Then
        XCTAssertEqual(blocked?.activity.category, .blocked)
        XCTAssertEqual(blocked?.notify, true)
        XCTAssertEqual(withoutPath?.activity.category, .blocked)
        XCTAssertEqual(withoutPath?.activity.origin.name, "other")
        XCTAssertNil(trusted)
        do { try await s.trust(event: try XCTUnwrap(withoutPath).activity.id); XCTFail("Expected refusal") } catch {}
    }
    func testBlockedListingsOfOneProcessStayOneQuietRow() async throws {
        // Given
        let s = try await open(root()), t = Date.now
        var source = Source()
        // When
        let first = try await s.record(source.listing(at: t))
        source.pid = 51
        let later = try await s.record(source.listing(at: t.addingTimeInterval(3600)))
        source.path = "/tmp/other"
        let other = try await s.record(source.listing(at: t.addingTimeInterval(3601)))
        try await s.setPaused(true, now: t.addingTimeInterval(3602))
        let paused = try await s.record(source.listing(at: t.addingTimeInterval(3603)))
        let folder = try await s.snapshot().folder
        // Then
        XCTAssertEqual(first?.activity.category, .listing)
        XCTAssertEqual(first?.activity.path, folder)
        XCTAssertEqual(first?.notify, false)
        XCTAssertEqual(later?.activity.id, first?.activity.id)
        XCTAssertEqual(later?.activity.count, 2)
        XCTAssertEqual(other?.activity.count, 1)
        XCTAssertNil(paused)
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
        try await s.setActive(file.id, false, now: t.addingTimeInterval(26))
        try await s.setActive(file.id, true, now: t.addingTimeInterval(27))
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
    func testPausesQueuedOldOpenAndRepeatInstance() async throws {
        // Given
        let s = try await open(root()), file = try await s.files()[0], t = Date.now
        var source = Source()
        // When
        let first = try await s.record(source.event(file, at: t))
        let repeatOpen = try await s.record(source.event(file, at: t.addingTimeInterval(0.3)))
        source.version = 3
        let reused = try await s.record(source.event(file, at: t.addingTimeInterval(0.5)))
        try await s.setActive(file.id, false, now: t.addingTimeInterval(1))
        let stopped = try await s.record(source.event(file, at: t.addingTimeInterval(2)))
        try await s.setPaused(true, now: t.addingTimeInterval(2)); try await s.setActive(file.id, true, now: t.addingTimeInterval(3))
        let global = try await s.record(source.event(file, at: t.addingTimeInterval(4)))
        try await s.setPaused(false, now: t.addingTimeInterval(5))
        let late = try await s.record(source.event(file, at: t.addingTimeInterval(4)))
        let resumed = try await s.record(source.event(file, at: t.addingTimeInterval(6)))
        // Then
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
    func testEveryReportedPathCanBeTrustedButSignaturesStayStrict() {
        // Given
        let hash = String(repeating: "c", count: 40)
        func origin(_ path: String, flags: UInt32, team: String = "A1B2C3D4E5", cdhash: String) -> Origin {
            Origin(executable: path, pid: 7, pidVersion: 1, signingID: "com.example.editor", teamID: team,
                   cdhash: cdhash, platform: false, flags: flags)
        }
        let app = "/Applications/Example Editor.app/Contents/MacOS/example_editor"
        // When
        let signed = origin(app, flags: 1, cdhash: hash)
        let rebuilt = origin(app, flags: 1, cdhash: String(repeating: "d", count: 40))
        let moved = origin("/Users/a/Example Editor.app/Contents/MacOS/example_editor", flags: 1, cdhash: hash)
        let invalidated = origin(app, flags: 0, cdhash: hash), teamless = origin(app, flags: 1, team: "", cdhash: hash)
        let unhashed = origin(app, flags: 0, cdhash: String(repeating: "0", count: 40))
        let unreported = origin("example_editor", flags: 0, cdhash: hash)
        // Then
        XCTAssertNotNil(signed.trustKey); XCTAssertEqual(signed.ruleKey, signed.signerKey)
        XCTAssertEqual(signed.ruleKey, "6#signer4#team10#A1B2C3D4E518#com.example.editor14#example_editor")
        XCTAssertEqual(rebuilt.ruleKey, signed.ruleKey)
        XCTAssertEqual(moved.ruleKey, signed.ruleKey)
        for observed in [invalidated, teamless] {
            XCTAssertNil(observed.trustKey); XCTAssertNil(observed.signerKey)
            XCTAssertEqual(observed.ruleKey?.hasPrefix("4#path"), true)
            XCTAssertNotEqual(observed.ruleKey, signed.trustKey)
            XCTAssertTrue(observed.hasCodeHash)
            XCTAssertEqual(observed.ruleKey?.hasSuffix("40#\(hash)62#\(app)"), true)
        }
        XCTAssertFalse(unhashed.hasCodeHash)
        XCTAssertEqual(unhashed.ruleKey?.hasSuffix("0#62#\(app)"), true)
        XCTAssertNil(unreported.ruleKey)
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
        let readers = [
            ("/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
             "com.apple.quicklook.ThumbnailsAgent"),
            ("/System/Library/ExtensionKit/Extensions/TextThumbnailExtension.appex/Contents/MacOS/TextThumbnailExtension",
             "com.apple.quicklook.thumbnail.TextExtension"),
        ]
        for (path, signer) in readers {
            // Given
            let identity = SystemIdentity(executable: path, signingID: signer, cdhash: String(repeating: "a", count: 40))
            let r = try root()
            var source = Source()
            source.path = path; source.signer = signer; source.platform = true; source.team = ""
            do {
                // When
                let unverified = try await open(r), file = try await unverified.files()[0]
                let recorded = try await unverified.record(source.event(file))
                // Then
                XCTAssertNotNil(recorded)
            }
            // When
            let s = try await open(r, system: [identity]), file = try await s.files()[0]
            let excluded = try await s.record(source.event(file))
            let history = try await s.snapshot()
            // Then
            XCTAssertNil(excluded)
            XCTAssertTrue(history.events.isEmpty)
            // Given
            var impostors = [source, source, source, source]
            impostors[0].path = "/tmp/" + URL(fileURLWithPath: path).lastPathComponent
            impostors[1].hash = String(repeating: "b", count: 40)
            impostors[2].signer = "org.example.other"
            impostors[3].platform = false
            for impostor in impostors {
                // When
                let recorded = try await s.record(impostor.event(file))
                // Then
                XCTAssertEqual(recorded?.activity.category, .unexpected)
                XCTAssertEqual(recorded?.notify, true)
            }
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
    func testFinderAlertsWhenItCopiesOrChangesAHoneypot() async throws {
        // Given
        let path = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        let identity = SystemIdentity(executable: path, signingID: "com.apple.finder", cdhash: String(repeating: "a", count: 40))
        let s = try await open(root(), system: [identity]), file = try await s.files()[0]
        var finder = Source()
        finder.path = path; finder.signer = identity.signingID; finder.platform = true; finder.team = ""
        let expected: [(AccessRecord.Action, HoneybaitCore.Category)] = [
            (.copy, .unexpected), (.change, .change), (.rename, .rename), (.delete, .delete)]
        for (action, category) in expected {
            // When
            let recorded = try await s.record(finder.event(file, action))
            let event = try XCTUnwrap(recorded)
            let notify = try await s.shouldNotify(event.activity)
            // Then
            XCTAssertEqual(event.activity.category, category)
            XCTAssertTrue(event.notify)
            XCTAssertTrue(notify)
        }
    }
    func testTrustedProcessCanDeleteWithoutAnAlert() async throws {
        // Given
        let s = try await open(root()), file = try await s.files()[0]
        let recorded = try await s.record(Source().event(file))
        try await s.trust(event: try XCTUnwrap(recorded).activity.id)
        // When
        let deleted = try await s.record(Source().event(file, .delete))
        // Then
        XCTAssertEqual(deleted?.activity.category, .trusted)
        XCTAssertEqual(deleted?.notify, false)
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
        let s = try Store(root: r, folder: r.appendingPathComponent("secrets"),
                          refreshSystemIdentities: { reads.next(); return [installed] })
        await s.use(systemIdentities: [launched])
        try await s.seedDefaults()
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
            try await s.setActive(id, false); try await s.setPaused(true)
            // Then
            do { _ = try Store(root: r, folder: r.appendingPathComponent("secrets")); XCTFail("A second writer should fail") } catch {}
        }
        // When
        let s = try await open(r), snap = try await s.snapshot()
        // Then
        XCTAssertTrue(snap.paused); XCTAssertEqual(snap.pots.first { $0.id == id }?.paused, true)
    }
    func testNewDatabaseCarriesTheSchemaVersionAndANewerOneIsRefused() async throws {
        // Given
        let r = try root()
        _ = try await open(r)
        let path = r.appendingPathComponent("honeypots.sqlite").path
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
