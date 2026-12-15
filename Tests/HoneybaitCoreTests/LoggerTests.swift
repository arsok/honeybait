import XCTest
import Foundation
@testable import HoneybaitCore

final class LoggerTests: XCTestCase {
    func testSplitMultilineEscapedAndOversizedFrames() {
        // Given
        var framer = JSONFrames(limit: 32)
        let small = #"{"text":"}\"{"}"#, large = #"{"long":""# + String(repeating: "x", count: 64) + #""}"#
        var frames = [Data]()
        // When
        for byte in (small + "\n" + large + "\n{\n\"ok\":true\n}").utf8 {
            framer.feed(Data([byte])) { frames.append($0) }
        }
        // Then
        XCTAssertEqual(framer.lost, 1)
        XCTAssertEqual(frames, [Data(small.utf8), Data("{\n\"ok\":true\n}".utf8)])
    }
    func testSyntheticOpenSchemaPreservesInodeBirthAndFiltersOwner() throws {
        // Given
        let body = """
        {"time":"2025-01-01T00:00:01.100001000Z","seq_num":8,"event":{"open":{"fflag":3,"file":{
        "path":"/tmp/example","path_truncated":false,"stat":{"st_dev":9,"st_ino":7,"st_uid":501,"st_mode":33152,
        "st_birthtimespec":"2025-01-01T00:00:00.123456789Z"}}}},"process":{"executable":{"path":"/bin/check","path_truncated":false},
        "audit_token":{"pid":42,"pidversion":3},"cdhash":null,"is_platform_binary":false,"codesigning_flags":0}}
        """
        let otherVolumeNumber = body.replacingOccurrences(of: "\"st_dev\":9", with: "\"st_dev\":16777234")
        let key = FileKey(inode: 7, seconds: 1735689600, nanos: 123456789, owner: 501)
        // When
        let event = try LoggerFormat.parse(Data(body.utf8), uid: 501, targets: [key])
        let wrongOwner = try LoggerFormat.parse(Data(body.utf8), uid: 502, targets: [key])
        let renumbered = try LoggerFormat.parse(Data(otherVolumeNumber.utf8), uid: 501, targets: [key])
        // Then
        XCTAssertEqual(event.sequence, 8); XCTAssertEqual(event.record?.key, key); XCTAssertNil(event.record?.origin.trustKey)
        XCTAssertEqual(event.record?.origin.ruleKey, "4#path0#0#0#10#/bin/check")
        XCTAssertNil(wrongOwner.record)
        XCTAssertEqual(renumbered.record?.key, key)
        XCTAssertThrowsError(try LoggerFormat.parse(Data("{}".utf8), uid: 501, targets: [key]))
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
        let unreported = origin("(executable unavailable)", flags: 0, cdhash: hash)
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
}
