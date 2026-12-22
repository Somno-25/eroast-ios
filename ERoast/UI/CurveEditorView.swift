import Charts
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

private extension UTType {
    static let eroastAlog = UTType(exportedAs: "com.somno25.alog", conformingTo: .json)
}

/// 按需懒生成 `.alog` 分享项：仅在用户点击「导出」触发系统分享时才序列化与写临时文件，编辑拖拽期间零磁盘 I/O。
private struct LazyAlogExport: Transferable {
    let filename: String
    let curve: RoastCurve

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .eroastAlog) { item in
            let data = try AlogWriter.data(for: item.curve)
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ERoastExport-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(item.filename)
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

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
/// - 刻意不订阅高频蓝牙 `ERoastCentral` 发布者，仅在保存时读取 `ERoastCentral.shared`，
///   彻底避免蓝牙每秒轮询触发整页重绘导致弹窗滚动闪回顶部或拖拽掉帧；
/// - 支持时间/温度直接键入、加减按钮长按连续加速调节、横屏三标签参考/模板选择器。
struct CurveEditorView: View {
    @EnvironmentObject var curves: CurveStore
    @EnvironmentObject var roasts: RoastStore
    @Environment(\.dismiss) private var dismiss

    let session: CurveEditorSession
    /// 保存完成回调（返回已保存曲线）
    var onSaved: ((RoastCurve) -> Void)?
    /// 由原生横屏模态呈递器注入的平滑退场回调；未注入时回退 SwiftUI dismiss
    var onRequestDismiss: (() -> Void)? = nil

    @State private var name: String
    @State private var beanName: String
    @State private var note: String
    @State private var points: [RoastCurve.ControlPoint]
    @State private var interpolation: RoastCurve.Interpolation
    @State private var selectedID: UUID?
    @State private var activeDrag: ActiveDrag?
    @State private var undoStack: [[RoastCurve.ControlPoint]] = []
    @State private var hasChanges = false

    @State private var showGhost = true
    @State private var ghostName: String?
    @State private var ghostTemperatures: [Double]?
    @State private var railCollapsed = false
    @State private var railTab: RailTab = .tune

    @State private var showReferencePicker = false
    @State private var referenceTab: ReferenceTab = .records

    @State private var timeInputText = ""
    @State private var tempInputText = ""

    @State private var confirmDiscard = false
    @State private var confirmSaveCopy = false
    @State private var confirmSetAsTarget = false
    @State private var toastMessage: String?
    @State private var snapshot: EditorSnapshot

    @FocusState private var focusedField: EditorField?

    /// 缓存一次规范化 + PCHIP 采样 + 15s OLS RoR + 预测指标，避免单次 `body` 渲染重复重算 10+ 次。
    private struct EditorSnapshot {
        let sortedPoints: [RoastCurve.ControlPoint]
        let sampledTemps: [Double]
        let predictedRoR: [(second: Int, ror: Double)]
        let metrics: CurveEditorEngine.Metrics

        static func compute(points: [RoastCurve.ControlPoint],
                            interpolation: RoastCurve.Interpolation) -> EditorSnapshot {
            let sorted = CurveEditorEngine.normalized(points)
            let temps = CurveEditorEngine.sample(controlPoints: sorted, interpolation: interpolation)
            let ror = CurveEditorEngine.predictedRoR(from: temps)
            let metrics = CurveEditorEngine.metrics(controlPoints: sorted, temperatures: temps, ror: ror)
            return EditorSnapshot(sortedPoints: sorted, sampledTemps: temps, predictedRoR: ror, metrics: metrics)
        }
    }

    /// 正在进行的一次按住节点的手势
    private struct ActiveDrag {
        /// 用按下的位置区分不同手势：系统中途取消手势时不会回调 onEnded，下一次按下要能识别出是新手势
        let startLocation: CGPoint
        var node: CurveEditorEngine.NodeDrag
        /// 按下时的坐标比例，拖动途中坐标轴自动伸缩也不会反过来推着节点跑
        let secondsPerPoint: Double
        let degreesPerPoint: Double
        /// 第一次真正改动时才记一条撤销，只点选不产生空撤销
        var didRecordUndo = false
    }

    private enum RailTab {
        case tune
        case list
    }

    private enum ReferenceTab: String, CaseIterable {
        case records = "历史记录"
        case curves = "已有曲线"
        case templates = "本机模板"
    }

    private enum EditorField: Hashable {
        case name
        case nodeTime
        case nodeTemp
    }

    init(session: CurveEditorSession,
         onSaved: ((RoastCurve) -> Void)? = nil,
         onRequestDismiss: (() -> Void)? = nil) {
        self.session = session
        self.onSaved = onSaved
        self.onRequestDismiss = onRequestDismiss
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
        _snapshot = State(initialValue: EditorSnapshot.compute(points: normalized, interpolation: session.initialInterpolation))
    }

    // MARK: - 派生采样与统计（O(1) 读取缓存快照）

    private var sortedPoints: [RoastCurve.ControlPoint] { snapshot.sortedPoints }
    private var sampledTemps: [Double] { snapshot.sampledTemps }
    private var predictedRoR: [(second: Int, ror: Double)] { snapshot.predictedRoR }
    private var metrics: CurveEditorEngine.Metrics { snapshot.metrics }

    private func refreshSnapshot() {
        snapshot = EditorSnapshot.compute(points: points, interpolation: interpolation)
    }

    private var lazyExportItem: LazyAlogExport {
        let curve = buildCurrentCurve(asCopy: false)
        let rawName = curve.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n")
        let cleaned = rawName
            .components(separatedBy: invalidChars)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let filename = "\(cleaned.isEmpty ? "目标曲线" : cleaned).alog"
        return LazyAlogExport(filename: filename, curve: curve)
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

    private func isEditingActiveFollowCurve() -> Bool {
        guard let editingID = session.editingCurveID else { return false }
        let central = ERoastCentral.shared
        return central.followState == .active && central.selectedCurve?.id == editingID
    }

    var body: some View {
        GeometryReader { geo in
            // 用短边判定紧凑态：iPhone 无论横竖恒为 true、iPad/Mac 恒为 false，彻底杜绝旋转中途拆建右侧栏产生重影
            let isCompactHeight = min(geo.size.width, geo.size.height) < 480
            let isLandscape = geo.size.width > geo.size.height
            // 仅在 iPhone 强制竖转横的瞬间隐藏过渡，绝不遮蔽 iPad 竖屏/分屏或 macOS 窄窗
            let hideWhilePhoneRotates: Bool = {
                #if os(iOS)
                return UIDevice.current.userInterfaceIdiom == .phone && !isLandscape
                #else
                return false
                #endif
            }()

            ZStack {
                Theme.bg.ignoresSafeArea()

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
                                .frame(width: isCompactHeight ? 252 : 280)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .opacity(hideWhilePhoneRotates ? 0 : 1)

                // 独立的横屏参考/模板浮层选择器：不依赖系统 UIMenu，彻底杜绝滚动闪回顶部
                if showReferencePicker {
                    referencePickerOverlay(canvasSize: geo.size)
                }
            }
            .animation(.easeOut(duration: 0.16), value: showReferencePicker)
        }
        .erIgnoreKeyboardBottom()
        .tint(Theme.fg)
        .erKeyboardDoneToolbar {
            commitAndDismissKeyboard()
        }
        .onAppear {
            syncNodeInputFields()
        }
        .onChange(of: selectedID) { _, _ in
            syncNodeInputFields()
        }
        .onChange(of: focusedField) { oldField, newField in
            if oldField == .nodeTime { commitTimeInput() }
            if oldField == .nodeTemp { commitTempInput() }
            if newField == .nodeTime {
                timeInputText = selectedPoint.map { Format.clock($0.second) } ?? ""
            } else if newField == .nodeTemp {
                tempInputText = selectedPoint.map { Format.temp($0.temperature) } ?? ""
            }
        }
        .confirmationDialog("放弃尚未保存的曲线修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { closeEditor() }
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

    private func commitAndDismissKeyboard() {
        if focusedField == .nodeTime { commitTimeInput() }
        if focusedField == .nodeTemp { commitTempInput() }
        focusedField = nil
        #if os(iOS)
        OrientationManager.shared.dismissKeyboard()
        #endif
    }

    private func syncNodeInputFields() {
        if focusedField != .nodeTime {
            timeInputText = selectedPoint.map { Format.clock($0.second) } ?? "--"
        }
        if focusedField != .nodeTemp {
            tempInputText = selectedPoint.map { "\(Format.temp($0.temperature))℃" } ?? "--"
        }
    }

    private func closeEditor() {
        commitAndDismissKeyboard()
        if let onRequestDismiss {
            onRequestDismiss()
        } else {
            dismiss()
        }
    }

    // MARK: - 顶部单行栏

    private func topBar(isCompactHeight: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                commitAndDismissKeyboard()
                if hasChanges {
                    confirmDiscard = true
                } else {
                    closeEditor()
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
            .fixedSize()

            Rectangle()
                .fill(Theme.line2)
                .frame(width: 0.5, height: 16)

            HStack(spacing: 6) {
                TextField("曲线名称", text: $name)
                    .textFieldStyle(.plain)
                    .font(Theme.text(14, .semibold))
                    .foregroundStyle(Theme.fg)
                    .focused($focusedField, equals: .name)
                    .submitLabel(.done)
                    .onSubmit { commitAndDismissKeyboard() }
                    .onChange(of: name) { _, _ in hasChanges = true }
                    .frame(minWidth: 120, maxWidth: 260)

                if focusedField != nil {
                    Button("完成") {
                        commitAndDismissKeyboard()
                    }
                    .font(Theme.text(11, .semibold))
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.fg))
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }

            Spacer(minLength: 8)

            if metrics.hasStallRisk {
                Text("失速风险")
                    .font(Theme.text(11, .semibold))
                    .foregroundStyle(Theme.red)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Theme.red.opacity(0.12)))
                    .fixedSize()
            }

            Button {
                commitAndDismissKeyboard()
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
            .keyboardShortcut("z", modifiers: .command)
            .accessibilityLabel("撤销")

            Button {
                commitAndDismissKeyboard()
                withAnimation(.easeInOut(duration: 0.18)) {
                    railCollapsed.toggle()
                }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(railCollapsed ? Theme.fg2 : Theme.fg)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.fill))
            }
            .buttonStyle(.plain)

            let exportItem = lazyExportItem
            ShareLink(item: exportItem, preview: SharePreview(exportItem.filename)) {
                Text("导出")
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.fg)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Theme.fill))
            }
            .buttonStyle(.plain)
            .fixedSize()

            Button {
                commitAndDismissKeyboard()
                if isEditingActiveFollowCurve() {
                    confirmSaveCopy = true
                } else if needsTargetChoice() {
                    confirmSetAsTarget = true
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
            .fixedSize()
            .keyboardShortcut("s", modifiers: .command)
            .confirmationDialog("保存「\(displayName)」", isPresented: $confirmSetAsTarget, titleVisibility: .visible) {
                Button("仅保存") { commitSave(asCopy: false) }
                Button("保存并设为目标曲线") { commitSave(asCopy: false, setAsTarget: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text(targetChoiceMessage)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: isCompactHeight ? 40 : 46)
        .background(Theme.panel)
    }

    // MARK: - 左侧全幅双画布

    private func canvasArea(isCompactHeight: Bool) -> some View {
        let temps = sampledTemps
        let ror = predictedRoR
        let m = metrics
        return VStack(spacing: isCompactHeight ? 6 : 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Capsule().fill(Theme.accent).frame(width: 12, height: 2.5)
                    Text("目标豆温")
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg)
                }
                .fixedSize()

                if ghostTemperatures != nil {
                    Button {
                        commitAndDismissKeyboard()
                        showGhost.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Rectangle()
                                .stroke(style: StrokeStyle(lineWidth: 1.4, dash: [3, 2]))
                                .foregroundStyle(showGhost ? Theme.fg2 : Theme.fg3)
                                .frame(width: 11, height: 1)
                            Text("参考:\(ghostName ?? "原曲线")")
                                .font(Theme.text(11))
                                .foregroundStyle(showGhost ? Theme.fg2 : Theme.fg3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: 120, alignment: .leading)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(showGhost ? Theme.fill : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(0)
                }

                Button {
                    commitAndDismissKeyboard()
                    interpolation = (interpolation == .monotoneCubic) ? .linear : .monotoneCubic
                    hasChanges = true
                    refreshSnapshot()
                } label: {
                    Text(interpolation.label)
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(1)

                Spacer(minLength: 6)

                Text(selectedReadout(ror: ror))
                    .font(Theme.number(11, .medium))
                    .foregroundStyle(Theme.fg2)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
            }
            .padding(.horizontal, 4)

            temperatureChart(temps: temps, metrics: m)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.panel)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                )

            rorChart(ror: ror, metrics: m, isCompactHeight: isCompactHeight)
                .padding(.horizontal, 8)
                .padding(.vertical, isCompactHeight ? 5 : 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.panel)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                )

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
        let displayGhost = showGhost ? downsampledCurve(ghostTemperatures ?? [], step: 2) : []
        let pts = sortedPoints

        return Chart {
            ForEach(metrics.stallRanges, id: \.lowerBound) { range in
                RectangleMark(
                    xStart: .value("开始", Double(range.lowerBound)),
                    xEnd: .value("结束", Double(range.upperBound)),
                    yStart: .value("底", yMin),
                    yEnd: .value("顶", yMax)
                )
                .foregroundStyle(Theme.red.opacity(0.08))
            }

            ForEach(displayMain, id: \.second) { pt in
                LineMark(
                    x: .value("时间", Double(pt.second)),
                    y: .value("温度", pt.temp)
                )
                .foregroundStyle(Theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.3))
            }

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
                        // 用原生 Path 直接按 ChartProxy 坐标绘制参考幽灵虚线，彻底规避 iOS 26 Swift Charts 动态双系列丢渲染
                        if displayGhost.count >= 2 {
                            Path { path in
                                var started = false
                                for pt in displayGhost {
                                    if let pos = proxy.position(for: (x: Double(pt.second), y: pt.temp)) {
                                        let cgPt = CGPoint(x: plotRect.minX + pos.x, y: plotRect.minY + pos.y)
                                        if !started {
                                            path.move(to: cgPt)
                                            started = true
                                        } else {
                                            path.addLine(to: cgPt)
                                        }
                                    }
                                }
                            }
                            .stroke(Theme.fg2.opacity(0.78), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [5, 4]))
                            .clipShape(Rectangle().path(in: plotRect))
                            .allowsHitTesting(false)

                            if let lastGhost = displayGhost.last,
                               let pos = proxy.position(for: (x: Double(lastGhost.second), y: lastGhost.temp)) {
                                Circle()
                                    .stroke(Theme.fg2.opacity(0.85), lineWidth: 1.5)
                                    .background(Circle().fill(Theme.panel))
                                    .frame(width: 6, height: 6)
                                    .position(x: plotRect.minX + pos.x, y: plotRect.minY + pos.y)
                                    .allowsHitTesting(false)
                            }
                        }

                        ForEach(pts) { pt in
                            if let pos = proxy.position(for: (x: Double(pt.second), y: pt.temperature)) {
                                let cx = plotRect.minX + pos.x
                                let cy = plotRect.minY + pos.y
                                let isSel = pt.id == selectedID

                                if let label = pt.markerLabel {
                                    let nearTop = cy - plotRect.minY < 32
                                    let lx = min(plotRect.maxX - 28, max(plotRect.minX + 26, cx - 18))
                                    let ly = nearTop ? min(plotRect.maxY - 14, cy + 24) : max(plotRect.minY + 12, cy - 24)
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

                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: plotRect.width, height: plotRect.height)
                            .position(x: plotRect.midX, y: plotRect.midY)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        if focusedField != nil { commitAndDismissKeyboard() }
                                        handleDrag(value, proxy: proxy)
                                    }
                                    .onEnded { value in
                                        // 松手位置可能比最后一次 onChanged 更远，补上最后一段
                                        if activeDrag != nil { handleDrag(value, proxy: proxy) }
                                        activeDrag = nil
                                    }
                            )
                            .simultaneousGesture(
                                SpatialTapGesture(count: 2)
                                    .onEnded { value in
                                        if focusedField != nil { commitAndDismissKeyboard() }
                                        handleDoubleTap(location: value.location, plotRect: plotRect, proxy: proxy)
                                    }
                            )
                    }
                }
            }
        }
    }

    /// 按下时选中 34 pt 内最近的节点；移动超过阈值才拖动，且只按相对位移移动。
    private func handleDrag(_ value: DragGesture.Value, proxy: ChartProxy) {
        if activeDrag?.startLocation != value.startLocation {
            activeDrag = beginDrag(at: value.startLocation, proxy: proxy)
        }
        guard var drag = activeDrag else { return }
        let target = drag.node.update(dx: Double(value.translation.width),
                                      dy: Double(value.translation.height),
                                      secondsPerPoint: drag.secondsPerPoint,
                                      degreesPerPoint: drag.degreesPerPoint)
        activeDrag = drag
        guard let target else { return }

        let sorted = sortedPoints
        guard let sortedIdx = sorted.firstIndex(where: { $0.id == drag.node.nodeID }),
              let idx = points.firstIndex(where: { $0.id == drag.node.nodeID }) else { return }

        var nextSecond = sorted[sortedIdx].second
        if sortedIdx > 0 {
            let minSec = sorted[sortedIdx - 1].second + CurveEditorEngine.minNodeGapSeconds
            let maxSec = sortedIdx < sorted.count - 1
                ? sorted[sortedIdx + 1].second - CurveEditorEngine.minNodeGapSeconds
                : CurveEditorEngine.maxDurationSeconds
            nextSecond = min(maxSec, max(minSec, target.second))
        }
        guard points[idx].second != nextSecond
                || abs(points[idx].temperature - target.temperature) >= 0.05 else { return }

        if !drag.didRecordUndo {
            pushUndo()
            drag.didRecordUndo = true
            activeDrag = drag
        }
        points[idx].second = nextSecond
        points[idx].temperature = target.temperature
        hasChanges = true
        refreshSnapshot()
        syncNodeInputFields()
    }

    private func beginDrag(at location: CGPoint, proxy: ChartProxy) -> ActiveDrag? {
        var nearest: RoastCurve.ControlPoint?
        var bestDist = CGFloat(34)
        for pt in sortedPoints {
            if let pos = proxy.position(for: (x: Double(pt.second), y: pt.temperature)) {
                let dist = hypot(pos.x - location.x, pos.y - location.y)
                if dist < bestDist {
                    bestDist = dist
                    nearest = pt
                }
            }
        }
        guard let nearest else { return nil }
        selectedID = nearest.id

        let size = proxy.plotSize
        guard size.width > 0, size.height > 0 else { return nil }
        return ActiveDrag(
            startLocation: location,
            node: CurveEditorEngine.NodeDrag(nodeID: nearest.id,
                                             startSecond: nearest.second,
                                             startTemperature: nearest.temperature),
            secondsPerPoint: Double(xMax) / Double(size.width),
            degreesPerPoint: (yMax - yMin) / Double(size.height)
        )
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
        refreshSnapshot()
        syncNodeInputFields()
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

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle().fill(Theme.fg).frame(width: 5, height: 5)
                    Text("预测 RoR（15s 回归 · ℃/min）")
                        .font(Theme.text(10))
                        .foregroundStyle(Theme.fg2)
                }
                Spacer(minLength: 8)
                if let avg = metrics.devRoRAvg, let minVal = metrics.devRoRMin {
                    Text(String(format: "后段均 %.1f · 最低 %.1f%@",
                                avg, minVal, metrics.hasStallRisk ? "（失速风险）" : ""))
                        .font(Theme.number(10, .medium))
                        .foregroundStyle(metrics.hasStallRisk ? Theme.red : Theme.fg2)
                        .padding(.trailing, 4)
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
            .padding(.top, 2)
            .frame(height: isCompactHeight ? 46 : 66)
        }
    }

    // MARK: - 底部批处理工具条 + 稳定的横屏参考/模板浮层选择器

    private func batchBar(sampleCount: Int) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    toolPill("整体 -1℃") { applyTransform { CurveEditorEngine.shiftTemperatures($0, delta: -1) } }
                    toolPill("整体 +1℃") { applyTransform { CurveEditorEngine.shiftTemperatures($0, delta: 1) } }
                    toolPill("发展 +15s") { applyTransform { CurveEditorEngine.stretchDevelopment($0, deltaSeconds: 15) } }
                    toolPill("平滑") { applyTransform { CurveEditorEngine.smooth($0) } }
                    toolPill("+ 加点") { insertMidpointNode() }
                    Button {
                        commitAndDismissKeyboard()
                        if roasts.roasts.isEmpty && !curves.curves.isEmpty {
                            referenceTab = .curves
                        } else if roasts.roasts.isEmpty {
                            referenceTab = .templates
                        }
                        showReferencePicker = true
                    } label: {
                        HStack(spacing: 3) {
                            Text("参考/模板")
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.fill))
                    }
                    .buttonStyle(PressFeedback())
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
        Button {
            commitAndDismissKeyboard()
            action()
        } label: {
            Text(title)
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.fg)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.fill))
        }
        .buttonStyle(PressFeedback())
    }

    /// 独立浮层选择器：按「历史记录 / 已有曲线 / 本机模板」分三栏，自带原生 ScrollView，
    /// 不受蓝牙遥测刷新影响，绝不会在滚动到底部时闪回顶部。
    private func referencePickerOverlay(canvasSize: CGSize) -> some View {
        let cardWidth = min(canvasSize.width - 48, 480)
        let cardHeight = min(canvasSize.height - 32, 320)

        return ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { showReferencePicker = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("参考线与本机模板")
                        .font(Theme.text(14, .semibold))
                        .foregroundStyle(Theme.fg)
                    Spacer()
                    if ghostTemperatures != nil {
                        Button(showGhost ? "隐藏当前参考线" : "显示参考线") {
                            showGhost.toggle()
                            showReferencePicker = false
                        }
                        .font(Theme.text(11, .medium))
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.fill))
                        .buttonStyle(.plain)
                    }
                    Button {
                        showReferencePicker = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.fg2)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Theme.fill))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                HStack(spacing: 4) {
                    ForEach(ReferenceTab.allCases, id: \.self) { tab in
                        let active = referenceTab == tab
                        Button {
                            referenceTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(Theme.text(12, active ? .semibold : .medium))
                                .foregroundStyle(active ? Theme.bg : Theme.fg2)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(active ? Theme.fg : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.fill))
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                Hairline()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        switch referenceTab {
                        case .records:
                            if roasts.roasts.isEmpty {
                                emptyPickerHint("还没有历史烘豆记录")
                            } else {
                                ForEach(roasts.roasts) { rec in
                                    pickerRow(
                                        title: rec.beanName.isEmpty ? "未命名锅次" : rec.beanName,
                                        subtitle: "\(Format.dateTime(rec.startedAt)) · \(Format.clock(rec.durationSeconds)) · 出豆 \(Format.temp(rec.dropTemperature))℃",
                                        actionLabel: "设为参考"
                                    ) {
                                        let c = RoastCurve.from(record: rec)
                                        ghostTemperatures = c.temperatures
                                        ghostName = rec.beanName.isEmpty ? "历史记录" : rec.beanName
                                        showGhost = true
                                        showReferencePicker = false
                                        showToast("已叠加参考：\(ghostName ?? "")")
                                    }
                                    Hairline().padding(.leading, 16)
                                }
                            }
                        case .curves:
                            if curves.curves.isEmpty {
                                emptyPickerHint("曲线库为空")
                            } else {
                                ForEach(curves.curves) { curve in
                                    pickerRow(
                                        title: curve.name,
                                        subtitle: "\(Format.clock(curve.durationSeconds)) · \(curve.temperatures.count) 秒",
                                        actionLabel: "设为参考"
                                    ) {
                                        ghostTemperatures = curve.temperatures
                                        ghostName = curve.name
                                        showGhost = true
                                        showReferencePicker = false
                                        showToast("已叠加参考：\(curve.name)")
                                    }
                                    Hairline().padding(.leading, 16)
                                }
                            }
                        case .templates:
                            ForEach(CurveEditorEngine.Template.allCases) { tpl in
                                pickerRow(
                                    title: tpl.title,
                                    subtitle: tpl.subtitle,
                                    actionLabel: "载入模板"
                                ) {
                                    pushUndo()
                                    points = tpl.controlPoints
                                    selectedID = points.first(where: { $0.markerLabel == "一爆" })?.id ?? points.last?.id
                                    hasChanges = true
                                    refreshSnapshot()
                                    syncNodeInputFields()
                                    showReferencePicker = false
                                    showToast("已载入模板：\(tpl.title)")
                                }
                                Hairline().padding(.leading, 16)
                            }
                        }
                    }
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.panel)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line2, lineWidth: 0.5))
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func emptyPickerHint(_ text: String) -> some View {
        Text(text)
            .font(Theme.text(12))
            .foregroundStyle(Theme.fg3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
    }

    private func pickerRow(title: String, subtitle: String, actionLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Theme.number(11))
                        .foregroundStyle(Theme.fg3)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(actionLabel)
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(Theme.fg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.fill))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 右侧贴边微调（支持直接输入 + 长按连续调节）、节点清单与底部 2×2 预测指标卡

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
                if isCompactHeight {
                    Spacer(minLength: 4)
                    Hairline()
                    metricsGridCard
                }
            }

            if !isCompactHeight {
                Hairline()
                nodeListSection
                Hairline()
                metricsGridCard
            } else if railTab == .list {
                nodeListSection
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
        .contentShape(Rectangle())
        .onTapGesture {
            if focusedField != nil { commitAndDismissKeyboard() }
        }
    }

    private func railTabButton(_ title: String, target: RailTab) -> some View {
        let active = railTab == target
        return Button {
            commitAndDismissKeyboard()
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
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选中节点")
                    .font(Theme.text(12, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                Button("删除") {
                    commitAndDismissKeyboard()
                    deleteSelected()
                }
                .font(Theme.text(11, .medium))
                .foregroundStyle(canDelete ? Theme.red : Theme.fg3)
                .disabled(!canDelete)
                .buttonStyle(.plain)
            }

            VStack(spacing: 6) {
                // 时间：支持直接输入 m:ss 或纯秒数 + 长按加减连续步进
                HStack(spacing: 8) {
                    Text("时间")
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                    Spacer(minLength: 4)
                    RepeatableStepButton(symbol: "minus", enabled: !isStart) { isFirst in
                        if focusedField != nil { commitAndDismissKeyboard() }
                        adjustSelected(deltaSec: -5, deltaTemp: 0, recordUndo: isFirst)
                    }
                    TextField("分:秒", text: $timeInputText)
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .nodeTime)
                        .disabled(isStart || sel == nil)
                        .erKeyboardNumbersAndPunctuation()
                        .submitLabel(.done)
                        .onSubmit { commitAndDismissKeyboard() }
                        .multilineTextAlignment(.center)
                        .font(Theme.number(12, .semibold))
                        .foregroundStyle(isStart ? Theme.fg3 : Theme.fg)
                        .frame(width: 64, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(focusedField == .nodeTime ? Theme.panel : Color.clear)
                        )
                    RepeatableStepButton(symbol: "plus", enabled: !isStart) { isFirst in
                        if focusedField != nil { commitAndDismissKeyboard() }
                        adjustSelected(deltaSec: 5, deltaTemp: 0, recordUndo: isFirst)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))

                // 温度：支持直接输入小数温度 + 长按加减连续步进
                HStack(spacing: 8) {
                    Text("温度")
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                    Spacer(minLength: 4)
                    RepeatableStepButton(symbol: "minus", enabled: sel != nil) { isFirst in
                        if focusedField != nil { commitAndDismissKeyboard() }
                        adjustSelected(deltaSec: 0, deltaTemp: -0.5, recordUndo: isFirst)
                    }
                    TextField("℃", text: $tempInputText)
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .nodeTemp)
                        .disabled(sel == nil)
                        .erKeyboardDecimal()
                        .submitLabel(.done)
                        .onSubmit { commitAndDismissKeyboard() }
                        .multilineTextAlignment(.center)
                        .font(Theme.number(12, .semibold))
                        .foregroundStyle(Theme.fg)
                        .frame(width: 64, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(focusedField == .nodeTemp ? Theme.panel : Color.clear)
                        )
                    RepeatableStepButton(symbol: "plus", enabled: sel != nil) { isFirst in
                        if focusedField != nil { commitAndDismissKeyboard() }
                        adjustSelected(deltaSec: 0, deltaTemp: 0.5, recordUndo: isFirst)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))
            }

            LazyVGrid(columns: columns, spacing: 6) {
                markerChip(nil, title: "无标记", selected: sel?.markerLabel == nil)
                ForEach(CurveEditorEngine.markerLabels, id: \.self) { label in
                    markerChip(label, title: label, selected: sel?.markerLabel == label)
                }
            }
        }
    }

    private func markerChip(_ label: String?, title: String, selected: Bool) -> some View {
        Button {
            commitAndDismissKeyboard()
            setMarker(label)
        } label: {
            Text(title)
                .font(Theme.text(11, selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.bg : Theme.fg2)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Theme.fg : Theme.fill))
        }
        .buttonStyle(.plain)
    }

    private var metricsGridCard: some View {
        let m = metrics
        let fcText: String = {
            guard let s = m.firstCrackSecond, let t = m.firstCrackTemp else { return "未标记" }
            return "\(Format.clock(s)) · \(Int(t.rounded()))℃"
        }()
        let dtrText: String = {
            guard let dev = m.developmentSeconds, let pct = m.developmentPercent else { return "--" }
            return String(format: "%.1f%% (%@)", pct, Format.clock(dev))
        }()
        let riseText: String = {
            guard let rise = m.postCrackTempRise else { return "--" }
            return String(format: "%+.1f℃", rise)
        }()
        let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

        return LazyVGrid(columns: columns, spacing: 6) {
            metricCell(label: "总时长", value: Format.clock(m.durationSeconds))
            metricCell(label: "预计一爆", value: fcText)
            metricCell(label: "发展率 DTR", value: dtrText, accent: m.developmentPercent != nil)
            metricCell(label: "一爆后温升", value: riseText)
        }
    }

    private func metricCell(label: String, value: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Theme.text(10))
                .foregroundStyle(Theme.fg3)
                .lineLimit(1)
            Text(value)
                .font(Theme.number(11, .semibold))
                .foregroundStyle(accent ? Theme.accent : Theme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill.opacity(0.75)))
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
                            commitAndDismissKeyboard()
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

    // MARK: - 直接输入提交

    private func commitTimeInput() {
        defer { syncNodeInputFields() }
        let sorted = sortedPoints
        guard let activeID = selectedID,
              let sortedIdx = sorted.firstIndex(where: { $0.id == activeID }),
              sortedIdx > 0,
              let rawIdx = points.firstIndex(where: { $0.id == activeID }),
              let parsed = CurveEditorEngine.parseTimeInput(timeInputText) else { return }

        let minSec = sorted[sortedIdx - 1].second + CurveEditorEngine.minNodeGapSeconds
        let maxSec = sortedIdx < sorted.count - 1
            ? sorted[sortedIdx + 1].second - CurveEditorEngine.minNodeGapSeconds
            : CurveEditorEngine.maxDurationSeconds
        let clamped = min(maxSec, max(minSec, parsed))
        guard clamped != points[rawIdx].second else { return }
        pushUndo()
        points[rawIdx].second = clamped
        hasChanges = true
        refreshSnapshot()
    }

    private func commitTempInput() {
        defer { syncNodeInputFields() }
        guard let activeID = selectedID,
              let rawIdx = points.firstIndex(where: { $0.id == activeID }),
              let parsed = CurveEditorEngine.parseTemperatureInput(tempInputText) else { return }
        guard abs(parsed - points[rawIdx].temperature) >= 0.05 else { return }
        pushUndo()
        points[rawIdx].temperature = parsed
        hasChanges = true
        refreshSnapshot()
    }

    // MARK: - 编辑动作

    private func pushUndo() {
        undoStack.append(points)
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    private func undo() {
        guard let previous = undoStack.popLast() else { return }
        points = previous
        refreshSnapshot()
        if !points.contains(where: { $0.id == selectedID }) {
            selectedID = sortedPoints.last?.id
        }
        hasChanges = true
        syncNodeInputFields()
    }

    private func applyTransform(_ transform: ([RoastCurve.ControlPoint]) -> [RoastCurve.ControlPoint]) {
        pushUndo()
        points = transform(points)
        refreshSnapshot()
        hasChanges = true
        syncNodeInputFields()
    }

    private func adjustSelected(deltaSec: Int, deltaTemp: Double, recordUndo: Bool = true) {
        let sorted = sortedPoints
        guard let activeID = selectedID,
              let sortedIdx = sorted.firstIndex(where: { $0.id == activeID }),
              let rawIdx = points.firstIndex(where: { $0.id == activeID }) else { return }

        var nextSec = points[rawIdx].second
        var nextTemp = points[rawIdx].temperature
        if deltaSec != 0, sortedIdx > 0 {
            let minSec = sorted[sortedIdx - 1].second + CurveEditorEngine.minNodeGapSeconds
            let maxSec = sortedIdx < sorted.count - 1
                ? sorted[sortedIdx + 1].second - CurveEditorEngine.minNodeGapSeconds
                : CurveEditorEngine.maxDurationSeconds
            nextSec = min(maxSec, max(minSec, nextSec + deltaSec))
        }
        if deltaTemp != 0 {
            nextTemp = CurveEditorEngine.clampEditorTemp(((nextTemp + deltaTemp) * 10).rounded() / 10)
        }
        guard nextSec != points[rawIdx].second || abs(nextTemp - points[rawIdx].temperature) >= 0.05 else { return }
        if recordUndo { pushUndo() }
        points[rawIdx].second = nextSec
        points[rawIdx].temperature = nextTemp
        refreshSnapshot()
        hasChanges = true
        syncNodeInputFields()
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
        refreshSnapshot()
        hasChanges = true
    }

    private func deleteSelected() {
        let sorted = sortedPoints
        guard let sel = selectedPoint, sel.second != 0, sorted.count > 2 else { return }
        pushUndo()
        points.removeAll { $0.id == sel.id }
        refreshSnapshot()
        selectedID = sortedPoints.last?.id
        hasChanges = true
        syncNodeInputFields()
    }

    private func insertMidpointNode() {
        let sorted = sortedPoints
        guard sorted.count >= 2 else { return }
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
        refreshSnapshot()
        selectedID = created.id
        hasChanges = true
        syncNodeInputFields()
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

    private var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "自定义曲线" : trimmed
    }

    /// 目标曲线决定下一次投豆跟随什么，保存别的曲线时要让用户自己选要不要换。
    /// 正在跟随时不提供切换；编辑的就是当前目标时直接保存。
    private func needsTargetChoice() -> Bool {
        let central = ERoastCentral.shared
        guard central.followState != .active else { return false }
        return session.editingCurveID == nil || central.selectedCurve?.id != session.editingCurveID
    }

    private var targetChoiceMessage: String {
        guard let current = ERoastCentral.shared.selectedCurve else {
            return "设为目标后，下一次投豆会自动打开 PID 并跟随它。"
        }
        return "当前目标是「\(current.name)」。设为目标后，下一次投豆会改为跟随这条曲线。"
    }

    private func commitSave(asCopy: Bool, setAsTarget: Bool = false) {
        let built = buildCurrentCurve(asCopy: asCopy)
        curves.upsert(built)
        let central = ERoastCentral.shared
        // 编辑的就是当前目标时要换成改过的版本，否则仍会按旧数据跟随
        if !asCopy, central.followState != .active, setAsTarget || central.selectedCurve?.id == built.id {
            central.selectedCurve = built
        }
        onSaved?(built)
        closeEditor()
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if toastMessage == text { toastMessage = nil }
        }
    }

    // MARK: - 绘图抽稀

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

