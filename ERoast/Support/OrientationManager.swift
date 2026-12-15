import SwiftUI
#if os(iOS)
import UIKit

/// 界面方向锁与原生横屏模态呈递器（针对 iOS 17 – iOS 26 深度优化）：
/// - 进场零等待：直接在当前顶层控制器（即使正打开 `CurveSheet`）上以 `.fullScreen` + `.crossDissolve` 弹出，
///   彻底消除「先等 Sheet 滑落 400ms 再转横屏」的顿挫感；
/// - 退场零状态栏滞后：不覆写 `prefersStatusBarHidden`（iPhone 横屏系统自动隐藏状态栏，避免 SpringBoard 状态栏显隐与旋转冲突），
///   退场时由 `rootVC` 一次性收起模态链并原子同步窗口与状态栏方向，不在过渡中途并发竞争的 `requestGeometryUpdate`。
@MainActor
final class OrientationManager {
    static let shared = OrientationManager()

    /// 当前允许的方向掩码（默认 iPhone 锁竖屏，iPad 放行全方向）。
    private(set) var allowedOrientations: UIInterfaceOrientationMask = {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }()

    private weak var activeLandscapeController: UIViewController?
    private var dismissFromRootOnExit = false
    private var onSheetCleanedUp: (() -> Void)?

    private init() {}

    /// 主动收起当前第一响应者键盘
    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// 零延迟弹出横屏曲线编辑器：
    /// 若当前正显示 `CurveSheet`，直接在其上方全屏 `.crossDissolve` 弹出，退出时一次性收起整条模态链回到主页。
    func presentCurveEditor(session: CurveEditorSession,
                            onSheetDismissed: (() -> Void)? = nil,
                            onSaved: ((RoastCurve) -> Void)? = nil) {
        guard let windowScene = activeWindowScene(),
              let rootVC = windowScene.keyWindow?.rootViewController else { return }

        let presenter = topMostViewController(from: rootVC)
        let hasUnderlyingSheet = (presenter !== rootVC)
        dismissFromRootOnExit = hasUnderlyingSheet
        onSheetCleanedUp = onSheetDismissed

        // 放开过渡期允许方向，让 UIKit 在 present 第 0 帧直接按横屏目标尺寸完成淡入+旋转
        if UIDevice.current.userInterfaceIdiom == .phone {
            allowedOrientations = .allButUpsideDown
        }

        var controllerBox: UIViewController?
        let editor = CurveEditorView(
            session: session,
            onSaved: onSaved,
            onRequestDismiss: { [weak self] in
                self?.dismissCurveEditor(controllerBox)
            }
        )
        .environmentObject(CurveStore.shared)
        .environmentObject(RoastStore.shared)

        let hosting = LandscapeHostingController(rootView: editor)
        hosting.modalPresentationStyle = .fullScreen
        hosting.modalTransitionStyle = .crossDissolve
        controllerBox = hosting
        activeLandscapeController = hosting

        presenter.present(hosting, animated: true) { [weak self, weak hosting, weak windowScene] in
            guard let self, let windowScene else { return }
            if UIDevice.current.userInterfaceIdiom == .phone {
                self.allowedOrientations = .landscape
                hosting?.setNeedsUpdateOfSupportedInterfaceOrientations()
                // 若系统开启了方向锁定导致 present 未自动横转，仅此时兜底发起一次几何更新
                if windowScene.interfaceOrientation.isPortrait {
                    self.requestGeometry(.landscapeRight, in: windowScene)
                }
            }
        }
    }

    /// 退出横屏编辑器：交由 UIKit 模态退场原子同步窗口与状态栏方向，避免状态栏滞后 1 秒。
    func dismissCurveEditor(_ controller: UIViewController? = nil) {
        dismissKeyboard()
        let target = controller ?? activeLandscapeController
        guard let target else {
            restorePortrait()
            return
        }
        let windowScene = target.view.window?.windowScene ?? activeWindowScene()
        let rootVC = windowScene?.keyWindow?.rootViewController
        let dismissAnchor: UIViewController = (dismissFromRootOnExit ? rootVC : nil) ?? target
        let cleanupSheet = onSheetCleanedUp
        dismissFromRootOnExit = false
        onSheetCleanedUp = nil

        if UIDevice.current.userInterfaceIdiom == .phone {
            allowedOrientations = .portrait
            rootVC?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }

        // 不在 dismiss 过渡中途并发 requestGeometryUpdate，让 UIKit 一次性把窗口与 Dynamic Island 状态栏同步回竖屏
        dismissAnchor.dismiss(animated: true) { [weak self, weak rootVC, weak windowScene] in
            guard let self else { return }
            self.activeLandscapeController = nil
            cleanupSheet?()
            if UIDevice.current.userInterfaceIdiom == .phone {
                self.allowedOrientations = .portrait
                rootVC?.setNeedsUpdateOfSupportedInterfaceOrientations()
                rootVC?.setNeedsStatusBarAppearanceUpdate()
                if let windowScene, windowScene.interfaceOrientation.isLandscape {
                    self.requestGeometry(.portrait, in: windowScene)
                }
            }
        }
    }

    /// 兜底恢复竖屏
    func restorePortrait() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        allowedOrientations = .portrait
        if let windowScene = activeWindowScene() {
            for window in windowScene.windows {
                var vc = window.rootViewController
                while let current = vc {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    vc = current.presentedViewController
                }
            }
            if windowScene.interfaceOrientation.isLandscape {
                requestGeometry(.portrait, in: windowScene)
            }
        }
    }

    private func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    private func topMostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    private func requestGeometry(_ mask: UIInterfaceOrientationMask, in scene: UIWindowScene) {
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        scene.requestGeometryUpdate(preferences) { _ in }
    }
}

/// 专用于横屏曲线编辑器的宿主控制器：
/// 声明仅支持横屏并首选 `.landscapeRight`；不强行覆写 `prefersStatusBarHidden`，
/// 让 iOS 26 原生状态栏方向与窗口方向保持完全原子同步。
private final class LandscapeHostingController<Content: View>: UIHostingController<Content> {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .landscape
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        .landscapeRight
    }

    override var shouldAutorotate: Bool { true }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        [.bottom]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 23.0 / 255.0, green: 23.0 / 255.0, blue: 23.0 / 255.0, alpha: 1)
                : UIColor(red: 250.0 / 255.0, green: 250.0 / 255.0, blue: 250.0 / 255.0, alpha: 1)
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
