import XCTest
@testable import ERoast

final class RoastRecordingStateTests: XCTestCase {

    func testIgnoresImplausibleSingleFrameJumpWithoutSplittingRoast() {
        var state = RoastRecordingState()
        let curveID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        state.startNewRoast(at: 0, now: start, curveID: curveID, confirmed: true)

        var finishCalls = 0
        for sec in 1...10 {
            let outcome = state.consume(
                second: sec, beanTemp: 150 + Double(sec), targetTemp: 180,
                firePower: 60, windPower: 65, isHeating: true, now: start.addingTimeInterval(Double(sec)),
                defaultCurveID: curveID, onFinishPrevious: { finishCalls += 1 }
            )
            XCTAssertTrue(outcome.appendedSample)
        }

        // 模拟错位/脏数据：R2 突然从 10 跳到 1800
        let bad = state.consume(
            second: 1800, beanTemp: 80, targetTemp: 180,
            firePower: 60, windPower: 65, isHeating: true, now: start.addingTimeInterval(11),
            defaultCurveID: curveID, onFinishPrevious: { finishCalls += 1 }
        )
        XCTAssertTrue(bad.ignoredImplausibleJump)
        XCTAssertEqual(state.samples.count, 10)
        XCTAssertEqual(state.lastObservedSecond, 10)

        // 下一秒正常回到 11：不应被误判成计时回卷而切锅
        let next = state.consume(
            second: 11, beanTemp: 161, targetTemp: 180,
            firePower: 60, windPower: 65, isHeating: true, now: start.addingTimeInterval(12),
            defaultCurveID: curveID, onFinishPrevious: { finishCalls += 1 }
        )
        XCTAssertFalse(next.startedNewRoast)
        XCTAssertEqual(finishCalls, 0)
        XCTAssertEqual(state.samples.count, 11)
    }

    func testDropThenDisconnectDoesNotBlockNextPanelRoast() {
        var state = RoastRecordingState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        state.startNewRoast(at: 0, now: t0, curveID: nil, confirmed: true)
        _ = state.consume(
            second: 10, beanTemp: 180, targetTemp: nil, firePower: 60, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(10), defaultCurveID: nil, onFinishPrevious: {}
        )
        XCTAssertTrue(state.finishByDropButton(second: 10, beanTemp: 180))
        XCTAssertTrue(state.awaitingStopAfterDrop)

        // 排豆后未点停止直接断连/关机
        XCTAssertFalse(state.handleLinkLost(now: t0.addingTimeInterval(15)))
        XCTAssertFalse(state.awaitingStopAfterDrop)

        // 重连后机器面板开新一锅（计时从 1 走到 2）：应正常自动开始记录
        _ = state.consume(
            second: 1, beanTemp: 140, targetTemp: nil, firePower: 70, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(600), defaultCurveID: nil, onFinishPrevious: {}
        )
        let secondTick = state.consume(
            second: 2, beanTemp: 142, targetTemp: nil, firePower: 70, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(601), defaultCurveID: nil, onFinishPrevious: {}
        )
        XCTAssertTrue(secondTick.startedNewRoast)
        XCTAssertTrue(state.isRecording)
    }

    func testMidRoastDisconnectReconnectResumesSameRoast() {
        var state = RoastRecordingState()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        state.startNewRoast(at: 0, now: t0, curveID: nil, confirmed: true)
        let originalID = state.recordID
        _ = state.consume(
            second: 120, beanTemp: 170, targetTemp: nil, firePower: 60, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(120), defaultCurveID: nil, onFinishPrevious: {}
        )
        _ = state.toggleEvent(.drying, second: 120, beanTemp: 170, isHeating: true, now: t0.addingTimeInterval(120), defaultCurveID: nil)

        // 蓝牙闪断
        XCTAssertTrue(state.handleLinkLost(now: t0.addingTimeInterval(122)))
        XCTAssertFalse(state.isRecording)

        // 8 秒后重连，计时走到 128 → 129
        _ = state.consume(
            second: 128, beanTemp: 175, targetTemp: nil, firePower: 60, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(130), defaultCurveID: nil, onFinishPrevious: {}
        )
        let resumed = state.consume(
            second: 129, beanTemp: 176, targetTemp: nil, firePower: 60, windPower: 65,
            isHeating: true, now: t0.addingTimeInterval(131), defaultCurveID: nil, onFinishPrevious: {}
        )
        XCTAssertTrue(resumed.resumedRoast)
        XCTAssertFalse(resumed.startedNewRoast)
        XCTAssertEqual(state.recordID, originalID)
        XCTAssertEqual(state.events.map(\.kind), [.drying])
        XCTAssertEqual(state.samples.map(\.second), [120, 129])
    }

    func testBuildRecordPreservesEditsAndDeletionPreventsResurrection() {
        var state = RoastRecordingState()
        state.startNewRoast(at: 0, curveID: nil, confirmed: true)

        var edited = RoastRecord(id: state.recordID, startedAt: Date(), deviceName: "E-Meter", beanName: "耶加雪菲")
        edited.weightInGrams = 150
        edited.weightOutGrams = 128
        edited.note = "浅烘测试"

        let built = state.buildRecord(finished: false, deviceName: "E-Meter", curveName: "旧曲线", existing: edited)
        XCTAssertEqual(built.beanName, "耶加雪菲")
        XCTAssertEqual(built.weightInGrams, 150)
        XCTAssertEqual(built.weightOutGrams, 128)
        XCTAssertEqual(built.note, "浅烘测试")

        state.noteRecordDeleted(state.recordID)
        XCTAssertFalse(state.canSaveProgress)
    }

    func testEventEdgeCasesAndTemperatureOffsetShift() {
        var state = RoastRecordingState()
        // 1. 待机误触事件键：忽略，不生成空记录
        XCTAssertEqual(
            state.toggleEvent(.drying, second: 0, beanTemp: 25, isHeating: false, defaultCurveID: nil),
            .ignored
        )
        XCTAssertFalse(state.isRecording)

        // 2. 正常烘焙打标 + 温度补偿同步平移事件点
        state.startNewRoast(at: 0, curveID: nil, confirmed: true)
        _ = state.consume(
            second: 100, beanTemp: 150, targetTemp: nil, firePower: 60, windPower: 65,
            isHeating: true, defaultCurveID: nil, onFinishPrevious: {}
        )
        _ = state.toggleEvent(.drying, second: 100, beanTemp: 150, isHeating: true, defaultCurveID: nil)
        state.shiftTemperature(by: -2.5)
        XCTAssertEqual(state.samples.first?.beanTemp ?? 0, 147.5, accuracy: 0.001)
        XCTAssertEqual(state.events.first?.beanTemp ?? 0, 147.5, accuracy: 0.001)

        // 3. 手动标出豆后结束记录，后续采样不会再把它写回未结束
        let dropAction = state.toggleEvent(.drop, second: 400, beanTemp: 202, isHeating: true, defaultCurveID: nil)
        if case .saved(let finished, _) = dropAction {
            XCTAssertTrue(finished)
        } else {
            XCTFail("Expected .saved(finished: true)")
        }
        XCTAssertFalse(state.isRecording)
        XCTAssertTrue(state.awaitingStopAfterDrop)

        // 4. 排豆后再点其他事件键：忽略，不清空旧事件也不新开重复记录
        let origID = state.recordID
        XCTAssertEqual(
            state.toggleEvent(.secondCrack, second: 410, beanTemp: 195, isHeating: true, defaultCurveID: nil),
            .ignored
        )
        XCTAssertEqual(state.recordID, origID)
        XCTAssertEqual(state.events.map(\.kind), [.drying, .drop])
    }
}
