import Foundation

/// E-Meter230 在线 PID 自整定纯逻辑引擎（无蓝牙 / 无 UI 依赖，可完整仿真单测）：
/// 1. 预热稳温（stabilizing）：固定安全风力，比例控火平稳逼近校准温区（默认 160 ℃）；
/// 2. 继电振荡（relayOscillation）：Åström–Hägglund 继电反馈（±20% 火力，±1.0℃ 滞回），
///    连续采集 3 个完整波峰/波谷，识别实机当前风力/豆量下的临界增益 Ku 与临界周期 Tu；
/// 3. 固件标度探测（probingScale）：用机器原 P/I/D 开启闭环并对目标温施加 +10℃ 阶跃，
///    实测首 8 秒火力跳变量反推固件 R21 整数的真实物理增益标度，解决固件公式未公开问题；
/// 4. 闭环验证（verifying）：写入新计算的 R20–R23 并再跑 45 秒阶跃跟随，量化超调、稳态误差与火力抖动；
/// 5. 完成并自动停火（completed）：输出校准前后对比报告，支持保留新参数或一键还原原参数。
///
/// 安全守卫：
/// - 硬温度上限 215 ℃：单帧触顶立即触发急停（停火 + 关 PID + 还原原参数）；
/// - 传感器/加热异常守卫：持续高火（≥65%）45 秒温升 < 2 ℃ 立即中止；
/// - 最长运行 480 秒硬超时；风力强制不低于 max(50%, R28)。
struct PIDTunerEngine {

    enum Style: String, CaseIterable, Identifiable, Equatable {
        case conservative
        case balanced
        case responsive

        var id: String { rawValue }

        var title: String {
            switch self {
            case .conservative: return "平稳防超调"
            case .balanced: return "均衡（推荐）"
            case .responsive: return "快速响应"
            }
        }

        var subtitle: String {
            switch self {
            case .conservative: return "超调极小，适合浅烘与精细控温"
            case .balanced: return "兼顾响应速度与稳定性"
            case .responsive: return "跟线更紧，允许轻微超调"
            }
        }

        /// Tyreus-Luyben / 阻尼 Ziegler-Nichols 增益系数
        var kpFactor: Double {
            switch self {
            case .conservative: return 0.33
            case .balanced: return 0.45
            case .responsive: return 0.55
            }
        }

        var tiMultiplier: Double {
            switch self {
            case .conservative: return 2.4
            case .balanced: return 2.2
            case .responsive: return 1.6
            }
        }

        var tdDivisor: Double {
            switch self {
            case .conservative: return 6.0
            case .balanced: return 6.3
            case .responsive: return 8.0
            }
        }
    }

    struct Config: Equatable {
        /// 校准中心豆温（℃），默认 160 ℃（美拉德核心工作温区）
        var setpointTemp: Double = 160.0
        /// 校准期间锁定的风力（%），实际下发时会与 max(50%, R28) 取大值
        var windPercent: Double = 60.0
        /// 调参风格
        var style: Style = .balanced
        /// 继电滞回半宽（℃）
        var hysteresis: Double = 1.0
        /// 继电火力半幅（%）
        var relayAmplitude: Double = 20.0
    }

    enum Phase: Equatable {
        case idle
        case stabilizing
        case relayOscillation(completedCycles: Int, targetCycles: Int)
        case probingScale
        case verifying(elapsed: Int, total: Int)
        case completed(Result)
        case aborted(reason: String, emergency: Bool)

        var isRunning: Bool {
            switch self {
            case .stabilizing, .relayOscillation, .probingScale, .verifying:
                return true
            case .idle, .completed, .aborted:
                return false
            }
        }

        var title: String {
            switch self {
            case .idle: return "准备校准"
            case .stabilizing: return "1/4 · 预热至校准温区"
            case .relayOscillation(let done, let total): return "2/4 · 继电热工识别（\(done)/\(total) 轮）"
            case .probingScale: return "3/4 · 探测固件 PID 标度"
            case .verifying(let elapsed, let total): return "4/4 · 闭环验证（\(elapsed)/\(total)s）"
            case .completed: return "校准完成"
            case .aborted(_, let emergency): return emergency ? "安全急停" : "已中止校准"
            }
        }
    }

    struct Sample: Equatable, Identifiable {
        let elapsed: Int
        let beanTemp: Double
        let targetTemp: Double?
        let firePower: Double
        var id: Int { elapsed }
    }

