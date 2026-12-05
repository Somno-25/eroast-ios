import SwiftUI

/// 烘焙页：实时读数 + 曲线。这一版只看不控，没有任何会改变机器状态的按钮。
struct RoastView: View {
    @EnvironmentObject var central: ERoastCentral
    @Binding var tab: Tab

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if case .ready = central.link, let telemetry = central.telemetry {
                    readouts(telemetry)
                    RoastChart(samples: central.samples)
                    parameterRows(telemetry)
                } else {
                    emptyState
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            deviceLabel
            Spacer()
            Text(freshness)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
        }
    }

    @ViewBuilder
    private var deviceLabel: some View {
        switch central.link {
        case .ready(let name):
            StatusLabel(text: name, color: Theme.green)
        case .connecting(let name):
            StatusLabel(text: "正在连接 \(name)…", color: Theme.fg3)
        case .lost(let name):
            StatusLabel(text: "\(name) 已断开", color: Theme.red)
        default:
            StatusLabel(text: "未连接", color: Theme.fg3)
        }
    }

    private var freshness: String {
        guard let last = central.lastDataAt else { return "--" }
        let age = Date().timeIntervalSince(last)
        if age < 3 { return "实时" }
        return "数据 \(Int(age)) 秒前"
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("未连接烘豆机")
                .font(Theme.text(15, .medium))
                .foregroundStyle(Theme.fg)
            Text("到「设备」页连接后，这里显示实时温度和曲线")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg3)
            CapsuleButton("去连接", style: .primary) {
                tab = .device
            }
            .frame(width: 132)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 96)
    }

    // MARK: - 读数

    private func readouts(_ telemetry: Telemetry) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(Format.temp(telemetry.beanTemp))
                .font(Theme.number(72, .light))
                .foregroundStyle(Theme.fg)
            HStack(spacing: 28) {
                metric("计时", Format.clock(telemetry.seconds))
                metric("升温率", central.ror.map { String(format: "%.1f", $0) } ?? "--", unit: "℃/min")
                metric("目标", Format.temp(telemetry.targetTemp), unit: "℃")
            }
        }
    }

    private func metric(_ title: String, _ value: String, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Theme.number(20, .medium))
                    .foregroundStyle(Theme.fg)
                if let unit {
                    Text(unit)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                }
            }
        }
    }

    private func parameterRows(_ telemetry: Telemetry) -> some View {
        VStack(spacing: 0) {
            DataRow(label: "火力", value: Format.percent(telemetry.firePower) + " %")
            Hairline()
            DataRow(label: "风力", value: Format.percent(telemetry.windPower) + " %")
            Hairline()
            DataRow(label: "PID", value: telemetry.pidEnabled == true ? "开" : "关")
        }
    }
}
