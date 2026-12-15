import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// 跨平台（iOS / iPadOS / macOS）轻量能力桥接：
/// 统一剪贴板、烘焙防息屏、macOS 原生文件选择与 View Modifier 兼容。
enum Platform {

    static var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    static func copyToPasteboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        #endif
    }

    #if os(macOS)
    @MainActor
    private static var sleepAssertion: NSObjectProtocol?
    #endif

    /// 烘焙中开启防息屏，结束或断开后恢复系统休眠策略。
    @MainActor
    static func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #elseif os(macOS)
        if disabled {
            if sleepAssertion == nil {
                sleepAssertion = ProcessInfo.processInfo.beginActivity(
                    options: [.idleDisplaySleepDisabled, .userInitiatedAllowingIdleSystemSleep],
                    reason: "ERoast 正在连接烘豆机记录烘焙曲线"
                )
            }
        } else if let token = sleepAssertion {
            ProcessInfo.processInfo.endActivity(token)
            sleepAssertion = nil
        }
        #endif
    }

    #if os(macOS)
    /// macOS 原生打开面板：放行 `.alog` 等全部文件类型，无置灰限制。
    @MainActor
    static func pickAlogFile(onPick: @escaping (Result<URL, Error>) -> Void, onCancel: @escaping () -> Void) {
        let panel = NSOpenPanel()
        panel.title = "导入 Artisan .alog 目标曲线"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.item]
        let response = panel.runModal()
        if response == .OK, let url = panel.url {
            onPick(.success(url))
        } else {
            onCancel()
        }
    }
    #endif
}

/// 跨平台宽度断点：iPad 宽屏与 macOS 窗口启用整屏横板工作台；iPhone 与窄分屏维持紧凑单栏。
enum LayoutMetrics {
    static let wideWidthThreshold: CGFloat = 820
    static func isWide(_ size: CGSize) -> Bool {
        size.width >= wideWidthThreshold
    }
}

extension View {
    @ViewBuilder
    func erKeyboardDecimal() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erKeyboardURL() -> some View {
        #if os(iOS)
        keyboardType(.URL)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erKeyboardNumbersAndPunctuation() -> some View {
        #if os(iOS)
        keyboardType(.numbersAndPunctuation)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erNoAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erInlineNavTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erHideNavBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erIgnoreKeyboardBottom() -> some View {
        #if os(iOS)
        ignoresSafeArea(.keyboard, edges: .bottom)
        #else
        self
        #endif
    }

    @ViewBuilder
    func erKeyboardDoneToolbar(visible: Bool = true, action: @escaping () -> Void) -> some View {
        #if os(iOS)
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if visible {
                    Spacer()
                    Button("完成", action: action)
                }
            }
        }
        #else
        self
        #endif
    }

    /// 跨平台面板外观：iOS/iPadOS 沿用 24pt 圆角底部抽屉，macOS 采用克制桌面弹窗尺寸。
    @ViewBuilder
    func erSheetChrome(mediumDetent: Bool = false) -> some View {
        #if os(iOS)
        if mediumDetent {
            presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(24)
                .presentationBackground(Theme.panel)
        } else {
            presentationDragIndicator(.visible)
                .presentationCornerRadius(24)
                .presentationBackground(Theme.panel)
        }
        #else
        if mediumDetent {
            frame(minWidth: 430, idealWidth: 460, minHeight: 420, idealHeight: 500)
                .background(Theme.panel)
        } else {
            frame(minWidth: 460, idealWidth: 520, minHeight: 500, idealHeight: 580)
                .background(Theme.panel)
        }
        #endif
    }
}
