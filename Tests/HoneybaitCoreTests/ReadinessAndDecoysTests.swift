import Foundation
import XCTest
@testable import HoneybaitCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class ReadinessAndDecoysTests: XCTestCase, @unchecked Sendable {
    func testShortPipeReadWhileWriterRemainsOpen() throws {
        // Given
        let pipe = Pipe()
        let output = pipe.fileHandleForWriting
        let input = pipe.fileHandleForReading
        let expected = Data("one complete frame\n".utf8)
        try output.write(contentsOf: expected)
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(2)) {
            try? output.close(); closed.signal()
        }
        let start = Date()
        // When
        let first = try PipeChunks.read(input.fileDescriptor)
        let elapsed = Date().timeIntervalSince(start)
        // Then
        XCTAssertEqual(first, expected)
        XCTAssertLessThan(elapsed, 1.5)
        XCTAssertEqual(closed.wait(timeout: .now()), .timedOut)
        // When
        try output.write(contentsOf: Data("second".utf8))
        let second = try PipeChunks.read(input.fileDescriptor)
        try output.close()
        let end = try PipeChunks.read(input.fileDescriptor)
        // Then
        XCTAssertEqual(second, Data("second".utf8))
        XCTAssertNil(end)
    }

    func testProbeRequiresCurrentExactIdentityClientAndRead() {
        // Given
        let key = FileKey(inode: 2, seconds: 3, nanos: 4, owner: 501)
        let t = Date.now
        let probe = ReadProbe(key: key, pid: 123, notBefore: t)
        var other = key; other.nanos += 1
        func event(_ k: FileKey = key, pid: Int32 = 123, flags: Int32 = 1, time: Date = t) -> OpenRecord {
            OpenRecord(key: k, openedPath: "/probe", origin: Origin(executable: "/app", pid: pid, pidVersion: 1,
                signingID: "", teamID: "", cdhash: "", platform: false, flags: 0), flags: flags, time: time)
        }
        // When
        let exact = probe.matches(event())
        let otherFile = probe.matches(event(other))
        let otherProcess = probe.matches(event(pid: 124))
        let otherFlags = probe.matches(event(flags: 2))
        let earlier = probe.matches(event(time: t.addingTimeInterval(-1)))
        // Then
        XCTAssertTrue(exact)
        XCTAssertFalse(otherFile)
        XCTAssertFalse(otherProcess)
        XCTAssertFalse(otherFlags)
        XCTAssertFalse(earlier)
    }

    func testProbeIsNotARegisteredDecoy() async throws {
        // Given
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(root: root, seedDirectory: root.appendingPathComponent("secrets"))
        // When
        let probe = try await store.monitorProbe()
        let files = try await store.files()
        // Then
        XCTAssertEqual(probe.url.lastPathComponent, "store.lock")
        XCTAssertEqual(probe.key.owner, geteuid())
        XCTAssertTrue(files.isEmpty)
        let opened = try FileHandle(forReadingFrom: probe.url); try opened.close()
    }

    func testRecoveryPhraseAgainstIndependentSHA256Vectors() throws {
        // Given
        let vectors: [(String, String)] = [
            ("00000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"),
            ("ffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong"),
            ("000102030405060708090a0b0c0d0e0f", "abandon amount liar amount expire adjust cage candy arch gather drum buyer"),
            ("701cff19abe7b468f23bcef483c4c561", "hybrid tree shoe fit kitten crucial similar keep virus bullet course section"),
            ("7d2adede98b1c33c568c7a57d0b6e9f6", "large finger response cousin bring owner focus monster fit mad risk ugly"),
            ("475930865132ff0e712de015443045c7", "elder sister canoe pen copper mango seven rose best canoe badge mixed"),
            ("670cc2d3a0fba839f1a72c16b6a88c4c", "grow gravity reject draft ritual brother shoot tortoise birth relief cart okay"),
            ("73a6c9da560ebd1571cbc7ff75bc04bb", "inhale curve isolate project type melt shrimp jump youth pupil abuse jelly"),
            ("69c99b5e9e1f497d45a1d2afe228fea4", "hawk error stumble destroy virus salt bird demise quiz bacon distance embody"),
            ("6a547a9ae4dbd971eee621171225d175", "heart phrase pluck situate rural rib romance service blade muffin inmate twist"),
            ("ebe8ca7becfcd56f48d40446b3ddfbce", "typical edge page supreme snap response cash letter effort page leave over"),
            ("248b0eaca3d595178978182257c57848", "cause flash private element flock mesh chalk adapt car sail fun muffin"),
            ("3d3335f61feeb6cc413a503c8cfbd939", "diamond often laugh divert twin great agent energy develop guitar wagon index"),
            ("9593d4e25402466e58da5524251747d4", "night pact decade pool caught damp gloom enjoy category chunk spin portion"),
            ("83a09f5828e5f5f53e7476edb629e50c", "lonely agent stock fade gap whisper what mom unit rally junk bone"),
            ("bbe215e276ce73896618924eb59c3bcb", "room awful joy unique transfer seven observe banner exchange provide auction novel"),
            ("786dd591cbe7a9918086692d8b36d2b4", "journey huge good oak kind silver acoustic snake collect fluid regret hard"),
            ("36b7ff545fb923172b3535960b10d736", "cute say steak satoshi mutual merit proud pluck noodle flat cupboard home"),
            ("1433a6299a732ff8c932d8e75fe04d6f", "before outdoor media crunch cream wise cave force trap yellow battle team"),
            ("2daf01179c59d895965f55db37f319ad", "color job echo december outside enlist floor turkey swamp sauce shoe force"),
            ("b97e4e1fcd17cda426448330c14b5f0c", "ride venue margin olive lamp spirit october motor cotton apart style boost"),
            ("ba6d66a610e2532fd9d9ead60a9af06e", "risk hen praise canyon cement obey guess diary stock feel rose tag"),
            ("04340129519ee77b15217bc3cc94be1b", "aerobic parade engage permit unveil rural fee control sense gorilla convince damage"),
            ("4dddfe1ae679535750cd477f54dd697d", "evidence useful mammal smooth news produce drip pottery leg plunge fog wife"),
            ("184c88b083bd3cd4ea0ade4a06175327", "blue gold club alter stable heavy popular forward energy cost state exchange"),
            ("bffca0ab9c094f3da99662a6b7333b54", "say topic cliff day neutral paddle play slush pluck ridge solution powder"),
            ("99e0b56ac2774dc5f7ca49ce6cd099da", "okay aisle follow lumber inquiry title tennis empty solar grief chapter reduce"),
            ("980d552c4a9c22456de40c746a61ae0d", "object height enrich news season cargo resource light inner fantasy high brand"),
            ("a145dd34358cb8ab445b01ab52ce46a8", "pattern confirm escape help slide fiber badge gasp prize nose museum fabric"),
            ("731beefcdf0c81aed9e12879e66bea9c", "indoor term sand safe siege student guide celery ketchup crew wide debate"),
            ("4d6c8dc275db9707f5966cd0fba92732", "estate good identify two ride loop stone snow special tail endorse goat"),
            ("32ce495c0276169a263e57b1d1780afb", "crazy inch finish agent gesture escape ocean slab range mesh actor want"),
            ("03d803ddc4a3ec6eb2b0fe503836cb50", "adult scale wash matter disagree dance skull cabin expand script ready patch"),
            ("de51e04ce86f43d31d64c2810a9527a5", "tattoo monitor basket speak vintage trumpet intact obscure library feed enemy engine"),
            ("5e297db08887373511bca9385886b291", "funny episode history baby inflict once eight news debate service protect card"),
        ]
        for (hex, expected) in vectors {
            let chars = Array(hex)
            let bytes = Data(stride(from: 0, to: chars.count, by: 2).map { UInt8(String(chars[$0...$0+1]), radix: 16)! })
            // When
            let phrase = try RecoveryPhrase.make(entropy: bytes)
            // Then
            XCTAssertEqual(phrase, expected)
        }
        // When
        let token = UUID().uuidString
        let first = try Catalog.content(Catalog.names[11], token: token)
        let second = try Catalog.content(Catalog.names[11], token: token)
        // Then
        XCTAssertEqual(RecoveryPhrase.words.count, 2048)
        XCTAssertEqual(Set(RecoveryPhrase.words).count, 2048)
        XCTAssertNotEqual(first, second)
    }

    func testDefaultLocationAndAllCredentialFormats() throws {
        // Given
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let token = UUID().uuidString
        // When
        let directory = Catalog.defaultDirectory(home: home)
        // Then
        XCTAssertEqual(directory.path, "/Users/example/secrets")
        for (index, name) in Catalog.names.enumerated() {
            // When
            let bytes = try Catalog.content(name, token: token)
            // Then
            XCTAssertGreaterThan(bytes.count, 20, name)
            if index == 13 {
                XCTAssertTrue(bytes.starts(with: Data("SQLite format 3\0".utf8)))
                continue
            }
            let text = String(decoding: bytes, as: UTF8.self)
            for forbidden in ["honeybait", "No credential is present", "synthetic backup", "Template:", "invalid-demo", "Account: example", "Wallet recovery backup"] {
                XCTAssertFalse(text.contains(forbidden), name)
            }
            switch index {
            case 0...2: XCTAssertTrue(text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
            case 3...5: XCTAssertTrue(text.hasPrefix("-----BEGIN PRIVATE KEY-----"))
            case 6: XCTAssertTrue(text.hasPrefix("AGE-SECRET-KEY-1"))
            case 7: XCTAssertTrue(text.hasPrefix("-----BEGIN PGP PRIVATE KEY BLOCK-----"))
            case 8: XCTAssertNotNil(text.trimmingCharacters(in: .newlines).range(of: "^0x[0-9a-f]{64}$", options: .regularExpression))
            case 9: XCTAssertNotNil((try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["crypto"])
            case 10: XCTAssertTrue(text.contains("DB_PASSWORD="))
            case 11: XCTAssertEqual(text.split(whereSeparator: \.isWhitespace).count, 12)
            case 12: XCTAssertTrue(text.contains("Vault password:"))
            case 14: XCTAssertEqual(((try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["logins"] as? [[String: Any]])?.count, 3)
            default: break
            }
        }
        XCTAssertNotEqual(try Catalog.content(Catalog.names[8], token: token), try Catalog.content(Catalog.names[8], token: token))
    }
}
