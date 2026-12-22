import Charts
import SwiftUI

/// 温度曲线（Stitch 方案 A 大画幅白卡 + 变体 1 上下斜向引线旗标）：
/// - 豆温实线 + 目标曲线虚线 + 主动事件左上深色引线胶囊 + 预设节点右下浅灰引线标签；
/// - 按住曲线拖动可以查看任意一秒的豆温、目标温、事件、火力和风力。
struct RoastChart: View {
    var samples: [RoastSample]
    var showsTarget = true
    /// 叠加显示的目标曲线
    var curve: RoastCurve?
    var events: [RoastEvent] = []
    /// 固定高度；nil 时自动撑满可用垂直空间（主页用来消除事件栏与底栏之间的空白）
    var height: CGFloat? = 210
    /// 可选外部查点绑定：传入后可与下方 `RoastLanes` 同步联动竖线和读数
    var externalSelectedSecond: Binding<Double?>? = nil

    @State private var internalSelectedSecond: Double?

    private var selectedSecondBinding: Binding<Double?> {
        externalSelectedSecond ?? $internalSelectedSecond
    }

    private var activeSelectedSecond: Double? {
        externalSelectedSecond?.wrappedValue ?? internalSelectedSecond
    }

    /// 图上的一条线
    private struct Series: Identifiable {
        struct Point {
            let second: Double
            let temp: Double
        }

        let name: String
        let points: [Point]
        let dashed: Bool
        var id: String { name }
    }

    private var series: [Series] {
        var list: [Series] = []
        if let curve {
            list.append(Series(name: "目标曲线",
                               points: curve.temperatures.enumerated().map { Series.Point(second: Double($0.offset), temp: $0.element) },
                               dashed: true))
        }
        list.append(Series(name: "豆温",
                           points: samples.map { Series.Point(second: Double($0.second), temp: $0.beanTemp) },
                           dashed: false))
        if showsTarget {
            let targets = samples.compactMap { sample in
                sample.targetTemp.map { Series.Point(second: Double(sample.second), temp: $0) }
            }
            list.append(Series(name: "目标", points: targets, dashed: true))
        }
        return list
    }

    private var xMax: Int {
        Self.xMax(samples: samples, curve: curve)
    }

    /// 时间轴的右端：曲线和记录里较晚的那个，再多留约 8%，最后一个刻度的文字不会被截断。
    static func xMax(samples: [RoastSample], curve: RoastCurve?) -> Int {
        let last = max(samples.last?.second ?? 0, curve?.durationSeconds ?? 0)
        return max(120, Int((Double(last) * 1.08).rounded(.up)))
    }

    private func yMin(for list: [Series]) -> Double {
        let low = list.flatMap(\.points).map(\.temp).min() ?? 0
        guard low >= 55 else { return 0 }
        return max(0, ((low - 15) / 10).rounded(.down) * 10)
    }

    private func yMax(for list: [Series]) -> Double {
        let top = list.flatMap(\.points).map(\.temp).max() ?? 0
        // 顶部留足 ~35 ℃ 余量，确保高温度区的一爆/出豆引线标签有舒展空间不压线
        return max(230, ((top + 35) / 10).rounded(.up) * 10)
    }

    private var selectedSample: RoastSample? {
        guard let activeSelectedSecond, !samples.isEmpty else { return nil }
        let target = Int(activeSelectedSecond.rounded())
        return samples.min(by: { abs($0.second - target) < abs($1.second - target) })
    }

