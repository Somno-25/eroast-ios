import Foundation

/// 单锅烘焙记录的纯逻辑状态机（与蓝牙和界面解耦，便于单元测试）。
/// 统一管理：自动启停、投豆/排豆/停止流转、蓝牙闪断重连续接同一锅、
/// 异常跳秒防护、事件标记边界、删除防复活与元数据合并。
struct RoastRecordingState {

    enum EventAction: Equatable {
        case ignored
        case saved(finished: Bool, log: String)
    }

    /// 上一锅在计时回卷前需要落盘保存的只读快照。
    /// 由 `consume(...)` 返回后在调用方保存，避免在 `mutating` 期间通过闭包回读 `self.recording`
    /// 触发 Swift 运行时独占访问冲突（Simultaneous accesses）闪退。
    struct FinishedSnapshot: Equatable {
        let recordID: UUID
        let startedAt: Date
        let curveID: UUID?
        let samples: [RoastSample]
        let events: [RoastEvent]

        func buildRecord(
            finished: Bool,
            deviceName: String,
            curveName: String?,
            existing: RoastRecord?
        ) -> RoastRecord {
            let matched = existing?.id == recordID ? existing : nil
            return RoastRecord(
                id: recordID,
                startedAt: startedAt,
                deviceName: deviceName,
                beanName: matched?.beanName ?? (curveName ?? ""),
                greenBeanId: matched?.greenBeanId,
                greenBeanName: matched?.greenBeanName,
                weightInGrams: matched?.weightInGrams,
                weightOutGrams: matched?.weightOutGrams,
                note: matched?.note ?? "",
                samples: samples,
                events: events,
                finished: finished
            )
        }
    }

    struct ConsumeOutcome: Equatable {
        var startedNewRoast = false
        var resumedRoast = false
        var appendedSample = false
        var shouldSaveProgress = false
        var ignoredImplausibleJump = false
        var finishedPrevious: FinishedSnapshot?
    }

    /// 单帧允许的最大正向跳秒（连续轮询时不可能一帧跳超过 3 分钟，防脏数据/错位帧污染）
    static let maxSingleFrameForwardJump = 180
    /// 蓝牙闪断后允许自动续接同一锅的最长时间窗口（秒）
    static let reconnectResumeWindow: TimeInterval = 300

    private(set) var isRecording = false
    private(set) var recordingConfirmed = false
    private(set) var awaitingStopAfterDrop = false
    private(set) var recordDeletedByUser = false
    private(set) var recordID = UUID()
    private(set) var recordStartedAt: Date?
    var recordCurveID: UUID?
    private(set) var samples: [RoastSample] = []
    private(set) var events: [RoastEvent] = []
    private(set) var rorTracker = RoRTracker()
    private(set) var ror: Double?
    var lastObservedSecond: Int?
    private(set) var lastObservedAt: Date?
    private var pendingJumpSecond: Int?
    private(set) var interruptedSecond: Int?
    private(set) var interruptedAt: Date?

    var canSaveProgress: Bool {
        isRecording && recordingConfirmed && !recordDeletedByUser
    }

    func snapshot(now: Date = Date()) -> FinishedSnapshot {
        FinishedSnapshot(
            recordID: recordID,
            startedAt: recordStartedAt ?? now,
            curveID: recordCurveID,
            samples: samples,
            events: events
        )
    }

    /// 构造当前锅次的记录快照；若本地已存在同 ID 记录，保留用户编辑过的豆名、重量和备注。
    func buildRecord(
        finished: Bool,
        deviceName: String,
        curveName: String?,
        existing: RoastRecord?
    ) -> RoastRecord {
        snapshot().buildRecord(
            finished: finished,
            deviceName: deviceName,
            curveName: curveName,
            existing: existing
        )
    }

    /// 正式开启新一锅（如点击「投豆」或机器面板开始新一锅）。
    mutating func startNewRoast(
        at second: Int = 0,
        now: Date = Date(),
        curveID: UUID?,
        confirmed: Bool
    ) {
        isRecording = true
        recordingConfirmed = confirmed
        awaitingStopAfterDrop = false
        recordDeletedByUser = false
        recordID = UUID()
        recordStartedAt = now.addingTimeInterval(-Double(max(0, second)))
        recordCurveID = curveID
        samples = []
        events = []
        rorTracker = RoRTracker()
        ror = nil
        interruptedSecond = nil
        interruptedAt = nil
        lastObservedSecond = second
        lastObservedAt = now
        pendingJumpSecond = nil
    }

