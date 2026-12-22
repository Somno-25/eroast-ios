import Foundation

/// 曲线编辑器纯算法引擎：
/// - Fritsch-Carlson 单调保形三次插值（PCHIP），确保采样曲线绝不产生虚假过冲回勾；
/// - Ramer-Douglas-Peucker（RDP）关键点自动抽提，强制保留首尾与全部烘焙事件节点；
/// - 15 秒滑动线性回归预测 RoR 与失速风险检测（复用 RoRTracker 口径）；
/// - 批量变换（整体平移、发展段伸缩、去抖平滑）与 E-Meter230 本机标定起点模板。
enum CurveEditorEngine {
    static let minTemperature: Double = 0
    static let maxTemperature: Double = 300
    static let editorMinTemperature: Double = 15
    static let editorMaxTemperature: Double = 270
    static let minNodeGapSeconds: Int = 10
    static let maxDurationSeconds: Int = 1_800
    static let stallRoRThreshold: Double = 0.5
    static let stallIgnoreBeforeSecond: Int = 60

    static let markerLabels: [String] = ["脱水", "一爆", "一爆末", "二爆", "出豆"]

    // MARK: - 统计与风险指标

    struct Metrics: Equatable {
        var durationSeconds: Int
        var dryingSecond: Int?
        var dryingTemp: Double?
        var firstCrackSecond: Int?
        var firstCrackTemp: Double?
        var developmentSeconds: Int?
        var developmentPercent: Double?
        var postCrackTempRise: Double?
        var dropTemp: Double?
        var devRoRAvg: Double?
        var devRoRMin: Double?
        var stallRanges: [ClosedRange<Int>]

        var hasStallRisk: Bool { !stallRanges.isEmpty }
    }

    // MARK: - 节点拖动

    /// 画布上一次按住节点的手势。按下只选中；手指移动超过 `activationDistance` 才开始拖动，
    /// 之后按相对位移移动节点，因此手指没有正好按在节点上时，节点也不会跳到手指位置。
    struct NodeDrag {
        /// 小于这个距离（pt）只算点按
        static let activationDistance: Double = 6

        let nodeID: UUID
        let startSecond: Int
        let startTemperature: Double
        /// 沿起手方向的阈值位移，从后续位移里扣掉，避免越过阈值时突然跳一下。
        /// 只扣阈值长度：甩得快时第一个事件就远超阈值，多出的部分不能被吞掉
        private var activation: (dx: Double, dy: Double)?

        init(nodeID: UUID, startSecond: Int, startTemperature: Double) {
            self.nodeID = nodeID
            self.startSecond = startSecond
            self.startTemperature = startTemperature
        }

        /// 返回节点应到的秒数（5 秒一档）和温度（0.5 ℃ 一档）；还只是点按时返回 nil。
        /// 某个方向的位移不足半档时，该方向保持原值，横拖不会顺带改掉温度。
        /// - Parameters:
        ///   - dx: 手指横向位移（pt，向右为正）
        ///   - dy: 手指纵向位移（pt，向下为正）
        mutating func update(dx: Double, dy: Double,
                             secondsPerPoint: Double,
                             degreesPerPoint: Double) -> (second: Int, temperature: Double)? {
            if activation == nil {
                let distance = (dx * dx + dy * dy).squareRoot()
                guard distance >= Self.activationDistance else { return nil }
                let scale = Self.activationDistance / distance
                activation = (dx * scale, dy * scale)
            }
            guard let activation else { return nil }
            let deltaSeconds = (dx - activation.dx) * secondsPerPoint
            let deltaTemp = -(dy - activation.dy) * degreesPerPoint
            guard deltaSeconds.isFinite, deltaTemp.isFinite else { return nil }

            let second = abs(deltaSeconds) < 2.5
                ? startSecond
                : Int(((Double(startSecond) + deltaSeconds) / 5).rounded()) * 5
            let temperature = abs(deltaTemp) < 0.25
                ? startTemperature
                : ((startTemperature + deltaTemp) * 2).rounded() / 2
            return (second, CurveEditorEngine.clampEditorTemp(temperature))
        }
    }