    struct Result: Equatable {
        let originalParams: MachineParams
        let recommendedParams: MachineParams
        /// 识别出的临界增益 Ku（%/℃）与临界周期 Tu（秒）
        let ultimateGain: Double
        let ultimatePeriod: Double
        /// 探测到的固件每单位 P 对应物理增益（%/℃ per P-unit）
        let estimatedFirmwareScale: Double
        /// 45 秒验证阶段实测指标
        let verificationOvershoot: Double
        let verificationSteadyMAE: Double
        let verificationFireJitter: Double
        /// 给用户看的一句话结论
        let summary: String
    }

    enum Command: Equatable {
        case startHeating(windRaw: Int, fireRaw: Int)
        case setFirePower(raw: Int)
        case enablePID(targetRaw: Int)
        case writePIDParams(MachineParams)
        case setTargetTemp(raw: Int)
        case stopHeating
        case restoreOriginalParams(MachineParams)
    }

    // MARK: - 安全常数

    static let maxSafeTemp: Double = 215.0
    static let maxTotalDurationSeconds: Int = 480
    static let minimumSafeWindPercent: Double = 50.0
    static let requiredRelayCycles: Int = 3
    static let probeDurationSeconds: Int = 20
    static let verifyDurationSeconds: Int = 45
    static let stuckHeatDurationSeconds: Int = 45
    static let stuckHeatMinTempRise: Double = 1.5
    static let maxPreheatFirePercent: Double = 92.0
    static let maxRelayFirePercent: Double = 95.0

    // MARK: - 内部状态

    private(set) var config = Config()
    private(set) var originalParams = MachineParams(from: nil)
    private(set) var candidateParams: MachineParams?
    private(set) var phase: Phase = .idle
    private(set) var samples: [Sample] = []
    private(set) var elapsedSeconds: Int = 0
    private(set) var effectiveWindPercent: Double = 60.0

    private var lastCommandedFireRaw: Int?
    private var stableWindowSeconds = 0
    /// 阶段 1 自适应积分基线火力（%）：自动收敛到当前风力/豆量在目标温度下的真实热平衡火力
    private var preheatIntegralFire: Double = 55.0

    // 继电振荡追踪
    private var relayHigh = true
    private var relayBaseFire: Double = 55.0
    private var relayStartElapsed = 0

    // 标度探测追踪
    private var ultimateGainKu: Double = 4.0
    private var ultimatePeriodTu: Double = 28.0
    private var probeStartElapsed = 0
    private var probeBaseFire: Double = 45.0
    private var probeTargetTemp: Double = 170.0
    private var probePeakFire: Double = 45.0
    private var estimatedScaleP: Double = 0.65

    // 验证阶段追踪
    private var verifyStartElapsed = 0
    private var verifyTargetTemp: Double = 170.0
    private var verifyTemps: [Double] = []
    private var verifyFires: [Double] = []

    // 加热异常检测
    private var highFireStreakSeconds = 0
    private var highFireStartTemp: Double?

    /// 启动新一轮在线校准，返回初始下发指令序列。
    mutating func start(
        config: Config,
        originalParams: MachineParams,
        hardwareMinWindPercent: Double?
    ) -> [Command] {
        var sanitized = config
        sanitized.setpointTemp = min(185.0, max(130.0, config.setpointTemp))
        let floorWind = max(Self.minimumSafeWindPercent, hardwareMinWindPercent ?? 0)
        effectiveWindPercent = min(100.0, max(floorWind, config.windPercent))
        sanitized.windPercent = effectiveWindPercent

        self.config = sanitized
        self.originalParams = originalParams
        self.candidateParams = nil
        self.samples = []
        self.elapsedSeconds = 0
        self.stableWindowSeconds = 0
        self.preheatIntegralFire = 55.0
        self.verifyTemps = []
        self.verifyFires = []
        self.highFireStreakSeconds = 0
        self.highFireStartTemp = nil
        self.phase = .stabilizing

        let initFireRaw = 800 // 80.0% 起步预热火力
        self.lastCommandedFireRaw = initFireRaw
        let windRaw = Int((effectiveWindPercent * 10).rounded())
        return [.startHeating(windRaw: windRaw, fireRaw: initFireRaw)]
    }