    /// 清空屏幕曲线并回到待机状态（如点击「停止」或计时归零后未在加热）。
    mutating func reset(defaultCurveID: UUID?) {
        isRecording = false
        recordingConfirmed = false
        awaitingStopAfterDrop = false
        recordDeletedByUser = false
        recordStartedAt = nil
        recordCurveID = defaultCurveID
        events = []
        samples = []
        rorTracker = RoRTracker()
        ror = nil
        interruptedSecond = nil
        interruptedAt = nil
        lastObservedAt = nil
        pendingJumpSecond = nil
    }

    /// 仅设置演示事件（CI 截图演示模式专用）。
    mutating func setDemoEvents(_ demoEvents: [RoastEvent]) {
        events = demoEvents
    }

    /// 用户在「记录」页删除了某条记录：若正是当前正在记录的这锅，后续自动保存不再写回复活。
    mutating func noteRecordDeleted(_ id: UUID) {
        if id == recordID {
            recordDeletedByUser = true
        }
    }

    /// 蓝牙断开：返回是否需要先保存草稿。
    /// - 正在烘豆时保留采样与断点，短时间重连且机器仍在走时可续接同一锅；
    /// - 清理 awaitingStopAfterDrop，避免排豆后直接关机/断连导致下一锅无法自动记录。
    mutating func handleLinkLost(now: Date = Date()) -> Bool {
        let shouldPersist = canSaveProgress
        if isRecording {
            interruptedSecond = lastObservedSecond ?? samples.last?.second
            interruptedAt = now
        } else {
            interruptedSecond = nil
            interruptedAt = nil
        }
        awaitingStopAfterDrop = false
        lastObservedSecond = nil
        lastObservedAt = nil
        pendingJumpSecond = nil
        isRecording = false
        return shouldPersist
    }

    /// 点击「排豆」结束本锅记录：保留曲线供复盘，不再追加排豆后采样。
    /// 返回是否需要保存「已结束」记录。
    mutating func finishByDropButton(second: Int?, beanTemp: Double?) -> Bool {
        guard isRecording else {
            awaitingStopAfterDrop = true
            interruptedSecond = nil
            interruptedAt = nil
            return false
        }
        if let second, !events.contains(where: { $0.kind == .drop }) {
            events.append(RoastEvent(second: second, beanTemp: beanTemp ?? 0, kind: .drop))
        }
        recordingConfirmed = true
        let shouldSave = !recordDeletedByUser
        isRecording = false
        awaitingStopAfterDrop = true
        interruptedSecond = nil
        interruptedAt = nil
        return shouldSave
    }

    /// 标记或取消一个事件。
    /// - 待机或已排豆后误触不会生成空记录或覆盖出重复记录；
    /// - 手动标记「出豆」后同样结束本锅记录，避免后续每 15 秒又写回成「未结束」。
    mutating func toggleEvent(
        _ kind: RoastEventKind,
        second: Int,
        beanTemp: Double,
        isHeating: Bool,
        now: Date = Date(),
        defaultCurveID: UUID?
    ) -> EventAction {
        if let index = events.firstIndex(where: { $0.kind == kind }) {
            guard isRecording else { return .ignored }
            events.remove(at: index)
            return .saved(finished: false, log: "取消\(kind.label)的标记")
        }

        if !isRecording {
            guard !awaitingStopAfterDrop, second > 0, isHeating else {
                return .ignored
            }
            startNewRoast(at: second, now: now, curveID: defaultCurveID, confirmed: true)
        }

        recordingConfirmed = true
        events.append(RoastEvent(second: second, beanTemp: beanTemp, kind: kind))
        let log = "标记\(kind.label) · \(Format.clock(second))"
        if kind == .drop {
            isRecording = false
            awaitingStopAfterDrop = true
            interruptedSecond = nil
            interruptedAt = nil
            return .saved(finished: true, log: log)
        }
        return .saved(finished: false, log: log)
    }

