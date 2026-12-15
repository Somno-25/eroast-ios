#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
import Foundation

/// 烘豆灵动岛与锁屏实时活动共享模型（由主 App、ERoastWidget 扩展与单元测试三端共用）。
/// 不依赖 App Group，所有实时状态通过 ActivityKit ContentState 单向推送，确保各类 P12 证书零额外权限直装。
struct RoastActivityAttributes: Sendable {

    /// 蓝牙与记录的连接状态
    enum LinkStatus: String, Codable, Hashable, Sendable {
        case connected
        case reconnecting
        case disconnected
    }

    /// 烘焙阶段（驱动三段式进度条与紧凑态自动换挡）
    enum RoastStage: String, Codable, Hashable, Sendable {
        case drying       // 脱水
        case maillard     // 梅纳
        case development  // 一爆发展
        case finished     // 已出豆

        var label: String {
            switch self {
            case .drying: return "脱水"
            case .maillard: return "梅纳"
            case .development: return "一爆发展"
            case .finished: return "已出豆"
            }
        }

        var badgeText: String {
            switch self {
            case .drying: return "脱水中"
            case .maillard: return "梅纳中"
            case .development: return "一爆发展中"
            case .finished: return "本锅已出豆"
            }
        }

        /// 三段进度条索引（0 脱水 / 1 梅纳 / 2 一爆发展 / 3 全部完成）
        var segmentIndex: Int {
            switch self {
            case .drying: return 0
            case .maillard: return 1
            case .development: return 2
            case .finished: return 3
            }
        }
    }

    /// 紧凑微曲线采样点（秒 + 0.1℃ 整数，保持 JSON 载荷远低于 ActivityKit 4 KB 上限）
    struct SparkPoint: Codable, Hashable, Sendable {
        /// 烘焙秒数
        var s: Int
        /// 豆温 ×10（单位 0.1℃）
        var t: Int

        var temp: Double { Double(t) / 10.0 }
    }

    struct ContentState: Codable, Hashable, Sendable {
        var linkState: LinkStatus
        var title: String
        var beanTemp: Double?
        var targetTemp: Double?
        var ror: Double?
        var firePower: Double?
        var windPower: Double?
        var pidEnabled: Bool
        var elapsedSeconds: Int
        /// 连接并持续计时时的起点时间，用于系统原生逐秒走字；断连或结束后置 nil 冻结显示
        var timerOrigin: Date?
        var phase: RoastStage
        var dryingSecond: Int?
        var firstCrackSecond: Int?
        /// 下一步可安全标记的事件（仅限 drying / firstCrack / firstCrackEnd / secondCrack，不含 drop 防误触）
        var nextMarkKind: String?
        var nextMarkLabel: String?
        /// 降采样实测微曲线（最多 28 点）与目标参考微曲线（最多 24 点）
        var actualPoints: [SparkPoint]
        var targetPoints: [SparkPoint]
        var xMaxSeconds: Int
        var yMinTenths: Int
        var yMaxTenths: Int

        // MARK: - 派生读数

        /// 一爆后的发展时长（秒）
        var developmentSeconds: Int? {
            guard let fc = firstCrackSecond, elapsedSeconds >= fc else { return nil }
            return elapsedSeconds - fc
        }

        /// 一爆后的发展率 DTR（%）
        var developmentPercent: Double? {
            guard let dev = developmentSeconds, elapsedSeconds > 0 else { return nil }
            return Double(dev) / Double(elapsedSeconds) * 100.0
        }

        /// 当前是否处于一爆发展期（紧凑态自动换挡的判断依据）
        var isDeveloping: Bool {
            phase == .development && developmentPercent != nil
        }

        /// 实测豆温与目标温度的偏差（℃）
        var tempDelta: Double? {
            guard let beanTemp, let targetTemp else { return nil }
            return beanTemp - targetTemp
        }

