import SwiftUI

// MARK: - 按钮

enum CapsuleStyle {
    case primary
    case secondary
    case danger
}

/// 胶囊按钮：主按钮深色实心，次按钮浅灰底。按下时变浅、略微缩小，一碰就有反应。
/// tint 用在正在发送的指令上，等机器确认期间换成强调色。
struct CapsuleButton: View {
    let title: String
    var style: CapsuleStyle = .secondary
    var enabled = true
    var tint: Color? = nil
    let action: () -> Void

    init(_ title: String, style: CapsuleStyle = .secondary, enabled: Bool = true,
         tint: Color? = nil, action: @escaping () -> Void) {
        self.title = title
        self.style = style
        self.enabled = enabled
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.text(14, .medium))
                .foregroundStyle(style == .secondary && tint == nil ? Theme.fg : Theme.bg)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Capsule().fill(tint ?? (style == .primary ? Theme.fg : (style == .danger ? Theme.red : Theme.fill))))
        }
        .buttonStyle(PressFeedback())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// 按下的瞬间变浅并缩小一点
struct PressFeedback: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 右上角的圆形图标按钮
struct IconButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Theme.fill))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 小零件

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
                .font(Theme.text(13, .medium))
                .foregroundStyle(Theme.fg)
        }
    }
}

struct SectionTitle: View {
    let title: String
    var trailing: String?

    var body: some View {
        HStack {
            Text(title)
                .font(Theme.text(13, .medium))
                .foregroundStyle(Theme.fg2)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
        }
    }
}

/// 设置行：左边名称和说明，右边控件
struct SettingRow<Control: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.text(14))
                    .foregroundStyle(Theme.fg)
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 12)
    }
}

// MARK: - 底部面板

/// 面板顶部的标题与「完成」
struct SheetHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(Theme.text(17, .semibold))
                .foregroundStyle(Theme.fg)
            Spacer()
            Button(action: close) {
                Text("完成")
                    .font(Theme.text(14, .medium))
                    .foregroundStyle(Theme.fg2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 12)
    }
}

/// 可折叠的一节：点标题展开或收起
struct DisclosureSection<Content: View>: View {
    let title: String
    @State private var expanded: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, expanded: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        _expanded = State(initialValue: expanded)
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    SectionTitle(title: title)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.fg3)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                content()
            }
        }
    }
}

/// 按内容宽度从左到右排列，放不下就换行
struct WrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arranged(in: proposal.width ?? 320, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, position) in zip(subviews, arranged(in: bounds.width, subviews: subviews).positions) {
            subview.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                          anchor: .topLeading, proposal: ProposedViewSize(subview.sizeThatFits(.unspecified)))
        }
    }

    /// 算出每个子视图左上角的位置，以及整体的大小
    private func arranged(in width: CGFloat, subviews: Subviews) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (positions, CGSize(width: width, height: y + rowHeight))
    }
}
