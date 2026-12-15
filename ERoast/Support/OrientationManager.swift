import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 全局曲线编辑器打开请求（挂在 `AppRootContainer` 顶层 `ZStack`，彻底摆脱 UIKit Modal/Sheet 嵌套与旋转竞态）。
struct CurveEditorRequest: Identifiable {
    let id = UUID()
    let session: CurveEditorSession
    let onSaved: ((RoastCurve) -> Void)?
}

/// 界面方向锁与顶层曲线编辑器调度器（兼容 iOS 17 – iOS 26 / 预留 macOS）：
/// - 弃用 UIKit 模态 `present/dismiss` 承载横屏页，避免模态过渡阻塞 `requestGeometryUpdate` 与状态栏方向同步；
/// - 进出场均在第 0 帧同轮提交视图切换 + `setNeedsUpdateOfSupportedInterfaceOrientations()` + `requestGeometryUpdate`，
///   使 iOS 26 窗口内容与灵动岛状态栏在单次原生系统旋转动画中原子同步完成。
@MainActor
final class OrientationManager: ObservableObject {
    static let shared = OrientationManager()

    @Published private(set) var activeEditor: CurveEditorRequest?

    #if os(iOS)
    /// 当前允许的方向掩码（默认 iPhone 锁竖屏，iPad 放行全方向）。
    private(set) var allowedOrientations: UIInterfaceOrientationMask = {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }()
    #endif

    private init() {}

    /// 主动收起当前第一响应者键盘
    func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    /// 打开横屏曲线编辑器：
    /// 1) 先挂载顶层 `CurveEditorView`；
    /// 2) 若当前正展示 `CurveSheet`，无动画即时关闭 Sheet（零 400ms 下滑等待，且主页已被编辑器遮住不会露底）；
    /// 3) 同帧更新方向掩码并调用 `requestGeometryUpdate(.landscapeRight)`。
    func openCurveEditor(session: CurveEditorSession,
                         onSheetDismissed: (() -> Void)? = nil,
                         onSaved: ((RoastCurve) -> Void)? = nil) {
        dismissKeyboard()
        activeEditor = CurveEditorRequest(session: session, onSaved: onSaved)

        #if os(iOS)
        if let windowScene = activeWindowScene(),
           let rootVC = windowScene.keyWindow?.rootViewController,
           let presented = rootVC.presentedViewController {
            presented.dismiss(animated: false)
        }
        onSheetDismissed?()
        applyOrientation(.landscape, geometry: .landscapeRight)
        #else
        onSheetDismissed?()
        #endif
    }

    /// 关闭横屏曲线编辑器：同帧移除顶层编辑器并同步回正竖屏（窗口与 iOS 26 状态栏原子同步）。
    func closeCurveEditor() {
        dismissKeyboard()
        withAnimation(.easeOut(duration: 0.18)) {
            activeEditor = nil
        }
        #if os(iOS)
        applyOrientation(.portrait, geometry: .portrait)
        #endif
    }

    #if os(iOS)
    private func applyOrientation(_ mask: UIInterfaceOrientationMask, geometry: UIInterfaceOrientationMask) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        allowedOrientations = mask
        guard let windowScene = activeWindowScene() else { return }
        for window in windowScene.windows {
            var vc = window.rootViewController
            while let current = vc {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = current.presentedViewController
            }
        }
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: geometry)
        windowScene.requestGeometryUpdate(preferences) { _ in }
    }

    private func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
    #endif
}

#if os(iOS)
final class OrientationAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            OrientationManager.shared.allowedOrientations
        }
    }
}
#endif
