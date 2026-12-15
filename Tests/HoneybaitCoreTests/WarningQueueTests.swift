import XCTest
@testable import HoneybaitCore

final class WarningQueueTests: XCTestCase {
    func testOneCalloutAtATimeInArrivalOrder() {
        // Given
        var queue = WarningQueue()
        let shown: Set = ["a", "b", "c"]
        // When
        queue.enqueue(["a", "b"])
        queue.enqueue(["b", "c"])
        // Then
        XCTAssertEqual(queue.ids, ["a", "b", "c"])
        XCTAssertEqual(queue.current(in: shown), "a")
        XCTAssertEqual(queue.waiting(in: shown), 2)
        // When
        queue.enqueue(["d"])
        // Then
        XCTAssertEqual(queue.current(in: shown.union(["d"])), "a")
        // When
        queue.dismiss("a")
        // Then
        XCTAssertEqual(queue.current(in: shown.union(["d"])), "b")
        XCTAssertEqual(queue.waiting(in: shown.union(["d"])), 2)
    }

    func testClearedOrExpiredEventsAreSkippedAndPruned() {
        // Given
        var queue = WarningQueue()
        // When
        queue.enqueue(["a", "b", "c"])
        // Then
        XCTAssertEqual(queue.current(in: ["b", "c"]), "b")
        XCTAssertEqual(queue.waiting(in: ["b", "c"]), 1)
        // When
        queue.prune(keeping: ["c"])
        // Then
        XCTAssertEqual(queue.ids, ["c"])
        XCTAssertEqual(queue.waiting(in: ["c"]), 0)
        // When
        queue.clear()
        // Then
        XCTAssertNil(queue.current(in: ["c"]))
    }

    func testLimitKeepsTheCurrentAndTheNewest() {
        // Given
        var queue = WarningQueue()
        // When
        queue.enqueue((0..<80).map(String.init))
        // Then
        XCTAssertEqual(queue.ids.count, WarningQueue.limit)
        XCTAssertEqual(queue.ids.first, "0")
        XCTAssertEqual(queue.ids.last, "79")
    }
}
