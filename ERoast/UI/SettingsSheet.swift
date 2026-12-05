import SwiftUI

/// 设置面板
struct SettingsSheet: View {
    @EnvironmentObject var settings: AppSettings
    @Binding var isPresented: Bool
    /// 打开设备面板（看通讯记录和寄存器）
    let openDiagnostics: () -> Void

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

                    group("控制") {
                        SettingRow(title: "允许向烘豆机发送指令",
                                   subtitle: settings.allowsControl
                                       ? "可以在「目标曲线」面板里开始跟随"
                                       : "打开后才能跟随曲线；平时只读取数据") {
                            Toggle("", isOn: $settings.allowsControl)
                                .labelsHidden()
                                .tint(Theme.fg)
                        }
                        Hairline()
                        Text("跟随曲线时，app 每秒向烘豆机写入目标温度，并打开机器的 PID。app 不提供启动、停止、投豆、排豆按钮，这些仍在机器面板上操作。")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg3)
                            .padding(.vertical, 10)
                    }

                    group("连接") {
                        SettingRow(title: "断开后自动重连", subtitle: "意外断开时最多重试 3 次") {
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
            Text(settings.allowsControl
                 ? "只有在你主动开始跟随后，app 才会写入目标温度和 PID 开关。启动、停止、投豆、排豆请在机器面板上操作；蓝牙断开后机器可能仍在加热。"
                 : "「允许向烘豆机发送指令」没有打开，这个版本不会向烘豆机写入任何数据。启动、停止、投豆、排豆请在机器面板上操作。")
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
