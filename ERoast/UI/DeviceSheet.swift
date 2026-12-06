import SwiftUI

/// 设备面板：连接状态、搜索与重连、附近的设备，以及用来排查问题的通讯记录和寄存器读数。
struct DeviceSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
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
        VStack(spacing: 0) {
            SheetHeader(title: "设备") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    statusSection
                    if !isReady {
                        nearbySection
                    }
                    diagnostics
                    Text(settings.allowsControl
                         ? "只有在你主动开始跟随曲线时，才会写入目标温度和 PID 开关。启动、停止、投豆、排豆仍在机器面板上操作。"
                         : "「允许向烘豆机发送指令」没有打开，当前只读取数据。")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
    }

    // MARK: - 状态与操作

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StatusLabel(text: statusText, color: statusColor)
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
            actions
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

    @ViewBuilder
    private var actions: some View {
        if isReady {
            CapsuleButton("断开") { central.disconnect() }
        } else if isConnecting {
            CapsuleButton("取消连接") { central.disconnect() }
        } else {
            HStack(spacing: 12) {
                if let id = central.lastDeviceID {
                    CapsuleButton("重新连接", style: .primary) { central.connect(id) }
                }
                CapsuleButton(central.isScanning ? "搜索中…" : "搜索设备") {
                    if central.isScanning {
                        central.stopScan()
                    } else {
                        central.scan()
                    }
                }
            }
        }
    }

    // MARK: - 附近的设备

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title: "附近的设备")
            if central.devices.isEmpty {
                Caption(text: central.isScanning
                        ? "正在搜索名字以 E-Meter 开头的设备…"
                        : "点「搜索设备」查找。请确认烘豆机已通电，并且没有连着其他手机。")
                    .padding(.vertical, 8)
            } else {
                ForEach(central.devices) { device in
                    deviceRow(device)
                }
            }
        }
    }

    private func deviceRow(_ device: DiscoveredDevice) -> some View {
        let connectingHere = isConnecting && device.id == central.lastDeviceID
        return Button {
            central.connect(device.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text(device.rssi == 0 ? "已由系统连接" : "信号 \(device.rssi) dBm")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }
                Spacer()
                Text(connectingHere ? "连接中" : "连接")
                    .font(Theme.text(13, .medium))
                    .foregroundStyle(connectingHere ? Theme.fg3 : Theme.fg)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.fill))
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(connectingHere)
    }

    // MARK: - 诊断

    /// 暂停通讯记录时显示的那一份；nil 表示跟着实时更新
    @State private var frozenLog: [ERoastCentral.LogEvent]?
    @State private var copied = false

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 20) {
            notesSection
            DisclosureSection("通讯记录", expanded: true) {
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
                DisclosureSection("寄存器 R0–R29", expanded: true) {
                    registerGrid
                }
            }
            Text("通讯 · 发送 \(central.stats.sent)  接收 \(central.stats.received)  超时 \(central.stats.timeouts)  异常 \(central.stats.badFrames)")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
        }
    }

    /// 操作记录：只记连接、导入这些关键步骤，可以整份复制出来
    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(title: "操作记录", trailing: "\(central.notes.count) 条")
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
            Text("记录导入、连接这些关键步骤。遇到问题时点「复制」，把内容发出来。")
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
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
