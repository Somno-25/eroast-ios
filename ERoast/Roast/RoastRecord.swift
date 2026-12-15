import Foundation

/// 烘焙过程中可以标记的事件
enum RoastEventKind: String, Codable, CaseIterable, Identifiable {
    case drying
    case firstCrack
    case firstCrackEnd
    case secondCrack
    case drop
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .drying: return "脱水"
        case .firstCrack: return "一爆"
        case .firstCrackEnd: return "一爆末"
        case .secondCrack: return "二爆"
        case .drop: return "出豆"
        case .custom: return "标记"
        }
    }
}

struct RoastEvent: Codable, Equatable, Identifiable {
    var id: UUID
    var second: Int
    var beanTemp: Double
    var kind: RoastEventKind
    var note: String

    init(id: UUID = UUID(), second: Int, beanTemp: Double, kind: RoastEventKind, note: String = "") {
        self.id = id
        self.second = second
        self.beanTemp = beanTemp
        self.kind = kind
        self.note = note
    }
}

/// 每秒一个采样
struct RoastSample: Codable, Equatable, Identifiable {
    var second: Int
    var beanTemp: Double
    var targetTemp: Double?
    var firePower: Double?
    var windPower: Double?
    var id: Int { second }
}

/// 一锅的完整记录
struct RoastRecord: Codable, Equatable, Identifiable {
    var id: UUID
    var startedAt: Date
    var deviceName: String
    var beanName: String
    var weightInGrams: Double?
    var weightOutGrams: Double?
    var note: String
    var samples: [RoastSample]
    var events: [RoastEvent]
    /// false 表示记录时 app 被打断（切到后台后进程被结束等），没有正常结束
    var finished: Bool

    init(id: UUID = UUID(),
         startedAt: Date,
         deviceName: String,
         beanName: String = "",
         weightInGrams: Double? = nil,
         weightOutGrams: Double? = nil,
         note: String = "",
         samples: [RoastSample] = [],
         events: [RoastEvent] = [],
         finished: Bool = true) {
        self.id = id
        self.startedAt = startedAt
        self.deviceName = deviceName
        self.beanName = beanName
        self.weightInGrams = weightInGrams
        self.weightOutGrams = weightOutGrams
        self.note = note
        self.samples = samples
        self.events = events
        self.finished = finished
    }

    // MARK: - 统计

    var durationSeconds: Int {
        samples.last?.second ?? 0
    }

    func event(_ kind: RoastEventKind) -> RoastEvent? {
        events.first { $0.kind == kind }
    }

    var firstCrack: RoastEvent? { event(.firstCrack) }
    var dropEvent: RoastEvent? { event(.drop) }

    var dropTemperature: Double? {
        dropEvent?.beanTemp ?? samples.last?.beanTemp
    }

    /// 失重率（%）：(生豆重 − 熟豆重) / 生豆重 × 100
    var weightLossPercent: Double? {
        guard let weightIn = weightInGrams, let weightOut = weightOutGrams,
              weightIn > 0, weightOut >= 0, weightOut <= weightIn else { return nil }
        return (weightIn - weightOut) / weightIn * 100
    }

    /// 一爆到出豆（或记录结束）的时间
    var developmentSeconds: Int? {
        guard let firstCrack else { return nil }
        let end = dropEvent?.second ?? durationSeconds
        return max(0, end - firstCrack.second)
    }

    /// 发展率：发展时间占一爆到出豆整锅时长的百分比
    var developmentPercent: Double? {
        guard let developmentSeconds else { return nil }
        let total = dropEvent?.second ?? durationSeconds
        guard total > 0 else { return nil }
        return Double(developmentSeconds) / Double(total) * 100
    }

    /// 查询某秒最接近的实测豆温（用于复盘补标或微调事件点）
    func beanTemp(at second: Int) -> Double? {
        guard !samples.isEmpty else { return nil }
        return samples.min(by: { abs($0.second - second) < abs($1.second - second) })?.beanTemp
    }

    /// 复盘补标或微调事件时间：自动按实测采样匹配对应豆温并按时间升序排列。
    mutating func setEvent(_ kind: RoastEventKind, at second: Int) {
        let clamped = max(0, min(durationSeconds, second))
        let temp = beanTemp(at: clamped) ?? 0
        if let idx = events.firstIndex(where: { $0.kind == kind }) {
            events[idx].second = clamped
            events[idx].beanTemp = temp
        } else {
            events.append(RoastEvent(second: clamped, beanTemp: temp, kind: kind))
        }
        events.sort { $0.second < $1.second }
    }

    /// 移除指定事件标记（用于复盘纠偏）
    mutating func removeEvent(_ kind: RoastEventKind) {
        events.removeAll { $0.kind == kind }
    }

    /// 全程有效 15 秒滑动 RoR 的算术均值（℃/min）
    var averageRoR: Double? {
        guard let first = samples.first, let last = samples.last,
              last.second > first.second, last.second - first.second >= 15 else { return nil }
        let points = RoRTracker.series(from: samples)
        guard !points.isEmpty else { return nil }
        return points.reduce(0.0) { $0 + $1.ror } / Double(points.count)
    }

    /// 一爆前后关键指标（全热风烘豆机核心复盘维度）
    struct FirstCrackMetrics: Equatable {
        /// 一爆前 60 秒平均 RoR（℃/min）
        var preCrackRoR: Double?
        /// 一爆后温升（出豆豆温 − 一爆豆温，℃）
        var postCrackTempRise: Double?
        /// 发展段（一爆到出豆）RoR 均值与最小/最大值（℃/min）
        var devRoRAvg: Double?
        var devRoRMin: Double?
        var devRoRMax: Double?
    }

    var firstCrackMetrics: FirstCrackMetrics? {
        guard let fc = firstCrack else { return nil }
        let endSec = dropEvent?.second ?? durationSeconds
        let rorPoints = RoRTracker.series(from: samples)

        let prePoints = rorPoints.filter { $0.second >= fc.second - 60 && $0.second <= fc.second }.map(\.ror)
        let preAvg = prePoints.isEmpty ? nil : prePoints.reduce(0, +) / Double(prePoints.count)

        let postRise = dropTemperature.map { $0 - fc.beanTemp }

        let devPoints = rorPoints.filter { $0.second >= fc.second && $0.second <= endSec }.map(\.ror)
        let devAvg = devPoints.isEmpty ? nil : devPoints.reduce(0, +) / Double(devPoints.count)
        let devMin = devPoints.min()
        let devMax = devPoints.max()

        return FirstCrackMetrics(
            preCrackRoR: preAvg,
            postCrackTempRise: postRise,
            devRoRAvg: devAvg,
            devRoRMin: devMin,
            devRoRMax: devMax
        )
    }
}
