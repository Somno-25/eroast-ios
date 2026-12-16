import SwiftUI

/// 设置面板
struct SettingsSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var isPresented: Bool
    /// 打开应用日志页面
    let openDiagnostics: () -> Void

    @State private var hubTestMessage: String?
    @State private var hubTesting = false
    #if os(macOS)
    @ObservedObject private var updater = MacUpdater.shared
    #endif

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "设置") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    group("读数") {
                        SettingRow(title: "温度补偿", subtitle: "豆温偏移校准") {
                            offsetStepper
                        }
                    }

                    group("曲线") {
                        SettingRow(title: "显示目标温度", subtitle: "无曲线时显示机器目标温") {
                            Toggle("", isOn: $settings.showsTargetLine)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                    }

                    #if os(iOS)
                    group("实时活动") {
                        SettingRow(title: "灵动岛与锁屏", subtitle: "锁屏展示豆温、微曲线与 DTR") {
                            Toggle("", isOn: $settings.liveActivityEnabled)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                    }
                    #endif

                    autoWindSection
                    autoDropSection
                    hubSection

                    group("连接") {
                        SettingRow(title: "自动重连", subtitle: "打开或断连时自动重连") {
                            Toggle("", isOn: $settings.autoReconnect)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                        Hairline()
                        Button {
                            isPresented = false
                            openDiagnostics()
                        } label: {
                            SettingRow(title: "应用日志", subtitle: "操作记录与蓝牙日志") {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.fg3)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    about
                    #if os(macOS)
                    macUpdateSection
                    #endif
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        .onChange(of: settings.liveActivityEnabled) { _, _ in
            central.syncLiveActivityPreference()
        }
    }

    // MARK: - 初始风力与自动风力

    private var autoWindSection: some View {
        DisclosureSection("风力预设与自动风力") {
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "启动/投豆初始风力", subtitle: "启动或投豆时自动切到此风速") {
                    Toggle("", isOn: $settings.startWindEnabled)
                        .labelsHidden()
                        .tint(Theme.fg)
                }
                if settings.startWindEnabled || settings.autoWindEnabled {
                    Hairline()
                    SettingRow(title: "初始风力") {
                        doubleStepper($settings.autoWindStartPower, step: 5, range: 0...100, format: "%.0f %%")
                    }
                }
                Hairline()
                SettingRow(title: "到温自动切风", subtitle: "到温切风，手调后本锅暂停") {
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
                SettingRow(title: "启用自动排豆", subtitle: "到温或到时自动排豆") {
                    Toggle("", isOn: $settings.autoDropEnabled)
                        .labelsHidden()
                        .tint(Theme.fg)
                }
                if settings.autoDropEnabled {
                    Hairline()
                    SettingRow(title: "触发豆温", subtitle: "0 为关闭") {
                        doubleStepper($settings.autoDropTemp, step: 1, range: 0...250, format: "%.0f ℃")
                    }
                    Hairline()
                    SettingRow(title: "触发时间", subtitle: "00:00 为关闭") {
                        intStepper($settings.autoDropSeconds, step: 30, range: 0...1800) { value in
                            value == 0 ? "关闭" : Format.clock(value)
                        }
                    }
                }
            }
        }
    }

    // MARK: - AI 数据联动（Cloudflare Hub）

    private var hubSection: some View {
        DisclosureSection("Cloudflare Hub 同步") {
            VStack(alignment: .leading, spacing: 10) {
                Caption(text: "同步记录到自建 Coffee Hub，供 AI 读取分析。")
                HStack {
                    Text("Hub 地址")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg2)
                    TextField("https://coffee-hub.xxx.workers.dev", text: $settings.hubURL)
                        .erKeyboardURL()
                        .erNoAutocapitalization()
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
                        .erNoAutocapitalization()
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg)
                }
                .padding(.vertical, 6)
                Hairline()
                SettingRow(title: "烘完自动同步", subtitle: "每锅结束后自动上传") {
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
        VStack(alignment: .leading, spacing: 6) {
            Text("关于")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
            Text("烘豆 \(versionString)")
                .font(Theme.text(14, .medium))
                .foregroundStyle(Theme.fg)
            Text("E-Meter 烘豆机伴侣。断开蓝牙不会自动停火，异常请以机身为准。")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
        }
    }

    private var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "--"
        return "v\(version)"
    }

    #if os(macOS)
    private var macUpdateSection: some View {
        group("软件更新") {
            VStack(alignment: .leading, spacing: 10) {
                switch updater.state {
                case .idle:
                    Caption(text: "检查并一键更新 macOS 新版。")
                case .checking:
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                        Text("正在检查新版本…")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg2)
                    }
                case .upToDate(let message):
                    Text(message)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg2)
                case .available(let info):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("发现新版本 \(info.tag)")
                                .font(Theme.text(13, .semibold))
                                .foregroundStyle(Theme.accent)
                            if info.sizeBytes > 0 {
                                Text(String(format: "%.1f MB", Double(info.sizeBytes) / 1_048_576.0))
                                    .font(Theme.number(11))
                                    .foregroundStyle(Theme.fg3)
                            }
                        }
                        if !info.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(info.notes)
                                .font(Theme.text(12))
                                .foregroundStyle(Theme.fg2)
                                .lineLimit(5)
                        }
                    }
                case .downloading(let info):
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                        Text("正在下载 \(info.tag)…")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg2)
                    }
                case .installing:
                    HStack(spacing: 8) {
                        ProgressView().scaleEffect(0.65).frame(width: 14, height: 14)
                        Text("正在解压替换并重启应用…")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg2)
                    }
                case .failed(let message):
                    Text(message)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    if case .available(let info) = updater.state {
                        CapsuleButton("立即下载并更新", style: .primary, enabled: !central.isRecording) {
                            Task { await updater.downloadAndInstall(info) }
                        }
                    }
                    let busy: Bool = {
                        switch updater.state {
                        case .checking, .downloading, .installing: return true
                        default: return false
                        }
                    }()
                    CapsuleButton(busy ? "处理中…" : "检查更新", enabled: !busy) {
                        Task { await updater.checkForUpdates(silentIfUpToDate: false) }
                    }
                }
                if central.isRecording, updater.availableRelease != nil {
                    Caption(text: "烘焙中暂不可重启更新。")
                }
            }
            .padding(.top, 6)
        }
    }
    #endif
}
