import SwiftUI
#if os(iOS)
import UIKit

/// 界面方向锁与原生横屏模态呈递器（兼容 iOS 17 – iOS 26）：
/// - 日常烘焙与记录页在 iPhone 上保持单手竖屏；
/// - 打开曲线编辑器时使用自定义 `LandscapeHostingController`（覆写 `supportedInterfaceOrientations = .landscape`
///   + `preferredInterfaceOrientationForPresentation = .landscapeRight` + `.crossDissolve`），
///   让淡入与 90° 横转在同一次动画里并行完成；
/// - 退出时在 `.crossDissolve` 淡出第 0 帧同步回正竖屏，彻底消除竖向压缩闪现、1 秒僵硬与退出横屏残影。
@MainActor
final class OrientationManager {
    static let shared = OrientationManager()

    /// 当前允许的方向掩码（默认 iPhone 锁竖屏，iPad 放行全方向）。
    private(set) var allowedOrientations: UIInterfaceOrientationMask = {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }()

    private weak var activeLandscapeController: UIViewController?

    private init() {}

    /// 主动收起当前第一响应者键盘
    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// 以原生 `.crossDissolve` + 横屏优先方向弹出曲线编辑器。
    /// 若当前正展示 Sheet（如 `CurveSheet`），先由 UIKit 单次顺滑收起并在回调里无缝接续弹出，避免双重 dismiss 竞态。
    func presentCurveEditor(session: CurveEditorSession,
                            onSheetDismissed: (() -> Void)? = nil,
                            onSaved: ((RoastCurve) -> Void)? = nil) {
        guard let windowScene = activeWindowScene(),
              let rootVC = windowScene.keyWindow?.rootViewController else { return }

        let performPresent: () -> Void = { [weak self, weak rootVC, weak windowScene] in
            guard let self, let rootVC, let windowScene else { return }
            let presenter = self.topMostViewController(from: rootVC)

            // 放开过渡期允许的方向，确保横屏目标 VC 能在第 0 帧即以横屏尺寸呈现
            if UIDevice.current.userInterfaceIdiom == .phone {
                self.allowedOrientations = .allButUpsideDown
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

            let hosting = LandscapeHostingController(rootView: editor) { [weak self, weak windowScene] in
                guard let self, let windowScene else { return }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    self.allowedOrientations = .landscape
                    self.requestGeometry(.landscapeRight, in: windowScene)
                }
            }
            hosting.modalPresentationStyle = .fullScreen
            hosting.modalTransitionStyle = .crossDissolve
            controllerBox = hosting
            self.activeLandscapeController = hosting

            presenter.present(hosting, animated: true) { [weak self, weak hosting, weak windowScene] in
                guard let self, let windowScene else { return }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    self.allowedOrientations = .landscape
                    hosting?.setNeedsUpdateOfSupportedInterfaceOrientations()
                    self.requestGeometry(.landscapeRight, in: windowScene)
                }
            }
        }

        // 若有正在显示的 Sheet，由 UIKit 单次顺滑关闭，在精确完成回调里同步 SwiftUI 状态并切入横屏编辑器
        if let presented = rootVC.presentedViewController, presented !== activeLandscapeController {
            if presented.isBeingDismissed, let coordinator = presented.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in
                    onSheetDismissed?()
                    performPresent()
                }
            } else {
                presented.dismiss(animated: true) {
                    onSheetDismissed?()
                    performPresent()
                }
            }
        } else {
            onSheetDismissed?()
            performPresent()
        }
    }

    /// 退出横屏编辑器：先启动 `.crossDissolve` 淡出，同时在淡出过渡中平滑回正竖屏，避免编辑器自身被扭成竖屏。
    func dismissCurveEditor(_ controller: UIViewController? = nil) {
        dismissKeyboard()
        let target = controller ?? activeLandscapeController
        guard let target else {
            restorePortrait()
            return
        }
        let windowScene = target.view.window?.windowScene ?? activeWindowScene()
        let presenting = target.presentingViewController

        if UIDevice.current.userInterfaceIdiom == .phone {
            allowedOrientations = .portrait
            presenting?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }

        target.dismiss(animated: true) { [weak self, weak presenting, weak windowScene] in
            guard let self else { return }
            self.activeLandscapeController = nil
            if UIDevice.current.userInterfaceIdiom == .phone {
                self.allowedOrientations = .portrait
                presenting?.setNeedsUpdateOfSupportedInterfaceOrientations()
                if let windowScene {
                    self.requestGeometry(.portrait, in: windowScene)
                }
            }
        }

        // 在淡出过渡启动后的下一微步立即发起竖屏几何更新，让旋转和淡出并行合一
        if UIDevice.current.userInterfaceIdiom == .phone, let windowScene {
            DispatchQueue.main.async { [weak self, weak windowScene] in
                guard let self, let windowScene else { return }
                self.requestGeometry(.portrait, in: windowScene)
            }
        }
    }

    /// 兜底恢复竖屏（如意外释放时）
    func restorePortrait() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        allowedOrientations = .portrait
        if let windowScene = activeWindowScene() {
            notifyAllViewControllers(in: windowScene)
            requestGeometry(.portrait, in: windowScene)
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

    private func notifyAllViewControllers(in scene: UIWindowScene) {
        for window in scene.windows {
            var vc = window.rootViewController
            while let current = vc {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = current.presentedViewController
            }
        }
    }

    private func requestGeometry(_ mask: UIInterfaceOrientationMask, in scene: UIWindowScene) {
        let preferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        scene.requestGeometryUpdate(preferences) { _ in }
    }
}

/// 专用于横屏曲线编辑器的宿主控制器：
/// 在 UIKit 呈现第 0 帧即声明仅支持横屏并首选 `.landscapeRight`，使淡入与旋转合一。
private final class LandscapeHostingController<Content: View>: UIHostingController<Content> {
    private let onWillAppearLandscape: () -> Void
    private var didTriggerLandscape = false

    init(rootView: Content, onWillAppearLandscape: @escaping () -> Void) {
        self.onWillAppearLandscape = onWillAppearLandscape
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .landscape
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        .landscapeRight
    }

    override var shouldAutorotate: Bool { true }

    override var prefersStatusBarHidden: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !didTriggerLandscape {
            didTriggerLandscape = true
            setNeedsUpdateOfSupportedInterfaceOrientations()
            onWillAppearLandscape()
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