    /// 手动取消或外部异常中止，返回立即停火 + 还原原参数指令。
    mutating func abort(reason: String, emergency: Bool = false) -> [Command] {
        guard phase.isRunning else { return [] }
        let hadWrittenCandidate: Bool = {
            if case .verifying = phase { return true }
            return false
        }()
        phase = .aborted(reason: reason, emergency: emergency)
        var commands: [Command] = [.stopHeating]
        if hadWrittenCandidate {
            commands.append(.restoreOriginalParams(originalParams))
        }
        return commands
    }

    /// 每秒消费一帧实测遥测，推进状态机并返回本秒需要下发给烘豆机的指令列表。
    mutating func tick(beanTemp: Double, currentFirePower: Double?) -> [Command] {
        guard phase.isRunning else { return [] }
        elapsedSeconds += 1

        let fireNow = currentFirePower ?? lastCommandedFireRaw.map { Double($0) / 10.0 } ?? 0
        let activeTarget: Double? = {
            switch phase {
            case .stabilizing, .relayOscillation: return config.setpointTemp
            case .probingScale: return probeTargetTemp
            case .verifying: return verifyTargetTemp
            default: return nil
            }
        }()
        samples.append(Sample(elapsed: elapsedSeconds, beanTemp: beanTemp, targetTemp: activeTarget, firePower: fireNow))

        // 1. 硬过温保护（最高优先级）
        if beanTemp >= Self.maxSafeTemp {
            return abort(
                reason: String(format: "豆温达到安全上限 %.1f ℃（≥ %.0f ℃），已自动停火保护", beanTemp, Self.maxSafeTemp),
                emergency: true
            )
        }

        // 2. 总时长硬超时保护
        if elapsedSeconds >= Self.maxTotalDurationSeconds {
            return abort(reason: "校准耗时超过 8 分钟上限，已自动停火保护", emergency: true)
        }

        // 3. 满火爬温异常保护：仅当处于预热/探测阶段、火力 ≥88% 且距离目标仍低 >8℃，连续 45 秒温升 <1.5℃ 才判定加热能力不足或探头异常
        let belowTargetByMoreThan8 = activeTarget.map { ($0 - beanTemp) > 8.0 } ?? false
        if fireNow >= 88.0 && belowTargetByMoreThan8 {
            if highFireStartTemp == nil {
                highFireStartTemp = beanTemp
                highFireStreakSeconds = 1
            } else {
                highFireStreakSeconds += 1
                if highFireStreakSeconds >= Self.stuckHeatDurationSeconds,
                   let baseTemp = highFireStartTemp,
                   beanTemp - baseTemp < Self.stuckHeatMinTempRise {
                    return abort(
                        reason: String(format: "持续高火 45 秒温升不足（当前 %.1f ℃），请适当降低校准温度或风力后重试，已自动停火", beanTemp),
                        emergency: true
                    )
                }
            }
        } else {
            highFireStreakSeconds = 0
            highFireStartTemp = nil
        }

        switch phase {
        case .stabilizing:
            return handleStabilizing(beanTemp: beanTemp)
        case .relayOscillation:
            return handleRelayOscillation(beanTemp: beanTemp)
        case .probingScale:
            return handleProbingScale(beanTemp: beanTemp, currentFirePower: fireNow)
        case .verifying:
            return handleVerifying(beanTemp: beanTemp, currentFirePower: fireNow)
        case .idle, .completed, .aborted:
            return []
        }
    }

    // MARK: - 阶段 1：自适应 PI 预热稳温（自动找到当前风力/豆量下的真实热平衡火力）