    var body: some View {
        let chartSeries = series
        let minY = yMin(for: chartSeries)
        let maxY = yMax(for: chartSeries)
        Chart {
            ForEach(chartSeries) { series in
                line(series)
            }

            // 目标曲线预设参考点：虚线上的浅灰圆点
            if let curve {
                ForEach(curve.markers) { marker in
                    if let temp = curve.target(at: marker.second) {
                        PointMark(x: .value("参考", Double(marker.second)), y: .value("温度", temp))
                            .foregroundStyle(Theme.fg3)
                            .symbolSize(18)
                    }
                }
            }

            // 主动标记的事件：豆温线上的高对比深色圆点
            ForEach(events) { event in
                PointMark(x: .value("时间", Double(event.second)), y: .value("温度", event.beanTemp))
                    .foregroundStyle(Theme.fg)
                    .symbolSize(28)
            }

            // 手指按住拖动查点：竖线 + 强调色圆点
            if let sample = selectedSample {
                RuleMark(x: .value("选中", Double(sample.second)))
                    .foregroundStyle(Theme.fg2.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("选中", Double(sample.second)), y: .value("温度", sample.beanTemp))
                    .foregroundStyle(Theme.accent)
                    .symbolSize(40)
            }
        }
        .chartXSelection(value: selectedSecondBinding)
        .chartForegroundStyleScale([
            "豆温": Theme.accent,
            "目标曲线": Theme.fg3.opacity(0.7),
            "目标": Theme.fg3.opacity(0.8),
        ])
        .chartLegend(.hidden)
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: minY...maxY)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let second = value.as(Int.self) {
                        Text(Format.clock(second))
                            .font(Theme.number(10))
                            .foregroundStyle(Theme.fg3)
                            .fixedSize()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let temp = value.as(Double.self) {
                        Text("\(Int(temp.rounded()))")
                            .font(Theme.number(10))
                            .foregroundStyle(Theme.fg3)
                            .frame(width: 28, alignment: .trailing)
                    }
                }
            }
        }
        // 变体 1 + 自动防重叠排布：按时间排序并为每个标签做矩形碰撞与曲线避让
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame {
                    let plotRect = geo[anchor]
                    let placements = computeLabelPlacements(proxy: proxy, plotRect: plotRect)
                    ZStack(alignment: .topLeading) {
                        ForEach(placements) { item in
                            leaderLine(from: item.dot,
                                       to: item.center,
                                       color: item.isPrimary ? Theme.fg.opacity(0.7) : Theme.fg3.opacity(0.6),
                                       width: item.isPrimary ? 1.0 : 0.8)
                            if item.isPrimary {
                                Text(item.label)
                                    .font(Theme.text(9, .semibold))
                                    .foregroundStyle(Theme.bg)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Theme.fg))
                                    .position(item.center)
                            } else {
                                Text(item.label)
                                    .font(Theme.text(9, .medium))
                                    .foregroundStyle(Theme.fg3)
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(Theme.bg.opacity(0.88)))
                                    .position(item.center)
                            }
                        }
                    }
                    .allowsHitTesting(false)

                    #if os(macOS)
                    // macOS 专属：鼠标滑过曲线即可实时悬停查点，无需按住拖拽
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: plotRect.width, height: plotRect.height)
                        .position(x: plotRect.midX, y: plotRect.midY)
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                if let sec: Double = proxy.value(atX: location.x) {
                                    selectedSecondBinding.wrappedValue = max(0, min(Double(xMax), sec))
                                }
                            case .ended:
                                selectedSecondBinding.wrappedValue = nil
                            }
                        }
                    #endif
                }
            }
        }
        .frame(minHeight: height ?? 120, idealHeight: height, maxHeight: height ?? .infinity)
        .overlay(alignment: .topLeading) {
            if let sample = selectedSample {
                scrubBadge(sample)
            }
        }
    }

    private struct LabelPlacement: Identifiable {
        let id: String
        let label: String
        let dot: CGPoint
        let center: CGPoint
        let isPrimary: Bool
    }

    /// 为主动事件与目标曲线预设节点计算互不重叠、且尽量避开豆温曲线的标签坐标。
    private func computeLabelPlacements(proxy: ChartProxy, plotRect: CGRect) -> [LabelPlacement] {
        var placedRects: [CGRect] = []
        var result: [LabelPlacement] = []

        // 把豆温曲线采样成少量碰撞点，避免标签压住曲线本体
        let strideStep = max(1, samples.count / 36)
        var curvePoints: [CGPoint] = []
        for idx in stride(from: 0, to: samples.count, by: strideStep) {
            let s = samples[idx]
            if let pt = proxy.position(for: (x: Double(s.second), y: s.beanTemp)) {
                curvePoints.append(CGPoint(x: plotRect.minX + pt.x, y: plotRect.minY + pt.y))
            }
        }

        func place(id: String, label: String, dot: CGPoint, isPrimary: Bool, candidates: [CGPoint]) {
            let w: CGFloat = CGFloat(max(2, label.count)) * 10.5 + (isPrimary ? 14 : 8)
            let h: CGFloat = isPrimary ? 17 : 14
            let minX = plotRect.minX + w / 2 + 2
            let maxX = plotRect.maxX - w / 2 - 2
            let minY = plotRect.minY + h / 2 + 2
            let maxY = plotRect.maxY - h / 2 - 4

            var bestCenter = CGPoint(x: min(max(dot.x, minX), maxX), y: min(max(dot.y - 24, minY), maxY))
            var bestScore = Int.max

            for offset in candidates {
                let cx = min(max(dot.x + offset.x, minX), maxX)
                let cy = min(max(dot.y + offset.y, minY), maxY)
                let rect = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h).insetBy(dx: -2, dy: -2)

                let labelOverlap = placedRects.filter { $0.intersects(rect) }.count
                let curveOverlap = curvePoints.filter { rect.contains($0) }.count
                let dotOverlap = hypot(cx - dot.x, cy - dot.y) < 16 ? 1 : 0
                let score = labelOverlap * 100 + curveOverlap * 15 + dotOverlap * 50

                if score < bestScore {
                    bestScore = score
                    bestCenter = CGPoint(x: cx, y: cy)
                    if score == 0 { break }
                }
            }

            let finalRect = CGRect(x: bestCenter.x - w / 2, y: bestCenter.y - h / 2, width: w, height: h)
            placedRects.append(finalRect)
            result.append(LabelPlacement(id: id, label: label, dot: dot, center: bestCenter, isPrimary: isPrimary))
        }

        // 先排主动标记事件（优先级最高，首选左上方空旷区，靠近时自动错层）
        let sortedEvents = events.sorted { $0.second < $1.second }
        for event in sortedEvents {
            guard let pt = proxy.position(for: (x: Double(event.second), y: event.beanTemp)) else { continue }
            let dot = CGPoint(x: plotRect.minX + pt.x, y: plotRect.minY + pt.y)
            let candidates: [CGPoint] = [
                CGPoint(x: -22, y: -26),
                CGPoint(x: -36, y: -42),
                CGPoint(x: 0, y: -32),
                CGPoint(x: -10, y: -50),
                CGPoint(x: 24, y: -26),
                CGPoint(x: 34, y: -44),
                CGPoint(x: -44, y: -22),
                CGPoint(x: 22, y: 26),
            ]
            place(id: "ev-\(event.id.uuidString)", label: event.kind.label, dot: dot, isPrimary: true, candidates: candidates)
        }

        // 再排目标曲线预设参考节点（首选右下方空旷区，自动避开主动事件与曲线）
        if let curve {
            let sortedMarkers = curve.markers.sorted { $0.second < $1.second }
            for marker in sortedMarkers {
                guard let temp = curve.target(at: marker.second),
                      let pt = proxy.position(for: (x: Double(marker.second), y: temp)) else { continue }
                let dot = CGPoint(x: plotRect.minX + pt.x, y: plotRect.minY + pt.y)
                let candidates: [CGPoint] = [
                    CGPoint(x: 20, y: 22),
                    CGPoint(x: 32, y: 38),
                    CGPoint(x: 0, y: 28),
                    CGPoint(x: -20, y: 24),
                    CGPoint(x: 16, y: 50),
                    CGPoint(x: -26, y: 40),
                    CGPoint(x: 24, y: -22),
                ]
                place(id: "mk-\(marker.id)", label: marker.label, dot: dot, isPrimary: false, candidates: candidates)
            }
        }

        return result
    }

    private func leaderLine(from start: CGPoint, to end: CGPoint, color: Color, width: CGFloat) -> some View {
        Path { path in
            path.move(to: start)
            path.addLine(to: end)
        }
        .stroke(color, lineWidth: width)
    }

    private func rorAt(second: Int) -> Double? {
        let windowStart = second - RoRTracker.windowSeconds
        let slice = samples.filter { $0.second >= windowStart && $0.second <= second }
        guard slice.count >= 2 else { return nil }
        var tracker = RoRTracker()
        for s in slice {
            tracker.add(second: s.second, beanTemp: s.beanTemp)
        }
        return tracker.value
    }

    private func scrubBadge(_ sample: RoastSample) -> some View {
        var parts = [
            Format.clock(sample.second),
            "\(Format.temp(sample.beanTemp))℃",
        ]
        if let nearEvent = events.first(where: { abs($0.second - sample.second) <= 8 }) {
            parts.append(nearEvent.kind.label)
        } else if let nearMarker = curve?.markers.first(where: { abs($0.second - sample.second) <= 8 }) {
            parts.append("参考:\(nearMarker.label)")
        }
        if let ror = rorAt(second: sample.second) {
            parts.append(String(format: "RoR %+.1f", ror))
        }
        if let target = curve?.target(at: sample.second) ?? sample.targetTemp {
            let delta = sample.beanTemp - target
            parts.append(String(format: "Δ%+.1f℃", delta))
        }
        if let fire = sample.firePower {
            parts.append("火\(Int(fire.rounded()))%")
        }
        if let wind = sample.windPower {
            parts.append("风\(Int(wind.rounded()))%")
        }
        return Text(parts.joined(separator: " · "))
            .font(Theme.number(11, .medium))
            .foregroundStyle(Theme.fg)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Theme.panel).overlay(Capsule().stroke(Theme.line2, lineWidth: 0.5)))
    }

    private func line(_ series: Series) -> some ChartContent {
        ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
            if series.dashed {
                LineMark(
                    x: .value("时间", point.second),
                    y: .value("温度", point.temp)
                )
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            } else {
                LineMark(
                    x: .value("时间", point.second),
                    y: .value("温度", point.temp)
                )
                .lineStyle(StrokeStyle(lineWidth: 2))
            }
        }
        .foregroundStyle(by: .value("系列", series.name))
        .interpolationMethod(.linear)
    }
}

