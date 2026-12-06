import Foundation

/// 升温率（RoR，℃/min）：按 30 秒真实时间窗计算带符号的变化率，容忍蓝牙轮询跳秒。
struct RoRTracker {
    static let windowSeconds = 30
    static let minSpanSeconds = 20
    static let maxSpanSeconds = 45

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
        // 只保留最近 60 秒内的点，足够做 30 秒窗口查找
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

    /// 当前带符号的升温率（℃/min）：正数表示升温，负数表示降温（如入豆回温前或冷却阶段）。
    var value: Double? {
        guard let latest = entries.last else { return nil }
        return Self.rate(at: latest, in: entries)
    }

    /// 从采样序列生成与实时读数完全一致的 RoR 序列（供小图绘制，容忍跳秒）。
    static func series(from samples: [RoastSample]) -> [(second: Int, ror: Double)] {
        var result: [(second: Int, ror: Double)] = []
        result.reserveCapacity(samples.count)
        var startIndex = 0
        for index in samples.indices {
            let current = samples[index]
            let targetSecond = current.second - windowSeconds
            // 双指针推进到离 targetSecond 最近的历史点
            while startIndex + 1 < index, samples[startIndex + 1].second <= targetSecond {
                startIndex += 1
            }
            var best = samples[startIndex]
            if startIndex + 1 < index {
                let next = samples[startIndex + 1]
                if abs(next.second - targetSecond) < abs(best.second - targetSecond) {
                    best = next
                }
            }
            let span = current.second - best.second
            guard span >= minSpanSeconds, span <= maxSpanSeconds else { continue }
            let ror = (current.beanTemp - best.beanTemp) / (Double(span) / 60.0)
            result.append((second: current.second, ror: ror))
        }
        return result
    }

    private static func rate(at latest: Entry, in entries: [Entry]) -> Double? {
        let targetSecond = latest.second - windowSeconds
        var best: Entry?
        var bestDistance = Int.max
        for entry in entries {
            let span = latest.second - entry.second
            guard span >= minSpanSeconds, span <= maxSpanSeconds else { continue }
            let distance = abs(entry.second - targetSecond)
            if distance < bestDistance {
                bestDistance = distance
                best = entry
            }
        }
        guard let past = best else { return nil }
        let span = latest.second - past.second
        return (latest.beanTemp - past.beanTemp) / (Double(span) / 60.0)
    }
}
