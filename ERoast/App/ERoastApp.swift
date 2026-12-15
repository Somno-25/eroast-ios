import SwiftUI

@main
struct ERoastApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(OrientationAppDelegate.self) private var appDelegate
    #endif

    @StateObject private var central: ERoastCentral
    @StateObject private var settings: AppSettings
    @StateObject private var roasts: RoastStore
    @StateObject private var curves: CurveStore

    init() {
        _central = StateObject(wrappedValue: ERoastCentral.shared)
        _settings = StateObject(wrappedValue: AppSettings.shared)
        _roasts = StateObject(wrappedValue: RoastStore.shared)
        _curves = StateObject(wrappedValue: CurveStore.shared)
    }

    var body: some Scene {
        WindowGroup {
            AppRootContainer()
                .environmentObject(central)
                .environmentObject(settings)
                .environmentObject(roasts)
                .environmentObject(curves)
        }
    }
}

/// 顶层容器：仅观察 `OrientationManager`，不订阅高频蓝牙遥测；
/// 外层用 `GeometryReader` 严格锁定视口宽高，彻底杜绝隐藏的竖屏 `RootView` 在横屏时反向撑高 `ZStack` 导致裁切。
private struct AppRootContainer: View {
    @ObservedObject private var orientation = OrientationManager.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RootView()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(orientation.activeEditor == nil ? 1 : 0)
                    .allowsHitTesting(orientation.activeEditor == nil)

                if let request = orientation.activeEditor {
                    CurveEditorView(
                        session: request.session,
                        onSaved: request.onSaved,
                        onRequestDismiss: {
                            orientation.closeCurveEditor()
                        }
                    )
                    .id(request.id)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .zIndex(10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}
