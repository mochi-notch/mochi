import XCTest
@testable import Mochi

final class BoundedCacheTests: XCTestCase {
    func testForgetsTheEntryUsedLongestAgo() {
        var cache = BoundedCache<String, Int>(capacity: 2)
        cache["a"] = 1
        cache["b"] = 2
        XCTAssertEqual(cache["a"], 1)
        cache["c"] = 3

        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(cache["b"], "a was read since, so b is the oldest")
        XCTAssertEqual(cache["a"], 1)
        XCTAssertEqual(cache["c"], 3)
    }

    func testReplacingAndRemovingEntriesFreesTheirPlace() {
        var cache = BoundedCache<String, Int>(capacity: 2)
        cache["a"] = 1
        cache["a"] = 2
        cache["b"] = 3
        XCTAssertEqual(cache["a"], 2)
        cache["a"] = nil
        cache["c"] = 4

        XCTAssertNil(cache["a"])
        XCTAssertEqual(cache["b"], 3)
        XCTAssertEqual(cache["c"], 4)
    }
}
