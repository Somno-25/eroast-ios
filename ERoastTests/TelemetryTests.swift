import XCTest
@testable import ERoast

final class TelemetryTests: XCTestCase {

    private func registers(_ pairs: (Int, UInt16)...) -> [Int: UInt16] {
        Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, $0.1) })
    }

    func testDecodesPhysicalValues() {
        let telemetry = Telemetry(registers: registers(
            (2, 755),       // 12:35
            (4, 1984),      // 198.4 ℃
            (9, 2050),      // 目标 205.0 ℃
            (11, 650),      // 火力 65.0 %
            (12, 800),      // 风力 80.0 %
            (15, 1),        // PID 开
            (20, 1000),
            (21, 6), (22, 1), (23, 8),
            (24, 200),
            (28, 450),
            (29, 1000)
        ))
        XCTAssertEqual(telemetry.seconds, 755)
        XCTAssertEqual(telemetry.beanTemp, 198.4)
        XCTAssertEqual(telemetry.targetTemp, 205.0)
        XCTAssertEqual(telemetry.firePower, 65.0)
        XCTAssertEqual(telemetry.windPower, 80.0)
        XCTAssertEqual(telemetry.pidEnabled, true)
        XCTAssertEqual(telemetry.pidCycle, 1000)
        XCTAssertEqual(telemetry.paramP, 6)
        XCTAssertEqual(telemetry.paramI, 1)
        XCTAssertEqual(telemetry.paramD, 8)
        XCTAssertEqual(telemetry.windDelay, 20.0)
        XCTAssertEqual(telemetry.minWindPower, 45.0)
        XCTAssertEqual(telemetry.hotPowerLimit, 100.0)
    }

    func testMissingRegistersAreNil() {
        let telemetry = Telemetry(registers: registers((4, 2000)))
        XCTAssertNil(telemetry.seconds)
        XCTAssertEqual(telemetry.beanTemp, 200.0)
        XCTAssertNil(telemetry.firePower)
        XCTAssertNil(telemetry.pidEnabled)
    }

    func testTemperatureOffsetIsAddedToBeanTempOnly() {
        let telemetry = Telemetry(registers: registers((4, 1984), (9, 2050)), temperatureOffset: -2.5)
        XCTAssertEqual(telemetry.beanTemp ?? 0, 195.9, accuracy: 0.0001)
        XCTAssertEqual(telemetry.targetTemp, 205.0)
    }

    func testPIDOffIsAnythingButOne() {
        XCTAssertFalse(Telemetry(registers: registers((15, 0))).pidEnabled ?? true)
        XCTAssertTrue(Telemetry(registers: registers((15, 1))).pidEnabled ?? false)
    }

    /// 机器没开机或寄存器无效时会读到 0xFFFF，不能当成 6553.5 ℃ 画到曲线上
    func testImplausibleTemperaturesAreDropped() {
        let telemetry = Telemetry(registers: registers((4, 0xFFFF), (9, 5000)))
        XCTAssertNil(telemetry.beanTemp)
        XCTAssertNil(telemetry.targetTemp)
        // 火力、风力是百分比，不走这个限制
        XCTAssertEqual(Telemetry(registers: registers((11, 0xFFFF))).firePower, 6553.5)
        // 刚好在范围内的高温仍然保留
        XCTAssertEqual(Telemetry(registers: registers((4, 3000))).beanTemp, 300.0)
    }

    /// 计时寄存器 R2 读到 0xFFFF 等异常值时应丢弃，不能切锅或中断跟随
    func testImplausibleRoastTimeIsDropped() {
        XCTAssertNil(Telemetry(registers: registers((2, 0xFFFF))).seconds)
        XCTAssertNil(Telemetry(registers: registers((2, 20_000))).seconds)
        XCTAssertEqual(Telemetry(registers: registers((2, 0))).seconds, 0)
        XCTAssertEqual(Telemetry(registers: registers((2, 14_400))).seconds, 14_400)
    }

    /// 加热时最低风力 R28 作为真实下限；待机时不受 R28 限制
    func testEffectiveMinWindRawAndSteppedClamping() {
        let heating = Telemetry(registers: registers((11, 500), (28, 650)))
        XCTAssertEqual(RegisterMap.effectiveMinWindRaw(telemetry: heating), 650)
        XCTAssertEqual(RegisterMap.steppedPowerRaw(base: 650, delta: -10, minRaw: 650), 650)
        XCTAssertEqual(RegisterMap.steppedPowerRaw(base: 650, delta: 10, minRaw: 650), 660)
        XCTAssertEqual(RegisterMap.steppedPowerRaw(base: 995, delta: 10, minRaw: 650), 1000)

        let standby = Telemetry(registers: registers((11, 0), (15, 0), (28, 650)))
        XCTAssertEqual(RegisterMap.effectiveMinWindRaw(telemetry: standby), 0)
        XCTAssertEqual(RegisterMap.steppedPowerRaw(base: 650, delta: -10, minRaw: 0), 640)
    }
}

final class DemoDataTests: XCTestCase {

    func testRegistersDecodeToTheSameValuesAsTheCurve() {
        XCTAssertEqual(DemoData.beanTemp(at: 0), DemoData.chargeTemp, accuracy: 0.0001)
        XCTAssertTrue(DemoData.beanTemp(at: 300) < DemoData.beanTemp(at: 600))
        XCTAssertTrue(DemoData.beanTemp(at: 2400) < 215)

        let telemetry = Telemetry(registers: DemoData.registers(at: 480))
        XCTAssertEqual(telemetry.seconds, 480)
        XCTAssertEqual(telemetry.beanTemp ?? 0, DemoData.beanTemp(at: 480), accuracy: 0.06)
        XCTAssertEqual(telemetry.targetTemp ?? 0, DemoData.targetTemp(at: 480), accuracy: 0.06)
        XCTAssertEqual(telemetry.firePower ?? 0, DemoData.firePower(at: 480), accuracy: 0.06)
        XCTAssertEqual(telemetry.pidEnabled, true)
    }

    func testDemoRecordsAreConsistent() {
        let records = DemoData.records()
        XCTAssertEqual(records.count, 3)
        for record in records {
            XCTAssertEqual(record.samples.count, record.durationSeconds + 1)
            for event in record.events {
                XCTAssertTrue(event.second <= record.durationSeconds)
            }
        }
        let washed = records[0]
        XCTAssertEqual(washed.firstCrack?.second, 470)
        XCTAssertEqual(washed.developmentSeconds, 160)
        XCTAssertEqual(washed.developmentPercent ?? 0, 160.0 / 630.0 * 100, accuracy: 0.001)
        XCTAssertFalse(records[2].finished)
        // 新的排在前面
        XCTAssertTrue(records[0].startedAt > records[1].startedAt)
    }

    func testDemoCurvesHaveTargetsEverySecond() {
        for curve in DemoData.curves() {
            XCTAssertEqual(curve.temperatures.count, curve.durationSeconds + 1)
            XCTAssertNotNil(curve.target(at: 0))
            XCTAssertNil(curve.target(at: curve.durationSeconds + 1))
        }
        XCTAssertEqual(DemoData.curves()[0].markers.map(\.label), ["脱水", "一爆", "出豆"])
    }
}
