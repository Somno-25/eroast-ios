import SwiftUI

struct RootView: View {
    @EnvironmentObject var central: ERoastCentral
    @State private var tab: Tab = .roast

    var body: some View {
        VStack(spacing: 0) {
            switch tab {
            case .device:
                DeviceView()
            case .roast:
                RoastView(tab: $tab)
            case .settings:
                SettingsView()
            }
            TextTabBar(selection: $tab)
        }
        .background(Theme.bg.ignoresSafeArea())
        .tint(Theme.fg)
        .task {
            central.start()
        }
    }
}
