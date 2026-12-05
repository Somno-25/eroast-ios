import XCTest
@testable import ERoast

final class RoRTrackerTests: XCTestCase {

    /// 每秒升温 0.5 ℃，相当于 30 ℃/min。
    private func linear(_ tracker: inout RoRTracker, from second: Int, count: Int) {
        for index in 0..<count {
            tracker.add(second: second + index, beanTemp: 100 + Double(index) * 0.5)
        }
    }

    func testNeedsThirtySecondsBeforeReporting() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 29)
        XCTAssertNil(tracker.value)
        tracker.add(second: 29, beanTemp: 114.5)
        // 30 个点：最新 114.5，最旧 100.0，相差 14.5 ℃ / 0.5 min = 29 ℃/min
        XCTAssertEqual(tracker.value ?? 0, 29.0, accuracy: 0.0001)
    }

    func testIgnoresDuplicateSecond() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 10)
        tracker.add(second: 9, beanTemp: 999)
        XCTAssertEqual(tracker.lastSecond, 9)
        XCTAssertNil(tracker.value)
    }

    func testResetWhenTimeRewinds() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 30)
        XCTAssertNotNil(tracker.value)
        tracker.resetIfRewound(to: 0)
        XCTAssertNil(tracker.value)
        XCTAssertNil(tracker.lastSecond)
    }

    func testCoolingGivesPositiveRate() {
        var tracker = RoRTracker()
        for index in 0..<30 {
            tracker.add(second: index, beanTemp: 200 - Double(index))
        }
        XCTAssertEqual(tracker.value ?? 0, 58.0, accuracy: 0.0001)
    }
}
