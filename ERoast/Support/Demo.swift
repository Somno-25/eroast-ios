import Foundation

/// 演示模式：用 `--demo-screen <页面>` 启动时不连蓝牙，用假数据把指定页面填满。
/// CI 借此在模拟器里给每个页面截图，用来检查界面（本机没有 Swift 编译器和模拟器）。
enum Demo {
    enum Screen: String, CaseIterable {
        case roast        // 烘焙页，记录到一半
        case following    // 烘焙页，正在跟随曲线
        case disconnected // 烘焙页，跟随途中蓝牙断开
        case empty        // 烘焙页，没有连接
        case settings
        case curves
        case devices
        case records
        case record       // 一锅的详情
        case editor       // 横屏曲线编辑器
    }

    static var screen: Screen? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--demo-screen"), index + 1 < arguments.count else { return nil }
        return Screen(rawValue: arguments[index + 1])
    }
}

/// 演示用的假数据：一条从 68 ℃ 慢慢逼近 215 ℃ 的豆温曲线
enum DemoData {
    /// 演示从这一秒开始继续往下走
    static let now = 520
    static let chargeTemp = 68.0
    static let deviceName = "E-Meter230 BLE"

    /// timeConstant 越大升得越慢
    static func beanTemp(at second: Int, timeConstant: Double = 300) -> Double {
        215 - (215 - chargeTemp) * exp(-Double(second) / timeConstant)
    }

    static func targetTemp(at second: Int) -> Double {
        beanTemp(at: second) + 2
    }

    static func firePower(at second: Int) -> Double {
        max(35, 80 - Double(second) / 12)
    }

    static func windPower(at second: Int) -> Double {
        min(75, 45 + Double(second) / 20)
    }

    /// 模拟一轮轮询读到的寄存器
    static func registers(at second: Int) -> [Int: UInt16] {
        func tenths(_ value: Double) -> UInt16 { UInt16((value * 10).rounded()) }
        let address = RegisterMap.Address.self
        return [
            address.roastTime: UInt16(second),
            address.beanTemp: tenths(beanTemp(at: second)),
            address.targetTemp: tenths(targetTemp(at: second)),
            address.firePower: tenths(firePower(at: second)),
            address.windPower: tenths(windPower(at: second)),
            address.pid: 1,
            address.pidCycle: 2000,
            address.paramP: 6,
            address.paramI: 1,
            address.paramD: 8,
            address.windDelay: 30,
            address.minWindPower: 450,
            address.hotPowerLimit: 1000,
        ]
    }

    static let dryingSecond = 210
    static let firstCrackSecond = 480

    static func events() -> [RoastEvent] {
        [
            RoastEvent(second: dryingSecond, beanTemp: beanTemp(at: dryingSecond), kind: .drying),
            RoastEvent(second: firstCrackSecond, beanTemp: beanTemp(at: firstCrackSecond), kind: .firstCrack),
        ]
    }

    static func sample(at second: Int, timeConstant: Double = 300) -> RoastSample {
        RoastSample(second: second,
                    beanTemp: (beanTemp(at: second, timeConstant: timeConstant) * 10).rounded() / 10,
                    targetTemp: (targetTemp(at: second) * 10).rounded() / 10,
                    firePower: firePower(at: second),
                    windPower: windPower(at: second))
    }

    static func samples(seconds: Int, timeConstant: Double = 300) -> [RoastSample] {
        (0...seconds).map { sample(at: $0, timeConstant: timeConstant) }
    }

    /// 三锅以前烘的：一锅浅烘、一锅中深烘、一锅没结束的
    static func records() -> [RoastRecord] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func started(daysAgo: Int, hour: Int, minute: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            return day.addingTimeInterval(Double(hour * 3600 + minute * 60))
        }

        var washed = RoastRecord(startedAt: started(daysAgo: 1, hour: 14, minute: 20),
                                 deviceName: deviceName,
                                 beanName: "埃塞俄比亚 耶加雪菲 水洗",
                                 weightInGrams: 120,
                                 note: "浅烘，酸质明亮",
                                 samples: samples(seconds: 630))
        washed.events = [
            RoastEvent(second: 205, beanTemp: beanTemp(at: 205), kind: .drying),
            RoastEvent(second: 470, beanTemp: beanTemp(at: 470), kind: .firstCrack),
            RoastEvent(second: 505, beanTemp: beanTemp(at: 505), kind: .firstCrackEnd),
            RoastEvent(second: 630, beanTemp: beanTemp(at: 630), kind: .drop),
        ]

        var brazil = RoastRecord(startedAt: started(daysAgo: 3, hour: 9, minute: 45),
                                 deviceName: deviceName,
                                 beanName: "巴西 桑托斯 日晒",
                                 weightInGrams: 150,
                                 note: "中深烘，腰果和巧克力",
                                 samples: samples(seconds: 690, timeConstant: 320))
        brazil.events = [
            RoastEvent(second: 220, beanTemp: beanTemp(at: 220, timeConstant: 320), kind: .drying),
            RoastEvent(second: 520, beanTemp: beanTemp(at: 520, timeConstant: 320), kind: .firstCrack),
            RoastEvent(second: 640, beanTemp: beanTemp(at: 640, timeConstant: 320), kind: .secondCrack),
            RoastEvent(second: 690, beanTemp: beanTemp(at: 690, timeConstant: 320), kind: .drop),
        ]

        var unfinished = RoastRecord(startedAt: started(daysAgo: 9, hour: 10, minute: 5),
                                     deviceName: deviceName,
                                     beanName: "哥伦比亚 慧兰",
                                     samples: samples(seconds: 300),
                                     finished: false)
        unfinished.events = [RoastEvent(second: 215, beanTemp: beanTemp(at: 215), kind: .drying)]

        return [washed, brazil, unfinished]
    }

    static func curves() -> [RoastCurve] {
        let direct = RoastCurve(
            name: "preset_direct",
            beanName: "耶加雪菲",
            temperatures: (0...600).map { (beanTemp(at: $0, timeConstant: 290) * 10).rounded() / 10 },
            markers: [
                RoastCurve.Marker(second: 210, label: "脱水"),
                RoastCurve.Marker(second: 480, label: "一爆"),
                RoastCurve.Marker(second: 600, label: "出豆"),
            ]
        )
        let dark = RoastCurve(
            name: "深烘 桑托斯",
            beanName: "桑托斯",
            temperatures: (0...840).map { (beanTemp(at: $0, timeConstant: 360) * 1.04 * 10).rounded() / 10 }
        )
        return [direct, dark]
    }
}
