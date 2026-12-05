import SwiftUI

enum Tab: Hashable {
    case device
    case roast
    case settings
}

// MARK: - 按钮

enum CapsuleStyle {
    case primary
    case secondary
}

/// 胶囊按钮：主按钮深色实心，次按钮浅灰底。
struct CapsuleButton: View {
    let title: String
    var style: CapsuleStyle = .secondary
    var enabled = true
    let action: () -> Void

    init(_ title: String, style: CapsuleStyle = .secondary, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.text(14, .medium))
                .foregroundStyle(style == .primary ? Theme.bg : Theme.fg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Capsule().fill(style == .primary ? Theme.fg : Theme.fill))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - 底部文字标签栏

struct TextTabBar: View {
    @Binding var selection: Tab

    private static let items: [(title: String, tab: Tab)] = [
        ("设备", .device),
        ("烘焙", .roast),
        ("设置", .settings),
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.items, id: \.tab) { item in
                row(for: item)
            }
        }
        .background(Theme.bg)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.line).frame(height: 0.5)
        }
    }

    private func row(for item: (title: String, tab: Tab)) -> some View {
        let selected = selection == item.tab
        return Button {
            selection = item.tab
        } label: {
            VStack(spacing: 9) {
                Text(item.title)
                    .font(Theme.text(13, selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.fg : Theme.fg3)
                Capsule()
                    .fill(Theme.fg)
                    .frame(width: 16, height: 1.5)
                    .opacity(selected ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 小零件

struct PageTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(Theme.text(26, .semibold))
            .foregroundStyle(Theme.fg)
    }
}

struct Caption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.text(12))
            .foregroundStyle(Theme.fg3)
    }
}

/// 一行「名称 …… 数值」，行间用发丝线分隔。
struct DataRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg2)
            Spacer(minLength: 12)
            Text(value)
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
        }
        .padding(.vertical, 9)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 0.5)
    }
}

/// 小圆点 + 文字的状态标签
struct StatusLabel: View {
    let text: String
    var color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(Theme.text(12, .medium))
                .foregroundStyle(Theme.fg2)
        }
    }
}
