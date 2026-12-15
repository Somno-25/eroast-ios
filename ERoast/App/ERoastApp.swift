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
        WindowGroup("烘豆 ERoast") {
            AppRootContainer()
                .environmentObject(central)
                .environmentObject(settings)
                .environmentObject(roasts)
                .environmentObject(curves)
                #if os(macOS)
                .frame(minWidth: 900, minHeight: 580)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1180, height: 720)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    NotificationCenter.default.post(name: .eroastOpenSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    NotificationCenter.default.post(name: .eroastCheckUpdate, object: nil)
                }
            }
            CommandMenu("工作区") {
                Button("烘焙工作台") {
                    NotificationCenter.default.post(name: .eroastSwitchTab, object: RootView.Tab.roast)
                }
                .keyboardShortcut("1", modifiers: .command)
                Button("目标曲线库") {
                    NotificationCenter.default.post(name: .eroastSwitchTab, object: RootView.Tab.curves)
                }
                .keyboardShortcut("2", modifiers: .command)
                Button("历史记录") {
                    NotificationCenter.default.post(name: .eroastSwitchTab, object: RootView.Tab.records)
                }
                .keyboardShortcut("3", modifiers: .command)
                Divider()
                Button("新建曲线（冷机 SOE 模板）") {
                    OrientationManager.shared.openCurveEditor(session: .from(template: .kenyaSOE))
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        #endif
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