/// 支持「单点步进 + 长按渐进加速连续步进」的圆形微调按钮：
/// - 按下即触发一次步进（传入 `isFirst: true` 供外部记入单次撤销快照）；
/// - 持续按住 320 ms 后每 110 ms 步进一次，6 次后加速到每 55 ms 一次；
/// - 松手、滑出按钮范围、触底禁用或视图销毁时立即取消任务。
private struct RepeatableStepButton: View {
    let symbol: String
    let enabled: Bool
    let onStep: (_ isFirst: Bool) -> Void
    var onRelease: () -> Void = {}

    @State private var isPressed = false
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.fg)
            .frame(width: 26, height: 26)
            .background(Circle().fill(isPressed ? Theme.line2 : Theme.panel))
            .scaleEffect(isPressed ? 0.90 : 1.0)
            .animation(.easeOut(duration: 0.1), value: isPressed)
            .contentShape(Circle())
            .opacity(enabled ? 1 : 0.35)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled else {
                            stopHolding()
                            return
                        }
                        // 手指拖出按钮中心 36pt 以外自动停止连发
                        let dist = hypot(value.location.x - 13, value.location.y - 13)
                        if dist > 36 {
                            stopHolding()
                            return
                        }
                        if !isPressed {
                            startHolding()
                        }
                    }
                    .onEnded { _ in
                        stopHolding()
                    }
            )
            .onChange(of: enabled) { _, newValue in
                if !newValue { stopHolding() }
            }
            .onDisappear {
                stopHolding()
            }
    }

    private func startHolding() {
        isPressed = true
        triggerHaptic(initial: true)
        onStep(true)
        repeatTask?.cancel()
        repeatTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            var ticks = 0
            while !Task.isCancelled && enabled {
                ticks += 1
                triggerHaptic(initial: false)
                onStep(false)
                let intervalMs = ticks >= 6 ? 55 : 110
                try? await Task.sleep(for: .milliseconds(intervalMs))
            }
        }
    }

    private func stopHolding() {
        guard isPressed || repeatTask != nil else { return }
        repeatTask?.cancel()
        repeatTask = nil
        isPressed = false
        onRelease()
    }

    private func triggerHaptic(initial: Bool) {
        #if os(iOS)
        if initial {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        #endif
    }
}
