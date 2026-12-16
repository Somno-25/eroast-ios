import SwiftUI

/// 设备面板（Brew Quiet 硬件状态与参数卡）：
/// - 已连接：设备主卡 + 硬件 PID / 最低风力保护直接调节；
/// - 未连接：搜索状态卡 + 常用烘豆机一键回连 + 附近设备（含信号强度）。
struct DeviceSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var isPresented: Bool

    @State private var machineParams = MachineParams(from: nil)
    @State private var paramsLoaded = false
    @State private var refreshingParams = false
    @State private var paramsMessage: String?
    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""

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
                        machineParamsCard
                    } else if !isConnecting {
                        deviceListSection
                    }

                    Text("断连或退出不会自动停火，请以机身为准。")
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
            syncParamsFromDevice()
        }
        .onChange(of: central.telemetry) { _, _ in
            if !paramsLoaded { syncParamsFromDevice() }
        }
        .onChange(of: central.configRevision) { _, _ in
            if refreshingParams {
                syncParamsFromDevice()
                refreshingParams = false
                paramsMessage = "已从烘豆机读回最新参数"
            }
        }
        .alert("保存当前 PID 为预设", isPresented: $showSavePresetAlert) {
            TextField("例如：100g 浅烘 / 150g 中深烘", text: $newPresetName)
            Button("保存") {
                let cleaned = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = cleaned.isEmpty ? "预设 \(machineParams.paramP)/\(machineParams.paramI)/\(machineParams.paramD)" : cleaned
                let preset = PIDPreset(
                    name: label,
                    pidCycle: machineParams.pidCycle,
                    paramP: machineParams.paramP,
                    paramI: machineParams.paramI,
                    paramD: machineParams.paramD
                )
                settings.pidPresets.append(preset)
                newPresetName = ""
                paramsMessage = "已保存预设「\(label)」"
            }
            Button("取消", role: .cancel) { newPresetName = "" }
        } message: {
            Text("将保存 P=\(machineParams.paramP) · I=\(machineParams.paramI) · D=\(machineParams.paramD) · 周期 \(machineParams.pidCycle)ms，方便按豆量一键切换。")
        }
    }

    private func syncParamsFromDevice() {
        // 必须等第 3 批（R16–R22，含 P）与第 4 批（R23–R29，含最低风力 R28）都读回后再锁定已加载
        guard let telemetry = central.telemetry,
              telemetry.paramP != nil,
              telemetry.minWindPower != nil else { return }
        machineParams = MachineParams(from: telemetry)
        paramsLoaded = true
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
            let ch = central.diagnostics.channelSummary
            if !ch.isEmpty { return "已连接 · \(ch)" }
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

    // MARK: - 已连接：机器参数直接调节（PID 与保护）

    private var machineParamsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "机器参数（PID 与保护）")
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "比例 P", subtitle: "越小越猛 · 默认 6") {
                    intStepper($machineParams.paramP, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "积分 I", subtitle: "越小越快 · 默认 1") {
                    intStepper($machineParams.paramI, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "微分 D", subtitle: "越大越稳 · 默认 8") {
                    intStepper($machineParams.paramD, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "PID 周期", subtitle: "默认 1000 ms") {
                    intStepper($machineParams.pidCycle, step: 100, range: 100...10000) { "\($0) ms" }
                }
                Hairline()
                SettingRow(title: "风力延迟", subtitle: "越大变化越缓") {
                    doubleStepper($machineParams.windDelay, step: 5, range: 0...100, format: "%.0f %%")
                }
                Hairline()
                SettingRow(title: "最低风力", subtitle: "加热保护下限 · 默认 45%") {
                    doubleStepper($machineParams.minWindPower, step: 5, range: 0...100, format: "%.0f %%")
                }
                Hairline()
                SettingRow(title: "功率上限", subtitle: "默认 100%") {
                    doubleStepper($machineParams.hotPowerLimit, step: 5, range: 0...100, format: "%.0f %%")
                }
                HStack(spacing: 10) {
                    CapsuleButton(refreshingParams ? "正在读取…" : "从设备读取", enabled: isReady && !refreshingParams) {
                        paramsMessage = nil
                        refreshingParams = true
                        central.requestConfigRefresh()
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            if refreshingParams {
                                syncParamsFromDevice()
                                refreshingParams = false
                                paramsMessage = "读取超时，已显示最近一次缓存值"
                            }
                        }
                    }
                    CapsuleButton("写入烘豆机", style: .primary, enabled: isReady) {
                        paramsMessage = nil
                        central.writeMachineParams(machineParams)
                    }
                }
                .padding(.top, 12)
                pidPresetsStrip
                    .padding(.top, 10)
                if let feedback = central.controlFeedback, feedback.text.hasPrefix("写入机器参数") {
                    HStack(spacing: 6) {
                        switch feedback.state {
                        case .sending:
                            ProgressView().scaleEffect(0.7).frame(width: 14, height: 14)
                            Text("正在写入机器参数…")
                        case .ok:
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
                            Text(feedback.text)
                        case .failed:
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.red)
                            Text(feedback.text)
                        }
                    }
                    .font(Theme.text(12))
                    .foregroundStyle(feedback.state == .failed ? Theme.red : Theme.fg2)
                    .padding(.top, 8)
                } else if let paramsMessage {
                    Text(paramsMessage)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg2)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.fill.opacity(0.55))
            )
        }
    }

    private var pidPresetsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PID 参数预设")
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(Theme.fg3)
                Spacer()
                Button("+ 存为预设") {
                    newPresetName = ""
                    showSavePresetAlert = true
                }
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    presetChip(PIDPreset.factoryDefault, removable: false)
                    ForEach(settings.pidPresets) { preset in
                        presetChip(preset, removable: true)
                    }
                }
            }
        }
    }

    private func presetChip(_ preset: PIDPreset, removable: Bool) -> some View {
        let isMatch = machineParams.paramP == preset.paramP
            && machineParams.paramI == preset.paramI
            && machineParams.paramD == preset.paramD
            && machineParams.pidCycle == preset.pidCycle
        return HStack(spacing: 4) {
            Button {
                machineParams.pidCycle = preset.pidCycle
                machineParams.paramP = preset.paramP
                machineParams.paramI = preset.paramI
                machineParams.paramD = preset.paramD
                paramsMessage = "已载入预设「\(preset.name)」（\(preset.summary)），点「写入烘豆机」生效"
            } label: {
                Text("\(preset.name) \(preset.summary)")
                    .font(Theme.number(11, isMatch ? .semibold : .medium))
                    .foregroundStyle(isMatch ? Theme.accent : Theme.fg2)
            }
            .buttonStyle(.plain)
            if removable {
                Button {
                    settings.pidPresets.removeAll { $0.id == preset.id }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.fg3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除预设 \(preset.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isMatch ? Theme.accent.opacity(0.12) : Theme.panel)
                .overlay(Capsule().stroke(isMatch ? Theme.accent.opacity(0.4) : Theme.line, lineWidth: 0.5))
        )
    }

    private func doubleStepper(_ binding: Binding<Double>, step: Double, range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 8) {
            paramStepButton("minus", enabled: binding.wrappedValue > range.lowerBound) {
                binding.wrappedValue = max(range.lowerBound, binding.wrappedValue - step)
            }
            Text(String(format: format, binding.wrappedValue))
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 64)
            paramStepButton("plus", enabled: binding.wrappedValue < range.upperBound) {
                binding.wrappedValue = min(range.upperBound, binding.wrappedValue + step)
            }
        }
    }

    private func intStepper(_ binding: Binding<Int>, step: Int, range: ClosedRange<Int>, label: (Int) -> String) -> some View {
        HStack(spacing: 8) {
            paramStepButton("minus", enabled: binding.wrappedValue > range.lowerBound) {
                binding.wrappedValue = max(range.lowerBound, binding.wrappedValue - step)
            }
            Text(label(binding.wrappedValue))
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 64)
            paramStepButton("plus", enabled: binding.wrappedValue < range.upperBound) {
                binding.wrappedValue = min(range.upperBound, binding.wrappedValue + step)
            }
        }
    }

    private func paramStepButton(_ systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.panel))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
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
}
