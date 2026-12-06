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
        // 回读已经变成 800：2 秒后不再补发
        XCTAssertNil(auto.evaluateAutoWind(config: config, second: 103, beanTemp: 155.0, currentWindRaw: 800))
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
}