    private mutating func handleStabilizing(beanTemp: Double) -> [Command] {
        let error = config.setpointTemp - beanTemp
        // 仅在距离目标不太远（|error| <= 40℃）时累积积分，避免冷机阶段积分饱和过冲，同时彻底消除高风/空锅稳态差
        if abs(error) <= 40.0 {
            preheatIntegralFire = min(Self.maxPreheatFirePercent, max(20.0, preheatIntegralFire + error * 0.08))
        }
        let desiredFirePercent = min(Self.maxPreheatFirePercent, max(15.0, preheatIntegralFire + error * 1.1))

        if abs(error) <= 3.5 {
            stableWindowSeconds += 1
        } else {
            stableWindowSeconds = 0
        }

        if stableWindowSeconds >= 8 {
            // 继承实测热平衡火力作为继电中心，确保高/低两档围绕目标温度对称振荡
            let effectiveAmp = min(config.relayAmplitude, max(12.0, min(Self.maxRelayFirePercent - preheatIntegralFire, preheatIntegralFire - 15.0)))
            relayBaseFire = min(Self.maxRelayFirePercent - 12.0, max(25.0, preheatIntegralFire))
            if effectiveAmp < config.relayAmplitude {
                config.relayAmplitude = max(12.0, effectiveAmp)
            }
            relayHigh = beanTemp <= config.setpointTemp
            relayStartElapsed = elapsedSeconds
            phase = .relayOscillation(completedCycles: 0, targetCycles: Self.requiredRelayCycles)
            let fireRaw = relayFireRaw(high: relayHigh)
            lastCommandedFireRaw = fireRaw
            return [.setFirePower(raw: fireRaw)]
        }

        // 火力变化超过 1% 再写寄存器，避免每秒发微小抖动指令占用 BLE 空口
        let nextRaw = Int((desiredFirePercent * 10).rounded())
        if let prev = lastCommandedFireRaw, abs(nextRaw - prev) < 10 {
            return []
        }
        lastCommandedFireRaw = nextRaw
        return [.setFirePower(raw: nextRaw)]
    }

    // MARK: - 阶段 2：Åström–Hägglund 继电振荡

    private func relayFireRaw(high: Bool) -> Int {
        let percent = high
            ? min(Self.maxRelayFirePercent, relayBaseFire + config.relayAmplitude)
            : max(15.0, relayBaseFire - config.relayAmplitude)
        return Int((percent * 10).rounded())
    }

    private mutating func handleRelayOscillation(beanTemp: Double) -> [Command] {
        var commands: [Command] = []

        if relayHigh, beanTemp >= config.setpointTemp + config.hysteresis {
            relayHigh = false
            let fireRaw = relayFireRaw(high: false)
            lastCommandedFireRaw = fireRaw
            commands.append(.setFirePower(raw: fireRaw))
        } else if !relayHigh, beanTemp <= config.setpointTemp - config.hysteresis {
            relayHigh = true
            let fireRaw = relayFireRaw(high: true)
            lastCommandedFireRaw = fireRaw
            commands.append(.setFirePower(raw: fireRaw))
        }

        let relaySamples = samples.filter { $0.elapsed >= relayStartElapsed }
        let extracted = Self.extractExtrema(from: relaySamples, setpoint: config.setpointTemp)
        let completedCycles = min(extracted.peaks.count, extracted.troughs.count)
        let effectiveCycles = max(0, completedCycles - 1) // 丢弃第 1 轮启动过渡

        if effectiveCycles >= Self.requiredRelayCycles || (elapsedSeconds - relayStartElapsed >= 160 && effectiveCycles >= 2) {
            let validPeaks = Array(extracted.peaks.dropFirst())
            let validTroughs = Array(extracted.troughs.dropFirst())
            let (ku, tu) = Self.computeRelayModel(
                peaks: validPeaks,
                troughs: validTroughs,
                relayAmplitude: config.relayAmplitude,
                hysteresis: config.hysteresis
            )
            ultimateGainKu = ku
            ultimatePeriodTu = tu

            // 进入阶段 3：固件标度探测（打开原 PID，给 +10℃ 目标阶跃观察机器火力增量）
            probeStartElapsed = elapsedSeconds
            probeBaseFire = samples.last?.firePower ?? relayBaseFire
            probePeakFire = probeBaseFire
            probeTargetTemp = min(198.0, beanTemp + 10.0)
            phase = .probingScale
            let targetRaw = Int((probeTargetTemp * 10).rounded())
            return [.enablePID(targetRaw: targetRaw)]
        }

        phase = .relayOscillation(completedCycles: min(effectiveCycles, Self.requiredRelayCycles), targetCycles: Self.requiredRelayCycles)
        return commands
    }

    // MARK: - 阶段 3：固件 PID 标度自校准

