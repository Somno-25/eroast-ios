import Foundation

/// 实机测得的风力-火力-温度耦合档案（持久化保存，供后续智能自动风力与风火前馈补偿直接复用）。
struct WindThermalProfile: Codable, Equatable {
    /// 校准时间戳
    var calibratedAt: Date
    /// 基准测试豆温（℃）
    var referenceTemp: Double
    /// 基准工作风力（%）与对应的稳态平衡火力（%）
    var baseWindPercent: Double
    var equilibriumFirePercent: Double
    /// 每提高 10% 风力引起的稳态/短时温降（℃ / 10% wind，正值表示降温）
    var tempDropPer10PctWind: Double
    /// 每提高 10% 风力需要补偿的等效火力（%fire / 10% wind）
    var fireCompensationPer10PctWind: Double
    /// 识别出的临界增益 Ku（%/℃）与临界周期 Tu（秒）
    var ultimateGain: Double
    var ultimatePeriod: Double
    /// 探测到的固件每单位 P 对应的物理增益（%/℃ per P-unit）
    var estimatedFirmwareScale: Double
}

/// E-Meter230 在线 PID 自整定纯逻辑引擎（风力 + 火力全自动接管，无蓝牙 / 无 UI 依赖）：
/// 1. 风火协同预热（stabilizing）：先在安全最低风力下高火快升，逼近校准温区后切到工作风力并自适应 PI 找到真实热平衡点；
/// 2. 风力热敏扫频（probingWind）：锁定平衡火力，主动施加 +15% 风力阶跃 24 秒，测出风力降温灵敏度与等效补火比，为自动风力铺路；
/// 3. 继电振荡识别（relayOscillation）：在工作风力与实测平衡火力中心跑 3 轮对称继电振荡，识别 Ku / Tu；
/// 4. 固件标度探测（probingScale）：用原 P/I/D 开启闭环施加 +10℃ 阶跃，反推固件 R21 真实增益标度；
/// 5. 闭环 + 抗风扰验证（verifying）：写入新 R20–R23 跑 45 秒闭环验证，第 22 秒注入 +10% 风力阶跃检验抗扰能力，完成后自动停火。
///
/// 安全守卫：
/// - 硬温度上限 215 ℃ 立即急停；风力全程不低于 max(50%, R28)；
/// - 满火（≥88%）且低目标 >8℃ 连续 45 秒温升 <1.5℃ 异常急停；最长运行 540 秒硬超时。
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
            case .balanced: return "兼顾响应速度、稳定性与抗风扰"
            case .responsive: return "跟线更紧，允许轻微超调"
            }
        }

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
        /// 调参风格
        var style: Style = .balanced
        /// 继电滞回半宽（℃）
        var hysteresis: Double = 1.0
        /// 继电火力半幅（%）
        var relayAmplitude: Double = 18.0
    }

    enum Phase: Equatable {
        case idle
        case stabilizing
        case probingWind(elapsed: Int, total: Int)
        case relayOscillation(completedCycles: Int, targetCycles: Int)
        case probingScale
        case verifying(elapsed: Int, total: Int)
        case completed(Result)
        case aborted(reason: String, emergency: Bool)

        var isRunning: Bool {
            switch self {
            case .stabilizing, .probingWind, .relayOscillation, .probingScale, .verifying:
                return true
            case .idle, .completed, .aborted:
                return false
            }
        }

        var title: String {
            switch self {
            case .idle: return "准备校准"
            case .stabilizing: return "1/5 · 风火协同预热稳温"
            case .probingWind(let elapsed, let total): return "2/5 · 风力热敏扫频（\(elapsed)/\(total)s）"
            case .relayOscillation(let done, let total): return "3/5 · 继电热工识别（\(done)/\(total) 轮）"
            case .probingScale: return "4/5 · 探测固件 PID 标度"
            case .verifying(let elapsed, let total): return "5/5 · 闭环与抗风扰验证（\(elapsed)/\(total)s）"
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
        let windPower: Double
        var id: Int { elapsed }
    }

    struct Result: Equatable {
        let originalParams: MachineParams
        let recommendedParams: MachineParams
        let thermalProfile: WindThermalProfile
        /// 45 秒闭环验证指标（含第 22 秒 +10% 风力阶跃抗扰最大回落）
        let verificationOvershoot: Double
        let verificationSteadyMAE: Double
        let verificationWindDip: Double
        let verificationFireJitter: Double
        let summary: String
    }

    enum Command: Equatable {
        case startHeating(windRaw: Int, fireRaw: Int)
        case setFirePower(raw: Int)
        case setWindPower(raw: Int)
        case enablePID(targetRaw: Int)
        case writePIDParams(MachineParams)
        case setTargetTemp(raw: Int)
        case stopHeating
        case restoreOriginalParams(MachineParams)
    }

    // MARK: - 安全与阶段常数

    static let maxSafeTemp: Double = 215.0
    static let maxTotalDurationSeconds: Int = 540
    static let minimumSafeWindPercent: Double = 50.0
    static let maxTuningWindPercent: Double = 90.0
    static let windProbeStepPercent: Double = 15.0
    static let windProbeDurationSeconds: Int = 24
    static let requiredRelayCycles: Int = 3
    static let probeDurationSeconds: Int = 20
    static let verifyDurationSeconds: Int = 45
    static let verifyWindStepAtSecond: Int = 22
    static let verifyWindStepPercent: Double = 10.0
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
    /// 安全下限风力（max(50%, R28)）与当前实控工作风力（%）
    private(set) var minSafeWindPercent: Double = 50.0
    private(set) var activeWindPercent: Double = 55.0

    private var baseWorkingWindPercent: Double = 60.0
    private var lastCommandedFireRaw: Int?
    private var lastCommandedWindRaw: Int?
    private var stableWindowSeconds = 0
    private var preheatIntegralFire: Double = 58.0
    private var switchedToWorkingWind = false

    // 阶段 2：风力热敏扫频
    private var windProbeStartElapsed = 0
    private var windProbeBaseTemp: Double = 160.0
    private var windProbeMinTemp: Double = 160.0
    private var windProbeStepApplied: Double = 15.0
    private var equilibriumFirePercent: Double = 60.0
    private var tempDropPer10PctWind: Double = 5.0
    private var fireCompPer10PctWind: Double = 4.0

    // 阶段 3：继电振荡
    private var relayHigh = true
    private var relayBaseFire: Double = 60.0
    private var relayStartElapsed = 0

    // 阶段 4：标度探测
    private var ultimateGainKu: Double = 4.0
    private var ultimatePeriodTu: Double = 28.0
    private var probeStartElapsed = 0
    private var probeBaseFire: Double = 60.0
    private var probeTargetTemp: Double = 170.0
    private var probePeakFire: Double = 60.0
    private var estimatedScaleP: Double = 0.65

    // 阶段 5：闭环与抗风扰验证
    private var verifyStartElapsed = 0
    private var verifyTargetTemp: Double = 170.0
    private var verifyWindDisturbanceApplied = false
    private var verifyTemps: [Double] = []
    private var verifyPostWindTemps: [Double] = []
    private var verifyFires: [Double] = []

    // 加热异常检测
    private var highFireStreakSeconds = 0
    private var highFireStartTemp: Double?

    /// 启动新一轮全自动风火接管 PID 校准。
    mutating func start(
        config: Config,
        originalParams: MachineParams,
        hardwareMinWindPercent: Double?
    ) -> [Command] {
        var sanitized = config
        sanitized.setpointTemp = min(185.0, max(125.0, config.setpointTemp))

        let floorWind = min(80.0, max(Self.minimumSafeWindPercent, hardwareMinWindPercent ?? 0))
        minSafeWindPercent = floorWind
        // 预热段使用安全最低风力快速爬温；进入稳温后切到工作风力（floor + 10%，上限 70% 留足扫频与抗扰空间）
        baseWorkingWindPercent = min(70.0, floorWind + 10.0)
        activeWindPercent = floorWind
        switchedToWorkingWind = false

        self.config = sanitized
        self.originalParams = originalParams
        self.candidateParams = nil
        self.samples = []
        self.elapsedSeconds = 0
        self.stableWindowSeconds = 0
        self.preheatIntegralFire = 58.0
        self.verifyTemps = []
        self.verifyPostWindTemps = []
        self.verifyFires = []
        self.verifyWindDisturbanceApplied = false
        self.highFireStreakSeconds = 0
        self.highFireStartTemp = nil
        self.phase = .stabilizing

        let initFireRaw = 850 // 85.0% 低风快升起步
        let initWindRaw = Int((activeWindPercent * 10).rounded())
        self.lastCommandedFireRaw = initFireRaw
        self.lastCommandedWindRaw = initWindRaw
        return [.startHeating(windRaw: initWindRaw, fireRaw: initFireRaw)]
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

    /// 每秒消费一帧实测遥测，自动协同调度风力与火力。
    mutating func tick(beanTemp: Double, currentFirePower: Double?, currentWindPower: Double? = nil) -> [Command] {
        guard phase.isRunning else { return [] }
        elapsedSeconds += 1

        let fireNow = currentFirePower ?? lastCommandedFireRaw.map { Double($0) / 10.0 } ?? 0
        let windNow = currentWindPower ?? activeWindPercent
        let activeTarget: Double? = {
            switch phase {
            case .stabilizing, .probingWind, .relayOscillation: return config.setpointTemp
            case .probingScale: return probeTargetTemp
            case .verifying: return verifyTargetTemp
            default: return nil
            }
        }()
        samples.append(Sample(
            elapsed: elapsedSeconds,
            beanTemp: beanTemp,
            targetTemp: activeTarget,
            firePower: fireNow,
            windPower: windNow
        ))

        // 1. 硬过温保护
        if beanTemp >= Self.maxSafeTemp {
            return abort(
                reason: String(format: "豆温达到安全上限 %.1f ℃（≥ %.0f ℃），已自动停火保护", beanTemp, Self.maxSafeTemp),
                emergency: true
            )
        }

        // 2. 总时长硬超时保护
        if elapsedSeconds >= Self.maxTotalDurationSeconds {
            return abort(reason: "校准耗时超过 9 分钟上限，已自动停火保护", emergency: true)
        }

        // 3. 满火爬温异常保护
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
                        reason: String(format: "持续满火 45 秒温升不足（当前 %.1f ℃），请适当降低校准温度后重试，已自动停火", beanTemp),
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
        case .probingWind:
            return handleProbingWind(beanTemp: beanTemp)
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

    // MARK: - 阶段 1：风火协同预热稳温

    private mutating func handleStabilizing(beanTemp: Double) -> [Command] {
        var commands: [Command] = []
        let error = config.setpointTemp - beanTemp

        // 逼近目标温 18℃ 以内时，从安全低风平滑切入工作风力
        if !switchedToWorkingWind && error <= 18.0 {
            switchedToWorkingWind = true
            activeWindPercent = baseWorkingWindPercent
            let windRaw = Int((activeWindPercent * 10).rounded())
            if windRaw != lastCommandedWindRaw {
                lastCommandedWindRaw = windRaw
                commands.append(.setWindPower(raw: windRaw))
            }
        }

        // 若工作风力下积分火力已逼近 80% 仍偏冷，自动向下微调 5% 风力（不低于安全下限）给继电振荡留足双向火力余量
        if switchedToWorkingWind && preheatIntegralFire >= 79.0 && error > 3.0 && activeWindPercent > minSafeWindPercent {
            activeWindPercent = max(minSafeWindPercent, activeWindPercent - 5.0)
            baseWorkingWindPercent = activeWindPercent
            let windRaw = Int((activeWindPercent * 10).rounded())
            if windRaw != lastCommandedWindRaw {
                lastCommandedWindRaw = windRaw
                commands.append(.setWindPower(raw: windRaw))
            }
        }

        if abs(error) <= 40.0 {
            preheatIntegralFire = min(Self.maxPreheatFirePercent, max(20.0, preheatIntegralFire + error * 0.09))
        }
        let desiredFirePercent = min(Self.maxPreheatFirePercent, max(15.0, preheatIntegralFire + error * 1.15))

        if switchedToWorkingWind && abs(error) <= 3.5 {
            stableWindowSeconds += 1
        } else {
            stableWindowSeconds = 0
        }

        if stableWindowSeconds >= 8 {
            // 锁定稳态平衡火力，进入阶段 2：风力热敏扫频（为自动风力/风火前馈建立实机参数）
            equilibriumFirePercent = min(82.0, max(25.0, preheatIntegralFire))
            let stepWind = min(Self.maxTuningWindPercent, activeWindPercent + Self.windProbeStepPercent)
            windProbeStepApplied = max(5.0, stepWind - activeWindPercent)
            activeWindPercent = stepWind
            windProbeStartElapsed = elapsedSeconds
            windProbeBaseTemp = beanTemp
            windProbeMinTemp = beanTemp
            phase = .probingWind(elapsed: 0, total: Self.windProbeDurationSeconds)

            let fireRaw = Int((equilibriumFirePercent * 10).rounded())
            let windRaw = Int((activeWindPercent * 10).rounded())
            lastCommandedFireRaw = fireRaw
            lastCommandedWindRaw = windRaw
            return [.setFirePower(raw: fireRaw), .setWindPower(raw: windRaw)]
        }

        let nextRaw = Int((desiredFirePercent * 10).rounded())
        if lastCommandedFireRaw.map({ abs(nextRaw - $0) >= 10 }) ?? true {
            lastCommandedFireRaw = nextRaw
            commands.append(.setFirePower(raw: nextRaw))
        }
        return commands
    }

    // MARK: - 阶段 2：风力热敏扫频（固定火力 + 主动风力阶跃）

    private mutating func handleProbingWind(beanTemp: Double) -> [Command] {
        let elapsedInProbe = elapsedSeconds - windProbeStartElapsed
        windProbeMinTemp = min(windProbeMinTemp, beanTemp)

        if elapsedInProbe < Self.windProbeDurationSeconds {
            phase = .probingWind(elapsed: elapsedInProbe, total: Self.windProbeDurationSeconds)
            return []
        }

        // 计算每 +10% 风力带来的降温幅度，以及维持等温所需的等效火力补偿（%/10%风力）
        let measuredDrop = max(0.5, windProbeBaseTemp - windProbeMinTemp)
        tempDropPer10PctWind = (measuredDrop / windProbeStepApplied) * 10.0
        // 用当前平衡点估算本地热增益 K ≈ (baseTemp - 25) / equilibriumFire，折算等效补火量
        let localThermalGain = max(0.8, (windProbeBaseTemp - 25.0) / max(15.0, equilibriumFirePercent))
        fireCompPer10PctWind = min(20.0, max(1.0, tempDropPer10PctWind / localThermalGain))

        // 恢复工作风力，并立刻以平衡火力为中心切入阶段 3：继电振荡
        activeWindPercent = baseWorkingWindPercent
        let effectiveAmp = min(config.relayAmplitude, max(12.0, min(Self.maxRelayFirePercent - equilibriumFirePercent, equilibriumFirePercent - 15.0)))
        if effectiveAmp < config.relayAmplitude {
            config.relayAmplitude = max(12.0, effectiveAmp)
        }
        relayBaseFire = min(Self.maxRelayFirePercent - 12.0, max(25.0, equilibriumFirePercent))
        relayHigh = beanTemp <= config.setpointTemp
        relayStartElapsed = elapsedSeconds
        phase = .relayOscillation(completedCycles: 0, targetCycles: Self.requiredRelayCycles)

        let windRaw = Int((activeWindPercent * 10).rounded())
        let fireRaw = relayFireRaw(high: relayHigh)
        lastCommandedWindRaw = windRaw
        lastCommandedFireRaw = fireRaw
        return [.setWindPower(raw: windRaw), .setFirePower(raw: fireRaw)]
    }

    // MARK: - 阶段 3：Åström–Hägglund 继电振荡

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
        let effectiveCycles = max(0, completedCycles - 1)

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

            // 进入阶段 4：固件标度探测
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

    // MARK: - 阶段 4：固件 PID 标度自校准

    private mutating func handleProbingScale(beanTemp: Double, currentFirePower: Double) -> [Command] {
        let elapsedInProbe = elapsedSeconds - probeStartElapsed
        if elapsedInProbe <= 8 {
            probePeakFire = max(probePeakFire, currentFirePower)
        }

        guard elapsedInProbe >= Self.probeDurationSeconds else { return [] }

        let fireJump = max(0.0, probePeakFire - probeBaseFire)
        let origP = Double(max(1, originalParams.paramP))
        if fireJump >= 5.0 && probePeakFire < 98.0 {
            estimatedScaleP = min(2.5, max(0.18, (fireJump / 10.0) / origP))
        } else {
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

        // 进入阶段 5：闭环阶跃 + 第 22 秒 +10% 风力扰动验证
        verifyStartElapsed = elapsedSeconds
        verifyTargetTemp = min(200.0, max(config.setpointTemp + 8.0, beanTemp + 8.0))
        verifyWindDisturbanceApplied = false
        verifyTemps = []
        verifyPostWindTemps = []
        verifyFires = []
        phase = .verifying(elapsed: 0, total: Self.verifyDurationSeconds)
        let targetRaw = Int((verifyTargetTemp * 10).rounded())
        return [
            .writePIDParams(recommended),
            .setTargetTemp(raw: targetRaw),
        ]
    }

    // MARK: - 阶段 5：闭环 + 抗风扰验证与评分

    private mutating func handleVerifying(beanTemp: Double, currentFirePower: Double) -> [Command] {
        verifyTemps.append(beanTemp)
        verifyFires.append(currentFirePower)
        let elapsedInVerify = elapsedSeconds - verifyStartElapsed
        var commands: [Command] = []

        // 第 22 秒主动注入 +10% 风力阶跃扰动，检验新 PID 在烘焙中途切风时的真实抗扰能力
        if !verifyWindDisturbanceApplied && elapsedInVerify >= Self.verifyWindStepAtSecond {
            verifyWindDisturbanceApplied = true
            let disturbedWind = min(Self.maxTuningWindPercent, baseWorkingWindPercent + Self.verifyWindStepPercent)
            activeWindPercent = disturbedWind
            let windRaw = Int((disturbedWind * 10).rounded())
            lastCommandedWindRaw = windRaw
            commands.append(.setWindPower(raw: windRaw))
        }
        if verifyWindDisturbanceApplied {
            verifyPostWindTemps.append(beanTemp)
        }

        if elapsedInVerify < Self.verifyDurationSeconds {
            phase = .verifying(elapsed: elapsedInVerify, total: Self.verifyDurationSeconds)
            return commands
        }

        let overshoot = max(0.0, (verifyTemps.max() ?? verifyTargetTemp) - verifyTargetTemp)
        let tailTemps = verifyTemps.suffix(12)
        let steadyMAE: Double = tailTemps.isEmpty
            ? 0
            : tailTemps.reduce(0.0) { $0 + abs($1 - verifyTargetTemp) } / Double(tailTemps.count)
        let windDip = verifyPostWindTemps.isEmpty
            ? 0
            : max(0.0, verifyTargetTemp - (verifyPostWindTemps.min() ?? verifyTargetTemp))

        let fireJitter: Double = {
            guard verifyFires.count >= 2 else { return 0 }
            var totalDiff = 0.0
            for i in 1..<verifyFires.count {
                totalDiff += abs(verifyFires[i] - verifyFires[i - 1])
            }
            return totalDiff / Double(verifyFires.count - 1)
        }()

        let recommended = candidateParams ?? originalParams
        let profile = WindThermalProfile(
            calibratedAt: Date(),
            referenceTemp: config.setpointTemp,
            baseWindPercent: baseWorkingWindPercent,
            equilibriumFirePercent: equilibriumFirePercent,
            tempDropPer10PctWind: tempDropPer10PctWind,
            fireCompensationPer10PctWind: fireCompPer10PctWind,
            ultimateGain: ultimateGainKu,
            ultimatePeriod: ultimatePeriodTu,
            estimatedFirmwareScale: estimatedScaleP
        )

        let summary: String
        if overshoot <= 1.8 && steadyMAE <= 1.5 {
            summary = String(format: "闭环与抗风扰表现优秀：超调 %.1f℃，切风回落 %.1f℃，已同步保存风力热敏模型供后续自动风力使用。", overshoot, windDip)
        } else if overshoot <= 3.2 && steadyMAE <= 2.5 {
            summary = String(format: "闭环表现良好：超调 %.1f℃，稳态误差 %.1f℃，已保存本机风力热敏模型。", overshoot, steadyMAE)
        } else {
            summary = String(format: "验证波动偏大（超调 %.1f℃，误差 %.1f℃），建议切「平稳防超调」重测或恢复原参数。", overshoot, steadyMAE)
        }

        let result = Result(
            originalParams: originalParams,
            recommendedParams: recommended,
            thermalProfile: profile,
            verificationOvershoot: overshoot,
            verificationSteadyMAE: steadyMAE,
            verificationWindDip: windDip,
            verificationFireJitter: fireJitter,
            summary: summary
        )
        phase = .completed(result)
        return [.stopHeating]
    }

    // MARK: - 纯算法静态函数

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

        let cycleMs = (500...2000).contains(original.pidCycle) ? original.pidCycle : 1000
        let cycleSec = Double(cycleMs) / 1000.0

        let rawP = Int((targetKp / max(0.15, scaleP)).rounded())
        let clampedP = min(45, max(2, rawP))

        let rawI = Int((Double(clampedP) * (cycleSec / ti) * 8.0).rounded())
        let clampedI = min(15, max(1, rawI))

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
