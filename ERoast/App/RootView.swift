import SwiftUI

/// 只有一个主页面；「设备」和「设置」都是从底部弹出的面板。
struct RootView: View {
    @EnvironmentObject var central: ERoastCentral
    @State private var showDevices = false
    @State private var showSettings = false

    var body: some View {
        RoastView(showDevices: $showDevices, showSettings: $showSettings)
            .background(Theme.bg.ignoresSafeArea())
            .overlay {
                BottomSheet(isPresented: $showDevices) {
                    DeviceSheet(isPresented: $showDevices)
                }
                BottomSheet(isPresented: $showSettings) {
                    SettingsSheet(isPresented: $showSettings) {
                        showDevices = true
                    }
                }
            }
            .tint(Theme.fg)
            .task {
                central.start()
            }
    }
}
