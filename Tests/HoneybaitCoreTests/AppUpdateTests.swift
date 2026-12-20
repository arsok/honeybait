import XCTest
@testable import HoneybaitCore

final class AppUpdateTests: XCTestCase {
    private let checksum = String(repeating: "ab", count: 32)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func release(tag: String, assets: String) throws -> GitHubRelease {
        let json = """
        {"tag_name": "\(tag)", "html_url": "https://github.com/arsok/honeybait/releases/tag/\(tag)",
         "draft": false, "prerelease": false, "assets": [\(assets)]}
        """
        return try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    }

    private func asset(_ name: String, digest: String?) -> String {
        let value = digest.map { "\"\($0)\"" } ?? "null"
        return """
        {"name": "\(name)", "size": 6086027, "digest": \(value),
         "browser_download_url": "https://github.com/arsok/honeybait/releases/download/v0.2.0/\(name)"}
        """
    }

    func testVersionsReadTagsAndBundleVersions() {
        // Given
        let texts = ["v0.1.0", "V2", "0.1", "10.0.3"]
        // When
        let parts = texts.map { AppVersion($0)?.parts }
        // Then
        XCTAssertEqual(parts, [[0, 1, 0], [2], [0, 1], [10, 0, 3]])
    }

    func testVersionsRejectOtherText() {
        // Given
        let texts = ["", "v", "0.2-beta", "1..2", "+1", " 1", "1.", "v.1", "١"]
        // When
        let parsed = texts.map { AppVersion($0) }
        // Then
        XCTAssertTrue(parsed.allSatisfy { $0 == nil })
    }

    func testVersionsComparePartByPart() throws {
        // Given
        let version = { (text: String) throws -> AppVersion in try XCTUnwrap(AppVersion(text)) }
        // When
        let ordered = try [version("0.1.9") < version("0.1.10"), version("0.1.10") < version("0.2"), version("0.99") < version("1.0")]
        let equal = try version("0.1") == version("v0.1.0")
        let newer = try version("0.1.1") > version("0.1")
        // Then
        XCTAssertEqual(ordered, [true, true, true])
        XCTAssertTrue(equal)
        XCTAssertTrue(newer)
    }

    func testVersionsReadLikeTheBundleVersion() {
        // Given
        let texts = ["v0.2.0", "v0.2.1", "1", "v1.0.0.0"]
        // When
        let shown = texts.map { AppVersion($0)?.description }
        // Then
        XCTAssertEqual(shown, ["0.2", "0.2.1", "1", "1.0"])
    }

    func testNewerReleaseOffersItsImageAndDigest() throws {
        // Given
        let latest = try release(tag: "v0.2.0", assets: [asset("honeybait.tar.gz", digest: "sha256:" + checksum),
                                                         asset("honeybait.dmg", digest: "sha256:" + checksum.uppercased())].joined(separator: ","))
        let current = try XCTUnwrap(AppVersion("0.1"))
        // When
        let update = latest.update(from: current, file: "honeybait.dmg")
        // Then
        XCTAssertEqual(update?.version.description, "0.2")
        XCTAssertEqual(update?.page.absoluteString, "https://github.com/arsok/honeybait/releases/tag/v0.2.0")
        XCTAssertEqual(update?.download?.url.lastPathComponent, "honeybait.dmg")
        XCTAssertEqual(update?.download?.sha256, checksum)
    }

    func testReleaseWithoutImageOrDigestOffersOnlyItsPage() throws {
        // Given
        let current = try XCTUnwrap(AppVersion("0.1"))
        let releases = try [release(tag: "v0.2.0", assets: asset("honeybait.tar.gz", digest: "sha256:" + checksum)),
                            release(tag: "v0.2.0", assets: asset("honeybait.dmg", digest: nil)),
                            release(tag: "v0.2.0", assets: asset("honeybait.dmg", digest: "md5:" + checksum)),
                            release(tag: "v0.2.0", assets: asset("honeybait.dmg", digest: "sha256:" + checksum.dropLast(2) + "zz"))]
        // When
        let updates = releases.map { $0.update(from: current, file: "honeybait.dmg") }
        // Then
        XCTAssertEqual(updates.map { $0?.version.description }, ["0.2", "0.2", "0.2", "0.2"])
        XCTAssertTrue(updates.allSatisfy { $0?.download == nil })
    }

    func testSameOlderOrUnreadableReleaseOffersNothing() throws {
        // Given
        let current = try XCTUnwrap(AppVersion("0.2"))
        let image = asset("honeybait.dmg", digest: "sha256:" + checksum)
        let releases = try ["v0.2.0", "0.1.9", "nightly"].map { try release(tag: $0, assets: image) }
        // When
        let updates = releases.map { $0.update(from: current, file: "honeybait.dmg") }
        // Then
        XCTAssertTrue(updates.allSatisfy { $0 == nil })
    }

    func testChecksRunOnceADay() {
        // Given
        let last = Date(timeIntervalSince1970: 1_797_000_000)
        // When
        let due = [UpdateSchedule.checkDue(last: nil, now: last),
                   UpdateSchedule.checkDue(last: last, now: last.addingTimeInterval(23 * 3600)),
                   UpdateSchedule.checkDue(last: last, now: last.addingTimeInterval(24 * 3600)),
                   UpdateSchedule.checkDue(last: last, now: last.addingTimeInterval(-60))]
        // Then
        XCTAssertEqual(due, [true, false, true, true])
    }

    func testDeclinedUpdateComesBackTheNextDay() throws {
        // Given
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 23, minute: 50)))
        let later = evening.addingTimeInterval(5 * 60)
        let nextDay = evening.addingTimeInterval(20 * 60)
        // When
        let due = [UpdateSchedule.offerDue(last: nil, now: evening, calendar: calendar),
                   UpdateSchedule.offerDue(last: evening, now: later, calendar: calendar),
                   UpdateSchedule.offerDue(last: evening, now: nextDay, calendar: calendar)]
        // Then
        XCTAssertEqual(due, [true, false, true])
    }
}
