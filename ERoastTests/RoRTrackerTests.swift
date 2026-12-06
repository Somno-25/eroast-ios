import XCTest
@testable import ERoast

final class RoRTrackerTests: XCTestCase {

    /// 每秒升温 0.5 ℃，相当于 30 ℃/min。
    private func linear(_ tracker: inout RoRTracker, from second: Int, count: Int, step: Int = 1) {
        for index in 0..<count {
            let t = second + index * step
            tracker.add(second: t, beanTemp: 100 + Double(t - second) * 0.5)
        }
    }

    func testNeedsMinimumWindowBeforeReporting() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 20) // 0...19，跨度 19 秒 < 20 秒
        XCTAssertNil(tracker.value)
        tracker.add(second: 30, beanTemp: 115.0)
        // 30 秒升温 15 ℃ → 30.0 ℃/min
        XCTAssertEqual(tracker.value ?? 0, 30.0, accuracy: 0.0001)
    }

    func testHandlesSkippedBleSecondsAccurately() {
        var tracker = RoRTracker()
        // 模拟蓝牙每 2 秒才收到一次（跳秒）：跨度 30 秒，升温 15 ℃ → 仍应是 30.0 ℃/min，而不是虚高一倍
        linear(&tracker, from: 0, count: 16, step: 2)
        XCTAssertEqual(tracker.value ?? 0, 30.0, accuracy: 0.0001)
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
        linear(&tracker, from: 0, count: 31)
        XCTAssertNotNil(tracker.value)
        tracker.resetIfRewound(to: 0)
        XCTAssertNil(tracker.value)
        XCTAssertNil(tracker.lastSecond)
    }

    func testCoolingGivesNegativeRate() {
        var tracker = RoRTracker()
        for second in 0...30 {
            tracker.add(second: second, beanTemp: 200 - Double(second))
        }
        // 每秒降 1 ℃ → -60.0 ℃/min
        XCTAssertEqual(tracker.value ?? 0, -60.0, accuracy: 0.0001)
    }

    func testSeriesToleratesSkippedSeconds() {
        let samples = stride(from: 0, through: 60, by: 2).map { second in
            RoastSample(second: second, beanTemp: 100 + Double(second) * 0.25)
        }
        let series = RoRTracker.series(from: samples)
        XCTAssertFalse(series.isEmpty)
        // 每秒升 0.25 ℃ → 15.0 ℃/min
        XCTAssertEqual(series.last?.ror ?? 0, 15.0, accuracy: 0.0001)
    }
}