        /// 最小态与温度环的归一化进度（0…1）
        var temperatureRingProgress: Double {
            guard let beanTemp else { return 0 }
            // 以 80℃…220℃ 映射常规烘豆温度区间
            return min(1, max(0.08, (beanTemp - 80.0) / 140.0))
        }

        /// 最小态发展率环进度（0…1，以 25% 发展率为满环基准）
        var developmentRingProgress: Double {
            guard let pct = developmentPercent else { return 0 }
            return min(1, max(0.08, pct / 25.0))
        }

        var isLinkAlert: Bool {
            linkState != .connected
        }
    }

    /// 锅次唯一标识
    var roastID: String
    /// 启动实时活动时的默认标题
    var initialTitle: String
}

#if canImport(ActivityKit) && os(iOS)
extension RoastActivityAttributes: ActivityAttributes {}
#endif

// MARK: - 纯逻辑快照构建器（便于单元测试与主 App 复用）

enum RoastActivitySnapshotBuilder {

    /// 安全快捷打点顺序（刻意排除「出豆 / 停止」防止锁屏误触）
    static let safeQuickMarkOrder: [(raw: String, label: String)] = [
        ("drying", "标记脱水"),
        ("firstCrack", "标记一爆"),
        ("firstCrackEnd", "标记一爆末"),
        ("secondCrack", "标记二爆"),
    ]

    /// 根据当前烘焙数据构造实时活动 ContentState。
    static func makeState(
        title: String,
        linkState: RoastActivityAttributes.LinkStatus,
        elapsedSeconds: Int,
        beanTemp: Double?,
        targetTemp: Double?,
        ror: Double?,
        firePower: Double?,
        windPower: Double?,
        pidEnabled: Bool,
        samples: [(second: Int, beanTemp: Double)],
        targetCurve: [Double]?,
        markedKinds: Set<String>,
        dryingSecond: Int?,
        firstCrackSecond: Int?,
        finished: Bool,
        now: Date = Date()
    ) -> RoastActivityAttributes.ContentState {
        let clampedElapsed = max(0, elapsedSeconds)
        let phase = resolvePhase(
            finished: finished,
            firstCrackSecond: firstCrackSecond,
            dryingSecond: dryingSecond,
            beanTemp: beanTemp
        )

        let actual = downsampleActual(
            samples: samples,
            pinnedSeconds: Set([dryingSecond, firstCrackSecond].compactMap { $0 }),
            maxPoints: 28
        )
        let target = downsampleTarget(temperatures: targetCurve, maxPoints: 24)

        let maxActualX = actual.last?.s ?? clampedElapsed
        let maxTargetX = target.last?.s ?? 0
        let xMax = max(300, max(clampedElapsed, max(maxActualX, maxTargetX)))

        let allTemps = actual.map(\.t) + target.map(\.t)
        let yBounds = resolveYBounds(tenths: allTemps, fallbackTemp: beanTemp)

        let nextMark: (raw: String, label: String)? = {
            guard !finished, linkState == .connected else { return nil }
            return safeQuickMarkOrder.first { !markedKinds.contains($0.raw) }
        }()

        let timerOrigin: Date? = (linkState == .connected && !finished)
            ? now.addingTimeInterval(-Double(clampedElapsed))
            : nil

        return RoastActivityAttributes.ContentState(
            linkState: linkState,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "E-Meter 烘豆" : title,
            beanTemp: beanTemp,
            targetTemp: targetTemp,
            ror: ror,
            firePower: firePower,
            windPower: windPower,
            pidEnabled: pidEnabled,
            elapsedSeconds: clampedElapsed,
            timerOrigin: timerOrigin,
            phase: phase,
            dryingSecond: dryingSecond,
            firstCrackSecond: firstCrackSecond,
            nextMarkKind: nextMark?.raw,
            nextMarkLabel: nextMark?.label,
            actualPoints: actual,
            targetPoints: target,
            xMaxSeconds: xMax,
            yMinTenths: yBounds.min,
            yMaxTenths: yBounds.max
        )
    }

