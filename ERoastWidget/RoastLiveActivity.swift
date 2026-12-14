import ActivityKit
import SwiftUI
import WidgetKit

/// ERoast 灵动岛与锁屏实时活动（融合方案：A 极简骨架 + B 实时微曲线 + C 分阶段自动换挡与断连告警）。
struct RoastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoastActivityAttributes.self) { context in
            LockScreenRoastView(state: context.state)
                .activityBackgroundTint(LivePalette.lockBg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "eroast://roast"))
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    expandedHeaderLeading(state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    expandedHeaderTrailing(state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedRoastBody(state: state)
                }
            } compactLeading: {
                compactLeadingView(state)
            } compactTrailing: {
                compactTrailingView(state)
            } minimal: {
                minimalView(state)
            }
            .keylineTint(state.isLinkAlert ? LivePalette.red : LivePalette.caramel)
            .widgetURL(URL(string: "eroast://roast"))
        }
    }

    // MARK: - Compact

    @ViewBuilder
    private func compactLeadingView(_ state: RoastActivityAttributes.ContentState) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(state.isLinkAlert ? LivePalette.red : LivePalette.caramel)
                .frame(width: 6, height: 6)
            Text(tempCompact(state.beanTemp))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(state.isLinkAlert ? LivePalette.fg2 : (state.isDeveloping ? .white : LivePalette.caramel))
                .lineLimit(1)
        }
        .padding(.leading, 2)
    }

    @ViewBuilder
    private func compactTrailingView(_ state: RoastActivityAttributes.ContentState) -> some View {
        Group {
            if state.isLinkAlert {
                Text(state.linkState == .reconnecting ? "重连中" : "已断开")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LivePalette.red)
            } else if state.isDeveloping, let pct = state.developmentPercent {
                Text(String(format: "%.1f%%", pct))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.caramel)
            } else if let origin = state.timerOrigin {
                Text(timerInterval: origin...Date.distantFuture, countsDown: false)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 46, alignment: .trailing)
            } else {
                Text(RoastActivitySnapshotBuilder.clockString(state.elapsedSeconds))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .lineLimit(1)
        .padding(.trailing, 2)
    }

    // MARK: - Minimal

    @ViewBuilder
    private func minimalView(_ state: RoastActivityAttributes.ContentState) -> some View {
        if state.isLinkAlert {
            Image(systemName: "exclamationmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(LivePalette.red)
        } else if state.isDeveloping, let pct = state.developmentPercent {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.16), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: state.developmentRingProgress)
                    .stroke(LivePalette.caramel, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(String(format: "%.0f%%", pct))
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.caramel)
                    .minimumScaleFactor(0.75)
            }
            .padding(2)
        } else {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: state.temperatureRingProgress)
                    .stroke(LivePalette.caramel, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(state.beanTemp.map { String(format: "%.0f°", $0) } ?? "--")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.caramel)
                    .minimumScaleFactor(0.7)
            }
            .padding(2)
        }
    }

    // MARK: - Expanded Header

    @ViewBuilder
    private func expandedHeaderLeading(_ state: RoastActivityAttributes.ContentState) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.isLinkAlert ? LivePalette.red : LivePalette.green)
                .frame(width: 7, height: 7)
            if state.isLinkAlert {
                Text(state.linkState == .reconnecting ? "蓝牙断开 · 重连中" : "蓝牙已断开")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LivePalette.red)
                    .lineLimit(1)
            } else {
                Text(state.isDeveloping ? "一爆发展中" : state.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LivePalette.fg1)
                    .lineLimit(1)
                if state.pidEnabled {
                    Text("PID 开")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LivePalette.fg1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
            }
        }
    }

    @ViewBuilder
    private func expandedHeaderTrailing(_ state: RoastActivityAttributes.ContentState) -> some View {
        Group {
            if let origin = state.timerOrigin {
                Text(timerInterval: origin...Date.distantFuture, countsDown: false)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 58, alignment: .trailing)
            } else {
                Text(RoastActivitySnapshotBuilder.clockString(state.elapsedSeconds))
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .foregroundStyle(state.isLinkAlert ? LivePalette.fg3 : LivePalette.fg1)
    }

    private func tempCompact(_ value: Double?) -> String {
        value.map { String(format: "%.1f°", $0) } ?? "--°"
    }
}

// MARK: - 展开态主体

