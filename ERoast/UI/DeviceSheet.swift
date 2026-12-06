import SwiftUI

/// 设备卡片：从顶栏下面弹出。连接状态、附近的设备、断开；用来排查问题的记录默认收起。
struct DeviceCard: View {
    @EnvironmentObject var central: ERoastCentral
    @Binding var isPresented: Bool

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var isConnecting: Bool {
        central.stage != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("设备")
                        .font(Theme.text(16, .semibold))
                        .foregroundStyle(Theme.fg)
                    Spacer()
                    Button("完成") { isPresented = false }
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(Theme.fg2)
                        .buttonStyle(.plain)
                }
                statusSection
                if !isReady && !isConnecting {
                    deviceList
                }
                diagnostics
            }
            .padding(20)
        }
        // 高度跟着内容走，内容多到超过 460 点时才在卡片里滚动
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: 460)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.panel)
                .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        )
        // 打开卡片时还没连上，就先找一次烘豆机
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
                        : "没有找到烘豆机。请确认它已通电，并且没有连着其他手机。")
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
            Text("连接过一次之后，app 启动时会自动连接这台烘豆机。")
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

    // MARK: - 排查问题

    /// 暂停通讯记录时显示的那一份；nil 表示跟着实时更新
    @State private var frozenLog: [ERoastCentral.LogEvent]?
    @State private var copied = false

    /// 平时不占地方，出问题时才展开
    private var diagnostics: some View {
        DisclosureSection("排查问题用的记录") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("操作记录")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg2)
                    Spacer()
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = lines(central.notes)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.fg)
                    .buttonStyle(.plain)
                    .disabled(central.notes.isEmpty)
                }
                ForEach(central.notes.prefix(30)) { event in
                    Text(event.text)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if central.notes.isEmpty {
                    Text("还没有记录")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }

                DisclosureSection("通讯记录") {
                    VStack(alignment: .leading, spacing: 8) {
                        // 连着烘豆机时每一帧都在往里加，记录会不停往上跳；可以暂停下来慢慢看
                        Button(frozenLog == nil ? "暂停刷新" : "继续刷新") {
                            frozenLog = frozenLog == nil ? central.log : nil
                        }
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg)
                        .buttonStyle(.plain)
                        let events = frozenLog ?? central.log
                        ForEach(events.prefix(40)) { event in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Self.timeFormatter.string(from: event.time))
                                    .foregroundStyle(Theme.fg3)
                                Text(event.text)
                                    .foregroundStyle(Theme.fg2)
                            }
                            .font(Theme.number(11))
                        }
                        if events.isEmpty {
                            Text("还没有通讯记录")
                                .font(Theme.text(12))
                                .foregroundStyle(Theme.fg3)
                        }
                    }
                }

                if isReady {
                    DisclosureSection("寄存器 R0–R29") {
                        registerGrid
                    }
                }
                Text("通讯 · 发送 \(central.stats.sent)  接收 \(central.stats.received)  超时 \(central.stats.timeouts)  异常 \(central.stats.badFrames)")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
        }
    }

    private func lines(_ events: [ERoastCentral.LogEvent]) -> String {
        events.reversed()
            .map { "\(Self.timeFormatter.string(from: $0.time))  \($0.text)" }
            .joined(separator: "\n")
    }

    private var registerGrid: some View {
        let count = RegisterMap.registerCount
        let rows = stride(from: 0, to: count, by: 2).map { $0 }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.self) { base in
                HStack(spacing: 16) {
                    registerCell(base)
                    registerCell(base + 1)
                }
                if base + 2 < count {
                    Hairline()
                }
            }
        }
    }

    private func registerCell(_ address: Int) -> some View {
        HStack {
            Text("R\(address)")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg2)
            Spacer()
            Text(central.registers[address].map { String($0) } ?? "--")
                .font(Theme.number(12, .medium))
                .foregroundStyle(Theme.fg)
        }
        .padding(.vertical, 7)
    }
}
