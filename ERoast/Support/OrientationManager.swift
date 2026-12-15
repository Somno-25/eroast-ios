import Foundation
#if os(iOS)
import UIKit

/// 界面方向锁：日常烘焙与记录页在 iPhone 上保持单手竖屏；
/// 进入横屏曲线编辑器时临时解锁并旋转到横屏全屏，退出时恢复竖屏。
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
        allowedOrientations = .landscape
        applyGeometryUpdate(to: .landscapeRight)
    }

    /// 退出编辑器后恢复竖屏
    func restorePortrait() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        allowedOrientations = .portrait
        applyGeometryUpdate(to: .portrait)
    }

    private func applyGeometryUpdate(to target: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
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