/// 温度图下面的双坐标系小图（Stitch 定稿版）：
/// 1. 升温率 RoR 独立坐标系（℃/min 真实纵轴，不与百分比混排）；
/// 2. 火力 + 风力共享 0–100% 坐标系（同量纲对照配合变化）。
struct RoastLanes: View {
    var samples: [RoastSample]
    /// 与上面温度图共用的横轴右端
    var xMax: Int
    /// 宽屏横板模式下将 RoR 与火/风小图横向并排，给主温度图留出更大画幅
    var horizontal: Bool = false
    /// 与主温度图联动的查点秒数（拖动主图时同步画竖线并切换读数）
    var selectedSecond: Double? = nil

    private struct RoRPoint: Identifiable {
        let second: Double
        let value: Double
        var id: Int { Int(second) }
    }

    private struct PowerPoint: Identifiable {
        let second: Double
        let value: Double
        let series: String
        var id: String { "\(series)-\(Int(second))" }
    }

    private var rorPoints: [RoRPoint] {
        RoRTracker.series(from: samples).map { RoRPoint(second: Double($0.second), value: $0.ror) }
    }

    private var powerPoints: [PowerPoint] {
        var list: [PowerPoint] = []
        list.reserveCapacity(samples.count * 2)
        for sample in samples {
            if let fire = sample.firePower {
                list.append(PowerPoint(second: Double(sample.second), value: min(100, max(0, fire)), series: "火力"))
            }
            if let wind = sample.windPower {
                list.append(PowerPoint(second: Double(sample.second), value: min(100, max(0, wind)), series: "风力"))
            }
        }
        return list
    }