    /// 温度补偿变更时，同步平移采样、RoR 缓冲与已标记事件点。
    mutating func shiftTemperature(by shift: Double) {
        for index in samples.indices {
            samples[index].beanTemp += shift
        }
        for index in events.indices {
            events[index].beanTemp += shift
        }
        rorTracker.shift(by: shift)
    }

    /// 消费一帧遥测数据。若检测到计时回卷需要先结束上一锅，会在 `outcome.finishedPrevious` 中返回只读快照，
    /// 由调用方在 `consume(...)` 返回后落盘，避免 mutating 期间回调引发独占访问冲突。
    mutating func consume(
        second: Int,
        beanTemp: Double?,
        targetTemp: Double?,
        firePower: Double?,
        windPower: Double?,
        isHeating: Bool,
        isDemo: Bool = false,
        now: Date = Date(),
        defaultCurveID: UUID?
    ) -> ConsumeOutcome {
        var outcome = ConsumeOutcome()

        // 防单帧跳秒（如异常值或错位应答）：连续记录时单帧向前跳超过 3 分钟视为疑似脏数据；
        // 但若墙钟时间同步推进（例如 iOS 后台挂起超过 3 分钟后恢复）或连续两帧在新时间点单调递增，则确认放行，避免整锅永久卡死。
        if !isDemo, isRecording, let prev = lastObservedSecond,
           second - prev > Self.maxSingleFrameForwardJump {
            let delta = second - prev
            let matchesWallClock: Bool = {
                guard let prevAt = lastObservedAt else { return false }
                let wallDelta = now.timeIntervalSince(prevAt)
                return wallDelta > 0 && Double(delta) <= wallDelta + Double(Self.maxSingleFrameForwardJump)
            }()
            let confirmedByNextFrame: Bool = {
                guard let pending = pendingJumpSecond else { return false }
                return second > pending && second - pending <= 5
            }()
            if !matchesWallClock && !confirmedByNextFrame {
                pendingJumpSecond = second
                outcome.ignoredImplausibleJump = true
                return outcome
            }
        }
        pendingJumpSecond = nil

        let prevObserved = lastObservedSecond
        lastObservedSecond = second
        lastObservedAt = now

        let clockTicking = prevObserved.map { second > $0 } ?? false
        let clockRewound = prevObserved.map { second < $0 } ?? false

        if clockRewound {
            if canSaveProgress {
                outcome.finishedPrevious = snapshot(now: now)
            }
            reset(defaultCurveID: defaultCurveID)
            if isHeating {
                startNewRoast(at: second, now: now, curveID: defaultCurveID, confirmed: false)
                outcome.startedNewRoast = true
            }
        } else if !isRecording, !awaitingStopAfterDrop, second > 0, isHeating, (clockTicking || isDemo) {
            // 蓝牙短时断连重连且仍在同一锅内：续接原有记录、保留采样与事件
            if let prevSec = interruptedSecond,
               let lostAt = interruptedAt,
               now.timeIntervalSince(lostAt) <= Self.reconnectResumeWindow,
               second >= prevSec,
               second - prevSec <= Int(Self.reconnectResumeWindow) {
                isRecording = true
                interruptedSecond = nil
                interruptedAt = nil
                outcome.resumedRoast = true
            } else {
                startNewRoast(at: second, now: now, curveID: defaultCurveID, confirmed: false)
                outcome.startedNewRoast = true
            }
        }

        guard isRecording else {
            ror = nil
            return outcome
        }

        rorTracker.resetIfRewound(to: second)
        if let beanTemp, samples.last?.second != second {
            samples.append(RoastSample(
                second: second,
                beanTemp: beanTemp,
                targetTemp: targetTemp,
                firePower: firePower,
                windPower: windPower
            ))
            rorTracker.add(second: second, beanTemp: beanTemp)
            outcome.appendedSample = true

            if !recordingConfirmed, samples.count > 30,
               beanTemp - samples[samples.count - 31].beanTemp > 0.5 {
                recordingConfirmed = true
                outcome.shouldSaveProgress = !recordDeletedByUser
            } else if recordingConfirmed, samples.count % 15 == 0 {
                outcome.shouldSaveProgress = !recordDeletedByUser
            }
        }

        if samples.count > 20_000 {
            samples.removeFirst(samples.count - 20_000)
        }
        ror = second >= RoRTracker.minSpanSeconds ? rorTracker.value : nil
        return outcome
    }
}
