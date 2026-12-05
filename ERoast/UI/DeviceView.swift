import SwiftUI

/// 设备页：搜索、连接、断开，以及 R0–R29 的原始读数（用来对照机器面板）。
struct DeviceView: View {
    @EnvironmentObject var central: ERoastCentral

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageTitle(title: "设备")
                statusCard
                switch central.link {
                case .ready:
                    registerTable
                default:
                    searchSection
                }
                statsRow
                Text("当前版本只读取数据，不会向烘豆机发送任何控制指令。")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
    }

    // MARK: - 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch central.link {
            case .ready(let name):
                StatusLabel(text: "已连接 · \(name)", color: Theme.green)
                CapsuleButton("断开") { central.disconnect() }
            case .connecting(let name):
                StatusLabel(text: "正在连接 \(name)…", color: Theme.fg3)
                CapsuleButton("取消") { central.disconnect() }
            case .lost(let name):
                StatusLabel(text: "\(name) 已断开", color: Theme.red)
                if let id = central.lastDeviceID {
                    CapsuleButton("重新连接", style: .primary) { central.connect(id) }
                }
                Text("蓝牙断开后烘豆机可能仍在加热，请看机器面板确认。")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            case .unavailable(let message):
                Text(message)
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg2)
            default:
                if !central.lastDeviceName.isEmpty {
                    StatusLabel(text: "上次连接：\(central.lastDeviceName)", color: Theme.fg3)
                    if let id = central.lastDeviceID {
                        CapsuleButton("连接 \(central.lastDeviceName)", style: .primary) {
                            central.connect(id)
                        }
                    }
                }
            }
        }
    }

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            CapsuleButton(central.isScanning ? "搜索中…" : "搜索附近的烘豆机") {
                if central.isScanning {
                    central.stopScan()
                } else {
                    central.scan()
                }
            }
            .disabled(!canScan)

            if case .unavailable = central.link {
                EmptyView()
            } else if central.devices.isEmpty {
                Text(central.isScanning ? "正在搜索名字以 E-Meter 开头的设备…" : "没有搜到设备。请确认烘豆机已通电，并且没有连着其他手机。")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            } else {
                VStack(spacing: 0) {
                    ForEach(central.devices) { device in
                        deviceRow(device)
                        if device.id != central.devices.last?.id {
                            Hairline()
                        }
                    }
                }
            }
        }
    }

    private var canScan: Bool {
        if case .unavailable = central.link { return false }
        if case .connecting = central.link { return false }
        return true
    }

    private func deviceRow(_ device: DiscoveredDevice) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(device.name)
                    .font(Theme.text(14, .medium))
                    .foregroundStyle(Theme.fg)
                Text(device.rssi == 0 ? "已连接" : "信号 \(device.rssi) dBm")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
            Spacer()
            Button {
                central.connect(device.id)
            } label: {
                Text("连接")
                    .font(Theme.text(13, .medium))
                    .foregroundStyle(Theme.fg)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.fill))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
    }

    // MARK: - 寄存器

    private var registerTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("寄存器")
                .font(Theme.text(13, .medium))
                .foregroundStyle(Theme.fg2)
            VStack(spacing: 0) {
                ForEach(0..<RegisterMap.registerCount, id: \.self) { address in
                    DataRow(label: "R\(address)", value: valueText(address))
                    if address != RegisterMap.registerCount - 1 {
                        Hairline()
                    }
                }
            }
        }
    }

    private func valueText(_ address: Int) -> String {
        guard let value = central.registers[address] else { return "--" }
        return String(format: "%d  ·  0x%04X", value, value)
    }

    private var statsRow: some View {
        let stats = central.stats
        return Text("通讯 · 发送 \(stats.sent)  接收 \(stats.received)  超时 \(stats.timeouts)  异常 \(stats.badFrames)")
            .font(Theme.text(12))
            .foregroundStyle(Theme.fg3)
    }
}
