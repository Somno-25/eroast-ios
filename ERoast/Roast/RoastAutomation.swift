import Foundation

/// 自动风力与自动排豆的纯逻辑状态机（与官方 app 一致，见 docs/eroast-protocol.md 第 7 节）。
/// 不依赖蓝牙和界面，方便单元测试。
struct RoastAutomation {

    struct AutoWindConfig: Equatable {
        var enabled: Bool
        /// 触发切换风力的豆温（℃）
        var triggerTemp: Double
        /// 低于触发豆温时的风力（%）
        var startPower: Double
        /// 达到或超过触发豆温时的风力（%）
        var targetPower: Double
    }

    struct AutoDropConfig: Equatable {
        var enabled: Bool
        /// 触发自动排豆的时间（秒），0 表示不按时间触发
        var triggerSeconds: Int
        /// 触发自动排豆的豆温（℃），0 表示不按温度触发
        var triggerTemp: Double
    }

    enum WindPhase: Equatable {
        case start
        case target
    }

    enum AutoDropReason: Equatable {
        case time(Int)
        case temperature(Double)

        var description: String {
            switch self {
            case .time(let seconds):
                return "计时达到 \(Format.clock(seconds))"
            case .temperature(let temp):
                return String(format: "豆温达到 %.1f ℃", temp)
            }
        }
    }

    private(set) var appliedWindPhase: WindPhase?
    private(set) var lastWindCommandRaw: Int?
    private(set) var lastWindCommandSecond: Int?
    private(set) var windVerificationPending = false
    private(set) var windRetriedForCurrentPhase = false
    /// 本锅内用户手动调节过风力后，暂停自动风力，避免自动逻辑把用户手调的风速又改回去
    private(set) var manualWindOverride = false
    private(set) var autoDropTriggered = false
    private var autoDropRetryAfterSecond: Int?

    mutating func reset() {
        appliedWindPhase = nil
        lastWindCommandRaw = nil
        lastWindCommandSecond = nil
        windVerificationPending = false
        windRetriedForCurrentPhase = false
        manualWindOverride = false
        autoDropTriggered = false
        autoDropRetryAfterSecond = nil
    }

    /// 用户手动加减或直接修改风力时调用：本锅不再自动覆盖风力。
    mutating func noteManualWindAdjustment() {
        manualWindOverride = true
        windVerificationPending = false
    }

    /// 评估当前秒是否需要写风力寄存器（返回 R12 原始值 ×0.1 %，nil 表示无需写入）。
    /// - 首次或豆温跨过触发温度时发出新风力（一旦进入目标风力阶段，不再因豆温抖动切回起始风力）；
    /// - 发出 2 秒后若机器回读的 R12 仍与目标不一致，补发一次；回读一致即结束本阶段校验，不再反复覆盖手动风力。
    mutating func evaluateAutoWind(
        config: AutoWindConfig,
        second: Int,
        beanTemp: Double,
        currentWindRaw: UInt16?,
        minWindRaw: Int = 0
    ) -> Int? {
        guard config.enabled, second > 0, !manualWindOverride else { return nil }
        let desiredPhase: WindPhase = (appliedWindPhase == .target || beanTemp >= config.triggerTemp) ? .target : .start
        let percent = desiredPhase == .start ? config.startPower : config.targetPower
        let floorRaw = min(RegisterMap.powerLimit, max(0, minWindRaw))
        let desiredRaw = max(floorRaw, Int((min(100, max(0, percent)) * 10).rounded()))

        if appliedWindPhase != desiredPhase {
            appliedWindPhase = desiredPhase
            lastWindCommandRaw = desiredRaw
            lastWindCommandSecond = second
            windVerificationPending = true
            windRetriedForCurrentPhase = false
            return desiredRaw
        }

        // 写完 2 秒后回读核对一次：一致就关闭校验；不一致最多补发一次
        if windVerificationPending,
           let sentSecond = lastWindCommandSecond,
           let sentRaw = lastWindCommandRaw,
           second - sentSecond >= 2,
           let actual = currentWindRaw {
            if Int(actual) == sentRaw {
                windVerificationPending = false
                return nil
            }
            if !windRetriedForCurrentPhase {
                windRetriedForCurrentPhase = true
                lastWindCommandSecond = second
                return sentRaw
            }
            windVerificationPending = false
        }

        return nil
    }

    /// 评估当前秒是否需要自动排豆。一锅最多触发一次；若蓝牙写入失败，调用 `noteAutoDropFailed(at:)` 解锁并在 2 秒后重试。
    mutating func evaluateAutoDrop(
        config: AutoDropConfig,
        second: Int,
        beanTemp: Double,
        alreadyDropped: Bool
    ) -> AutoDropReason? {
        guard config.enabled, second > 0, !autoDropTriggered, !alreadyDropped else { return nil }
        if let retryAfter = autoDropRetryAfterSecond, second < retryAfter {
            return nil
        }
        if config.triggerSeconds > 0, second >= config.triggerSeconds {
            autoDropTriggered = true
            autoDropRetryAfterSecond = nil
            return .time(second)
        }
        if config.triggerTemp > 0, beanTemp >= config.triggerTemp {
            autoDropTriggered = true
            autoDropRetryAfterSecond = nil
            return .temperature(beanTemp)
        }
        return nil
    }

    /// 自动排豆 BLE 写入失败时回滚触发锁，允许 2 秒后再次尝试，防止瞬时超时导致永久失灵。
    mutating func noteAutoDropFailed(at second: Int) {
        autoDropTriggered = false
        autoDropRetryAfterSecond = second + 2
    }
}
