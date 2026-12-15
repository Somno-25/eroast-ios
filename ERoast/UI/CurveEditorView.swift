import Charts
import SwiftUI

/// 打开横屏曲线编辑器的会话参数（新建模板 / 编辑已有曲线 / 从历史记录抽点微调）。
struct CurveEditorSession: Identifiable {
    let id = UUID()
    /// 非 nil 表示编辑已有曲线；nil 表示新建。
    let editingCurveID: UUID?
    let initialName: String
    let initialBeanName: String
    let initialControlPoints: [RoastCurve.ControlPoint]
    let initialInterpolation: RoastCurve.Interpolation
    let initialNote: String
    let ghostName: String?
    let ghostTemperatures: [Double]?

    static func from(template: CurveEditorEngine.Template) -> CurveEditorSession {
        CurveEditorSession(
            editingCurveID: nil,
            initialName: template.title,
            initialBeanName: "",
            initialControlPoints: template.controlPoints,
            initialInterpolation: .monotoneCubic,
            initialNote: "",
            ghostName: nil,
            ghostTemperatures: nil
        )
    }

    static func from(curve: RoastCurve) -> CurveEditorSession {
        let extracted: [RoastCurve.ControlPoint]
        let ghost: [Double]?
        let ghostLabel: String?
        if let existing = curve.controlPoints, existing.count >= 2 {
            extracted = CurveEditorEngine.normalized(existing)
            ghost = curve.temperatures.count >= 2 ? curve.temperatures : nil
            ghostLabel = "编辑前"
        } else {
            extracted = CurveEditorEngine.extractControlPoints(from: curve.temperatures, markers: curve.markers)
            ghost = curve.temperatures.count >= 2 ? curve.temperatures : nil
            ghostLabel = "原曲线"
        }
        return CurveEditorSession(
            editingCurveID: curve.id,
            initialName: curve.name,
            initialBeanName: curve.beanName,
            initialControlPoints: extracted,
            initialInterpolation: curve.interpolation ?? .monotoneCubic,
            initialNote: curve.note ?? "",
            ghostName: ghostLabel,
            ghostTemperatures: ghost
        )
    }

    static func from(record: RoastRecord) -> CurveEditorSession {
        let baseCurve = RoastCurve.from(record: record)
        let extracted = CurveEditorEngine.extractControlPoints(from: baseCurve.temperatures, markers: baseCurve.markers)
        let label = record.beanName.isEmpty ? "实测记录" : "\(record.beanName) 实测"
        return CurveEditorSession(
            editingCurveID: nil,
            initialName: baseCurve.name,
            initialBeanName: record.beanName,
            initialControlPoints: extracted,
            initialInterpolation: .monotoneCubic,
            initialNote: record.note,
            ghostName: label,
            ghostTemperatures: baseCurve.temperatures.count >= 2 ? baseCurve.temperatures : nil
        )
    }
}