    // MARK: - 起点模板（基于 E-Meter230 冷机实测标定，而非外部滚筒/探针温区）

    enum Template: String, CaseIterable, Identifiable {
        case kenyaSOE
        case washedPourOver
        case anaerobicPourOver
        case blank

        var id: String { rawValue }

        var title: String {
            switch self {
            case .kenyaSOE: return "E-Meter 冷机 SOE 奶咖"
            case .washedPourOver: return "E-Meter 冷机水洗手冲"
            case .anaerobicPourOver: return "E-Meter 冷机厌氧手冲"
            case .blank: return "空白基础曲线"
            }
        }

        var subtitle: String {
            switch self {
            case .kenyaSOE: return "120g · 8:05 一爆 · 10:30 出豆 241℃"
            case .washedPourOver: return "100g · 7:30 一爆 · 9:00 出豆 232℃"
            case .anaerobicPourOver: return "90g · 8:10 一爆 · 9:35 出豆 233.5℃"
            case .blank: return "4 个基础节点 · 自由绘制"
            }
        }

        var controlPoints: [RoastCurve.ControlPoint] {
            switch self {
            case .kenyaSOE:
                return [
                    .init(second: 0, temperature: 26.0),
                    .init(second: 90, temperature: 92.0),
                    .init(second: 150, temperature: 140.0),
                    .init(second: 275, temperature: 185.0, markerLabel: "脱水"),
                    .init(second: 380, temperature: 205.5),
                    .init(second: 485, temperature: 221.6, markerLabel: "一爆"),
                    .init(second: 560, temperature: 232.0),
                    .init(second: 630, temperature: 241.0, markerLabel: "出豆"),
                ]
            case .washedPourOver:
                return [
                    .init(second: 0, temperature: 25.0),
                    .init(second: 90, temperature: 96.0),
                    .init(second: 150, temperature: 144.0),
                    .init(second: 260, temperature: 186.0, markerLabel: "脱水"),
                    .init(second: 360, temperature: 206.0),
                    .init(second: 450, temperature: 220.0, markerLabel: "一爆"),
                    .init(second: 540, temperature: 232.0, markerLabel: "出豆"),
                ]
            case .anaerobicPourOver:
                return [
                    .init(second: 0, temperature: 25.0),
                    .init(second: 90, temperature: 88.0),
                    .init(second: 160, temperature: 136.0),
                    .init(second: 290, temperature: 183.0, markerLabel: "脱水"),
                    .init(second: 395, temperature: 206.0),
                    .init(second: 490, temperature: 223.5, markerLabel: "一爆"),
                    .init(second: 575, temperature: 233.5, markerLabel: "出豆"),
                ]
            case .blank:
                return [
                    .init(second: 0, temperature: 25.0),
                    .init(second: 270, temperature: 185.0, markerLabel: "脱水"),
                    .init(second: 480, temperature: 220.0, markerLabel: "一爆"),
                    .init(second: 600, temperature: 238.0, markerLabel: "出豆"),
                ]
            }
        }

        func makeCurve() -> RoastCurve {
            let pts = controlPoints
            return CurveEditorEngine.buildCurve(
                name: title,
                beanName: "",
                controlPoints: pts,
                interpolation: .monotoneCubic
            )
        }
    }

    // MARK: - 规范化与插值采样（PCHIP / 折线）

    /// 按时间升序排列控制点，合并重复秒数并钳制合法温区。
    static func normalized(_ points: [RoastCurve.ControlPoint]) -> [RoastCurve.ControlPoint] {
        let sorted = points.sorted { $0.second < $1.second }
        var result: [RoastCurve.ControlPoint] = []
        result.reserveCapacity(sorted.count)
        for raw in sorted {
            var pt = raw
            pt.second = max(0, min(RegisterMap.maxPlausibleRoastSeconds, pt.second))
            pt.temperature = clampTemp(pt.temperature)
            if let last = result.last, last.second == pt.second {
                // 同秒合并时保留已有事件标记，防止标记意外丢失
                if (pt.markerLabel?.isEmpty ?? true), let prevLabel = last.markerLabel, !prevLabel.isEmpty {
                    pt.markerLabel = prevLabel
                }
                result[result.count - 1] = pt
            } else {
                result.append(pt)
            }
        }
        return result
    }

