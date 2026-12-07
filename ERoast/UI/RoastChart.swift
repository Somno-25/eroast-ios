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
    /// 主页高度（172pt）确保一屏完整放下主图 + RoR/火风小图 + 5 列事件栏 + 底部控制区
    var height: CGFloat = 172

    @State private var selectedSecond: Double?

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

    private var yMax: Double {
        let top = series.flatMap(\.points).map(\.temp).max() ?? 0
        // 顶部留适度余量给斜向引线旗标
        return max(220, ((top + 20) / 10).rounded(.up) * 10)
    }

    private var selectedSample: RoastSample? {
        guard let selectedSecond, !samples.isEmpty else { return nil }
        let target = Int(selectedSecond.rounded())
        return samples.min(by: { abs($0.second - target) < abs($1.second - target) })
    }

    var body: some View {
        Chart {
            ForEach(series) { series in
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
        .chartXSelection(value: $selectedSecond)
        .chartForegroundStyleScale([
            "豆温": Theme.accent,
            "目标曲线": Theme.fg3.opacity(0.7),
            "目标": Theme.fg3.opacity(0.8),
        ])
        .chartLegend(.hidden)
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: 0...yMax)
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
        // 变体 1：用精确坐标在绘图区内绘制斜向引线旗标（主动事件左上黑胶囊、参考节点右下灰字）
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame {
                    let plotRect = geo[anchor]
                    ZStack(alignment: .topLeading) {
                        // 1. 目标曲线预设节点（右下斜向引线 + 浅灰文字）
                        if let curve {
                            ForEach(Array(curve.markers.enumerated()), id: \.element.id) { index, marker in
                                if let temp = curve.target(at: marker.second),
                                   let pt = proxy.position(for: (x: Double(marker.second), y: temp)) {
                                    let dot = CGPoint(x: plotRect.minX + pt.x, y: plotRect.minY + pt.y)
                                    let preferLeft = pt.x > plotRect.width - 42
                                    let dx: CGFloat = preferLeft ? -16 : 14
                                    let dy: CGFloat = index % 2 == 0 ? 20 : 32
                                    let end = CGPoint(
                                        x: min(max(dot.x + dx, plotRect.minX + 22), plotRect.maxX - 22),
                                        y: min(dot.y + dy, plotRect.maxY - 10)
                                    )
                                    leaderLine(from: dot, to: end, color: Theme.fg3.opacity(0.65), width: 0.8)
                                    Text(marker.label)
                                        .font(Theme.text(9, .medium))
                                        .foregroundStyle(Theme.fg3)
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 1)
                                        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.bg.opacity(0.88)))
                                        .position(x: end.x + (preferLeft ? -10 : 10), y: end.y + 4)
                                }
                            }
                        }

                        // 2. 主动标记的事件（左上斜向引线 + 深色小胶囊）
                        ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                            if let pt = proxy.position(for: (x: Double(event.second), y: event.beanTemp)) {
                                let dot = CGPoint(x: plotRect.minX + pt.x, y: plotRect.minY + pt.y)
                                let preferRight = pt.x < 46
                                let dx: CGFloat = preferRight ? 18 : -18
                                let dy: CGFloat = index % 2 == 0 ? -24 : -38
                                let end = CGPoint(
                                    x: min(max(dot.x + dx, plotRect.minX + 24), plotRect.maxX - 24),
                                    y: max(dot.y + dy, plotRect.minY + 12)
                                )
                                leaderLine(from: dot, to: end, color: Theme.fg.opacity(0.75), width: 1.0)
                                Text(event.kind.label)
                                    .font(Theme.text(9, .semibold))
                                    .foregroundStyle(Theme.bg)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Theme.fg))
                                    .position(x: end.x, y: end.y - 4)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: height)
        .overlay(alignment: .topLeading) {
            if let sample = selectedSample {
                scrubBadge(sample)
            }
        }
    }

    private func leaderLine(from start: CGPoint, to end: CGPoint, color: Color, width: CGFloat) -> some View {
        Path { path in
            path.move(to: start)
            path.addLine(to: end)
        }
        .stroke(color, lineWidth: width)
    }

    private func scrubBadge(_ sample: RoastSample) -> some View {
        var parts = [
            Format.clock(sample.second),
            "\(Format.temp(sample.beanTemp)) ℃",
        ]
        if let nearEvent = events.first(where: { abs($0.second - sample.second) <= 8 }) {
            parts.append(nearEvent.kind.label)
        } else if let nearMarker = curve?.markers.first(where: { abs($0.second - sample.second) <= 8 }) {
            parts.append("参考:\(nearMarker.label)")
        }
        if let target = curve?.target(at: sample.second) ?? sample.targetTemp {
            parts.append("目标 \(Format.temp(target))")
        }
        if let fire = sample.firePower {
            parts.append("火 \(Int(fire.rounded()))%")
        }
        if let wind = sample.windPower {
            parts.append("风 \(Int(wind.rounded()))%")
        }
        return Text(parts.joined(separator: " · "))
            .font(Theme.number(11, .medium))
            .foregroundStyle(Theme.fg)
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

/// 温度图下面的紧凑三线合一小图卡片（Stitch 方案 A）：
/// 升温率（映射到 0–100，满格 25 ℃/min）、火力（0–100%）、风力（0–100%）合在同一个白卡内，
/// 省出更多垂直空间给主温度图，横轴与上方主图完全对齐。
struct RoastLanes: View {
    var samples: [RoastSample]
    /// 与上面温度图共用的横轴右端
    var xMax: Int

    private struct Point: Identifiable {
        let second: Double
        let value: Double
        let series: String
        var id: String { "\(series)-\(Int(second))" }
    }

    private var rorSeries: [(second: Int, ror: Double)] {
        RoRTracker.series(from: samples)
    }

    private var latestRoR: Double? { rorSeries.last?.ror }
    private var latestFire: Double? { samples.last(where: { $0.firePower != nil })?.firePower }
    private var latestWind: Double? { samples.last(where: { $0.windPower != nil })?.windPower }

    private var allPoints: [Point] {
        var list: [Point] = []
        // 升温率按 0...25 ℃/min 映射到 0...100，负值截断在 0 便于和火风同图观察趋势
        for item in rorSeries {
            let scaled = min(100, max(0, item.ror * 4.0))
            list.append(Point(second: Double(item.second), value: scaled, series: "升温率"))
        }
        for sample in samples {
            if let fire = sample.firePower {
                list.append(Point(second: Double(sample.second), value: min(100, max(0, fire)), series: "火力"))
            }
            if let wind = sample.windPower {
                list.append(Point(second: Double(sample.second), value: min(100, max(0, wind)), series: "风力"))
            }
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                legendItem("升温率", color: Theme.fg,
                           value: latestRoR.map { String(format: "%.1f", $0) } ?? "--", unit: "℃/min")
                legendItem("火力", color: Theme.accent,
                           value: latestFire.map { String(format: "%.0f", $0) } ?? "--", unit: "%")
                legendItem("风力", color: Theme.green,
                           value: latestWind.map { String(format: "%.0f", $0) } ?? "--", unit: "%")
                Spacer(minLength: 0)
            }

            Chart(allPoints) { point in
                LineMark(
                    x: .value("时间", point.second),
                    y: .value("数值", point.value),
                    series: .value("系列", point.series)
                )
                .foregroundStyle(by: .value("系列", point.series))
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .interpolationMethod(.linear)
            }
            .chartForegroundStyleScale([
                "升温率": Theme.fg,
                "火力": Theme.accent,
                "风力": Theme.green,
            ])
            .chartLegend(.hidden)
            .chartXScale(domain: 0...xMax)
            .chartYScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 100]) { value in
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
            .frame(height: 48)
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

/// 曲线列表里的小缩略图
struct CurvePreview: View {
    let curve: RoastCurve

    var body: some View {
        Chart {
            ForEach(0..<curve.temperatures.count, id: \.self) { second in
                AreaMark(
                    x: .value("时间", second),
                    y: .value("温度", curve.temperatures[second])
                )
                .foregroundStyle(Theme.fg3.opacity(0.25))
                .interpolationMethod(.linear)
            }
        }
        .chartXScale(domain: 0...max(1, curve.durationSeconds))
        .chartYScale(domain: 0...max(220, (curve.temperatures.max() ?? 0) + 10))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 36)
    }
}
