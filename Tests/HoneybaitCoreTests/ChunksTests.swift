import Foundation
import XCTest
@testable import HoneybaitCore

final class ChunksTests: XCTestCase, @unchecked Sendable {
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
        let first = try Chunks.read(input.fileDescriptor)
        let elapsed = Date().timeIntervalSince(start)
        // Then
        XCTAssertEqual(first, expected)
        XCTAssertLessThan(elapsed, 1.5)
        XCTAssertEqual(closed.wait(timeout: .now()), .timedOut)
        // When
        try output.write(contentsOf: Data("second".utf8))
        let second = try Chunks.read(input.fileDescriptor)
        try output.close()
        let end = try Chunks.read(input.fileDescriptor)
        // Then
        XCTAssertEqual(second, Data("second".utf8))
        XCTAssertNil(end)
    }
}