    private mutating func handleProbingScale(beanTemp: Double, currentFirePower: Double) -> [Command] {
        let elapsedInProbe = elapsedSeconds - probeStartElapsed
        if elapsedInProbe <= 8 {
            probePeakFire = max(probePeakFire, currentFirePower)
        }

        guard elapsedInProbe >= Self.probeDurationSeconds else { return [] }

        // 根据首 8 秒最大火力跳变量估算固件每单位 P 对应的物理增益（%/℃）
        let fireJump = max(0.0, probePeakFire - probeBaseFire)
        let stepError = 10.0
        let origP = Double(max(1, originalParams.paramP))
        if fireJump >= 5.0 && probePeakFire < 98.0 {
            let rawScale = (fireJump / stepError) / origP
            estimatedScaleP = min(2.5, max(0.18, rawScale))
        } else {
            // 若火力打满饱和或原始 P=0，采用 E-Meter230 实机经验基准标度
            estimatedScaleP = 0.65
        }

        let recommended = Self.synthesizeParams(
            ku: ultimateGainKu,
            tu: ultimatePeriodTu,
            scaleP: estimatedScaleP,
            style: config.style,
            original: originalParams
        )
        candidateParams = recommended

        // 进入阶段 4：写入推荐参数并跑 45 秒闭环阶跃验证
        verifyStartElapsed = elapsedSeconds
        verifyTargetTemp = min(200.0, max(config.setpointTemp + 8.0, beanTemp + 8.0))
        verifyTemps = []
        verifyFires = []
        phase = .verifying(elapsed: 0, total: Self.verifyDurationSeconds)
        let targetRaw = Int((verifyTargetTemp * 10).rounded())
        return [
            .writePIDParams(recommended),
            .setTargetTemp(raw: targetRaw),
        ]
    }

    // MARK: - 阶段 4：闭环验证与评分

    private mutating func handleVerifying(beanTemp: Double, currentFirePower: Double) -> [Command] {
        verifyTemps.append(beanTemp)
        verifyFires.append(currentFirePower)
        let elapsedInVerify = elapsedSeconds - verifyStartElapsed

        if elapsedInVerify < Self.verifyDurationSeconds {
            phase = .verifying(elapsed: elapsedInVerify, total: Self.verifyDurationSeconds)
            return []
        }

        let overshoot = max(0.0, (verifyTemps.max() ?? verifyTargetTemp) - verifyTargetTemp)
        let tailTemps = verifyTemps.suffix(15)
        let steadyMAE: Double = tailTemps.isEmpty
            ? 0
            : tailTemps.reduce(0.0) { $0 + abs($1 - verifyTargetTemp) } / Double(tailTemps.count)

        let fireJitter: Double = {
            guard verifyFires.count >= 2 else { return 0 }
            var totalDiff = 0.0
            for i in 1..<verifyFires.count {
                totalDiff += abs(verifyFires[i] - verifyFires[i - 1])
            }
            return totalDiff / Double(verifyFires.count - 1)
        }()

        let recommended = candidateParams ?? originalParams
        let summary: String
        if overshoot <= 1.5 && steadyMAE <= 1.2 {
            summary = "闭环验证表现优秀：超调仅 \(String(format: "%.1f", overshoot))℃，稳态误差 \(String(format: "%.1f", steadyMAE))℃，建议保留新参数。"
        } else if overshoot <= 3.0 && steadyMAE <= 2.5 {
            summary = "闭环验证表现良好：超调 \(String(format: "%.1f", overshoot))℃，稳态误差 \(String(format: "%.1f", steadyMAE))℃，可直接用于跟线烘焙。"
        } else {
            summary = "验证阶段波动偏大（超调 \(String(format: "%.1f", overshoot))℃，误差 \(String(format: "%.1f", steadyMAE))℃），建议切换「平稳防超调」重测或恢复原参数。"
        }

        let result = Result(
            originalParams: originalParams,
            recommendedParams: recommended,
            ultimateGain: ultimateGainKu,
            ultimatePeriod: ultimatePeriodTu,
            estimatedFirmwareScale: estimatedScaleP,
            verificationOvershoot: overshoot,
            verificationSteadyMAE: steadyMAE,
            verificationFireJitter: fireJitter,
            summary: summary
        )
        phase = .completed(result)
        return [.stopHeating]
    }

    // MARK: - 纯算法静态函数（便于直接单测）