    /// 把关键控制点采样成每秒 1 个点的目标豆温序列（下标即秒数）。
    static func sample(controlPoints: [RoastCurve.ControlPoint],
                       interpolation: RoastCurve.Interpolation = .monotoneCubic) -> [Double] {
        let pts = normalized(controlPoints)
        guard !pts.isEmpty else { return [] }
        let n = pts.count
        let lastSecond = max(0, pts[n - 1].second)
        if n == 1 {
            return Array(repeating: roundTenth(pts[0].temperature), count: lastSecond + 1)
        }

        let xs = pts.map { Double($0.second) }
        let ys = pts.map(\.temperature)

        if interpolation == .linear || n == 2 {
            var out: [Double] = []
            out.reserveCapacity(lastSecond + 1)
            var seg = 0
            for sec in 0...lastSecond {
                let x = Double(sec)
                if x <= xs[0] {
                    out.append(roundTenth(ys[0]))
                    continue
                }
                while seg < n - 2, x > xs[seg + 1] { seg += 1 }
                let span = xs[seg + 1] - xs[seg]
                let u = span > 0 ? min(1, max(0, (x - xs[seg]) / span)) : 0
                out.append(roundTenth(clampTemp(ys[seg] + (ys[seg + 1] - ys[seg]) * u)))
            }
            return out
        }

        // Fritsch-Carlson 单调保形三次埃尔米特插值（PCHIP）
        var h = [Double](repeating: 1, count: n - 1)
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(1, xs[i + 1] - xs[i])
            d[i] = (ys[i + 1] - ys[i]) / h[i]
        }

        var m = [Double](repeating: 0, count: n)
        m[0] = endpointSlope(h0: h[0], h1: h[1], d0: d[0], d1: d[1])
        m[n - 1] = endpointSlope(h0: h[n - 2], h1: h[n - 3], d0: d[n - 2], d1: d[n - 3])

        for i in 1..<(n - 1) {
            if d[i - 1] * d[i] <= 0 {
                m[i] = 0
            } else {
                let w1 = 2 * h[i] + h[i - 1]
                let w2 = h[i] + 2 * h[i - 1]
                m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
            }
        }

