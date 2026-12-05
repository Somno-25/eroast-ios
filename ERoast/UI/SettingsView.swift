import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var central: ERoastCentral
    @State private var offsetText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageTitle(title: "设置")

                VStack(alignment: .leading, spacing: 6) {
                    Text("温度补偿")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg2)
                    HStack(spacing: 6) {
                        TextField("0", text: $offsetText)
                            .keyboardType(.numbersAndPunctuation)
                            .font(Theme.number(16, .medium))
                            .foregroundStyle(Theme.fg)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 96)
                            .onSubmit(saveOffset)
                        Text("℃")
                            .font(Theme.text(13))
                            .foregroundStyle(Theme.fg3)
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Theme.line2).frame(height: 1)
                    }
                    Text("豆温读数整体加上这个数（-30 ~ 30），用来校准探头。")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("关于")
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg2)
                    Text("烘豆 · 用于 E-Meter 烘豆机的只读伴侣。\n通过低功耗蓝牙读取温度、计时、火力和风力，并把它们画成曲线。")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg2)
                    Text("这个版本不会向烘豆机发送控制指令。启动、停止、投豆、排豆请在机器面板上操作。")
                        .font(Theme.text(13))
                        .foregroundStyle(Theme.fg)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .onAppear {
            offsetText = central.temperatureOffset == 0 ? "" : String(format: "%.0f", central.temperatureOffset)
        }
    }

    private func saveOffset() {
        guard let value = Double(offsetText.trimmingCharacters(in: .whitespaces)) else { return }
        let clamped = min(30, max(-30, value))
        UserDefaults.standard.set(clamped, forKey: ERoastConfig.temperatureOffsetKey)
        offsetText = String(format: "%.0f", clamped)
        central.refreshOffset()
    }
}
