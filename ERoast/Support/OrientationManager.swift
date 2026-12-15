import Foundation
#if os(iOS)
import UIKit

/// 界面方向锁：日常烘焙与记录页在 iPhone 上保持单手竖屏；
/// 进入横屏曲线编辑器前提前解锁并触发横屏旋转，退出时恢复竖屏。
@MainActor
final class OrientationManager {
    static let shared = OrientationManager()

    /// 当前允许的方向掩码（默认在 iPhone 上仅允许竖屏；iPad 放行全方向）。
    private(set) var allowedOrientations: UIInterfaceOrientationMask = {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }()

    private init() {}

    /// 进入横屏全屏（曲线编辑器）
    func lockLandscape() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        guard allowedOrientations != .landscape else { return }
        allowedOrientations = .landscape
        applyGeometryUpdate(to: .landscapeRight)
    }

    /// 退出编辑器后恢复竖屏
    func restorePortrait() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        guard allowedOrientations != .portrait else { return }
        allowedOrientations = .portrait
        applyGeometryUpdate(to: .portrait)
    }

    /// 主动收起当前第一响应者键盘（横屏编辑名称后点击画布/按钮即可关闭）
    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func applyGeometryUpdate(to target: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                // 必须沿 presentedViewController 链全部通知，否则在 Sheet / FullScreenCover 场景下 UIKit 会延迟旋转
                var vc = window.rootViewController
                while let current = vc {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    vc = current.presentedViewController
                }
            }
            let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: target)
            scene.requestGeometryUpdate(preferences) { _ in }
        }
    }
}

final class OrientationAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            OrientationManager.shared.allowedOrientations
        }
    }
}
#endif
