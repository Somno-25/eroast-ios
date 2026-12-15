import SwiftUI

/// 设备面板（Brew Quiet 硬件状态卡）：
/// - 已连接：设备主卡 + 2×2 实时机况（豆温/火风/控温模式/最低风力保护）+ 硬件 PID 参数速览 + 自动重连 + 连接诊断入口；
/// - 未连接：搜索状态卡 + 常用烘豆机一键回连 + 附近设备（含信号强度）+ 自动重连与诊断入口。
struct DeviceSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var isPresented: Bool
    var onOpenDiagnostics: (() -> Void)? = nil

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var isConnecting: Bool {
        if case .connecting = central.link { return true }
        return central.stage != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "设备") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroCard

                    if isReady {
                        liveMetricsGrid
                        machineSummaryCard
                    } else if !isConnecting {
                        deviceListSection
                    }

                    quickActionsSection

                    Text("蓝牙断开或关闭 App 不会让烘豆机自动停火，异常情况请以机身面板为准。")
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 26)
            }
        }
        .onAppear {
            if !isReady, !isConnecting, !central.isScanning { central.scan() }
        }
    }

    // MARK: - 顶部硬件主卡

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isReady ? Theme.fg : Theme.panel)
                        .frame(width: 44, height: 44)
                    Image(systemName: isReady ? "flame.fill" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isReady ? Theme.bg : Theme.fg2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(deviceName.isEmpty ? "未连接烘豆机" : deviceName)
                        .font(Theme.text(15, .semibold))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(statusSubtitle)
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg2)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isReady {
                    CapsuleButton("断开") { central.disconnect() }
                        .frame(width: 74)
                } else if isConnecting {
                    CapsuleButton("取消") { central.disconnect() }
                        .frame(width: 74)
                } else {
                    Button {
                        if central.isScanning {
                            central.stopScan()
                        } else {
                            central.scan()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if central.isScanning {
                                ProgressView().scaleEffect(0.6).frame(width: 12, height: 12)
                            }
                            Text(central.isScanning ? "停止" : "搜索")
                                .font(Theme.text(12, .medium))
                                .foregroundStyle(Theme.fg)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(Theme.panel))
                    }
                    .buttonStyle(PressFeedback())
                }
            }

            if let error = central.lastError, !isReady {
                Text(error)
                    .font(Theme.text(12))
                    .foregroundStyle(isConnecting ? Theme.fg3 : Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.fill)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        )
    }

    private var statusSubtitle: String {
        switch central.link {
        case .ready:
            return central.isRecording ? "已连接 · 烘焙记录中" : "已连接 · 待机就绪"
        case .connecting:
            return "正在连接 · \(central.stageText)"
        case .scanning:
            return "正在搜索 E-Meter BLE 设备…"
        case .unavailable(let reason):
            return reason
        case .idle:
            return central.lastDeviceName.isEmpty ? "请确认烘豆机已通电" : "点击下方设备快速回连"
        }
    }

    private var statusColor: Color {
        switch central.link {
        case .ready: return Theme.green
        case .connecting, .scanning: return Theme.accent
        default: return Theme.line2
        }
    }

    private var deviceName: String {
        if case .ready(let name) = central.link { return name }
        if case .connecting(let name) = central.link { return name }
        return central.lastDeviceName
    }

    // MARK: - 已连接：2×2 实时机况快览

    private var liveMetricsGrid: some View {
        let t = central.telemetry
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        let fireWindText: String = {
            let f = t?.firePower.map { "\(Int($0.rounded()))%" } ?? "--"
            let w = t?.windPower.map { "\(Int($0.rounded()))%" } ?? "--"
            return "\(f) / \(w)"
        }()
        let modeText: String = {
            if central.followState == .active { return "曲线跟随" }
            if central.rorTakeoverActive { return "RoR 接管" }
            if t?.pidEnabled == true { return "PID 控温" }
            return "手动控制"
        }()
        let minWindText = t?.minWindPower.map { String(format: "%.0f%%", $0) } ?? "--"

        return LazyVGrid(columns: cols, spacing: 10) {
            metricCard(title: "当前豆温",
                       value: t?.beanTemp.map { "\(Format.temp($0)) ℃" } ?? "--",
                       accent: true)
            metricCard(title: "火力 / 风力", value: fireWindText)
            metricCard(title: "控温模式", value: modeText)
            metricCard(title: "最低风力保护", value: minWindText)
        }
    }

    private func metricCard(title: String, value: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(15, .semibold))
                .foregroundStyle(accent ? Theme.accent : Theme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.fill.opacity(0.7))
        )
    }

    // MARK: - 已连接：硬件参数与链路摘要

    private var machineSummaryCard: some View {
        let t = central.telemetry
        let pidText: String = {
            guard let p = t?.paramP, let i = t?.paramI, let d = t?.paramD else { return "读取中…" }
            let cycle = t?.pidCycle.map { "\($0) ms" } ?? "--"
            return "P \(p) · I \(i) · D \(d) · \(cycle)"
        }()
        let protectText: String = {
            let delay = t?.windDelay.map { String(format: "延迟 %.0f%%", $0) } ?? "--"
            let limit = t?.hotPowerLimit.map { String(format: "热端上限 %.0f%%", $0) } ?? "--"
            return "\(delay) · \(limit)"
        }()
        let channelText = central.diagnostics.channelSummary.isEmpty ? "BLE Modbus RTU" : central.diagnostics.channelSummary

        return VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: "设备参数")
                .padding(.bottom, 6)
            VStack(spacing: 0) {
                DataRow(label: "PID 参数", value: pidText)
                Hairline()
                DataRow(label: "风控与功率", value: protectText)
                Hairline()
                DataRow(label: "蓝牙通道", value: channelText)
            }
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.fill.opacity(0.55))
            )
        }
    }

    // MARK: - 未连接：设备列表

    private var rememberedDevice: DiscoveredDevice? {
        guard let id = central.lastDeviceID else { return nil }
        return DiscoveredDevice(id: id, name: central.lastDeviceName.isEmpty ? "E-Meter" : central.lastDeviceName, rssi: 0)
    }

    private var nearbyDevices: [DiscoveredDevice] {
        central.devices.filter { $0.id != central.lastDeviceID }
    }

    private var deviceListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "可连接烘豆机", trailing: central.isScanning ? "搜索中…" : nil)
            VStack(spacing: 8) {
                if let device = rememberedDevice {
                    deviceRow(device, caption: "上次连接", primary: true)
                }
                ForEach(nearbyDevices) { device in
                    deviceRow(device, caption: "信号 \(device.rssi) dBm", primary: false)
                }
                if rememberedDevice == nil, central.devices.isEmpty {
                    VStack(spacing: 6) {
                        Text(central.isScanning ? "正在扫描名称以 E-Meter 开头的设备…" : "暂未发现烘豆机")
                            .font(Theme.text(13, .medium))
                            .foregroundStyle(Theme.fg2)
                        Text("请确认烘豆机已通电，且未与其他手机或平板保持蓝牙连接。")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg3)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill.opacity(0.5)))
                }
            }
        }
    }

    private func deviceRow(_ device: DiscoveredDevice, caption: String, primary: Bool) -> some View {
        Button {
            central.connect(device.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: primary ? "clock.arrow.circlepath" : "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.fg2)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.panel))
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text(caption)
                        .font(Theme.number(11))
                        .foregroundStyle(Theme.fg3)
                }
                Spacer()
                Text("连接")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(primary ? Theme.bg : Theme.fg)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(primary ? Theme.fg : Theme.panel))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill.opacity(0.75)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }

    // MARK: - 快捷偏好与诊断入口

    private var quickActionsSection: some View {
        VStack(spacing: 0) {
            SettingRow(title: "启动时自动重连", subtitle: "打开应用或意外断开时自动连回上次的烘豆机") {
                Toggle("", isOn: $settings.autoReconnect)
                    .labelsHidden()
                    .tint(Theme.fg)
            }
            if let onOpenDiagnostics {
                Hairline()
                Button {
                    isPresented = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        onOpenDiagnostics()
                    }
                } label: {
                    SettingRow(title: "连接诊断", subtitle: "连接健康度、事件日志与诊断报告") {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.fg3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.fill.opacity(0.55))
        )
    }
}
