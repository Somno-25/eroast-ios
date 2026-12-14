import XCTest
@testable import ERoast

final class RoastActivitySnapshotTests: XCTestCase {

    func testMaillardPhaseBeforeFirstCrackShowsClockAndNextFirstCrackMark() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = (0...340).map { sec in (second: sec, beanTemp: 90.0 + Double(sec) * 0.25) }
        let curve = (0...600).map { sec in 90.0 + Double(sec) * 0.252 }

        let state = RoastActivitySnapshotBuilder.makeState(
            title: "耶加雪菲 · 浅烘",
            linkState: .connected,
            elapsedSeconds: 340,
            beanTemp: 175.0,
            targetTemp: 175.7,
            ror: 8.4,
            firePower: 42.0,
            windPower: 65.0,
            pidEnabled: true,
            samples: samples,
            targetCurve: curve,
            markedKinds: ["drying"],
            dryingSecond: 240,
            firstCrackSecond: nil,
            finished: false,
            now: now
        )

        XCTAssertEqual(state.phase, .maillard)
        XCTAssertFalse(state.isDeveloping)
        XCTAssertNil(state.developmentPercent)
        XCTAssertEqual(state.nextMarkKind, "firstCrack")
        XCTAssertEqual(state.nextMarkLabel, "标记一爆")
        XCTAssertEqual(state.timerOrigin, now.addingTimeInterval(-340))
        XCTAssertEqual(state.tempDelta ?? 0, -0.7, accuracy: 0.01)
        XCTAssertLessThanOrEqual(state.actualPoints.count, 28)
        XCTAssertLessThanOrEqual(state.targetPoints.count, 24)
        // 保形降采样必须保留脱水锚点与末点
        XCTAssertTrue(state.actualPoints.contains(where: { $0.s == 240 }))
        XCTAssertEqual(state.actualPoints.last?.s, 340)
    }

    func testDevelopmentPhaseSwitchesCompactToDTRAndNeverExposesDropButton() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = (0...522).map { sec in (second: sec, beanTemp: 95.0 + Double(sec) * 0.195) }

        let state = RoastActivitySnapshotBuilder.makeState(
            title: "",
            linkState: .connected,
            elapsedSeconds: 522,
            beanTemp: 196.4,
            targetTemp: 196.7,
            ror: 5.2,
            firePower: 28.0,
            windPower: 75.0,
            pidEnabled: true,
            samples: samples,
            targetCurve: nil,
            markedKinds: ["drying", "firstCrack"],
            dryingSecond: 240,
            firstCrackSecond: 444,
            finished: false,
            now: now
        )

        XCTAssertEqual(state.title, "E-Meter 烘豆")
        XCTAssertEqual(state.phase, .development)
        XCTAssertTrue(state.isDeveloping)
        XCTAssertEqual(state.developmentSeconds, 78)
        XCTAssertEqual(state.developmentPercent ?? 0, 78.0 / 522.0 * 100.0, accuracy: 0.05)
        XCTAssertEqual(state.nextMarkKind, "firstCrackEnd")
        XCTAssertEqual(state.nextMarkLabel, "标记一爆末")

        // 标完所有安全阶段事件后不再露出出豆按钮
        let allMarked = RoastActivitySnapshotBuilder.makeState(
            title: "耶加雪菲",
            linkState: .connected,
            elapsedSeconds: 560,
            beanTemp: 205.0,
            targetTemp: nil,
            ror: 4.1,
            firePower: 20.0,
            windPower: 80.0,
            pidEnabled: false,
            samples: samples,
            targetCurve: nil,
            markedKinds: ["drying", "firstCrack", "firstCrackEnd", "secondCrack"],
            dryingSecond: 240,
            firstCrackSecond: 444,
            finished: false,
            now: now
        )
        XCTAssertNil(allMarked.nextMarkKind)
        XCTAssertNil(allMarked.nextMarkLabel)
    }

    func testDisconnectedFreezesTimerHidesQuickMarkAndStaysUnderPayloadBudget() throws {
        let samples = (0...900).map { sec in (second: sec, beanTemp: 85.0 + Double(sec) * 0.14) }
        let curve = (0...900).map { sec in 85.0 + Double(sec) * 0.142 }

        let state = RoastActivitySnapshotBuilder.makeState(
            title: "瑰夏水洗 · 浅烘",
            linkState: .reconnecting,
            elapsedSeconds: 522,
            beanTemp: 196.4,
            targetTemp: 196.0,
            ror: 5.0,
            firePower: 28.0,
            windPower: 75.0,
            pidEnabled: true,
            samples: samples,
            targetCurve: curve,
            markedKinds: ["drying", "firstCrack"],
            dryingSecond: 230,
            firstCrackSecond: 440,
            finished: false
        )

        XCTAssertTrue(state.isLinkAlert)
        XCTAssertNil(state.timerOrigin)
        XCTAssertNil(state.nextMarkKind)

        // ActivityKit ContentState 硬限制 4096 bytes，这里确保 JSON 远低于 2048 bytes
        let encoded = try JSONEncoder().encode(state)
        XCTAssertLessThan(encoded.count, 2048, "Live Activity ContentState JSON 不应接近 4 KB 限制")
    }
}
