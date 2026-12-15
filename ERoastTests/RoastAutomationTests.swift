import XCTest
@testable import ERoast

final class RoastAutomationTests: XCTestCase {

    func testAutoWindSwitchesAtTriggerTempAndRetriesOnceOnMismatch() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoWindConfig(
            enabled: true,
            triggerTemp: 150,
            startPower: 60,
            targetPower: 80
        )

        // 第 1 秒低于触发温度：写起始风力 60.0% (600)
        XCTAssertEqual(auto.evaluateAutoWind(config: config, second: 1, beanTemp: 120, currentWindRaw: 500), 600)
        // 第 2 秒未满 2 秒且阶段未变：不重复写
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 2, beanTemp: 125, currentWindRaw: 500))
        // 第 3 秒已满 2 秒且回读仍为 500：补发一次 600
        XCTAssertEqual(auto.evaluateAutoWind(config: config, second: 3, beanTemp: 130, currentWindRaw: 500), 600)
        // 第 6 秒仍不一致：同一阶段不再无限重发
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 6, beanTemp: 140, currentWindRaw: 500))

        // 达到 150 ℃：切换到目标风力 80.0% (800)
        XCTAssertEqual(auto.evaluateAutoWind(config: config, second: 100, beanTemp: 150.0, currentWindRaw: 600), 800)
        // 回读已经变成 800：2 秒后校验通过并关闭校验窗口
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 103, beanTemp: 155.0, currentWindRaw: 800))
        // 校验关闭后哪怕读数变化，也不会再被旧阶段强行覆盖回 800
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 110, beanTemp: 160.0, currentWindRaw: 750))
        // 进入目标阶段后豆温轻微回落到触发点以下，不会切回起始风力
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 112, beanTemp: 149.5, currentWindRaw: 750))
    }

    func testManualWindAdjustmentOverridesAutoWindForCurrentRoast() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoWindConfig(
            enabled: true,
            triggerTemp: 150,
            startPower: 65,
            targetPower: 80
        )

        // 第 1 秒自动下发起始风力 65%
        XCTAssertEqual(auto.evaluateAutoWind(config: config, second: 1, beanTemp: 110, currentWindRaw: 500), 650)
        // 第 3 秒回读 650 确认生效
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 3, beanTemp: 115, currentWindRaw: 650))
        // 用户手动调成 70%（700）
        auto.noteManualWindAdjustment()
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 4, beanTemp: 120, currentWindRaw: 700))
        // 后续跨过 150 ℃ 触发温度也不会再覆盖用户的手动风力
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 120, beanTemp: 160, currentWindRaw: 700))

        // 下一锅 reset 后自动风力恢复生效
        auto.reset()
        XCTAssertEqual(auto.evaluateAutoWind(config: config, second: 1, beanTemp: 110, currentWindRaw: 700), 650)
    }

    func testAutoWindDisabledOrZeroSecondDoesNothing() {
        var auto = RoastAutomation()
        let disabled = RoastAutomation.AutoWindConfig(enabled: false, triggerTemp: 150, startPower: 60, targetPower: 80)
        XCTAssertNil(auto.evaluateAutoWind(config: disabled, second: 10, beanTemp: 160, currentWindRaw: 500))

        let enabled = RoastAutomation.AutoWindConfig(enabled: true, triggerTemp: 150, startPower: 60, targetPower: 80)
        XCTAssertNil(auto.evaluateAutoWind(config: enabled, second: 0, beanTemp: 160, currentWindRaw: 500))
    }

    func testAutoDropTriggersOnceByTempOrTime() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoDropConfig(enabled: true, triggerSeconds: 600, triggerTemp: 210)

        XCTAssertNil(auto.evaluateAutoDrop(config: config, second: 599, beanTemp: 209.5, alreadyDropped: false))
        XCTAssertEqual(auto.evaluateAutoDrop(config: config, second: 599, beanTemp: 210.0, alreadyDropped: false),
                       .temperature(210.0))
        // 同一锅不会重复触发
        XCTAssertNil(auto.evaluateAutoDrop(config: config, second: 600, beanTemp: 212.0, alreadyDropped: false))

        auto.reset()
        XCTAssertEqual(auto.evaluateAutoDrop(config: config, second: 600, beanTemp: 195.0, alreadyDropped: false),
                       .time(600))
    }

    func testAutoDropSkipsWhenAlreadyDropped() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoDropConfig(enabled: true, triggerSeconds: 300, triggerTemp: 200)
        XCTAssertNil(auto.evaluateAutoDrop(config: config, second: 400, beanTemp: 215, alreadyDropped: true))
    }

    func testAutoWindClampsToHardwareMinWindFloor() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoWindConfig(
            enabled: true,
            triggerTemp: 150,
            startPower: 30,
            targetPower: 40
        )
        // 硬件 R28 最低风力 50% (500)：自动风力应钳制到 500，避免设备钳位后引发 2 秒无效重试
        XCTAssertEqual(
            auto.evaluateAutoWind(config: config, second: 1, beanTemp: 120, currentWindRaw: 600, minWindRaw: 500),
            500
        )
        XCTAssertNil(
            auto.evaluateAutoWind(config: config, second: 3, beanTemp: 125, currentWindRaw: 500, minWindRaw: 500)
        )
    }

    func testAutoDropRetriesAfterWriteFailureWithCooldown() {
        var auto = RoastAutomation()
        let config = RoastAutomation.AutoDropConfig(enabled: true, triggerSeconds: 0, triggerTemp: 210)

        XCTAssertEqual(
            auto.evaluateAutoDrop(config: config, second: 500, beanTemp: 210.5, alreadyDropped: false),
            .temperature(210.5)
        )
        // 模拟蓝牙瞬时超时：解锁并在 2 秒冷却后重试
        auto.noteAutoDropFailed(at: 500)
        XCTAssertNil(auto.evaluateAutoDrop(config: config, second: 501, beanTemp: 211.0, alreadyDropped: false))
        XCTAssertEqual(
            auto.evaluateAutoDrop(config: config, second: 502, beanTemp: 211.5, alreadyDropped: false),
            .temperature(211.5)
        )
    }
}
