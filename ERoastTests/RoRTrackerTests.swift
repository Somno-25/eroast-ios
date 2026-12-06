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
        linear(&tracker, from: 0, count: 10) // 0...9，跨度 9 秒 < 10 秒
        XCTAssertNil(tracker.value)
        tracker.add(second: 15, beanTemp: 107.5)
        // 15 秒线性升温 7.5 ℃ → 30.0 ℃/min
        XCTAssertEqual(tracker.value ?? 0, 30.0, accuracy: 0.0001)
    }

    func testHandlesSkippedBleSecondsAccurately() {
        var tracker = RoRTracker()
        // 模拟蓝牙每 2 秒才收到一次（跳秒）：跨度 16 秒，升温 8 ℃ → 仍应是 30.0 ℃/min
        linear(&tracker, from: 0, count: 9, step: 2)
        XCTAssertEqual(tracker.value ?? 0, 30.0, accuracy: 0.0001)
    }

    func testIgnoresDuplicateSecond() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 8)
        tracker.add(second: 7, beanTemp: 999)
        XCTAssertEqual(tracker.lastSecond, 7)
        XCTAssertNil(tracker.value)
    }

    func testResetWhenTimeRewinds() {
        var tracker = RoRTracker()
        linear(&tracker, from: 0, count: 16)
        XCTAssertNotNil(tracker.value)
        tracker.resetIfRewound(to: 0)
        XCTAssertNil(tracker.value)
        XCTAssertNil(tracker.lastSecond)
    }

    func testCoolingGivesNegativeRate() {
        var tracker = RoRTracker()
        for second in 0...15 {
            tracker.add(second: second, beanTemp: 200 - Double(second))
        }
        // 每秒降 1 ℃ → -60.0 ℃/min
        XCTAssertEqual(tracker.value ?? 0, -60.0, accuracy: 0.0001)
    }

    func testSeriesToleratesSkippedSeconds() {
        let samples = stride(from: 0, through: 40, by: 2).map { second in
            RoastSample(second: second, beanTemp: 100 + Double(second) * 0.25)
        }
        let series = RoRTracker.series(from: samples)
        XCTAssertFalse(series.isEmpty)
        // 每秒升 0.25 ℃ → 15.0 ℃/min
        XCTAssertEqual(series.last?.ror ?? 0, 15.0, accuracy: 0.0001)
    }
}
