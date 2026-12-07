import Charts
import SwiftUI

/// 温度曲线：豆温实线，可以叠加目标曲线虚线、机器设定的目标温度虚线和事件标记。
/// 按住曲线拖动可以查看任意一秒的豆温、目标温、火力和风力。
struct RoastChart: View {
    var samples: [RoastSample]
    var showsTarget = true
    /// 叠加显示的目标曲线
    var curve: RoastCurve?
    var events: [RoastEvent] = []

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

    /// 每条线是一个独立的系列。逐点画线段而不分系列的话，Charts 会把前一条线的末尾和后一条线的开头连起来。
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
    /// 温度图和下面的小图共用它，上下才对得齐。
    static func xMax(samples: [RoastSample], curve: RoastCurve?) -> Int {
        let last = max(samples.last?.second ?? 0, curve?.durationSeconds ?? 0)
        return max(120, Int((Double(last) * 1.08).rounded(.up)))
    }

    private var yMax: Double {
        let top = series.flatMap(\.points).map(\.temp).max() ?? 0
        // 向上取整到 10 ℃
        return max(220, ((top + 10) / 10).rounded(.down) * 10)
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

            // 目标曲线自带的参考标记（脱水 / 一爆 / 出豆等）：标签紧跟曲线点位下方（低温时放上方），不压横轴时间刻度
            if let curve {
                ForEach(Array(curve.markers.enumerated()), id: \.element.id) { index, marker in
                    if let temp = curve.target(at: marker.second) {
                        RuleMark(x: .value("参考", Double(marker.second)))
                            .foregroundStyle(Theme.fg3.opacity(0.28))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        PointMark(x: .value("参考", Double(marker.second)), y: .value("温度", temp))
                            .foregroundStyle(Theme.fg3)
                            .symbolSize(18)
                            .annotation(position: temp < 45 ? .top : .bottom,
                                        alignment: .center,
                                        spacing: index % 2 == 0 ? 4 : 16) {
                                Text(marker.label)
                                    .font(Theme.text(9))
                                    .foregroundStyle(Theme.fg3)
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(Theme.bg.opacity(0.85)))
                            }
                    }
                }
            }

            // 主动标记的事件：画在豆温曲线对应的点位上，带清晰深色小标签（不再漂在图表上方外面）
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                RuleMark(x: .value("时间", Double(event.second)))
                    .foregroundStyle(Theme.line2)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                PointMark(x: .value("时间", Double(event.second)), y: .value("温度", event.beanTemp))
                    .foregroundStyle(Theme.fg)
                    .symbolSize(26)
                    .annotation(position: event.beanTemp > yMax - 35 ? .bottom : .top,
                                alignment: .center,
                                spacing: index % 2 == 0 ? 5 : 17) {
                        Text(event.kind.label)
                            .font(Theme.text(9, .semibold))
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.fg))
                    }
            }

            // 手指按住拖动查点：竖线 + 豆温圆点
            if let sample = selectedSample {
                RuleMark(x: .value("选中", Double(sample.second)))
                    .foregroundStyle(Theme.fg2.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("选中", Double(sample.second)), y: .value("温度", sample.beanTemp))
                    .foregroundStyle(Theme.accent)
                    .symbolSize(36)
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
        // 刻度让 Charts 按数量自己挑，范围再大也不会挤在一起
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
        .frame(height: 164)
        .padding(.top, 4)
        .overlay(alignment: .topLeading) {
            if let sample = selectedSample {
                scrubBadge(sample)
            }
        }
    }

    private func scrubBadge(_ sample: RoastSample) -> some View {
        var parts = [
            Format.clock(sample.second),
            "\(Format.temp(sample.beanTemp)) ℃",
        ]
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
            .offset(y: -2)
    }

    private func line(_ series: Series) -> some ChartContent {
        ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
            if series.dashed {
                LineMark(
                    x: .value("时间", point.second),
                    y: .value("温度", point.temp)
                )
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            } else {
                LineMark(
                    x: .value("时间", point.second),
                    y: .value("温度", point.temp)
                )
            }
        }
        .foregroundStyle(by: .value("系列", series.name))
        .interpolationMethod(.linear)
    }
}

