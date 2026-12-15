#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
import Foundation

#if canImport(ActivityKit) && os(iOS)
/// 管理烘豆灵动岛与锁屏实时活动的生命周期、更新节流与断连超时收起。
@MainActor
final class RoastActivityController {

    /// 常规遥测更新的最小间隔（秒），控制高频 BLE 帧不触发 ActivityKit 限流；关键状态变化不受此限制。
    private let minUpdateInterval: TimeInterval = 2.0
    /// 蓝牙断连后灵动岛保留告警的最长时间（与 RoastRecordingState.reconnectResumeWindow 对齐）
    private let disconnectedHoldDuration: TimeInterval = RoastRecordingState.reconnectResumeWindow

    var onDiagnostic: ((String) -> Void)?

    private var activeActivity: Activity<RoastActivityAttributes>?
    private var activeRoastID: String?
    private var lastPushedAt: Date?
    private var lastSignature: PushSignature?
    private var reconnectExpiryTask: Task<Void, Never>?

    /// 用于去重与识别关键状态跃迁的轻量签名（排除随 Date 漂移的 timerOrigin）
    private struct PushSignature: Equatable {
        let linkState: RoastActivityAttributes.LinkStatus
        let title: String
        let beanTempTenths: Int?
        let targetTempTenths: Int?
        let rorTenths: Int?
        let fireTenths: Int?
        let windTenths: Int?
        let pidEnabled: Bool
        let phase: RoastActivityAttributes.RoastStage
        let dryingSecond: Int?
        let firstCrackSecond: Int?
        let nextMarkKind: String?
        let elapsedSeconds: Int
        let sampleCount: Int
        let targetCount: Int

        init(_ state: RoastActivityAttributes.ContentState) {
            linkState = state.linkState
            title = state.title
            beanTempTenths = RoastActivitySnapshotBuilder.safeTenths(state.beanTemp)
            targetTempTenths = RoastActivitySnapshotBuilder.safeTenths(state.targetTemp)
            rorTenths = RoastActivitySnapshotBuilder.safeTenths(state.ror)
            fireTenths = RoastActivitySnapshotBuilder.safeTenths(state.firePower)
            windTenths = RoastActivitySnapshotBuilder.safeTenths(state.windPower)
            pidEnabled = state.pidEnabled
            phase = state.phase
            dryingSecond = state.dryingSecond
            firstCrackSecond = state.firstCrackSecond
            nextMarkKind = state.nextMarkKind
            elapsedSeconds = state.elapsedSeconds
            sampleCount = state.actualPoints.count
            targetCount = state.targetPoints.count
        }

        /// 关键语义跃迁：即使未满 2 秒节流间隔也必须立即刷新灵动岛
        func hasUrgentTransition(from previous: PushSignature?) -> Bool {
            guard let previous else { return true }
            return linkState != previous.linkState
                || phase != previous.phase
                || pidEnabled != previous.pidEnabled
                || dryingSecond != previous.dryingSecond
                || firstCrackSecond != previous.firstCrackSecond
                || nextMarkKind != previous.nextMarkKind
                || title != previous.title
        }
    }

    var isActive: Bool {
        activeActivity != nil
    }

