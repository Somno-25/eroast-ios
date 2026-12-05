import XCTest
@testable import ERoast

final class DeviceFilterTests: XCTestCase {

    func testAcceptsEMeterNames() {
        XCTAssertTrue(ERoastCentral.matches(name: "E-Meter BLE"))
        XCTAssertTrue(ERoastCentral.matches(name: "E-Meter-01"))
        XCTAssertTrue(ERoastCentral.matches(name: "e-meter ble"))
        XCTAssertTrue(ERoastCentral.matches(name: "  E-Meter BLE  "))
    }

    func testRejectsOtherDevices() {
        XCTAssertFalse(ERoastCentral.matches(name: "HB-M6S-E"))
        XCTAssertFalse(ERoastCentral.matches(name: "SUPVAN T50"))
        XCTAssertFalse(ERoastCentral.matches(name: ""))
        XCTAssertFalse(ERoastCentral.matches(name: "XXE-Meter"))
    }
}
