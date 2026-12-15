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

/// 顶层容器：仅观察 `OrientationManager`，不订阅高频蓝牙遥测，
/// 用顶层 `ZStack` 直接承载横屏曲线编辑器，消除 UIKit 模态旋转阻塞与状态栏滞后。
private struct AppRootContainer: View {
    @ObservedObject private var orientation = OrientationManager.shared

    var body: some View {
        ZStack {
            RootView()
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
                .zIndex(10)
            }
        }
    }
}