    /// App 启动时清理上一次被系统杀进程遗留的僵尸实时活动。
    func cleanupStaleOnLaunch() {
        guard activeActivity == nil else { return }
        let stale = Activity<RoastActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task {
            for activity in stale {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// 同步最新烘焙快照到灵动岛与锁屏实时活动。
    func sync(
        roastID: UUID,
        title: String,
        linkState: RoastActivityAttributes.LinkStatus,
        elapsedSeconds: Int,
        beanTemp: Double?,
        targetTemp: Double?,
        ror: Double?,
        firePower: Double?,
        windPower: Double?,
        pidEnabled: Bool,
        samples: [RoastSample],
        events: [RoastEvent],
        curve: RoastCurve?,
        finished: Bool,
        enabled: Bool,
        force: Bool = false,
        now: Date = Date()
    ) {
        guard enabled else {
            endImmediately()
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let dryingSec = events.first(where: { $0.kind == .drying })?.second
        let fcSec = events.first(where: { $0.kind == .firstCrack })?.second
        let markedKinds = Set(events.map(\.kind.rawValue))
        let state = RoastActivitySnapshotBuilder.makeState(
            title: title,
            linkState: linkState,
            elapsedSeconds: elapsedSeconds,
            beanTemp: beanTemp,
            targetTemp: targetTemp,
            ror: ror,
            firePower: firePower,
            windPower: windPower,
            pidEnabled: pidEnabled,
            samples: samples.map { ($0.second, $0.beanTemp) },
            targetCurve: curve?.temperatures,
            markedKinds: markedKinds,
            dryingSecond: dryingSec,
            firstCrackSecond: fcSec,
            finished: finished,
            now: now
        )

        let roastKey = roastID.uuidString
        let signature = PushSignature(state)

        // 排豆/标出豆完成：推送最终定格状态并在锁屏保留 2 分钟后自动收起
        if finished {
            cancelReconnectExpiry()
            guard let activity = activeActivity else { return }
            let dismissAt = now.addingTimeInterval(120)
            let content = ActivityContent(state: state, staleDate: dismissAt)
            activeActivity = nil
            activeRoastID = nil
            lastPushedAt = nil
            lastSignature = nil
            Task {
                await activity.end(content, dismissalPolicy: .after(dismissAt))
            }
            return
        }

        // 断连告警期间启动 5 分钟自动收起倒计时；恢复连接立即取消倒计时
        if linkState == .connected {
            cancelReconnectExpiry()
        } else if activeActivity != nil {
            scheduleReconnectExpiry()
        }

        // 若还没有活动：只在已连接正常烘焙时发起新活动，断连态不凭空弹出
        if activeActivity == nil || activeRoastID != roastKey {
            guard linkState == .connected else { return }
            startNewActivity(roastKey: roastKey, title: state.title, state: state, signature: signature, now: now)
            return
        }

        guard let activity = activeActivity else { return }

        // 节流与去重：关键跃迁或显式 force 立即推送，常规读数按 2 秒节流
        let urgent = force || signature.hasUrgentTransition(from: lastSignature)
        if !urgent {
            if signature == lastSignature { return }
            if let last = lastPushedAt, now.timeIntervalSince(last) < minUpdateInterval {
                return
            }
        }

        lastPushedAt = now
        lastSignature = signature
        let staleDate = linkState == .connected ? now.addingTimeInterval(20) : now.addingTimeInterval(disconnectedHoldDuration)
        let content = ActivityContent(state: state, staleDate: staleDate)
        Task {
            await activity.update(content)
        }
    }

    /// 立即收起当前及任何残留的实时活动（停止烘焙、主动断开、关闭设置开关）。
    func endImmediately() {
        cancelReconnectExpiry()
        let current = activeActivity
        activeActivity = nil
        activeRoastID = nil
        lastPushedAt = nil
        lastSignature = nil

        let all = Activity<RoastActivityAttributes>.activities
        guard current != nil || !all.isEmpty else { return }
        Task {
            if let current {
                await current.end(nil, dismissalPolicy: .immediate)
            }
            for item in all where item.id != current?.id {
                await item.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // MARK: - 内部辅助

    private func startNewActivity(
        roastKey: String,
        title: String,
        state: RoastActivityAttributes.ContentState,
        signature: PushSignature,
        now: Date
    ) {
        let staleActivities = Activity<RoastActivityAttributes>.activities
        if !staleActivities.isEmpty {
            Task {
                for old in staleActivities {
                    await old.end(nil, dismissalPolicy: .immediate)
                }
            }
        }

        let attributes = RoastActivityAttributes(roastID: roastKey, initialTitle: title)
        let content = ActivityContent(state: state, staleDate: now.addingTimeInterval(20))
        do {
            let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            activeActivity = activity
            activeRoastID = roastKey
            lastPushedAt = now
            lastSignature = signature
        } catch {
            activeActivity = nil
            activeRoastID = nil
            onDiagnostic?("启动实时活动失败：\(error.localizedDescription)")
        }
    }

    private func scheduleReconnectExpiry() {
        guard reconnectExpiryTask == nil else { return }
        let hold = disconnectedHoldDuration
        reconnectExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            guard !Task.isCancelled, let self else { return }
            self.endImmediately()
        }
    }

    private func cancelReconnectExpiry() {
        reconnectExpiryTask?.cancel()
        reconnectExpiryTask = nil
    }
}
#else
/// macOS 平台空实现：保持与 iOS 端 `ERoastCentral` 调用签名完全一致。
@MainActor
final class RoastActivityController {
    var onDiagnostic: ((String) -> Void)?
    var isActive: Bool { false }
    func cleanupStaleOnLaunch() {}
    func sync(
        roastID: UUID,
        title: String,
        linkState: RoastActivityAttributes.LinkStatus,
        elapsedSeconds: Int,
        beanTemp: Double?,
        targetTemp: Double?,
        ror: Double?,
        firePower: Double?,
        windPower: Double?,
        pidEnabled: Bool,
        samples: [RoastSample],
        events: [RoastEvent],
        curve: RoastCurve?,
        finished: Bool,
        enabled: Bool,
        force: Bool = false,
        now: Date = Date()
    ) {}
    func endImmediately() {}
}
#endif
