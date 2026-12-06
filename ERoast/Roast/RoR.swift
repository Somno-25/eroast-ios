import Foundation

/// 升温率（RoR，℃/min）：针对全热风烘豆机采用 15 秒滑动线性回归（OLS），
/// 相比 30 秒两点差分响应快一倍、抗单点温度抖动，且天然容忍蓝牙轮询跳秒。
struct RoRTracker {
    static let windowSeconds = 15
    static let minSpanSeconds = 10
    static let minPoints = 4

    private struct Entry {
        let second: Int
        var beanTemp: Double
    }

    private var entries: [Entry] = []
    private(set) var lastSecond: Int?

    /// 是否需要先清空（新的一锅从更小的秒数重新开始）。
    mutating func resetIfRewound(to second: Int) {
        if let last = lastSecond, second < last {
            entries.removeAll()
            lastSecond = nil
        }
    }

    /// 加入一个新的整秒读数；同一个秒数重复加入会被忽略。
    mutating func add(second: Int, beanTemp: Double) {
        if lastSecond == second { return }
        lastSecond = second
        entries.append(Entry(second: second, beanTemp: beanTemp))
        // 只保留最近 30 秒内的点，足够覆盖 15 秒滑动回归窗
        let cutoff = second - (Self.windowSeconds * 2)
        if let firstValid = entries.firstIndex(where: { $0.second >= cutoff }), firstValid > 0 {
            entries.removeFirst(firstValid)
        }
    }

    /// 整体平移历史读数（温度补偿改变时用），升温率不受影响。
    mutating func shift(by delta: Double) {
        for index in entries.indices {
            entries[index].beanTemp += delta
        }
    }

    /// 当前带符号的升温率（℃/min）：正数表示升温，负数表示降温。
    var value: Double? {
        guard let latest = entries.last else { return nil }
        let cutoff = latest.second - Self.windowSeconds
        let window = entries.filter { $0.second >= cutoff }
        return Self.linearRegressionRate(window.map { (Double($0.second), $0.beanTemp) })
    }

    /// 从采样序列生成与实时读数完全一致的 15 秒滑动线性回归 RoR 序列。
    static func series(from samples: [RoastSample]) -> [(second: Int, ror: Double)] {
        var result: [(second: Int, ror: Double)] = []
        result.reserveCapacity(samples.count)
        var startIndex = 0
        for index in samples.indices {
            let current = samples[index]
            let cutoff = current.second - windowSeconds
            while startIndex < index, samples[startIndex].second < cutoff {
                startIndex += 1
            }
            let slice = samples[startIndex...index]
            if let ror = linearRegressionRate(slice.map { (Double($0.second), $0.beanTemp) }) {
                result.append((second: current.second, ror: ror))
            }
        }
        return result
    }

    /// 最小二乘线性回归斜率（℃/min）。
    private static func linearRegressionRate(_ points: [(x: Double, y: Double)]) -> Double? {
        guard points.count >= minPoints,
              let first = points.first, let last = points.last,
              last.x - first.x >= Double(minSpanSeconds) else { return nil }
        let n = Double(points.count)
        let meanX = points.reduce(0.0) { $0 + $1.x } / n
        let meanY = points.reduce(0.0) { $0 + $1.y } / n
        var numerator = 0.0
        var denominator = 0.0
        for point in points {
            let dx = point.x - meanX
            numerator += dx * (point.y - meanY)
            denominator += dx * dx
        }
        guard denominator > 1e-9 else { return nil }
        return (numerator / denominator) * 60.0
    }
}