        var out: [Double] = []
        out.reserveCapacity(lastSecond + 1)
        var seg = 0
        for sec in 0...lastSecond {
            let x = Double(sec)
            if x <= xs[0] {
                out.append(roundTenth(ys[0]))
                continue
            }
            while seg < n - 2, x > xs[seg + 1] { seg += 1 }
            let hi = h[seg]
            let u = min(1, max(0, (x - xs[seg]) / hi))
            let u2 = u * u
            let u3 = u2 * u
            let h00 = 2 * u3 - 3 * u2 + 1
            let h10 = u3 - 2 * u2 + u
            let h01 = -2 * u3 + 3 * u2
            let h11 = u3 - u2
            let value = h00 * ys[seg] + h10 * hi * m[seg] + h01 * ys[seg + 1] + h11 * hi * m[seg + 1]
            out.append(roundTenth(clampTemp(value)))
        }
        return out
    }

    private static func endpointSlope(h0: Double, h1: Double, d0: Double, d1: Double) -> Double {
        let raw = ((2 * h0 + h1) * d0 - h0 * d1) / (h0 + h1)
        if sameSign(raw, d0) == false {
            return 0
        }
        if sameSign(d0, d1) == false, abs(raw) > 3 * abs(d0) {
            return 3 * d0
        }
        return raw
    }

    private static func sameSign(_ a: Double, _ b: Double) -> Bool {
        (a > 0 && b > 0) || (a < 0 && b < 0)
    }

    // MARK: - 从 1 秒密集曲线反提关键控制点（RDP + 事件锚点锁定）

    /// 对导入的 .alog 或历史记录曲线用 RDP 算法抽取少量可拖拽节点，
    /// 始终锁定起点、终点与所有烘焙事件节点（脱水 / 一爆 / 一爆末 / 二爆 / 出豆）。
    static func extractControlPoints(from temperatures: [Double],
                                     markers: [RoastCurve.Marker] = [],
                                     maxPoints: Int = 10,
                                     baseEpsilon: Double = 1.6) -> [RoastCurve.ControlPoint] {
        guard !temperatures.isEmpty else { return Template.blank.controlPoints }
        let lastIdx = temperatures.count - 1
        if lastIdx == 0 {
            return [.init(second: 0, temperature: roundTenth(temperatures[0]))]
        }

        // 构建锁定锚点（0 秒、末秒、全部有效事件节点）
        var markerBySecond: [Int: String] = [:]
        for marker in markers {
            let clamped = max(0, min(lastIdx, marker.second))
            if markerBySecond[clamped] == nil {
                markerBySecond[clamped] = marker.label
            }
        }
        var pinned = Set<Int>([0, lastIdx])
        for sec in markerBySecond.keys { pinned.insert(sec) }
        let sortedPinned = pinned.sorted()

        let limit = max(sortedPinned.count, maxPoints)
        var epsilon = max(0.3, baseEpsilon)
        var keptIndices = Set<Int>(sortedPinned)

        // 若点数超出目标上限，逐步放大容差重新简化，确保拖动手柄清爽不拥挤
        for _ in 0..<12 {
            var current = Set<Int>(sortedPinned)
            for pairIdx in 0..<(sortedPinned.count - 1) {
                let start = sortedPinned[pairIdx]
                let end = sortedPinned[pairIdx + 1]
                rdpCollect(temperatures, start: start, end: end, epsilon: epsilon, into: &current)
            }
            keptIndices = current
            if keptIndices.count <= limit { break }
            epsilon *= 1.35
        }

        // 过滤过近的非锁定点（与相邻点间隔 < 12 秒）
        let ordered = keptIndices.sorted()
        var filtered: [Int] = []
        for idx in ordered {
            if let prev = filtered.last, idx - prev < 12, !pinned.contains(idx) {
                continue
            }
            filtered.append(idx)
        }

        // 若曲线非常平滑导致点数过少（< 4 且时长 >= 180s），补充中段等分控制点方便拖动
        if filtered.count < 4, lastIdx >= 180 {
            let step = lastIdx / 3
            for candidate in [step, step * 2] where !filtered.contains(where: { abs($0 - candidate) < 20 }) {
                filtered.append(candidate)
            }
            filtered.sort()
        }

        return filtered.map { sec in
            RoastCurve.ControlPoint(
                second: sec,
                temperature: roundTenth(clampTemp(temperatures[sec])),
                markerLabel: markerBySecond[sec]
            )
        }
    }

    private static func rdpCollect(_ temps: [Double], start: Int, end: Int, epsilon: Double, into kept: inout Set<Int>) {
        guard end - start > 1 else { return }
        let x1 = Double(start)
        let y1 = temps[start]
        let x2 = Double(end)
        let y2 = temps[end]
        let dx = x2 - x1
        guard dx > 0 else { return }

        // 用垂直温差（℃）作为误差度量：直接对应 PID 目标温度偏差，物理直观
        var maxDist = 0.0
        var bestIndex = -1
        for i in (start + 1)..<end {
            let u = (Double(i) - x1) / dx
            let projected = y1 + (y2 - y1) * u
            let dist = abs(temps[i] - projected)
            if dist > maxDist {
                maxDist = dist
                bestIndex = i
            }
        }
        if maxDist > epsilon, bestIndex > start, bestIndex < end {
            kept.insert(bestIndex)
            rdpCollect(temps, start: start, end: bestIndex, epsilon: epsilon, into: &kept)
            rdpCollect(temps, start: bestIndex, end: end, epsilon: epsilon, into: &kept)
        }
    }

    // MARK: - 预测 RoR 与烘焙指标

    static func predictedRoR(from temperatures: [Double]) -> [(second: Int, ror: Double)] {
        guard temperatures.count > RoRTracker.minSpanSeconds else { return [] }
        let samples = temperatures.enumerated().map { RoastSample(second: $0.offset, beanTemp: $0.element) }
        return RoRTracker.series(from: samples)
    }

    static func metrics(controlPoints: [RoastCurve.ControlPoint],
                        temperatures: [Double],
                        ror: [(second: Int, ror: Double)]) -> Metrics {
        let sorted = normalized(controlPoints)
        let duration = max(0, temperatures.count - 1)
        let drying = sorted.first { $0.markerLabel == "脱水" }
        let fc = sorted.first { $0.markerLabel == "一爆" }
        let dropTemp = temperatures.last

        var devSeconds: Int?
        var devPercent: Double?
        var postRise: Double?
        if let fc {
            let dev = max(0, duration - fc.second)
            devSeconds = dev
            if duration > 0 {
                devPercent = (Double(dev) / Double(duration)) * 100.0
            }
            if let dropTemp {
                postRise = dropTemp - fc.temperature
            }
        }

        let devStart = fc?.second ?? Int(Double(duration) * 0.75)
        let devRoRs = ror.filter { $0.second >= devStart }.map(\.ror)
        let devRoRAvg = devRoRs.isEmpty ? nil : devRoRs.reduce(0, +) / Double(devRoRs.count)
        let devRoRMin = devRoRs.min()

        // 检测 60 秒之后连续 RoR <= 0.5 ℃/min 的失速风险区间
        var stallRanges: [ClosedRange<Int>] = []
        var runStart: Int?
        var runLast: Int?
        for item in ror where item.second >= stallIgnoreBeforeSecond {
            if item.ror <= stallRoRThreshold {
                if runStart == nil { runStart = item.second }
                runLast = item.second
            } else if let start = runStart, let last = runLast {
                if last - start >= 5 { stallRanges.append(start...last) }
                runStart = nil
                runLast = nil
            }
        }
        if let start = runStart, let last = runLast, last - start >= 5 {
            stallRanges.append(start...last)
        }

        return Metrics(
            durationSeconds: duration,
            dryingSecond: drying?.second,
            dryingTemp: drying?.temperature,
            firstCrackSecond: fc?.second,
            firstCrackTemp: fc?.temperature,
            developmentSeconds: devSeconds,
            developmentPercent: devPercent,
            postCrackTempRise: postRise,
            dropTemp: dropTemp,
            devRoRAvg: devRoRAvg,
            devRoRMin: devRoRMin,
            stallRanges: stallRanges
        )
    }

    // MARK: - 批量变换

    /// 整体平移温度（默认保留 0 秒起步冷机温度不变）。
    static func shiftTemperatures(_ points: [RoastCurve.ControlPoint],
                                  delta: Double,
                                  keepStart: Bool = true) -> [RoastCurve.ControlPoint] {
        normalized(points).map { pt in
            var copy = pt
            if !(keepStart && pt.second == 0) {
                copy.temperature = roundTenth(clampEditorTemp(pt.temperature + delta))
            }
            return copy
        }
    }

    /// 伸缩一爆后的发展段时长（未标记一爆时伸缩最后两个节点区间）。
    /// 对尾段保留最小节点间距并尊重已有超长曲线上限，防止多个尾节点撞在同一秒被吃掉。
    static func stretchDevelopment(_ points: [RoastCurve.ControlPoint],
                                   deltaSeconds: Int) -> [RoastCurve.ControlPoint] {
        var sorted = normalized(points)
        guard sorted.count >= 2 else { return sorted }
        let anchorIndex = sorted.firstIndex(where: { $0.markerLabel == "一爆" }) ?? (sorted.count - 2)
        guard anchorIndex < sorted.count - 1 else { return sorted }
        let upperBound = min(
            RegisterMap.maxPlausibleRoastSeconds,
            max(maxDurationSeconds, sorted.last?.second ?? maxDurationSeconds)
        )
        for i in (anchorIndex + 1)..<sorted.count {
            let remainingAfter = sorted.count - 1 - i
            let minSec = sorted[i - 1].second + minNodeGapSeconds
            let maxSec = max(minSec, upperBound - remainingAfter * minNodeGapSeconds)
            let nextSec = min(maxSec, max(minSec, sorted[i].second + deltaSeconds))
            sorted[i].second = nextSec
        }
        return sorted
    }

    /// 对中间控制点做 0.2 / 0.6 / 0.2 加权平滑，消除手绘或抽点毛刺。
    static func smooth(_ points: [RoastCurve.ControlPoint]) -> [RoastCurve.ControlPoint] {
        var sorted = normalized(points)
        guard sorted.count >= 4 else { return sorted }
        let original = sorted.map(\.temperature)
        for i in 1..<(sorted.count - 1) {
            let blended = original[i - 1] * 0.2 + original[i] * 0.6 + original[i + 1] * 0.2
            sorted[i].temperature = ((blended * 2).rounded() / 2)
        }
        return sorted
    }

    /// 由控制点与插值方式生成完整的 `RoastCurve`（自动采样每秒温度并同步事件标记）。
    static func buildCurve(id: UUID = UUID(),
                           name: String,
                           beanName: String,
                           note: String? = nil,
                           controlPoints: [RoastCurve.ControlPoint],
                           interpolation: RoastCurve.Interpolation,
                           createdAt: Date = Date()) -> RoastCurve {
        let sorted = normalized(controlPoints)
        let temps = sample(controlPoints: sorted, interpolation: interpolation)
        let markers = sorted.compactMap { pt -> RoastCurve.Marker? in
            guard let label = pt.markerLabel, !label.isEmpty else { return nil }
            return RoastCurve.Marker(second: pt.second, label: label)
        }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return RoastCurve(
            id: id,
            name: cleanedName.isEmpty ? "自定义曲线 \(Format.day(createdAt))" : cleanedName,
            createdAt: createdAt,
            beanName: beanName.trimmingCharacters(in: .whitespacesAndNewlines),
            temperatures: temps,
            markers: markers,
            controlPoints: sorted,
            interpolation: interpolation,
            note: note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        )
    }

    static func clampTemp(_ value: Double) -> Double {
        min(maxTemperature, max(minTemperature, value))
    }

    static func clampEditorTemp(_ value: Double) -> Double {
        min(editorMaxTemperature, max(editorMinTemperature, value))
    }

    /// 解析用户直接输入的时间文本：支持 `m:ss`、`m：ss`、`m.ss`、`m ss` 或纯秒数（如 `495`）。
    static func parseTimeInput(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: ".", with: ":")
            .replacingOccurrences(of: " ", with: ":")
        if normalized.contains(":") {
            let parts = normalized.split(separator: ":", omittingEmptySubsequences: true)
            guard parts.count == 2,
                  let minutes = Int(parts[0]),
                  let seconds = Int(parts[1]),
                  minutes >= 0, seconds >= 0, seconds < 60 else { return nil }
            return minutes * 60 + seconds
        }
        guard let totalSeconds = Int(normalized), totalSeconds >= 0 else { return nil }
        return totalSeconds
    }

    /// 解析用户直接输入的温度文本（兼容逗号小数点）。
    static func parseTemperatureInput(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "℃", with: "")
            .replacingOccurrences(of: "°C", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value.isFinite else { return nil }
        return ((clampEditorTemp(value)) * 10).rounded() / 10
    }

    private static func roundTenth(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
