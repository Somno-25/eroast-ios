import SwiftUI

/// 设置面板
struct SettingsSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var isPresented: Bool
    /// 打开设备面板（看通讯记录和寄存器）
    let openDiagnostics: () -> Void

    @State private var machineParams = MachineParams(from: nil)
    @State private var paramsLoaded = false
    @State private var hubTestMessage: String?
    @State private var hubTesting = false

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "设置") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    group("读数") {
                        SettingRow(title: "温度补偿", subtitle: "豆温读数整体加上这个数，用来校准探头") {
                            offsetStepper
                        }
                    }

                    group("曲线") {
                        SettingRow(title: "显示目标温度", subtitle: "没有选择目标曲线时，在曲线上叠加机器设定的目标温度虚线") {
                            Toggle("", isOn: $settings.showsTargetLine)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                    }

                    autoWindSection
                    autoDropSection
                    machineParamsSection
                    hubSection

                    group("控制") {
                        Text("启动、停止、投豆、排豆和火力、风力的调节都是直接发给烘豆机的指令，每一条都会记进「设备」面板的操作记录。蓝牙断开后机器可能仍在加热，请在机器面板上确认。")
                            .font(Theme.text(13))
                            .foregroundStyle(Theme.fg2)
                            .padding(.vertical, 8)
                    }

                    group("连接") {
                        SettingRow(title: "自动重连", subtitle: "启动时和意外断开时，自动连接上一次的烘豆机") {
                            Toggle("", isOn: $settings.autoReconnect)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                        Hairline()
                        Button {
                            isPresented = false
                            openDiagnostics()
                        } label: {
                            SettingRow(title: "连接诊断", subtitle: "通讯记录、连接到了哪一步") {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.fg3)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    about
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        .onAppear { syncParamsFromDevice() }
        .onChange(of: central.telemetry) { _, _ in
            if !paramsLoaded { syncParamsFromDevice() }
        }
    }

    private func syncParamsFromDevice() {
        guard let telemetry = central.telemetry, telemetry.paramP != nil else { return }
        machineParams = MachineParams(from: telemetry)
        paramsLoaded = true
    }

    // MARK: - 自动风力

    private var autoWindSection: some View {
        DisclosureSection("自动风力") {
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "启用自动风力", subtitle: "烘焙中低于触发豆温用起始风力，达到后切到目标风力") {
                    Toggle("", isOn: $settings.autoWindEnabled)
                        .labelsHidden()
                        .tint(Theme.fg)
                }
                if settings.autoWindEnabled {
                    Hairline()
                    SettingRow(title: "触发豆温") {
                        doubleStepper($settings.autoWindTriggerTemp, step: 5, range: 50...250, format: "%.0f ℃")
                    }
                    Hairline()
                    SettingRow(title: "起始风力") {
                        doubleStepper($settings.autoWindStartPower, step: 5, range: 0...100, format: "%.0f %%")
                    }
                    Hairline()
                    SettingRow(title: "目标风力") {
                        doubleStepper($settings.autoWindTargetPower, step: 5, range: 0...100, format: "%.0f %%")
                    }
                }
            }
        }
    }

    // MARK: - 自动排豆

    private var autoDropSection: some View {
        DisclosureSection("自动排豆") {
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "启用自动排豆", subtitle: "达到触发豆温或触发时间时自动发送排豆指令（每锅一次）") {
                    Toggle("", isOn: $settings.autoDropEnabled)
                        .labelsHidden()
                        .tint(Theme.fg)
                }
                if settings.autoDropEnabled {
                    Hairline()
                    SettingRow(title: "触发豆温", subtitle: "设为 0 表示不按温度触发") {
                        doubleStepper($settings.autoDropTemp, step: 1, range: 0...250, format: "%.0f ℃")
                    }
                    Hairline()
                    SettingRow(title: "触发时间", subtitle: "设为 00:00 表示不按时间触发") {
                        intStepper($settings.autoDropSeconds, step: 30, range: 0...1800) { value in
                            value == 0 ? "关闭" : Format.clock(value)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 机器参数（PID 与保护）

    private var machineParamsSection: some View {
        DisclosureSection("机器参数（PID 与保护）") {
            VStack(alignment: .leading, spacing: 0) {
                if !isReady {
                    Caption(text: "连接烘豆机后自动读取当前参数，修改后点下方按钮写入设备。")
                        .padding(.vertical, 6)
                }
                SettingRow(title: "PID 比例 P", subtitle: "寄存器 R21（默认 6）") {
                    intStepper($machineParams.paramP, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "PID 积分 I", subtitle: "寄存器 R22（默认 1）") {
                    intStepper($machineParams.paramI, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "PID 微分 D", subtitle: "寄存器 R23（默认 8）") {
                    intStepper($machineParams.paramD, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "PID 周期", subtitle: "寄存器 R20（默认 1000 ms）") {
                    intStepper($machineParams.pidCycle, step: 100, range: 100...10000) { "\($0) ms" }
                }
                Hairline()
                SettingRow(title: "风延迟", subtitle: "寄存器 R24") {
                    intStepper($machineParams.windDelay, step: 1, range: 0...100) { "\($0)" }
                }
                Hairline()
                SettingRow(title: "最低风力", subtitle: "寄存器 R28（默认 45 %）") {
                    doubleStepper($machineParams.minWindPower, step: 5, range: 0...100, format: "%.0f %%")
                }
                Hairline()
                SettingRow(title: "热端功率上限", subtitle: "寄存器 R29（默认 100 %，需较新固件）") {
                    doubleStepper($machineParams.hotPowerLimit, step: 5, range: 0...100, format: "%.0f %%")
                }
                HStack(spacing: 10) {
                    CapsuleButton("从设备读取", enabled: isReady) {
                        paramsLoaded = false
                        syncParamsFromDevice()
                    }
                    CapsuleButton("写入烘豆机", style: .primary, enabled: isReady) {
                        central.writeMachineParams(machineParams)
                    }
                }
                .padding(.top, 12)
            }
        }
    }

    // MARK: - AI 数据联动（Cloudflare Hub）

    private var hubSection: some View {
        DisclosureSection("AI 数据联动（Cloudflare Hub）") {
            VStack(alignment: .leading, spacing: 10) {
                Caption(text: "把烘豆记录同步到你部署在 Cloudflare Workers 的 Coffee Hub，Gemini 网页端/App 通过 MCP 即可直接读取分析。")
                HStack {
                    Text("Hub 地址")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg2)
                    TextField("https://coffee-hub.xxx.workers.dev", text: $settings.hubURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg)
                }
                .padding(.vertical, 6)
                Hairline()
                HStack {
                    Text("访问口令")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg2)
                    SecureField("HUB_TOKEN（可选）", text: $settings.hubToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg)
                }
                .padding(.vertical, 6)
                Hairline()
                SettingRow(title: "烘完自动同步", subtitle: "标记出豆或计时清零时自动上传") {
                    Toggle("", isOn: $settings.hubAutoSync)
                        .labelsHidden()
                        .tint(Theme.fg)
                }
                CapsuleButton(hubTesting ? "正在测试…" : "测试连接", enabled: !hubTesting && !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty) {
                    hubTesting = true
                    hubTestMessage = nil
                    let url = settings.hubURL
                    let token = settings.hubToken
                    Task {
                        do {
                            try await HubSync.testConnection(baseURL: url, token: token)
                            hubTestMessage = "连接成功，可以同步记录到云端 Hub。"
                        } catch {
                            hubTestMessage = error.localizedDescription
                        }
                        hubTesting = false
                    }
                }
                if let hubTestMessage {
                    Text(hubTestMessage)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func doubleStepper(_ binding: Binding<Double>, step: Double, range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 8) {
            stepButton("minus", enabled: binding.wrappedValue > range.lowerBound) {
                binding.wrappedValue = max(range.lowerBound, binding.wrappedValue - step)
            }
            Text(String(format: format, binding.wrappedValue))
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 64)
            stepButton("plus", enabled: binding.wrappedValue < range.upperBound) {
                binding.wrappedValue = min(range.upperBound, binding.wrappedValue + step)
            }
        }
    }

    private func intStepper(_ binding: Binding<Int>, step: Int, range: ClosedRange<Int>, label: (Int) -> String) -> some View {
        HStack(spacing: 8) {
            stepButton("minus", enabled: binding.wrappedValue > range.lowerBound) {
                binding.wrappedValue = max(range.lowerBound, binding.wrappedValue - step)
            }
            Text(label(binding.wrappedValue))
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 64)
            stepButton("plus", enabled: binding.wrappedValue < range.upperBound) {
                binding.wrappedValue = min(range.upperBound, binding.wrappedValue + step)
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
                .padding(.bottom, 2)
            content()
        }
    }

    // MARK: - 温度补偿

    private var offsetStepper: some View {
        HStack(spacing: 10) {
            stepButton("minus", enabled: settings.temperatureOffset > -30) {
                settings.temperatureOffset = max(-30, settings.temperatureOffset - 0.5)
            }
            Text(String(format: "%+.1f ℃", settings.temperatureOffset))
                .font(Theme.number(14, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 78)
            stepButton("plus", enabled: settings.temperatureOffset < 30) {
                settings.temperatureOffset = min(30, settings.temperatureOffset + 0.5)
            }
        }
    }

    private func stepButton(_ systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.fill))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    // MARK: - 关于

    private var about: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("关于")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
            Text("烘豆 \(versionString)")
                .font(Theme.text(14, .medium))
                .foregroundStyle(Theme.fg)
            Text("用于 E-Meter 烘豆机的伴侣 app。通过低功耗蓝牙读取温度、计时、火力和风力，把它们画成曲线并记录下来；可以导入 Artisan 曲线，让烘豆机按曲线跟随。")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg2)
            Text("启动、停止、投豆、排豆和火力、风力的调节，用的是与官方 app 一致的指令。")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg)
        }
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "--"
        let build = info?["CFBundleVersion"] as? String ?? "--"
        return "\(version)（build \(build)）"
    }
}
