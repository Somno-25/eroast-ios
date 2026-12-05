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
}
