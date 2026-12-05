import Charts
import SwiftUI

/// 实时曲线：豆温实线；机器在跟随曲线时叠加目标温度虚线。
struct RoastChart: View {
    let samples: [TelemetrySample]
    var showsTarget = true

    private var xMax: Int {
        max(120, (samples.last?.second ?? 0) + 10)
    }

    private var yMax: Double {
        max(220, ((samples.map(\.beanTemp).max() ?? 0) + 10) / 10) * 10
    }

    var body: some View {
        Chart {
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
        }
        .chartXScale(domain: 0...xMax)
        .chartYScale(domain: 0...yMax)
        .chartXAxis {
            AxisMarks(values: Array(stride(from: 0, through: xMax, by: max(30, xMax / 4)))) { value in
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
            AxisMarks(position: .trailing, values: Array(stride(from: 0, through: yMax, by: 50))) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let temp = value.as(Double.self) {
                        Text("\(Int(temp))")
                            .font(Theme.text(10))
                            .foregroundStyle(Theme.fg3)
                    }
                }
            }
        }
        .frame(height: 240)
    }
}
