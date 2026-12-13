import Foundation

/// 烘豆机的保持寄存器表。地址与缩放来自官方 app，详见 docs/eroast-protocol.md 第 5 节。
enum RegisterMap {
    enum Address {
        static let roastTime = 2       // 烘焙计时（秒）；写 0 清零
        static let beanTemp = 4        // 豆温 ×0.1 ℃
        static let targetTemp = 9      // 目标温度 ×0.1 ℃
        static let firePower = 11      // 火力 ×0.1 %
        static let windPower = 12      // 风力 ×0.1 %
        static let startRoast = 13     // 写 1 = 启动
        static let stopOrDrop = 14     // 写 1 = 停止，写 2 = 排豆
        static let pid = 15            // 读：1 = PID 开；写 1 开 / 0 关
        static let pidCycle = 20       // PID 周期（ms）
        static let paramP = 21
        static let paramI = 22
        static let paramD = 23
        static let windDelay = 24
        static let minWindPower = 28   // 最低风力 ×0.1 %
        static let hotPowerLimit = 29  // 热端功率上限 ×0.1 %
    }

    struct Batch: Equatable {
        let start: Int
        let count: Int
    }

    /// 官方 app 的轮询分批：R2–R8、R9–R15（实时数据）、R16–R22、R23–R29（静态参数）。
    static let liveBatches: [Batch] = [
        Batch(start: 2, count: 7),
        Batch(start: 9, count: 7),
    ]

    static let configBatches: [Batch] = [
        Batch(start: 16, count: 7),
        Batch(start: 23, count: 7),
    ]

    static let batches: [Batch] = liveBatches + configBatches

    static let registerCount = 30

    /// 火力、风力寄存器的上限：×0.1 %，即 100.0 %（与官方 app 的 0–100 范围一致）
    static let powerLimit = 1000

    /// 合理烘焙计时上限（4 小时）：机器未就绪或异常读数（如 0xFFFF）不应当成真实秒数
    static let maxPlausibleRoastSeconds = 14_400

    /// 加热状态下固件对风力 R12 强制维持的硬件下限（×0.1 %，来自 R28 最低风力）；待机时无下限。
    static func effectiveMinWindRaw(telemetry: Telemetry?) -> Int {
        guard let telemetry else { return 0 }
        let isHeating = (telemetry.firePower ?? 0) > 0 || telemetry.pidEnabled == true
        guard isHeating, let minWind = telemetry.minWindPower, minWind > 0 else { return 0 }
        return min(powerLimit, Int((minWind * 10).rounded()))
    }

    /// 计算步进调节后的合法原始值（自动钳制在 [minRaw, powerLimit]）。
    static func steppedPowerRaw(base: Int, delta: Int, minRaw: Int = 0) -> Int {
        let lower = min(powerLimit, max(0, minRaw))
        return min(powerLimit, max(lower, base + delta))
    }

    /// 批与批之间、一轮结束后的间隔（纳秒）。缩短空等让实时读数和按钮响应都更快。
    static let batchGap: UInt64 = 120_000_000
    static let cycleGap: UInt64 = 200_000_000

    /// 等待应答的时间：单帧 BLE-UART 正常 40–120 ms，0.7 s 足够且丢包时能快速重试。
    static let readTimeout: TimeInterval = 0.8
    static let writeTimeout: TimeInterval = 0.7
    static let writeRetries = 2
}

/// 一轮轮询读到的寄存器，换算成物理量。
struct Telemetry: Equatable {
    var seconds: Int?
    var beanTemp: Double?       // ℃，已含温度补偿
    var targetTemp: Double?     // ℃
    var firePower: Double?      // %
    var windPower: Double?      // %
    var pidEnabled: Bool?
    var pidCycle: Int?          // ms
    var paramP: Int?
    var paramI: Int?
    var paramD: Int?
    var windDelay: Double?      // %（×0.1，风力变化延迟/阻尼）
    var minWindPower: Double?   // %
    var hotPowerLimit: Double?  // %

    init(registers: [Int: UInt16], temperatureOffset: Double = 0) {
        func raw(_ address: Int) -> UInt16? { registers[address] }
        func tenths(_ address: Int) -> Double? { raw(address).map { Double($0) / 10 } }
        // 温度超过 400 ℃ 不可能是真的（机器没开机或寄存器无效时会读到 0xFFFF 之类的值），当作没有读数
        func temperature(_ address: Int) -> Double? {
            guard let value = tenths(address), value <= 400 else { return nil }
            return value
        }

        seconds = raw(RegisterMap.Address.roastTime).flatMap {
            let value = Int($0)
            return value <= RegisterMap.maxPlausibleRoastSeconds ? value : nil
        }
        beanTemp = temperature(RegisterMap.Address.beanTemp).map { $0 + temperatureOffset }
        targetTemp = temperature(RegisterMap.Address.targetTemp)
        firePower = tenths(RegisterMap.Address.firePower)
        windPower = tenths(RegisterMap.Address.windPower)
        pidEnabled = raw(RegisterMap.Address.pid).map { $0 == 1 }
        pidCycle = raw(RegisterMap.Address.pidCycle).map { Int($0) }
        paramP = raw(RegisterMap.Address.paramP).map { Int($0) }
        paramI = raw(RegisterMap.Address.paramI).map { Int($0) }
        paramD = raw(RegisterMap.Address.paramD).map { Int($0) }
        windDelay = tenths(RegisterMap.Address.windDelay)
        minWindPower = tenths(RegisterMap.Address.minWindPower)
        hotPowerLimit = tenths(RegisterMap.Address.hotPowerLimit)
    }
}