private struct ExpandedRoastBody: View {
    let state: RoastActivityAttributes.ContentState

    var body: some View {
        if state.isLinkAlert {
            disconnectedBody
        } else {
            connectedBody
        }
    }

    private var disconnectedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(LiveFormat.temp(state.beanTemp))
                    .font(.system(size: 28, weight: .light).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                Text("℃ (最后读数)")
                    .font(.system(size: 11))
                    .foregroundStyle(LivePalette.fg3)
                Spacer()
            }
            Rectangle()
                .fill(Color.white.opacity(0.1))
                .frame(height: 0.5)
            HStack {
                Text("5 分钟内重连将自动续接本锅曲线")
                    .font(.system(size: 11))
                    .foregroundStyle(LivePalette.fg2)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("轻点打开 ›")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.top, 2)
    }

    private var connectedBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            // 核心读数行：左超大豆温，右按阶段智能换挡（一爆前 RoR+目标温 / 一爆后 发展时间DTR+RoR）
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(LiveFormat.temp(state.beanTemp))
                        .font(.system(size: 30, weight: .light).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("℃")
                        .font(.system(size: 12))
                        .foregroundStyle(LivePalette.fg3)
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2) {
                    if state.isDeveloping,
                       let devSec = state.developmentSeconds,
                       let devPct = state.developmentPercent {
                        Text("发展 \(RoastActivitySnapshotBuilder.shortClockString(devSec)) · \(String(format: "%.1f%%", devPct))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(LivePalette.caramel)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text("RoR")
                                .foregroundStyle(LivePalette.fg3)
                            Text(LiveFormat.rorShort(state.ror))
                                .foregroundStyle(LivePalette.fg1)
                        }
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                    } else {
                        HStack(spacing: 4) {
                            Text("RoR")
                                .foregroundStyle(LivePalette.fg3)
                            Text(LiveFormat.rorShort(state.ror))
                                .foregroundStyle(LivePalette.caramel)
                        }
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())

                        if let target = state.targetTemp {
                            HStack(spacing: 4) {
                                Text("目标")
                                    .foregroundStyle(LivePalette.fg3)
                                Text(String(format: "%.1f°", target))
                                    .foregroundStyle(LivePalette.fg1)
                            }
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                        } else {
                            Text(state.phase.badgeText)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(LivePalette.fg2)
                        }
                    }
                }
            }

            // 实时微曲线卡片
            RoastSparklineView(state: state, showEventLabels: true)
                .frame(height: 46)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(0.045))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
                        )
                )

            // 底栏：火/风 + 温差或阶段胶囊
            HStack {
                Text("火 \(LiveFormat.percentInt(state.firePower)) · 风 \(LiveFormat.percentInt(state.windPower))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(LivePalette.fg2)
                Spacer(minLength: 6)
                if let delta = state.tempDelta {
                    let isHighDrift = abs(delta) >= 2.5
                    Text(String(format: "温差 %+.1f℃", delta))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isHighDrift ? LivePalette.caramel : LivePalette.fg1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.11)))
                } else {
                    Text(state.phase.badgeText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LivePalette.caramel)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
            }
        }
        .padding(.top, 2)
    }
}

// MARK: - 锁屏实时活动（桌面副屏）

private struct LockScreenRoastView: View {
    let state: RoastActivityAttributes.ContentState

    var body: some View {
        if state.isLinkAlert {
            disconnectedCard
        } else {
            connectedCard
        }
    }