    private var activeSample: RoastSample? {
        guard let selectedSecond, !samples.isEmpty else { return nil }
        let target = Int(selectedSecond.rounded())
        return samples.min(by: { abs($0.second - target) < abs($1.second - target) })
    }

    private var latestFire: Double? { activeSample?.firePower ?? samples.last(where: { $0.firePower != nil })?.firePower }
    private var latestWind: Double? { activeSample?.windPower ?? samples.last(where: { $0.windPower != nil })?.windPower }

    private func rorDomainAndTicks(for points: [RoRPoint]) -> (ClosedRange<Double>, [Double]) {
        let values = points.map(\.value)
        let rawMin = values.min() ?? 0
        let rawMax = values.max() ?? 20
        let lo = min(0, (rawMin / 5).rounded(.down) * 5)
        let hi = max(20, ((rawMax + 2) / 5).rounded(.up) * 5)
        let mid = ((lo + hi) / 2).rounded()
        return (lo...hi, [lo, mid, hi])
    }

    var body: some View {
        // 单次计算并复用，彻底消除 Chart 逐点闭包重复计算 rorPoints 造成的 O(N^2) 卡死
        let points = rorPoints
        let (rorDomain, rorTicks) = rorDomainAndTicks(for: points)
        if horizontal {
            HStack(spacing: 12) {
                rorLane(points: points, domain: rorDomain, ticks: rorTicks, chartHeight: 62)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(laneCardBackground)
                powerLane(chartHeight: 62)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(laneCardBackground)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                rorLane(points: points, domain: rorDomain, ticks: rorTicks, chartHeight: 54)
                powerLane(chartHeight: 54)
            }
        }
    }

