import Charts
import SwiftUI

/// 温度曲线：豆温实线，可以叠加目标曲线虚线和事件标记。
struct RoastChart: View {
    var samples: [RoastSample]
    var showsTarget = true
    /// 叠加显示的目标曲线
    var curve: RoastCurve?
    var events: [RoastEvent] = []

    private var xMax: Int {
        let last = max(samples.last?.second ?? 0, curve?.durationSeconds ?? 0)
        // 右边留出约 8%，最后一个刻度的文字不会被截断
        return max(120, Int((Double(last) * 1.08).rounded(.up)))
    }

    private var yMax: Double {
        let top = (samples.map(\.beanTemp) + (curve?.temperatures ?? [])).max() ?? 0
        // 向上取整到 10 ℃
        return max(220, ((top + 10) / 10).rounded(.down) * 10)
    }

    var body: some View {
        Chart {
            if let curve {
                ForEach(0..<curve.temperatures.count, id: \.self) { second in
                    LineMark(
                        x: .value("时间", second),
                        y: .value("目标曲线", curve.temperatures[second])
                    )
                    .foregroundStyle(Theme.fg3.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .interpolationMethod(.linear)
                }
            }

            ForEach(samples) { sample in
                LineMark(
                    x: .value("时间", sample.second),
                    y: .value("豆温", sample.beanTemp)
                )
                .foregroundStyle(Theme.accent)
                .interpolationMethod(.linear)

                if showsTarget, let target = sample.targetTemp {
                    LineMark(
                        x: .value("时间", sample.second),
                        y: .value("目标", target)
                    )
                    .foregroundStyle(Theme.fg3.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .interpolationMethod(.linear)
                }
            }

            // 相邻的事件名一上一下错开，离得近也不会叠在一起
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                RuleMark(x: .value("时间", event.second))
                    .foregroundStyle(Theme.line2)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: index % 2 == 0 ? .top : .bottom, alignment: .center, spacing: 4) {
                        Text(event.kind.label)
                            .font(Theme.text(10))
                            .foregroundStyle(Theme.fg2)
                    }
            }
        }
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: 0...yMax)
        .chartXAxis {
            // 刻度让 Charts 按数量自己挑，范围再大也不会挤在一起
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
