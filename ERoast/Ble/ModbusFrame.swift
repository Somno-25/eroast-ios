import Foundation

/// Modbus RTU 帧的构造、校验与解析。纯函数，不依赖蓝牙，方便单元测试。
/// 协议细节见 docs/eroast-protocol.md。
enum Modbus {
    static let slaveAddress: UInt8 = 0x01

    enum FunctionCode: UInt8 {
        case readHolding = 0x03
        case writeSingle = 0x06
    }

    enum FrameError: Error, Equatable {
        case tooShort
        case crcMismatch
        case badSlaveAddress
        case badFunctionCode
        case badByteCount
    }

    enum Response: Equatable {
        case read(start: Int, registers: [UInt16])
        case writeAck(address: Int, value: UInt16)
        case exception(function: UInt8, code: UInt8)
    }

    // MARK: - CRC

    /// 标准 Modbus CRC16：初值 0xFFFF，多项式 0xA001。
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 0x0001 != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    static func crcIsValid(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 4 else { return false }
        let body = Array(frame.dropLast(2))
        let received = UInt16(frame[frame.count - 2]) | (UInt16(frame[frame.count - 1]) << 8)
        return crc16(body) == received
    }

    private static func framed(_ body: [UInt8]) -> [UInt8] {
        let crc = crc16(body)
        return body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    // MARK: - 构造请求

    /// FC03 读保持寄存器：01 03 startHi startLo qtyHi qtyLo crcLo crcHi
    static func readRequest(start: Int, count: Int) -> [UInt8] {
        framed([
            slaveAddress, FunctionCode.readHolding.rawValue,
            UInt8((start >> 8) & 0xFF), UInt8(start & 0xFF),
            UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF),
        ])
    }

    /// FC06 写单个寄存器：01 06 addrHi addrLo valHi valLo crcLo crcHi
    static func writeSingleRequest(address: Int, value: Int) -> [UInt8] {
        framed([
            slaveAddress, FunctionCode.writeSingle.rawValue,
            UInt8((address >> 8) & 0xFF), UInt8(address & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF),
        ])
    }

    // MARK: - 拆帧

    /// 根据帧头判断整帧长度（含 2 字节 CRC）。头部非法时返回 nil。
    static func expectedLength(ofHead head: [UInt8]) -> Int? {
        guard head.count >= 3 else { return nil }
        guard head[0] == slaveAddress else { return nil }
        let function = head[1]
        if function & 0x80 != 0 { return 5 }
        switch function {
        case FunctionCode.readHolding.rawValue:
            let byteCount = Int(head[2])
            guard byteCount > 0, byteCount <= 62, byteCount % 2 == 0 else { return nil }
            return 5 + byteCount
        case FunctionCode.writeSingle.rawValue:
            return 8
        default:
            return nil
        }
    }

    /// 解析一条完整帧。读应答里不含起始地址，所以要由调用方传入发起读取时的 `readStart`。
    static func parse(_ frame: [UInt8], readStart: Int) -> Result<Response, FrameError> {
        guard frame.count >= 5 else { return .failure(.tooShort) }
        guard crcIsValid(frame) else { return .failure(.crcMismatch) }
        guard frame[0] == slaveAddress else { return .failure(.badSlaveAddress) }
        let function = frame[1]
        if function & 0x80 != 0 {
            return .success(.exception(function: function & 0x7F, code: frame[2]))
        }
        switch function {
        case FunctionCode.readHolding.rawValue:
            let byteCount = Int(frame[2])
            guard byteCount % 2 == 0, byteCount > 0, frame.count == byteCount + 5 else {
                return .failure(.badByteCount)
            }
            var registers: [UInt16] = []
            for index in 0..<(byteCount / 2) {
                registers.append((UInt16(frame[3 + index * 2]) << 8) | UInt16(frame[4 + index * 2]))
            }
            return .success(.read(start: readStart, registers: registers))
        case FunctionCode.writeSingle.rawValue:
            guard frame.count == 8 else { return .failure(.badByteCount) }
            let address = (Int(frame[2]) << 8) | Int(frame[3])
            let value = (UInt16(frame[4]) << 8) | UInt16(frame[5])
            return .success(.writeAck(address: address, value: value))
        default:
            return .failure(.badFunctionCode)
        }
    }
}

/// 把通知收到的字节流拼成完整的帧。BLE 一次通知可能只有半帧，也可能包含多帧。
struct ModbusStreamParser {
    private(set) var buffer: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    mutating func reset() {
        buffer.removeAll()
    }

    /// 取出下一条完整且 CRC 正确的帧；数据不够时返回 nil。头部非法时丢一个字节重新对齐。
    mutating func nextFrame() -> [UInt8]? {
        while buffer.count >= 3 {
            guard let length = Modbus.expectedLength(ofHead: buffer) else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= length else { return nil }
            let frame = Array(buffer.prefix(length))
            if Modbus.crcIsValid(frame) {
                buffer.removeFirst(length)
                return frame
            }
            // CRC 不对说明这里不是真正的帧头，只丢 1 字节继续滑窗对齐，避免吞掉紧随其后的有效帧
            buffer.removeFirst()
        }
        return nil
    }
}
