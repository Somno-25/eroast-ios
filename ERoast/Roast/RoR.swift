import Foundation

/// 升温率（RoR，℃/min），算法与官方 app 一致：
/// 保留最近 30 个每秒豆温，用最新值减最旧值后除以 0.5 分钟。
struct RoRTracker {
    static let window = 30
    static let divisor = 0.5

    private var values: [Double] = []
    private(set) var lastSecond: Int?

    /// 是否需要先清空（新的一锅从更小的秒数重新开始）。
    mutating func resetIfRewound(to second: Int) {
        if let last = lastSecond, second < last {
            values.removeAll()
            lastSecond = nil
        }
    }

    /// 加入一个新的整秒读数；同一个秒数重复加入会被忽略。
    mutating func add(second: Int, beanTemp: Double) {
        if lastSecond == second { return }
        lastSecond = second
        values.insert(beanTemp, at: 0)
        if values.count > RoRTracker.window {
            values.removeLast(values.count - RoRTracker.window)
        }
    }

    /// 整体平移历史读数（温度补偿改变时用），升温率不受影响。
    mutating func shift(by delta: Double) {
        for index in values.indices {
            values[index] += delta
        }
    }

    var value: Double? {
        guard values.count == RoRTracker.window else { return nil }
        return abs(values[0] - values[RoRTracker.window - 1]) / RoRTracker.divisor
    }
}