    /// 从继电振荡段采样中按跨中心点半周期提取每个完整波峰与波谷。
    static func extractExtrema(
        from samples: [Sample],
        setpoint: Double
    ) -> (peaks: [(sec: Int, temp: Double)], troughs: [(sec: Int, temp: Double)]) {
        guard samples.count >= 6 else { return ([], []) }
        var peaks: [(sec: Int, temp: Double)] = []
        var troughs: [(sec: Int, temp: Double)] = []

        var inUpper = samples[0].beanTemp >= setpoint
        var extremeSec = samples[0].elapsed
        var extremeTemp = samples[0].beanTemp

        for s in samples.dropFirst() {
            let nowUpper = s.beanTemp >= setpoint
            if nowUpper == inUpper {
                if inUpper {
                    if s.beanTemp > extremeTemp {
                        extremeTemp = s.beanTemp
                        extremeSec = s.elapsed
                    }
                } else {
                    if s.beanTemp < extremeTemp {
                        extremeTemp = s.beanTemp
                        extremeSec = s.elapsed
                    }
                }
            } else {
                // 穿过中心点：封存刚才这个半周期的真实极值
                if inUpper {
                    peaks.append((sec: extremeSec, temp: extremeTemp))
                } else {
                    troughs.append((sec: extremeSec, temp: extremeTemp))
                }
                inUpper = nowUpper
                extremeSec = s.elapsed
                extremeTemp = s.beanTemp
            }
        }
        return (peaks, troughs)
    }

    /// Åström–Hägglund 描述函数法计算临界增益 Ku（%/℃）与临界周期 Tu（秒）。
    static func computeRelayModel(
        peaks: [(sec: Int, temp: Double)],
        troughs: [(sec: Int, temp: Double)],
        relayAmplitude: Double,
        hysteresis: Double
    ) -> (ku: Double, tu: Double) {
        let meanPeak = peaks.isEmpty ? 162.0 : peaks.map(\.temp).reduce(0, +) / Double(peaks.count)
        let meanTrough = troughs.isEmpty ? 158.0 : troughs.map(\.temp).reduce(0, +) / Double(troughs.count)
        let amplitude = max(0.6, (meanPeak - meanTrough) / 2.0)

        var periods: [Double] = []
        if peaks.count >= 2 {
            for i in 1..<peaks.count {
                let dt = Double(peaks[i].sec - peaks[i - 1].sec)
                if dt >= 6 { periods.append(dt) }
            }
        }
        if periods.isEmpty, troughs.count >= 2 {
            for i in 1..<troughs.count {
                let dt = Double(troughs[i].sec - troughs[i - 1].sec)
                if dt >= 6 { periods.append(dt) }
            }
        }
        let tu = periods.isEmpty ? 28.0 : max(8.0, min(120.0, periods.reduce(0, +) / Double(periods.count)))
        let effAmp = sqrt(max(amplitude * amplitude - hysteresis * hysteresis, (amplitude * 0.5) * (amplitude * 0.5)))
        let ku = min(40.0, max(0.5, (4.0 * relayAmplitude) / (.pi * effAmp)))
        return (ku, tu)
    }

    /// 结合识别出的 (Ku, Tu) 与探测到的固件增益标度 scaleP，合成安全的 E-Meter230 整型 R20–R23 参数。
    static func synthesizeParams(
        ku: Double,
        tu: Double,
        scaleP: Double,
        style: Style,
        original: MachineParams
    ) -> MachineParams {
        let targetKp = ku * style.kpFactor
        let ti = max(12.0, tu * style.tiMultiplier)
        let td = max(1.0, tu / style.tdDivisor)

        // 保持 1000ms（与 1Hz 曲线跟随对齐）；若用户原值在 500...2000ms 内则沿用
        let cycleMs = (500...2000).contains(original.pidCycle) ? original.pidCycle : 1000
        let cycleSec = Double(cycleMs) / 1000.0

        let rawP = Int((targetKp / max(0.15, scaleP)).rounded())
        let clampedP = min(45, max(2, rawP))

        // 固件积分项相对比例项通常偏敏感（默认 P=6, I=1），按 cycle/Ti 保守换算并限制在 [1, 15]
        let rawI = Int((Double(clampedP) * (cycleSec / ti) * 8.0).rounded())
        let clampedI = min(15, max(1, rawI))

        // 微分项抑制超调但过高会放大小数噪声（默认 P=6, D=8），限制在 [2, 35]
        let rawD = Int((Double(clampedP) * (td / max(1.0, cycleSec)) * 0.35).rounded())
        let clampedD = min(35, max(2, rawD))

        var next = original
        next.pidCycle = cycleMs
        next.paramP = clampedP
        next.paramI = clampedI
        next.paramD = clampedD
        return next
    }
}