/// 温度图下面的三条小图：升温率、火力、风力。横轴与温度图一致，一眼能看出
/// 火力、风力的变化和升温率的变化是在同一时刻。
struct RoastLanes: View {
    var samples: [RoastSample]
    /// 与上面温度图共用的横轴右端
    var xMax: Int

    private struct Lane: Identifiable {
        struct Point: Identifiable {
            let second: Double
            let value: Double
            var id: Double { second }
        }

        let name: String
        let color: Color
        let points: [Point]
        let unit: String
        let digits: Int
        /// 纵轴固定范围；nil 表示按数据自动
        let range: ClosedRange<Double>?
        var id: String { name }
    }

    private var lanes: [Lane] {
        // 升温率：与 RoRTracker 共用同一时间窗算法，容忍蓝牙跳秒并保留正负号
        let ror = RoRTracker.series(from: samples).map {
            Lane.Point(second: Double($0.second), value: $0.ror)
        }
        func power(_ keyPath: KeyPath<RoastSample, Double?>) -> [Lane.Point] {
            samples.compactMap { sample in
                sample[keyPath: keyPath].map { Lane.Point(second: Double(sample.second), value: $0) }
            }
        }
        return [
            Lane(name: "升温率", color: Theme.fg2, points: ror, unit: "℃/min", digits: 1, range: nil),
            Lane(name: "火力", color: Theme.accent, points: power(\.firePower), unit: "%", digits: 0, range: 0...100),
            Lane(name: "风力", color: Theme.green, points: power(\.windPower), unit: "%", digits: 0, range: 0...100),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 名称和当前值放在小图上面的一行，用颜色对应下面的线；
            // 不放成图旁边的单独一栏，小图才和温度图一样宽，横轴对得齐
            HStack(spacing: 14) {
                ForEach(lanes) { lane in
                    label(lane)
                }
            }
            ForEach(lanes) { lane in
                laneRow(lane)
            }
        }
    }

    private func label(_ lane: Lane) -> some View {
        let current = lane.points.last?.value
        let value = current.map { String(format: "%." + String(lane.digits) + "f", $0) } ?? "--"
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Circle().fill(lane.color).frame(width: 6, height: 6)
            Text(lane.name)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(12, .medium))
                .foregroundStyle(lane.color)
            Text(lane.unit)
                .font(Theme.text(10))
                .foregroundStyle(Theme.fg3)
        }
    }

    private func laneRow(_ lane: Lane) -> some View {
        // 每条小图只画 2 条刻度（上下边界），并留足上下内边距，彻底避免相邻小图刻度重叠
        let values = lane.points.map(\.value)
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let margin = max((high - low) * 0.35, 1.5)
        let domain: ClosedRange<Double> = lane.range ?? (low - margin)...(high + margin)
        let ticks: [Double]
        if lane.range != nil {
            ticks = [0, 100]
        } else if abs(high - low) < 0.05 {
            ticks = [low]
        } else {
            ticks = [low, high]
        }
        return Chart {
            ForEach(lane.points) { point in
                // 只有一个点时画不成线，画一个点
                if lane.points.count == 1 {
                    PointMark(x: .value("时间", point.second), y: .value("数值", point.value))
                } else {
                    LineMark(x: .value("时间", point.second), y: .value("数值", point.value),
                             series: .value("线", lane.name))
                }
            }
            .foregroundStyle(lane.color)
            .interpolationMethod(.linear)
        }
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        // 右侧的数值刻度和横向网格线，固定宽度与上方温度图对齐
        .chartYAxis {
            AxisMarks(position: .trailing, values: ticks) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(lane.digits == 0 ? "\(Int(number.rounded()))" : String(format: "%.1f", number))
                            .font(Theme.number(9))
                            .foregroundStyle(Theme.fg3)
                            .frame(width: 28, alignment: .trailing)
                    }
                }
            }
        }
        .frame(height: 36)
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