    static func resolvePhase(
        finished: Bool,
        firstCrackSecond: Int?,
        dryingSecond: Int?,
        beanTemp: Double?
    ) -> RoastActivityAttributes.RoastStage {
        if finished { return .finished }
        if firstCrackSecond != nil { return .development }
        if dryingSecond != nil || (beanTemp ?? 0) >= 150.0 { return .maillard }
        return .drying
    }

    static func safeTenths(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        let clamped = min(10_000.0, max(-10_000.0, value))
        return Int((clamped * 10.0).rounded())
    }

    /// 保形降采样实测曲线：始终保留首点、末点以及脱水/一爆锚点，控制总点数 <= maxPoints。
    static func downsampleActual(
        samples: [(second: Int, beanTemp: Double)],
        pinnedSeconds: Set<Int>,
        maxPoints: Int
    ) -> [RoastActivityAttributes.SparkPoint] {
        let validSamples = samples.filter { $0.beanTemp.isFinite }
        guard !validSamples.isEmpty, maxPoints >= 2 else { return [] }
        if validSamples.count <= maxPoints {
            return validSamples.compactMap { sample in
                guard let t = safeTenths(sample.beanTemp) else { return nil }
                return RoastActivityAttributes.SparkPoint(s: max(0, sample.second), t: t)
            }
        }

        var chosen = Set<Int>([0, validSamples.count - 1])
        for targetSec in pinnedSeconds {
            if let nearest = validSamples.indices.min(by: { abs(validSamples[$0].second - targetSec) < abs(validSamples[$1].second - targetSec) }) {
                chosen.insert(nearest)
            }
        }

        let remainingBudget = max(0, maxPoints - chosen.count)
        if remainingBudget > 0 {
            let step = Double(validSamples.count - 1) / Double(remainingBudget + 1)
            for i in 1...remainingBudget {
                let idx = min(validSamples.count - 1, max(0, Int((Double(i) * step).rounded())))
                chosen.insert(idx)
            }
        }

        return chosen.sorted().compactMap { idx in
            let item = validSamples[idx]
            guard let t = safeTenths(item.beanTemp) else { return nil }
            return RoastActivityAttributes.SparkPoint(s: max(0, item.second), t: t)
        }
    }

    /// 均匀采样目标参考曲线（下标即为秒数）。
    static func downsampleTarget(
        temperatures: [Double]?,
        maxPoints: Int
    ) -> [RoastActivityAttributes.SparkPoint] {
        guard let temperatures, !temperatures.isEmpty, maxPoints >= 2 else { return [] }
        if temperatures.count <= maxPoints {
            return temperatures.enumerated().compactMap { offset, element in
                guard let t = safeTenths(element) else { return nil }
                return RoastActivityAttributes.SparkPoint(s: offset, t: t)
            }
        }
        let step = Double(temperatures.count - 1) / Double(maxPoints - 1)
        var points: [RoastActivityAttributes.SparkPoint] = []
        points.reserveCapacity(maxPoints)
        for i in 0..<maxPoints {
            let idx = min(temperatures.count - 1, Int((Double(i) * step).rounded()))
            if let t = safeTenths(temperatures[idx]) {
                points.append(RoastActivityAttributes.SparkPoint(s: idx, t: t))
            }
        }
        return points
    }

    static func resolveYBounds(tenths: [Int], fallbackTemp: Double?) -> (min: Int, max: Int) {
        if let lo = tenths.min(), let hi = tenths.max() {
            let span = max(200, hi - lo) // 至少保持 20℃ 纵轴跨度，避免刚起步时噪点拉满微图
            let pad = max(40, span / 8)
            let mid = (lo + hi) / 2
            let half = max(span / 2 + pad, 120)
            return (mid - half, mid + half)
        }
        let base = safeTenths(fallbackTemp) ?? 1500
        return (base - 250, base + 250)
    }

    static func clockString(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    static func shortClockString(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}
