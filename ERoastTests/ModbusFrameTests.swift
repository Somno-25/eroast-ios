import XCTest
@testable import ERoast

final class ModbusFrameTests: XCTestCase {

    // MARK: CRC

    func testCRCMatchesStandardCheckValue() {
        let check = Array("123456789".utf8)
        XCTAssertEqual(Modbus.crc16(check), 0x4B37)
    }

    func testCRCIsValidChecksLowByteFirst() {
        // 01 03 00 02 00 07 + CRC(A5 C8)
        XCTAssertTrue(Modbus.crcIsValid([0x01, 0x03, 0x00, 0x02, 0x00, 0x07, 0xA5, 0xC8]))
        XCTAssertFalse(Modbus.crcIsValid([0x01, 0x03, 0x00, 0x02, 0x00, 0x07, 0xC8, 0xA5]))
    }

    // MARK: 构造请求

    func testReadRequestBytes() {
        XCTAssertEqual(Modbus.readRequest(start: 2, count: 7),
                       [0x01, 0x03, 0x00, 0x02, 0x00, 0x07, 0xA5, 0xC8])
    }

    func testWriteSingleRequestBytes() {
        // R11 = 650（火力 65.0%）
        XCTAssertEqual(Modbus.writeSingleRequest(address: 11, value: 650),
                       [0x01, 0x06, 0x00, 0x0B, 0x02, 0x8A, 0x78, 0xCF])
    }

    func testBatchesCoverOfficialRanges() {
        XCTAssertEqual(RegisterMap.batches.map(\.start), [2, 9, 16, 23])
        XCTAssertTrue(RegisterMap.batches.allSatisfy { $0.count == 7 })
    }

    // MARK: 解析

    func testParseReadResponse() throws {
        let frame: [UInt8] = [0x01, 0x03, 0x04, 0x00, 0x7B, 0x01, 0xF4, 0x8A, 0x3D]
        let response = try XCTUnwrap(try Modbus.parse(frame, readStart: 4).get())
        XCTAssertEqual(response, .read(start: 4, registers: [123, 500]))
    }

    func testParseWriteAck() throws {
        let frame = Modbus.writeSingleRequest(address: 11, value: 650)
        let response = try XCTUnwrap(try Modbus.parse(frame, readStart: -1).get())
        XCTAssertEqual(response, .writeAck(address: 11, value: 650))
    }

    func testParseExceptionResponse() throws {
        // 非法数据地址：功能码 0x83，异常码 0x02
        let body: [UInt8] = [0x01, 0x83, 0x02]
        let crc = Modbus.crc16(body)
        let frame = body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        let response = try XCTUnwrap(try Modbus.parse(frame, readStart: 0).get())
        XCTAssertEqual(response, .exception(function: 0x03, code: 0x02))
    }

    func testParseRejectsBadCRC() {
        let frame: [UInt8] = [0x01, 0x03, 0x04, 0x00, 0x7B, 0x01, 0xF4, 0x00, 0x00]
        XCTAssertEqual(Modbus.parse(frame, readStart: 4), .failure(.crcMismatch))
    }

    func testExpectedLength() {
        XCTAssertEqual(Modbus.expectedLength(ofHead: [0x01, 0x03, 0x0E, 0x00]), 19)   // 7 个寄存器
        XCTAssertEqual(Modbus.expectedLength(ofHead: [0x01, 0x06, 0x00, 0x0B]), 8)
        XCTAssertEqual(Modbus.expectedLength(ofHead: [0x01, 0x83, 0x02]), 5)
        XCTAssertNil(Modbus.expectedLength(ofHead: [0x01, 0x03, 0x07]))                // 奇数长度非法
        XCTAssertNil(Modbus.expectedLength(ofHead: [0x01, 0x03]))                      // 还不够
    }

    // MARK: 拆帧

    /// 设备返回的读应答：01 03 byteCount data… crc
    private func readResponse(registers: [UInt16]) -> [UInt8] {
        var body: [UInt8] = [0x01, 0x03, UInt8(registers.count * 2)]
        for register in registers {
            body += [UInt8(register >> 8), UInt8(register & 0xFF)]
        }
        let crc = Modbus.crc16(body)
        return body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    func testParserJoinsSplitFrame() {
        let frame = Modbus.writeSingleRequest(address: 11, value: 650)
        var parser = ModbusStreamParser()
        parser.append(Array(frame[0..<3]))
        XCTAssertNil(parser.nextFrame())
        parser.append(Array(frame[3...]))
        XCTAssertEqual(parser.nextFrame(), frame)
        XCTAssertNil(parser.nextFrame())
    }

    func testParserSplitsTwoFramesInOneNotification() {
        let first = readResponse(registers: [100, 200, 300])
        let second = readResponse(registers: [400, 500])
        var parser = ModbusStreamParser()
        parser.append(first + second)
        XCTAssertEqual(parser.nextFrame(), first)
        XCTAssertEqual(parser.nextFrame(), second)
        XCTAssertNil(parser.nextFrame())
    }

    func testParserSkipsLeadingGarbage() {
        let frame = readResponse(registers: [755, 0, 0, 1984])
        var parser = ModbusStreamParser()
        parser.append([0x00, 0xFF, 0x02] + frame)
        XCTAssertEqual(parser.nextFrame(), frame)
    }

    func testParserResyncsWhenFalseHeaderPrecedesValidFrame() {
        let frame = readResponse(registers: [755, 1984])
        var parser = ModbusStreamParser()
        // 01 03 04 看起来像合法帧头（预期 9 字节），但实际只是残余字节，紧接着才是真帧
        parser.append([0x01, 0x03, 0x04] + frame)
        XCTAssertEqual(parser.nextFrame(), frame)
        XCTAssertNil(parser.nextFrame())
    }
}