    private var disconnectedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(LivePalette.red).frame(width: 7, height: 7)
                    Text(state.linkState == .reconnecting ? "蓝牙断开 · 正在尝试自动重连" : "蓝牙已断开")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LivePalette.red)
                }
                Spacer()
                Text(RoastActivitySnapshotBuilder.clockString(state.elapsedSeconds))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(LivePalette.fg3)
            }
            Text("最后豆温 \(LiveFormat.temp(state.beanTemp))℃ · 已自动暂存本锅采样。靠近机器或轻点回到 App 检查连接。")
                .font(.system(size: 12))
                .foregroundStyle(LivePalette.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
    }

    private var connectedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                // 左列：标题 + 大号豆温 + 耗时 + RoR / 发展率
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.phase == .finished ? LivePalette.caramel : LivePalette.green)
                            .frame(width: 6, height: 6)
                        Text(state.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LivePalette.fg2)
                            .lineLimit(1)
                        if state.pidEnabled {
                            Text("PID 开")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(LivePalette.fg1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(LiveFormat.temp(state.beanTemp))
                                .font(.system(size: 26, weight: .light).monospacedDigit())
                                .foregroundStyle(.white)
                            Text("℃")
                                .font(.system(size: 11))
                                .foregroundStyle(LivePalette.fg3)
                        }
                        Group {
                            if let origin = state.timerOrigin {
                                Text(timerInterval: origin...Date.distantFuture, countsDown: false)
                                    .frame(maxWidth: 56, alignment: .leading)
                            } else {
                                Text(RoastActivitySnapshotBuilder.clockString(state.elapsedSeconds))
                            }
                        }
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(LivePalette.fg2)
                    }

                    if state.isDeveloping,
                       let devSec = state.developmentSeconds,
                       let devPct = state.developmentPercent {
                        HStack(spacing: 5) {
                            Text("发展 \(String(format: "%.1f%%", devPct)) (\(RoastActivitySnapshotBuilder.shortClockString(devSec)))")
                                .foregroundStyle(LivePalette.caramel)
                            Text("· \(LiveFormat.rorShort(state.ror))")
                                .foregroundStyle(LivePalette.fg2)
                        }
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                    } else {
                        HStack(spacing: 5) {
                            Text("RoR")
                                .foregroundStyle(LivePalette.fg3)
                            Text(LiveFormat.rorShort(state.ror))
                                .foregroundStyle(LivePalette.caramel)
                            if let delta = state.tempDelta {
                                Text(String(format: "· 温差 %+.1f℃", delta))
                                    .foregroundStyle(LivePalette.fg2)
                            }
                        }
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 右列：微曲线小卡片
                VStack(spacing: 3) {
                    RoastSparklineView(state: state, showEventLabels: false)
                        .frame(height: 42)
                    Text(sparklineCaption)
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(LivePalette.fg3)
                        .lineLimit(1)
                }
                .frame(width: 108)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.black.opacity(0.38))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
                        )
                )
            }

            // 三段式阶段进度条
            StageProgressBar(phase: state.phase)

            // 底部火风参数 + 安全快捷打点按钮（通过 URL Scheme 回传主 App，无需 App Group）
            HStack(spacing: 8) {
                Text("火 \(LiveFormat.percentInt(state.firePower)) · 风 \(LiveFormat.percentInt(state.windPower))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(LivePalette.fg2)
                Spacer(minLength: 6)
                if let kind = state.nextMarkKind,
                   let label = state.nextMarkLabel,
                   let url = URL(string: "eroast://mark/\(kind)") {
                    Link(destination: url) {
                        Text("+ \(label)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(.white))
                    }
                } else {
                    Text(state.phase.badgeText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LivePalette.caramel)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
    }

    private var sparklineCaption: String {
        if let delta = state.tempDelta, state.isDeveloping {
            return String(format: "温差 %+.1f℃", delta)
        }
        if let target = state.targetTemp {
            return String(format: "目标 %.1f°", target)
        }
        return state.phase.badgeText
    }
}

// MARK: - 实时微曲线组件

private struct RoastSparklineView: View {
    let state: RoastActivityAttributes.ContentState
    let showEventLabels: Bool

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let xSpan = max(1.0, Double(state.xMaxSeconds))
            let yLo = Double(state.yMinTenths)
            let ySpan = max(10.0, Double(state.yMaxTenths - state.yMinTenths))

            let mapPoint: (RoastActivityAttributes.SparkPoint) -> CGPoint = { pt in
                let x = min(w, max(0, CGFloat(Double(pt.s) / xSpan) * w))
                let yRatio = min(1, max(0, (Double(pt.t) - yLo) / ySpan))
                let y = h - CGFloat(yRatio) * h
                return CGPoint(x: x, y: y)
            }

            ZStack {
                // 轻细参考横线
                Path { path in
                    for frac in [0.25, 0.65] {
                        let y = h * frac
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.06), lineWidth: 0.5)

                // 目标曲线（虚线）
                if state.targetPoints.count >= 2 {
                    Path { path in
                        let pts = state.targetPoints.map(mapPoint)
                        path.move(to: pts[0])
                        for p in pts.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(
                        Color.white.opacity(0.32),
                        style: StrokeStyle(lineWidth: 1.1, lineCap: .round, dash: [3, 3])
                    )
                }

                // 实测曲线下方柔和焦糖渐变
                if state.actualPoints.count >= 2 {
                    let pts = state.actualPoints.map(mapPoint)
                    Path { path in
                        path.move(to: pts[0])
                        for p in pts.dropFirst() { path.addLine(to: p) }
                        path.addLine(to: CGPoint(x: pts.last!.x, y: h))
                        path.addLine(to: CGPoint(x: pts[0].x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [LivePalette.caramel.opacity(0.28), LivePalette.caramel.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    // 实测焦糖曲线主体
                    Path { path in
                        path.move(to: pts[0])
                        for p in pts.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(LivePalette.caramel, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                    // 脱水 / 一爆事件锚点
                    if let drySec = state.dryingSecond,
                       let pt = nearestPoint(to: drySec, in: state.actualPoints) {
                        eventDot(at: mapPoint(pt), label: showEventLabels ? "脱水" : nil, highlight: false, height: h)
                    }
                    if let fcSec = state.firstCrackSecond,
                       let pt = nearestPoint(to: fcSec, in: state.actualPoints) {
                        eventDot(at: mapPoint(pt), label: showEventLabels ? "一爆" : nil, highlight: true, height: h)
                    }

                    // 末端当前实时发光点
                    if let last = pts.last {
                        Circle()
                            .fill(.white)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(LivePalette.caramel, lineWidth: 1.8))
                            .position(last)
                    }
                } else if let single = state.actualPoints.first {
                    Circle()
                        .fill(.white)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(LivePalette.caramel, lineWidth: 1.8))
                        .position(mapPoint(single))
                }
            }
        }
    }

    private func nearestPoint(to second: Int, in points: [RoastActivityAttributes.SparkPoint]) -> RoastActivityAttributes.SparkPoint? {
        points.min(by: { abs($0.s - second) < abs($1.s - second) })
    }

    @ViewBuilder
    private func eventDot(at pos: CGPoint, label: String?, highlight: Bool, height: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(.black)
                .frame(width: 5, height: 5)
                .overlay(Circle().stroke(LivePalette.caramel, lineWidth: 1.4))
                .position(pos)
            if let label {
                let above = pos.y > 14
                Text(label)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(highlight ? LivePalette.caramel : LivePalette.fg3)
                    .position(x: pos.x, y: above ? pos.y - 9 : min(height - 6, pos.y + 9))
            }
        }
    }
}

// MARK: - 三段式阶段进度条

private struct StageProgressBar: View {
    let phase: RoastActivityAttributes.RoastStage

    private let labels = ["脱水", "梅纳", "一爆发展"]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { index in
                let active = phase.segmentIndex == index
                let done = phase.segmentIndex > index
                VStack(alignment: alignment(for: index), spacing: 3) {
                    Capsule()
                        .fill(active ? LivePalette.caramel : (done ? Color.white.opacity(0.45) : Color.white.opacity(0.12)))
                        .frame(height: 3.5)
                    Text(labels[index])
                        .font(.system(size: 10, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? LivePalette.caramel : LivePalette.fg3)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func alignment(for index: Int) -> HorizontalAlignment {
        switch index {
        case 0: return .leading
        case 2: return .trailing
        default: return .center
        }
    }
}

// MARK: - 配色与格式化（与主 App 极简灰阶 + 焦糖金一致）

private enum LivePalette {
    static let caramel = Color(red: 0xD4 / 255, green: 0xA2 / 255, blue: 0x6A / 255)
    static let green = Color(red: 0x4A / 255, green: 0xDE / 255, blue: 0x80 / 255)
    static let red = Color(red: 0xF8 / 255, green: 0x71 / 255, blue: 0x71 / 255)
    static let fg1 = Color(white: 0.94)
    static let fg2 = Color(white: 0.72)
    static let fg3 = Color(white: 0.50)
    static let lockBg = Color(red: 0.09, green: 0.09, blue: 0.09).opacity(0.88)
}

private enum LiveFormat {
    static func temp(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "--"
    }

    static func percentInt(_ value: Double?) -> String {
        value.map { String(format: "%.0f%%", $0) } ?? "--"
    }

    static func rorShort(_ value: Double?) -> String {
        value.map { String(format: "%+.1f", $0) } ?? "--"
    }
}