    private var laneCardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.panel)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
    }

    private func rorLane(points: [RoRPoint], domain: ClosedRange<Double>, ticks: [Double], chartHeight: CGFloat) -> some View {
        let isSinglePoint = points.count == 1
        let shownRoR: Double? = {
            if let selectedSecond, !points.isEmpty {
                return points.min(by: { abs($0.second - selectedSecond) < abs($1.second - selectedSecond) })?.value
            }
            return points.last?.value
        }()
        return VStack(alignment: .leading, spacing: 4) {
            legendItem("升温率", color: Theme.fg,
                       value: shownRoR.map { String(format: "%.1f", $0) } ?? "--", unit: "℃/min")
            Chart {
                ForEach(points) { point in
                    if isSinglePoint {
                        PointMark(x: .value("时间", point.second), y: .value("升温率", point.value))
                            .foregroundStyle(Theme.fg)
                    } else {
                        LineMark(x: .value("时间", point.second), y: .value("升温率", point.value))
                            .foregroundStyle(Theme.fg)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .interpolationMethod(.linear)
                    }
                }
                if let selectedSecond {
                    RuleMark(x: .value("选中", selectedSecond))
                        .foregroundStyle(Theme.fg2.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXScale(domain: 0...xMax)
            .chartYScale(domain: domain)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: ticks) { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text("\(Int(num.rounded()))")
                                .font(Theme.number(9))
                                .foregroundStyle(Theme.fg3)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                }
            }
            .frame(height: chartHeight)
        }
    }

    private func powerLane(chartHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                legendItem("火力", color: Theme.accent,
                           value: latestFire.map { String(format: "%.0f", $0) } ?? "--", unit: "%")
                legendItem("风力", color: Theme.green,
                           value: latestWind.map { String(format: "%.0f", $0) } ?? "--", unit: "%")
                Spacer(minLength: 0)
            }
            Chart {
                ForEach(powerPoints) { point in
                    LineMark(
                        x: .value("时间", point.second),
                        y: .value("百分比", point.value),
                        series: .value("系列", point.series)
                    )
                    .foregroundStyle(by: .value("系列", point.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.linear)
                }
                if let selectedSecond {
                    RuleMark(x: .value("选中", selectedSecond))
                        .foregroundStyle(Theme.fg2.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale([
                "火力": Theme.accent,
                "风力": Theme.green,
            ])
            .chartLegend(.hidden)
            .chartXScale(domain: 0...xMax)
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let num = value.as(Double.self) {
                            Text("\(Int(num))")
                                .font(Theme.number(9))
                                .foregroundStyle(Theme.fg3)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                }
            }
            .frame(height: chartHeight)
        }
    }

    private func legendItem(_ name: String, color: Color, value: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(12, .medium))
                .foregroundStyle(Theme.fg)
            Text(unit)
                .font(Theme.text(10))
                .foregroundStyle(Theme.fg3)
        }
    }
}

/// 曲线列表里的小缩略图（均匀降采样至 ≤60 点，避免长列表渲染上万个 AreaMark 掉帧）
struct CurvePreview: View {
    let curve: RoastCurve

    private var previewPoints: [(second: Int, temp: Double)] {
        let temps = curve.temperatures
        guard !temps.isEmpty else { return [] }
        let maxPoints = 60
        if temps.count <= maxPoints {
            return temps.enumerated().map { ($0.offset, $0.element) }
        }
        let step = max(1, temps.count / maxPoints)
        var result: [(Int, Double)] = []
        result.reserveCapacity(maxPoints + 2)
        var idx = 0
        while idx < temps.count {
            result.append((idx, temps[idx]))
            idx += step
        }
        if result.last?.0 != temps.count - 1 {
            result.append((temps.count - 1, temps[temps.count - 1]))
        }
        return result
    }

    var body: some View {
        let points = previewPoints
        let yUpper = max(220, (points.map(\.temp).max() ?? 0) + 10)
        Chart {
            ForEach(points, id: \.second) { point in
                AreaMark(
                    x: .value("时间", point.second),
                    y: .value("温度", point.temp)
                )
                .foregroundStyle(Theme.fg3.opacity(0.25))
                .interpolationMethod(.linear)
            }
        }
        .chartXScale(domain: 0...max(1, curve.durationSeconds))
        .chartYScale(domain: 0...yUpper)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
    }
}
