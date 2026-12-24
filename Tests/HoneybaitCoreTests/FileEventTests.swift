import XCTest
import Foundation
@testable import HoneybaitCore

final class FileEventTests: XCTestCase {
    private func number<Number: FixedWidthInteger>(_ value: Number) -> Data { withUnsafeBytes(of: value) { Data($0) } }
    private func argument(_ tag: UInt16, _ value: Data) -> Data { number(tag) + number(UInt16(value.count)) + value }
    private func path(_ value: String) -> Data { argument(2, Data(value.utf8) + [0]) }
    private func event(_ type: Int32, pid: Int32, _ arguments: [Data]) -> Data {
        arguments.reduce(number(type) + number(pid), +) + number(UInt16(0xb33f))
    }

    func testReadsTheProcessAndPathsOfEachEvent() {
        // Given
        let time = argument(5, number(UInt64(1))), inode = argument(7, number(UInt64(9)))
        let deleted = event(1, pid: 41, [path("/System/Volumes/Data/Users/a/secrets/id_rsa"), inode, time])
        let dropped = event(999, pid: 0, [])
        let renamed = event(3, pid: 42, [path("/Volumes/Work/a"), inode, path("/Volumes/Work/b"), time])
        // When
        let events = FileEvent.parse(deleted + dropped + renamed)
        // Then
        XCTAssertEqual(events, [FileEvent(pid: 41, paths: ["/Users/a/secrets/id_rsa"]),
                                FileEvent(pid: 42, paths: ["/Volumes/Work/a", "/Volumes/Work/b"])])
    }

    func testACutEventEndsTheList() {
        // Given
        let whole = event(1, pid: 41, [path("/tmp/a")]), cut = event(1, pid: 42, [path("/tmp/b")]).dropLast(6)
        // When
        let events = FileEvent.parse(whole + cut)
        // Then
        XCTAssertEqual(events, [FileEvent(pid: 41, paths: ["/tmp/a"])])
    }
}
