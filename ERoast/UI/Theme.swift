import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 设计变量，沿用 brew-guide 的灰阶风格（与 BeanCard 的 Theme 一致）。
/// 整个界面只用灰阶；曲线线和「停止」这类会改变加热状态的按钮才用色。
enum Theme {

    // MARK: 底色

    /// 页面底色
    static let bg = Color.adaptive(light: 0xFAFAFA, dark: 0x171717)
    /// 浮层表面（底部弹层）
    static let panel = Color.adaptive(light: 0xFFFFFF, dark: 0x1E1E1E)
    /// 轻灰底：次级按钮、标签
    static let fill = Color.adaptive(light: 0xF2F2F2, dark: 0x2A2A2A)

    // 发丝线
    static let line = Color.adaptive(light: 0x000000, lightAlpha: 0.065,
                                      dark: 0xFFFFFF, darkAlpha: 0.075)
    static let line2 = Color.adaptive(light: 0x000000, lightAlpha: 0.13,
                                      dark: 0xFFFFFF, darkAlpha: 0.14)

    // 文字三级
    static let fg = Color.adaptive(light: 0x171717, dark: 0xF5F5F5)
    static let fg2 = Color.adaptive(light: 0x6B6B6B, dark: 0xA3A3A3)
    static let fg3 = Color.adaptive(light: 0xA3A3A3, dark: 0x737373)

    // 语义色（克制使用）
    static let accent = Color.adaptive(light: 0x8C5A2B, dark: 0xD4A26A)   // 豆温曲线
    static let red = Color.adaptive(light: 0xE7000B, dark: 0xF87171)      // 停止 / 危险
    static let green = Color.adaptive(light: 0x16A34A, dark: 0x4ADE80)    // 已连接的小圆点

    // MARK: 字体

    static let corner: CGFloat = 8

    /// size 和 weight 都按位置传入：Theme.text(14, .medium)
    static func text(_ size: CGFloat = 14, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// 读数用：等宽数字，跳动时不会左右晃
    static func number(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
}

extension Color {
    /// 0xRRGGBB
    init(hex: UInt32, alpha: Double = 1.0) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    static func adaptive(light: UInt32,
                         lightAlpha: CGFloat = 1.0,
                         dark: UInt32,
                         darkAlpha: CGFloat = 1.0) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: alpha)
        })
        #else
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: alpha)
        })
        #endif
    }
}

enum Format {
    static func temp(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "--"
    }

    static func percent(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "--"
    }

    static func clock(_ seconds: Int?) -> String {
        guard let seconds, seconds >= 0 else { return "--:--" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: 日期

    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let artisanFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "EEE MMM d yyyy"
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    static func isoDate(_ date: Date) -> String { isoFormatter.string(from: date) }
    static func artisanDate(_ date: Date) -> String { artisanFormatter.string(from: date) }
    static func clockOfDay(_ date: Date) -> String { timeFormatter.string(from: date) }
    static func dateTime(_ date: Date) -> String { displayFormatter.string(from: date) }
    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
}