/// 横屏全屏曲线编辑器（Brew Quiet 极简灰阶风格）：
/// - 单行紧凑顶栏（内联总时长 / 一爆 / DTR / 一爆后温升 + 失速风险提醒 + 导出/保存）；
/// - 左侧全幅双画布（可拖拽目标豆温主图 + 同轴 15s 预测 RoR 副图 + 批处理工具条）；
/// - 右侧贴边微调与节点清单栏（支持一键收起进入 100% 纯画布）。
struct CurveEditorView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var curves: CurveStore
    @EnvironmentObject var roasts: RoastStore
    @Environment(\.dismiss) private var dismiss

    let session: CurveEditorSession
    /// 保存完成回调（返回已保存曲线）
    var onSaved: ((RoastCurve) -> Void)?

    @State private var name: String
    @State private var beanName: String
    @State private var note: String
    @State private var points: [RoastCurve.ControlPoint]
    @State private var interpolation: RoastCurve.Interpolation
    @State private var selectedID: UUID?
    @State private var draggingID: UUID?
    @State private var undoStack: [[RoastCurve.ControlPoint]] = []
    @State private var hasChanges = false

    @State private var showGhost = true
    @State private var ghostName: String?
    @State private var ghostTemperatures: [Double]?
    @State private var railCollapsed = false
    @State private var railTab: RailTab = .tune

    @State private var confirmDiscard = false
    @State private var confirmSaveCopy = false
    @State private var toastMessage: String?
    @State private var exportURL: URL?

    private enum RailTab {
        case tune
        case list
    }

    init(session: CurveEditorSession, onSaved: ((RoastCurve) -> Void)? = nil) {
        self.session = session
        self.onSaved = onSaved
        let normalized = CurveEditorEngine.normalized(session.initialControlPoints)
        _name = State(initialValue: session.initialName)
        _beanName = State(initialValue: session.initialBeanName)
        _note = State(initialValue: session.initialNote)
        _points = State(initialValue: normalized)
        _interpolation = State(initialValue: session.initialInterpolation)
        let preferred = normalized.first(where: { $0.markerLabel == "一爆" }) ?? normalized.last
        _selectedID = State(initialValue: preferred?.id)
        _ghostName = State(initialValue: session.ghostName)
        _ghostTemperatures = State(initialValue: session.ghostTemperatures)
    }

    // MARK: - 派生采样与统计

    private var sortedPoints: [RoastCurve.ControlPoint] {
        CurveEditorEngine.normalized(points)
    }

    private var sampledTemps: [Double] {
        CurveEditorEngine.sample(controlPoints: sortedPoints, interpolation: interpolation)
    }

    private var predictedRoR: [(second: Int, ror: Double)] {
        CurveEditorEngine.predictedRoR(from: sampledTemps)
    }

    private var metrics: CurveEditorEngine.Metrics {
        CurveEditorEngine.metrics(controlPoints: sortedPoints, temperatures: sampledTemps, ror: predictedRoR)
    }

    private var xMax: Int {
        let curveEnd = max(0, sampledTemps.count - 1)
        let ghostEnd = showGhost ? max(0, (ghostTemperatures?.count ?? 1) - 1) : 0
        let raw = max(curveEnd, ghostEnd)
        let padded = Int((Double(raw) * 1.07).rounded(.up))
        return max(300, ((padded + 59) / 60) * 60)
    }

    private var yMin: Double { 0 }

    private var yMax: Double {
        let mainTop = sampledTemps.max() ?? 240
        let ghostTop = (showGhost ? ghostTemperatures?.max() : nil) ?? 0
        let top = max(mainTop, ghostTop)
        return max(260, ((top + 25) / 10).rounded(.up) * 10)
    }

    private var selectedPoint: RoastCurve.ControlPoint? {
        sortedPoints.first(where: { $0.id == selectedID }) ?? sortedPoints.first
    }

    private var isEditingActiveFollowCurve: Bool {
        guard let editingID = session.editingCurveID else { return false }
        return central.followState == .active && central.selectedCurve?.id == editingID
    }

    var body: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 480
            VStack(spacing: 0) {
                topBar(isCompactHeight: isCompactHeight)
                Hairline()
                HStack(spacing: 0) {
                    canvasArea(isCompactHeight: isCompactHeight)
                    if !railCollapsed {
                        Rectangle()
                            .fill(Theme.line)
                            .frame(width: 0.5)
                        rightRail(isCompactHeight: isCompactHeight)
                            .frame(width: isCompactHeight ? 222 : 268)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.bg.ignoresSafeArea())
        }
        .tint(Theme.fg)
        .onAppear {
            #if os(iOS)
            OrientationManager.shared.lockLandscape()
            #endif
            refreshExportURL()
        }
        .onDisappear {
            #if os(iOS)
            OrientationManager.shared.restorePortrait()
            #endif
        }
        .confirmationDialog("放弃尚未保存的曲线修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .confirmationDialog(
            "当前正在跟随这条曲线，为不影响正在烘焙的锅次，将另存为一条新曲线。",
            isPresented: $confirmSaveCopy,
            titleVisibility: .visible
        ) {
            Button("另存为新曲线") { commitSave(asCopy: true) }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶部单行栏（内联实时指标）

    private func topBar(isCompactHeight: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                if hasChanges {
                    confirmDiscard = true
                } else {
                    dismiss()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text("返回")
                        .font(Theme.text(13, .medium))
                }
                .foregroundStyle(Theme.fg2)
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(Theme.line2)
                .frame(width: 0.5, height: 16)

            TextField("曲线名称", text: $name)
                .font(Theme.text(14, .semibold))
                .foregroundStyle(Theme.fg)
                .frame(minWidth: 110, maxWidth: 190)
                .onChange(of: name) { _, _ in hasChanges = true }

            Spacer(minLength: 6)

            metricsCapsule

            Spacer(minLength: 6)

            if metrics.hasStallRisk {
                Text("失速风险")
                    .font(Theme.text(11, .semibold))
                    .foregroundStyle(Theme.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.red.opacity(0.12)))
            }

            Button {
                undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(undoStack.isEmpty ? Theme.fg3 : Theme.fg)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.fill))
            }
            .buttonStyle(.plain)
            .disabled(undoStack.isEmpty)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    railCollapsed.toggle()
                }
            } label: {
                Image(systemName: railCollapsed ? "sidebar.right" : "rectangle.arrowtriangle.2.outward")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.fill))
            }
            .buttonStyle(.plain)

            if let exportURL {
                ShareLink(item: exportURL) {
                    Text("导出")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(.plain)
            }

            Button {
                if isEditingActiveFollowCurve {
                    confirmSaveCopy = true
                } else {
                    commitSave(asCopy: false)
                }
            } label: {
                Text("保存")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(Capsule().fill(Theme.fg))
            }
            .buttonStyle(PressFeedback())
        }
        .padding(.horizontal, 14)
        .frame(height: isCompactHeight ? 40 : 46)
        .background(Theme.panel)
    }

    private var metricsCapsule: some View {
        let m = metrics
        return HStack(spacing: 10) {
            metricChip("总", Format.clock(m.durationSeconds))
            if let fcSec = m.firstCrackSecond, let fcTemp = m.firstCrackTemp {
                dividerDot
                metricChip("一爆", "\(Format.clock(fcSec)) · \(Format.temp(fcTemp))℃")
            }
            if let dev = m.developmentSeconds, let dtr = m.developmentPercent {
                dividerDot
                metricChip("发展", String(format: "%@ · %.1f%%", Format.clock(dev), dtr), accent: true)
            }
            if let rise = m.postCrackTempRise {
                dividerDot
                metricChip("温升", String(format: "%+.1f℃", rise))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.fill))
        .lineLimit(1)
    }

    private func metricChip(_ label: String, _ value: String, accent: Bool = false) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(11, .semibold))
                .foregroundStyle(accent ? Theme.accent : Theme.fg)
        }
    }

    private var dividerDot: some View {
        Text("|")
            .font(Theme.text(10))
            .foregroundStyle(Theme.line2)
    }

    // MARK: - 左侧全幅双画布

    private func canvasArea(isCompactHeight: Bool) -> some View {
        let temps = sampledTemps
        let ror = predictedRoR
        let m = metrics
        return VStack(spacing: isCompactHeight ? 6 : 8) {
            // 画布顶状态行
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Capsule().fill(Theme.accent).frame(width: 12, height: 2.5)
                    Text("目标豆温")
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg)
                }

                if ghostTemperatures != nil {
                    Button {
                        showGhost.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Rectangle()
                                .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                                .foregroundStyle(showGhost ? Theme.fg2 : Theme.fg3)
                                .frame(width: 12, height: 1)
                            Text("参考:\(ghostName ?? "原曲线")")
                                .font(Theme.text(11))
                                .foregroundStyle(showGhost ? Theme.fg2 : Theme.fg3)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(showGhost ? Theme.fill : Color.clear))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    interpolation = (interpolation == .monotoneCubic) ? .linear : .monotoneCubic
                    hasChanges = true
                    refreshExportURL()
                } label: {
                    Text(interpolation.label)
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Text(selectedReadout(ror: ror))
                    .font(Theme.number(11, .medium))
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)

            // 温度交互主图
            temperatureChart(temps: temps, metrics: m)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.panel)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                )

            // 同步 15s 预测 RoR 副图
            rorChart(ror: ror, metrics: m, isCompactHeight: isCompactHeight)
                .padding(.horizontal, 8)
                .padding(.vertical, isCompactHeight ? 4 : 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.panel)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                )

            // 底部单行批处理工具条
            batchBar(sampleCount: temps.count)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCompactHeight ? 6 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectedReadout(ror: [(second: Int, ror: Double)]) -> String {
        guard let sel = selectedPoint else { return "拖动节点 · 双击画布加点" }
        var parts = [
            Format.clock(sel.second),
            "\(Format.temp(sel.temperature))℃",
        ]
        if let label = sel.markerLabel { parts.append(label) }
        if let nearest = ror.min(by: { abs($0.second - sel.second) < abs($1.second - sel.second) }),
           abs(nearest.second - sel.second) <= 10 {
            parts.append(String(format: "RoR %+.1f", nearest.ror))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 交互式温度主图

    private func temperatureChart(temps: [Double], metrics: CurveEditorEngine.Metrics) -> some View {
        let displayMain = downsampledCurve(temps, step: 2)
        let displayGhost = showGhost ? downsampledCurve(ghostTemperatures ?? [], step: 3) : []
        let pts = sortedPoints

        return Chart {
            // 失速风险半透明竖带
            ForEach(metrics.stallRanges, id: \.lowerBound) { range in
                RectangleMark(
                    xStart: .value("开始", Double(range.lowerBound)),
                    xEnd: .value("结束", Double(range.upperBound)),
                    yStart: .value("底", yMin),
                    yEnd: .value("顶", yMax)
                )
                .foregroundStyle(Theme.red.opacity(0.08))
            }

            // 参考幽灵曲线
            ForEach(displayGhost, id: \.second) { pt in
                LineMark(
                    x: .value("时间", Double(pt.second)),
                    y: .value("温度", pt.temp),
                    series: .value("系列", "参考")
                )
                .foregroundStyle(Theme.fg3.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1.3, dash: [4, 4]))
            }

            // 当前编辑的目标温度曲线
            ForEach(displayMain, id: \.second) { pt in
                LineMark(
                    x: .value("时间", Double(pt.second)),
                    y: .value("温度", pt.temp),
                    series: .value("系列", "目标")
                )
                .foregroundStyle(Theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.3))
            }

            // 选中节点的纵向准星线
            if let sel = selectedPoint {
                RuleMark(x: .value("选中", Double(sel.second)))
                    .foregroundStyle(Theme.accent.opacity(0.32))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: 0...Double(xMax))
        .chartYScale(domain: yMin...yMax)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let sec = value.as(Double.self) {
                        Text(Format.clock(Int(sec.rounded())))
                            .font(Theme.number(10))
                            .foregroundStyle(Theme.fg3)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let temp = value.as(Double.self) {
                        Text("\(Int(temp.rounded()))")
                            .font(Theme.number(10))
                            .foregroundStyle(Theme.fg3)
                            .frame(width: 28, alignment: .trailing)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame {
                    let plotRect = geo[anchor]
                    ZStack(alignment: .topLeading) {
                        // 控制点圆环手柄与事件引线胶囊
                        ForEach(pts) { pt in
                            if let pos = proxy.position(for: (x: Double(pt.second), y: pt.temperature)) {
                                let cx = plotRect.minX + pos.x
                                let cy = plotRect.minY + pos.y
                                let isSel = pt.id == selectedID

                                if let label = pt.markerLabel {
                                    let lx = min(plotRect.maxX - 24, max(plotRect.minX + 24, cx - 14))
                                    let ly = max(plotRect.minY + 12, cy - 22)
                                    Path { p in
                                        p.move(to: CGPoint(x: cx, y: cy))
                                        p.addLine(to: CGPoint(x: lx, y: ly))
                                    }
                                    .stroke(Theme.fg.opacity(0.45), lineWidth: 1)

                                    Text(label)
                                        .font(Theme.text(9, .semibold))
                                        .foregroundStyle(Theme.bg)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Theme.fg))
                                        .position(x: lx, y: ly)
                                }

                                if isSel {
                                    Circle()
                                        .fill(Theme.accent.opacity(0.18))
                                        .frame(width: 24, height: 24)
                                        .position(x: cx, y: cy)
                                }

                                Circle()
                                    .fill(isSel ? Theme.accent : Theme.panel)
                                    .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
                                    .frame(width: isSel ? 13 : 10, height: isSel ? 13 : 10)
                                    .position(x: cx, y: cy)
                            }
                        }
                        .allowsHitTesting(false)

                        // 手势透明捕获层：拖动节点 + 双击空白加点
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: plotRect.width, height: plotRect.height)
                            .position(x: plotRect.midX, y: plotRect.midY)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        handleDrag(location: value.location, plotRect: plotRect, proxy: proxy)
                                    }
                                    .onEnded { _ in
                                        if draggingID != nil {
                                            draggingID = nil
                                            refreshExportURL()
                                        }
                                    }
                            )
                            .simultaneousGesture(
                                SpatialTapGesture(count: 2)
                                    .onEnded { value in
                                        handleDoubleTap(location: value.location, plotRect: plotRect, proxy: proxy)
                                    }
                            )
                    }
                }
            }
        }
    }

    private func handleDrag(location: CGPoint, plotRect: CGRect, proxy: ChartProxy) {
        let sorted = sortedPoints
        // 首次按下时命中半径 34pt 内最近的控制点
        if draggingID == nil {
            var nearestID: UUID?
            var bestDist = CGFloat(34)
            for pt in sorted {
                if let pos = proxy.position(for: (x: Double(pt.second), y: pt.temperature)) {
                    let dist = hypot(pos.x - location.x, pos.y - location.y)
                    if dist < bestDist {
                        bestDist = dist
                        nearestID = pt.id
                    }
                }
            }
            guard let hitID = nearestID else { return }
            selectedID = hitID
            draggingID = hitID
            pushUndo()
        }

        guard let activeID = draggingID,
              let sortedIdx = sorted.firstIndex(where: { $0.id == activeID }),
              let raw: (Double, Double) = proxy.value(at: location) else { return }

        let snappedTemp = CurveEditorEngine.clampEditorTemp((raw.1 * 2).rounded() / 2)
        var snappedSec = sorted[sortedIdx].second
        if sortedIdx > 0 {
            let minSec = sorted[sortedIdx - 1].second + CurveEditorEngine.minNodeGapSeconds
            let maxSec = sortedIdx < sorted.count - 1
                ? sorted[sortedIdx + 1].second - CurveEditorEngine.minNodeGapSeconds
                : CurveEditorEngine.maxDurationSeconds
            let rounded = Int((raw.0 / 5.0).rounded()) * 5
            snappedSec = min(maxSec, max(minSec, rounded))
        }

        if let idx = points.firstIndex(where: { $0.id == activeID }) {
            points[idx].second = snappedSec
            points[idx].temperature = snappedTemp
            hasChanges = true
        }
    }

    private func handleDoubleTap(location: CGPoint, plotRect: CGRect, proxy: ChartProxy) {
        guard let raw: (Double, Double) = proxy.value(at: location) else { return }
        let sec = min(CurveEditorEngine.maxDurationSeconds, max(15, Int((raw.0 / 5.0).rounded()) * 5))
        guard !sortedPoints.contains(where: { abs($0.second - sec) < CurveEditorEngine.minNodeGapSeconds }) else { return }
        let temp = CurveEditorEngine.clampEditorTemp((raw.1 * 2).rounded() / 2)
        pushUndo()
        let created = RoastCurve.ControlPoint(second: sec, temperature: temp)
        points.append(created)
        selectedID = created.id
        hasChanges = true
        refreshExportURL()
        showToast("已添加节点 \(Format.clock(sec)) · \(Format.temp(temp))℃")
    }

    // MARK: - 同步 15s 预测 RoR 副图

    private func rorChart(ror: [(second: Int, ror: Double)],
                          metrics: CurveEditorEngine.Metrics,
                          isCompactHeight: Bool) -> some View {
        let values = ror.map(\.ror)
        let lo = min(0, ((values.min() ?? 0) / 5).rounded(.down) * 5)
        let hi = max(25, (((values.max() ?? 20) + 3) / 5).rounded(.up) * 5)
        let mid = ((lo + hi) / 2).rounded()
        let displayRoR = stridePoints(ror, step: 2)

        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                HStack(spacing: 5) {
                    Circle().fill(Theme.fg).frame(width: 5, height: 5)
                    Text("预测 RoR（15s 回归 · ℃/min）")
                        .font(Theme.text(10))
                        .foregroundStyle(Theme.fg2)
                }
                Spacer()
                if let avg = metrics.devRoRAvg, let minVal = metrics.devRoRMin {
                    Text(String(format: "后段均 %.1f · 最低 %.1f%@",
                                avg, minVal, metrics.hasStallRisk ? "（失速风险）" : ""))
                        .font(Theme.number(10, .medium))
                        .foregroundStyle(metrics.hasStallRisk ? Theme.red : Theme.fg2)
                }
            }

            Chart {
                RuleMark(y: .value("零线", 0.0))
                    .foregroundStyle(Theme.red.opacity(0.38))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                ForEach(displayRoR, id: \.second) { pt in
                    LineMark(
                        x: .value("时间", Double(pt.second)),
                        y: .value("RoR", pt.ror)
                    )
                    .foregroundStyle(Theme.fg)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                }

                // 标红失速风险点
                ForEach(displayRoR.filter { $0.second >= CurveEditorEngine.stallIgnoreBeforeSecond && $0.ror <= CurveEditorEngine.stallRoRThreshold }, id: \.second) { pt in
                    PointMark(
                        x: .value("时间", Double(pt.second)),
                        y: .value("RoR", pt.ror)
                    )
                    .foregroundStyle(Theme.red)
                    .symbolSize(14)
                }
            }
            .chartXScale(domain: 0...Double(xMax))
            .chartYScale(domain: lo...hi)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [lo, mid, hi]) { value in
                    AxisGridLine().foregroundStyle(Theme.line)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("\(Int(v.rounded()))")
                                .font(Theme.number(9))
                                .foregroundStyle(Theme.fg3)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                }
            }
            .frame(height: isCompactHeight ? 48 : 68)
        }
    }

    // MARK: - 底部批处理工具条

    private func batchBar(sampleCount: Int) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    toolPill("整体 -1℃") { applyTransform { CurveEditorEngine.shiftTemperatures($0, delta: -1) } }
                    toolPill("整体 +1℃") { applyTransform { CurveEditorEngine.shiftTemperatures($0, delta: 1) } }
                    toolPill("发展 +15s") { applyTransform { CurveEditorEngine.stretchDevelopment($0, deltaSeconds: 15) } }
                    toolPill("平滑") { applyTransform { CurveEditorEngine.smooth($0) } }
                    toolPill("+ 加点") { insertMidpointNode() }
                    referencePickerMenu
                }
            }

            if let toastMessage {
                Text(toastMessage)
                    .font(Theme.text(10))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
            } else {
                Text("\(sampleCount) 秒")
                    .font(Theme.number(10))
                    .foregroundStyle(Theme.fg3)
                    .fixedSize()
            }
        }
    }

    private func toolPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.fg)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.fill))
        }
        .buttonStyle(PressFeedback())
    }

    private var referencePickerMenu: some View {
        Menu {
            if ghostTemperatures != nil {
                Button(showGhost ? "隐藏参考线" : "显示参考线") {
                    showGhost.toggle()
                }
            }
            if !roasts.roasts.isEmpty {
                Section("叠加历史记录作为参考") {
                    ForEach(roasts.roasts.prefix(8)) { rec in
                        Button(rec.beanName.isEmpty ? Format.dateTime(rec.startedAt) : rec.beanName) {
                            let c = RoastCurve.from(record: rec)
                            ghostTemperatures = c.temperatures
                            ghostName = rec.beanName.isEmpty ? "历史记录" : rec.beanName
                            showGhost = true
                        }
                    }
                }
            }
            if !curves.curves.isEmpty {
                Section("叠加已有曲线作为参考") {
                    ForEach(curves.curves.prefix(8)) { curve in
                        Button(curve.name) {
                            ghostTemperatures = curve.temperatures
                            ghostName = curve.name
                            showGhost = true
                        }
                    }
                }
            }
            Section("重置为本机标定模板") {
                ForEach(CurveEditorEngine.Template.allCases) { tpl in
                    Button(tpl.title) {
                        pushUndo()
                        points = tpl.controlPoints
                        selectedID = points.first(where: { $0.markerLabel == "一爆" })?.id ?? points.last?.id
                        hasChanges = true
                        refreshExportURL()
                        showToast("已载入模板：\(tpl.title)")
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("参考/模板")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(Theme.text(11, .medium))
            .foregroundStyle(Theme.fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Theme.fill))
        }
    }

    // MARK: - 右侧贴边微调与节点清单栏

    private func rightRail(isCompactHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if isCompactHeight {
                HStack(spacing: 2) {
                    railTabButton("微调", target: .tune)
                    railTabButton("节点 (\(sortedPoints.count))", target: .list)
                }
                .padding(2)
                .background(Capsule().fill(Theme.fill))
            }

            if !isCompactHeight || railTab == .tune {
                selectedNodeInspector
            }

            if !isCompactHeight {
                Hairline()
            }

            if !isCompactHeight || railTab == .list {
                nodeListSection
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }

    private func railTabButton(_ title: String, target: RailTab) -> some View {
        let active = railTab == target
        return Button {
            railTab = target
        } label: {
            Text(title)
                .font(Theme.text(11, active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.bg : Theme.fg2)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Capsule().fill(active ? Theme.fg : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var selectedNodeInspector: some View {
        let sorted = sortedPoints
        let sel = selectedPoint
        let canDelete = sel != nil && sel?.second != 0 && sorted.count > 2
        let isStart = sel?.second == 0

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选中节点")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                Button("删除") {
                    deleteSelected()
                }
                .font(Theme.text(11, .medium))
                .foregroundStyle(canDelete ? Theme.red : Theme.fg3)
                .disabled(!canDelete)
                .buttonStyle(.plain)
            }

            // 时间微调
            HStack {
                Text("时间")
                    .font(Theme.text(11))
                    .foregroundStyle(Theme.fg3)
                Spacer()
                HStack(spacing: 8) {
                    miniStep("minus", enabled: !isStart) { adjustSelected(deltaSec: -5, deltaTemp: 0) }
                    Text(sel.map { Format.clock($0.second) } ?? "--")
                        .font(Theme.number(12, .semibold))
                        .foregroundStyle(Theme.fg)
                        .frame(width: 44)
                    miniStep("plus", enabled: !isStart) { adjustSelected(deltaSec: 5, deltaTemp: 0) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))

            // 温度微调
            HStack {
                Text("温度")
                    .font(Theme.text(11))
                    .foregroundStyle(Theme.fg3)
                Spacer()
                HStack(spacing: 8) {
                    miniStep("minus", enabled: sel != nil) { adjustSelected(deltaSec: 0, deltaTemp: -0.5) }
                    Text(sel.map { "\(Format.temp($0.temperature))℃" } ?? "--")
                        .font(Theme.number(12, .semibold))
                        .foregroundStyle(Theme.fg)
                        .frame(width: 54)
                    miniStep("plus", enabled: sel != nil) { adjustSelected(deltaSec: 0, deltaTemp: 0.5) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))

            // 节点事件绑定标签
            WrapLayout(spacing: 5) {
                markerChip(nil, title: "无标记", selected: sel?.markerLabel == nil)
                ForEach(CurveEditorEngine.markerLabels, id: \.self) { label in
                    markerChip(label, title: label, selected: sel?.markerLabel == label)
                }
            }
        }
    }

    private func miniStep(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.fg)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.panel))
        }
        .buttonStyle(PressFeedback())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private func markerChip(_ label: String?, title: String, selected: Bool) -> some View {
        Button {
            setMarker(label)
        } label: {
            Text(title)
                .font(Theme.text(11, selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.bg : Theme.fg2)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(selected ? Theme.fg : Theme.fill))
        }
        .buttonStyle(.plain)
    }

    private var nodeListSection: some View {
        let sorted = sortedPoints
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("关键节点")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                Text("\(sorted.count) 个")
                    .font(Theme.number(11))
                    .foregroundStyle(Theme.fg3)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(sorted) { pt in
                        let isSel = pt.id == selectedID
                        Button {
                            selectedID = pt.id
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(isSel ? Theme.accent : Theme.fg3.opacity(0.6))
                                    .frame(width: 5, height: 5)
                                Text(Format.clock(pt.second))
                                    .font(Theme.number(12, .medium))
                                    .foregroundStyle(Theme.fg)
                                if let label = pt.markerLabel {
                                    Text(label)
                                        .font(Theme.text(9, .semibold))
                                        .foregroundStyle(Theme.bg)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Theme.fg))
                                }
                                Spacer()
                                Text("\(Format.temp(pt.temperature))℃")
                                    .font(Theme.number(12, isSel ? .semibold : .regular))
                                    .foregroundStyle(isSel ? Theme.accent : Theme.fg2)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isSel ? Theme.fill : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - 编辑动作

    private func pushUndo() {
        undoStack.append(points)
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        points = previous
        if !points.contains(where: { $0.id == selectedID }) {
            selectedID = sortedPoints.last?.id
        }
        hasChanges = true
        refreshExportURL()
    }

    private func applyTransform(_ transform: ([RoastCurve.ControlPoint]) -> [RoastCurve.ControlPoint]) {
        pushUndo()
        points = transform(points)
        hasChanges = true
        refreshExportURL()
    }

    private func adjustSelected(deltaSec: Int, deltaTemp: Double) {
        let sorted = sortedPoints
        guard let activeID = selectedID,
              let sortedIdx = sorted.firstIndex(where: { $0.id == activeID }),
              let rawIdx = points.firstIndex(where: { $0.id == activeID }) else { return }
        pushUndo()
        if deltaSec != 0, sortedIdx > 0 {
            let minSec = sorted[sortedIdx - 1].second + CurveEditorEngine.minNodeGapSeconds
            let maxSec = sortedIdx < sorted.count - 1
                ? sorted[sortedIdx + 1].second - CurveEditorEngine.minNodeGapSeconds
                : CurveEditorEngine.maxDurationSeconds
            points[rawIdx].second = min(maxSec, max(minSec, points[rawIdx].second + deltaSec))
        }
        if deltaTemp != 0 {
            points[rawIdx].temperature = CurveEditorEngine.clampEditorTemp(((points[rawIdx].temperature + deltaTemp) * 10).rounded() / 10)
        }
        hasChanges = true
        refreshExportURL()
    }

    private func setMarker(_ label: String?) {
        guard let activeID = selectedID,
              let rawIdx = points.firstIndex(where: { $0.id == activeID }) else { return }
        pushUndo()
        if let label {
            for idx in points.indices where points[idx].markerLabel == label {
                points[idx].markerLabel = nil
            }
        }
        points[rawIdx].markerLabel = label
        hasChanges = true
        refreshExportURL()
    }

    private func deleteSelected() {
        let sorted = sortedPoints
        guard let sel = selectedPoint, sel.second != 0, sorted.count > 2 else { return }
        pushUndo()
        points.removeAll { $0.id == sel.id }
        selectedID = sortedPoints.last?.id
        hasChanges = true
        refreshExportURL()
    }

    private func insertMidpointNode() {
        let sorted = sortedPoints
        guard sorted.count >= 2 else { return }
        // 优先在选中点之后一段插点，否则找时间间隔最大的段插点
        var insertAfter = 0
        if let activeID = selectedID,
           let idx = sorted.firstIndex(where: { $0.id == activeID }),
           idx < sorted.count - 1,
           sorted[idx + 1].second - sorted[idx].second >= CurveEditorEngine.minNodeGapSeconds * 2 {
            insertAfter = idx
        } else {
            var bestSpan = 0
            for i in 0..<(sorted.count - 1) {
                let span = sorted[i + 1].second - sorted[i].second
                if span > bestSpan {
                    bestSpan = span
                    insertAfter = i
                }
            }
            guard bestSpan >= CurveEditorEngine.minNodeGapSeconds * 2 else {
                showToast("节点间隔已很密")
                return
            }
        }
        let midSec = ((sorted[insertAfter].second + sorted[insertAfter + 1].second) / 2 / 5) * 5
        let temps = sampledTemps
        let temp = midSec < temps.count ? temps[midSec] : (sorted[insertAfter].temperature + sorted[insertAfter + 1].temperature) / 2
        pushUndo()
        let created = RoastCurve.ControlPoint(second: midSec, temperature: ((temp * 2).rounded() / 2))
        points.append(created)
        selectedID = created.id
        hasChanges = true
        refreshExportURL()
        showToast("已插入节点 \(Format.clock(midSec))")
    }

    private func buildCurrentCurve(asCopy: Bool) -> RoastCurve {
        let id = (asCopy ? nil : session.editingCurveID) ?? UUID()
        let finalName = asCopy ? "\(name.trimmingCharacters(in: .whitespacesAndNewlines))（副本）" : name
        return CurveEditorEngine.buildCurve(
            id: id,
            name: finalName,
            beanName: beanName,
            note: note,
            controlPoints: sortedPoints,
            interpolation: interpolation
        )
    }

    private func commitSave(asCopy: Bool) {
        let built = buildCurrentCurve(asCopy: asCopy)
        curves.upsert(built)
        if !asCopy, central.followState != .active {
            central.selectedCurve = built
        }
        onSaved?(built)
        dismiss()
    }

    private func refreshExportURL() {
        let preview = buildCurrentCurve(asCopy: false)
        exportURL = try? curves.exportURL(for: preview)
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if toastMessage == text { toastMessage = nil }
        }
    }

    // MARK: - 绘图抽稀（保持拖动 60-120fps 顺滑）

    private struct ChartPoint {
        let second: Int
        let temp: Double
    }

    private func downsampledCurve(_ temps: [Double], step: Int) -> [ChartPoint] {
        guard !temps.isEmpty else { return [] }
        var out: [ChartPoint] = []
        out.reserveCapacity(temps.count / max(1, step) + 2)
        for sec in stride(from: 0, to: temps.count, by: max(1, step)) {
            out.append(ChartPoint(second: sec, temp: temps[sec]))
        }
        if let last = out.last, last.second != temps.count - 1 {
            out.append(ChartPoint(second: temps.count - 1, temp: temps[temps.count - 1]))
        }
        return out
    }

    private func stridePoints(_ items: [(second: Int, ror: Double)], step: Int) -> [(second: Int, ror: Double)] {
        guard !items.isEmpty else { return [] }
        var out: [(second: Int, ror: Double)] = []
        out.reserveCapacity(items.count / max(1, step) + 2)
        for idx in stride(from: 0, to: items.count, by: max(1, step)) {
            out.append(items[idx])
        }
        if let last = items.last, out.last?.second != last.second {
            out.append(last)
        }
        return out
    }
}
