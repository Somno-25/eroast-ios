import Charts
import SwiftUI

/// 温度曲线：豆温实线，可以叠加目标曲线虚线、机器设定的目标温度虚线和事件标记。
struct RoastChart: View {
    var samples: [RoastSample]
    var showsTarget = true
    /// 叠加显示的目标曲线
    var curve: RoastCurve?
    var events: [RoastEvent] = []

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
        let last = max(samples.last?.second ?? 0, curve?.durationSeconds ?? 0)
        // 右边留出约 8%，最后一个刻度的文字不会被截断
        return max(120, Int((Double(last) * 1.08).rounded(.up)))
    }

    private var yMax: Double {
        let top = series.flatMap(\.points).map(\.temp).max() ?? 0
        // 向上取整到 10 ℃
        return max(220, ((top + 10) / 10).rounded(.down) * 10)
    }

    var body: some View {
        Chart {
            ForEach(series) { series in
                line(series)
            }

            // 事件名放在曲线上方，分两排错开，离得近也不会叠在一起
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                RuleMark(x: .value("时间", event.second))
                    .foregroundStyle(Theme.line2)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .center, spacing: index % 2 == 0 ? 4 : 18) {
                        Text(event.kind.label)
                            .font(Theme.text(10))
                            .foregroundStyle(Theme.fg2)
                    }
            }
        }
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
                            .font(Theme.text(10))
                            .foregroundStyle(Theme.fg3)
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
                            .font(Theme.text(10))
                            .foregroundStyle(Theme.fg3)
                    }
                }
            }
        }
        .frame(height: 240)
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
