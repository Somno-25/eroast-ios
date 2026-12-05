import SwiftUI

/// 主页面：实时读数 + 曲线。这一版只看不控，没有任何会改变机器状态的按钮。
struct RoastView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var showDevices: Bool
    @Binding var showSettings: Bool

    /// 每秒跳一次，让「数据 N 秒前」保持准确
    @State private var tick = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var telemetry: Telemetry? {
        isReady ? central.telemetry : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                readouts
                chartSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .onReceive(ticker) { _ in tick.toggle() }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                showDevices = true
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(deviceDot).frame(width: 6, height: 6)
                    Text(deviceText)
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(Theme.fill))
            }
            .buttonStyle(.plain)
            Spacer()
            IconButton(systemName: "gearshape") {
                showSettings = true
            }
        }
    }

    private var deviceText: String {
        switch central.link {
        case .ready(let name), .connecting(let name):
            return name
        case .scanning:
            return "搜索中…"
        case .unavailable:
            return "蓝牙不可用"
        case .idle:
            return central.lastDeviceName.isEmpty ? "连接设备" : central.lastDeviceName
        }
    }

    private var deviceDot: Color {
        switch central.link {
        case .ready: return Theme.green
        case .connecting, .scanning: return Theme.fg3
        default: return Theme.line2
        }
    }

    // MARK: - 读数

    private var readouts: some View {
        let telemetry = telemetry
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.temp(telemetry?.beanTemp))
                    .font(Theme.number(76, .light))
                    .foregroundStyle(Theme.fg)
                Text("℃")
                    .font(Theme.text(20))
                    .foregroundStyle(Theme.fg3)
            }
            HStack(spacing: 28) {
                metric("计时", Format.clock(telemetry?.seconds))
                metric("升温率", isReady ? (central.ror.map { String(format: "%.1f", $0) } ?? "--") : "--", unit: "℃/min")
                metric("目标", Format.temp(telemetry?.targetTemp), unit: "℃")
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

    // MARK: - 曲线

    @ViewBuilder
    private var chartSection: some View {
        if isReady {
            VStack(alignment: .leading, spacing: 12) {
                RoastChart(samples: central.samples, showsTarget: settings.showsTargetLine)
                legend
                parameters
            }
        } else {
            VStack(spacing: 10) {
                Text(central.isScanning ? "正在搜索烘豆机…" : "还没有连接烘豆机")
                    .font(Theme.text(14, .medium))
                    .foregroundStyle(Theme.fg)
                Text("连接后这里显示实时温度曲线")
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg3)
                CapsuleButton("连接烘豆机", style: .primary) {
                    showDevices = true
                }
                .frame(width: 140)
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 240)
            .background(
                RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                    .fill(Theme.fill.opacity(0.5))
            )
        }
    }

    private var legend: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text("豆温").font(Theme.text(11)).foregroundStyle(Theme.fg3)
            }
            if settings.showsTargetLine {
                HStack(spacing: 6) {
                    Rectangle()
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(Theme.fg3)
                        .frame(width: 14, height: 0.5)
                    Text("目标").font(Theme.text(11)).foregroundStyle(Theme.fg3)
                }
            }
            Spacer()
            Text(freshness)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
        }
    }

    private var freshness: String {
        guard let last = central.lastDataAt else { return "" }
        let age = Date().timeIntervalSince(last)
        if age < 3 { return "实时" }
        return "数据 \(Int(age)) 秒前"
    }

    private var parameters: some View {
        let telemetry = telemetry
        return VStack(spacing: 0) {
            DataRow(label: "火力", value: Format.percent(telemetry?.firePower) + " %")
            Hairline()
            DataRow(label: "风力", value: Format.percent(telemetry?.windPower) + " %")
            Hairline()
            DataRow(label: "PID", value: telemetry?.pidEnabled == true ? "开" : "关")
        }
    }
}
