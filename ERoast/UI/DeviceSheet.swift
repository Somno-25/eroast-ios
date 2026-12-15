import SwiftUI

/// 设备连接面板：只聚焦连接状态、断开与附近烘豆机选择；底层通讯与寄存器诊断已独立到「设置 → 连接诊断」。
struct DeviceSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @Binding var isPresented: Bool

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
                VStack(alignment: .leading, spacing: 22) {
                    statusSection
                    if !isReady && !isConnecting {
                        Hairline()
                        deviceList
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        // 打开面板时还没连上，就先找一次烘豆机
        .onAppear {
            if !isReady, !isConnecting, !central.isScanning { central.scan() }
        }
    }

    // MARK: - 状态

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                StatusLabel(text: statusText, color: statusColor)
                Text(deviceName)
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg3)
                    .lineLimit(1)
                Spacer()
                if isReady {
                    CapsuleButton("断开") { central.disconnect() }
                        .frame(width: 76)
                } else if isConnecting {
                    CapsuleButton("取消") { central.disconnect() }
                        .frame(width: 76)
                }
            }
            if isConnecting {
                Text("正在连接 · \(central.stageText)")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
            if let error = central.lastError {
                Text(error)
                    .font(Theme.text(13))
                    .foregroundStyle(isConnecting ? Theme.fg3 : Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusText: String {
        switch central.link {
        case .ready: return "已连接"
        case .connecting: return "正在连接"
        case .scanning: return "正在搜索"
        case .unavailable, .idle: return "未连接"
        }
    }

    private var statusColor: Color {
        switch central.link {
        case .ready: return Theme.green
        case .connecting, .scanning: return Theme.fg3
        default: return Theme.line2
        }
    }

    private var deviceName: String {
        if case .ready(let name) = central.link { return name }
        if case .connecting(let name) = central.link { return name }
        return central.lastDeviceName
    }

    // MARK: - 设备列表

    /// 上一次连过的烘豆机排在最前面。它不在搜索结果里时也列出来，点一下就能连。
    private var rememberedDevice: DiscoveredDevice? {
        guard let id = central.lastDeviceID else { return nil }
        return DiscoveredDevice(id: id, name: central.lastDeviceName.isEmpty ? "E-Meter" : central.lastDeviceName, rssi: 0)
    }

    private var nearbyDevices: [DiscoveredDevice] {
        central.devices.filter { $0.id != central.lastDeviceID }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title: "烘豆机", trailing: central.isScanning ? "搜索中…" : nil)
            if let device = rememberedDevice {
                deviceRow(device, caption: "上次连接")
            }
            ForEach(nearbyDevices) { device in
                deviceRow(device, caption: "信号 \(device.rssi) dBm")
            }
            if rememberedDevice == nil, central.devices.isEmpty {
                Caption(text: central.isScanning
                        ? "正在搜索名字以 E-Meter 开头的设备…"
                        : "没有找到烘豆机。请确认它已通电，并且没有连着其他设备。")
                    .padding(.vertical, 8)
            }
            Button(central.isScanning ? "停止搜索" : "重新搜索") {
                if central.isScanning {
                    central.stopScan()
                } else {
                    central.scan()
                }
            }
            .font(Theme.text(12, .medium))
            .foregroundStyle(Theme.fg2)
            .buttonStyle(.plain)
            .padding(.vertical, 8)
            Text("连接过一次之后，app 启动时会自动连接这台烘豆机；如需查看通讯日志请前往「设置 → 连接诊断」。")
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
        }
    }

    private func deviceRow(_ device: DiscoveredDevice, caption: String) -> some View {
        Button {
            central.connect(device.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text(caption)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }
                Spacer()
                Text("连接")
                    .font(Theme.text(13, .medium))
                    .foregroundStyle(Theme.fg)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.fill))
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }
}
