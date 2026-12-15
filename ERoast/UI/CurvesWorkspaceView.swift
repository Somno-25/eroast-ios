import Charts
import SwiftUI

/// iPad / Mac 整屏横板「曲线库」工作区：
/// 左侧 292pt 曲线清单（新建模板 / 导入 .alog / 当前锅次抽点 / 云端拉取）+
/// 右侧全幅目标曲线与预测 RoR 预览，一键设为目标曲线、导出 `.alog` 或直接进入整屏曲线编辑器。
struct CurvesWorkspaceView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var curves: CurveStore

    @State private var focusedCurveID: UUID?
    @State private var showImporter = false
    @State private var confirmDelete: RoastCurve?
    @State private var confirmSwitch: RoastCurve?
    @State private var confirmClear = false
    @State private var importError: String?
    @State private var pullingCloud = false
    @State private var statusMessage: String?

    private var canMakeFromRecord: Bool {
        central.liveRecord.samples.count >= 60
    }

    private var activeCurve: RoastCurve? {
        if let id = focusedCurveID, let found = curves.curves.first(where: { $0.id == id }) {
            return found
        }
        return central.selectedCurve ?? curves.curves.first
    }

    var body: some View {
        HStack(spacing: 0) {
            leftListPane
                .frame(width: 296)
            Rectangle()
                .fill(Theme.line)
                .frame(width: 0.5)
            rightPreviewPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .onAppear {
            if focusedCurveID == nil {
                focusedCurveID = central.selectedCurve?.id ?? curves.curves.first?.id
            }
        }
        .sheet(isPresented: $showImporter) {
            NativeFilePicker(onPick: { result in
                showImporter = false
                switch result {
                case .success(let url):
                    let wasFollowing = central.followState == .active
                    importError = central.importCurve(at: url)
                    if importError == nil {
                        focusedCurveID = curves.curves.first?.id
                        statusMessage = wasFollowing ? "已导入曲线（正在跟随当前曲线，未自动切换）" : "已导入曲线"
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }, onCancel: {
                showImporter = false
            })
            #if os(iOS)
            .ignoresSafeArea()
            #endif
        }
        .confirmationDialog("删除「\(confirmDelete?.name ?? "")」？", isPresented: Binding(
            get: { confirmDelete != nil },
            set: { if !$0 { confirmDelete = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let curve = confirmDelete { delete(curve) }
            }
        }
        .confirmationDialog(
            "正在跟随当前曲线，切换到「\(confirmSwitch?.name ?? "")」将停止跟随并关闭 PID。",
            isPresented: Binding(
                get: { confirmSwitch != nil },
                set: { if !$0 { confirmSwitch = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("停止跟随并切换", role: .destructive) {
                if let curve = confirmSwitch {
                    central.stopFollowing()
                    central.selectedCurve = curve
                    statusMessage = "已切换目标曲线为「\(curve.name)」"
                }
            }
        }
        .confirmationDialog(
            "正在跟随当前曲线，取消目标曲线将停止跟随并关闭 PID。",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("停止跟随并切回手动", role: .destructive) {
                central.clearSelectedCurve()
                statusMessage = "已停止跟随并切回纯手动模式"
            }
        }
        .alert("导入失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - 左侧曲线库列表

    private var leftListPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("曲线库")
                    .font(Theme.text(14, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                Text("\(curves.curves.count) 条")
                    .font(Theme.number(12))
                    .foregroundStyle(Theme.fg3)
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(CurveEditorEngine.Template.allCases) { tpl in
                        Button("\(tpl.title)（\(tpl.subtitle)）") {
                            openEditor(.from(template: tpl))
                        }
                    }
                } label: {
                    Text("+ 新建曲线")
                        .font(Theme.text(12, .semibold))
                        .foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Capsule().fill(Theme.fg))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                Button {
                    triggerImport()
                } label: {
                    Text("导入 .alog")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(PressFeedback())
            }

            ScrollView {
                LazyVStack(spacing: 4) {
                    if curves.curves.isEmpty {
                        Text("还没有目标曲线。点上方「+ 新建曲线」或导入 Artisan 的 .alog 文件。")
                            .font(Theme.text(12))
                            .foregroundStyle(Theme.fg3)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(curves.curves) { curve in
                            curveListRow(curve)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 8) {
                if canMakeFromRecord {
                    CapsuleButton("当前这锅抽点编辑") {
                        openEditor(.from(record: central.liveRecord))
                    }
                }
                if !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty {
                    CapsuleButton(pullingCloud ? "正在拉取云端曲线…" : "拉取云端 / AI 曲线", enabled: !pullingCloud) {
                        pullCloudCurves()
                    }
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .background(Theme.panel)
    }

    private func curveListRow(_ curve: RoastCurve) -> some View {
        let isFocused = activeCurve?.id == curve.id
        let isSelectedTarget = central.selectedCurve?.id == curve.id
        let isFollowing = isSelectedTarget && central.followState == .active
        return HStack(spacing: 10) {
            CurvePreview(curve: curve)
                .frame(width: 58)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(curve.name)
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    if isFollowing {
                        Text("跟随中")
                            .font(Theme.text(9, .semibold))
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.accent))
                    } else if isSelectedTarget {
                        Text("目标")
                            .font(Theme.text(9, .semibold))
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.fg))
                    }
                }
                Text("\(Format.clock(curve.durationSeconds)) · \(curve.controlPoints?.count ?? curve.temperatures.count) \(curve.controlPoints != nil ? "节点" : "秒")")
                    .font(Theme.number(11))
                    .foregroundStyle(Theme.fg3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                confirmDelete = curve
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg3)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isFocused ? Theme.fill : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            focusedCurveID = curve.id
        }
    }

    // MARK: - 右侧全幅曲线预览

    @ViewBuilder
    private var rightPreviewPane: some View {
        if let curve = activeCurve {
            let ror = CurveEditorEngine.predictedRoR(from: curve.temperatures)
            let pts = curve.controlPoints ?? CurveEditorEngine.extractControlPoints(from: curve.temperatures, markers: curve.markers)
            let m = CurveEditorEngine.metrics(controlPoints: pts, temperatures: curve.temperatures, ror: ror)
            let isTarget = central.selectedCurve?.id == curve.id

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(curve.name)
                            .font(Theme.text(17, .semibold))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                        Text(previewSubtitle(curve: curve, nodeCount: pts.count))
                            .font(Theme.number(12))
                            .foregroundStyle(Theme.fg3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let url = try? curves.exportURL(for: curve) {
                        ShareLink(item: url) {
                            Text("导出 .alog")
                                .font(Theme.text(12, .medium))
                                .foregroundStyle(Theme.fg)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Capsule().fill(Theme.fill))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        if isTarget {
                            if central.followState == .active {
                                confirmClear = true
                            } else {
                                central.clearSelectedCurve()
                                statusMessage = "已取消目标曲线，切回纯手动模式"
                            }
                        } else {
                            selectAsTarget(curve)
                        }
                    } label: {
                        Text(isTarget ? "取消目标曲线" : "设为目标曲线")
                            .font(Theme.text(12, .medium))
                            .foregroundStyle(isTarget ? Theme.accent : Theme.fg)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(Capsule().fill(Theme.fill))
                    }
                    .buttonStyle(PressFeedback())

                    Button {
                        openEditor(.from(curve: curve))
                    } label: {
                        Text("整屏编辑曲线")
                            .font(Theme.text(12, .semibold))
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Capsule().fill(Theme.fg))
                    }
                    .buttonStyle(PressFeedback())
                }

                // 全幅曲线大图
                curvePreviewChart(curve: curve, controlPoints: pts)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.panel)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                    )

                // 底部 4 列预测指标条
                HStack(spacing: 10) {
                    statCard("总时长", Format.clock(m.durationSeconds))
                    statCard("预计一爆", m.firstCrackSecond.map { "\(Format.clock($0)) · \(Format.temp(m.firstCrackTemp))℃" } ?? "未标记")
                    statCard("发展率 DTR",
                             m.developmentPercent.map { String(format: "%.1f%% (%@)", $0, Format.clock(m.developmentSeconds)) } ?? "--",
                             accent: m.developmentPercent != nil)
                    statCard("出豆目标", m.dropTemp.map { "\(Format.temp($0)) ℃" } ?? "--")
                }
            }
            .padding(18)
        } else {
            VStack(spacing: 12) {
                Text("选择或新建一条目标曲线")
                    .font(Theme.text(15, .medium))
                    .foregroundStyle(Theme.fg)
                Text(Platform.isMac
                     ? "支持直接把 Artisan 的 .alog 文件拖入窗口导入，或从本机冷机模板开始绘制。"
                     : "点击左侧「+ 新建曲线」或「导入 .alog」即可预览与整屏编辑。")
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg3)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func curvePreviewChart(curve: RoastCurve, controlPoints: [RoastCurve.ControlPoint]) -> some View {
        let xMax = max(120, Int((Double(curve.durationSeconds) * 1.07).rounded(.up)))
        let yMax = max(250, (((curve.temperatures.max() ?? 230) + 25) / 10).rounded(.up) * 10)
        let sampled = stride(from: 0, to: curve.temperatures.count, by: max(1, curve.temperatures.count / 300)).map {
            (second: $0, temp: curve.temperatures[$0])
        }

        return Chart {
            ForEach(sampled, id: \.second) { pt in
                LineMark(x: .value("时间", Double(pt.second)), y: .value("温度", pt.temp))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.3))
            }
            ForEach(controlPoints) { pt in
                PointMark(x: .value("时间", Double(pt.second)), y: .value("温度", pt.temperature))
                    .foregroundStyle(pt.markerLabel != nil ? Theme.fg : Theme.accent)
                    .symbolSize(pt.markerLabel != nil ? 42 : 24)
            }
        }
        .chartXScale(domain: 0...Double(xMax))
        .chartYScale(domain: 0...yMax)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let sec = value.as(Double.self) {
                        Text(Format.clock(Int(sec.rounded())))
                            .font(Theme.number(11))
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
                            .font(Theme.number(11))
                            .foregroundStyle(Theme.fg3)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func statCard(_ title: String, _ value: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(14, .semibold))
                .foregroundStyle(accent ? Theme.accent : Theme.fg)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.panel)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        )
    }

    private func previewSubtitle(curve: RoastCurve, nodeCount: Int) -> String {
        var parts = [Format.clock(curve.durationSeconds), "\(nodeCount) 节点", (curve.interpolation ?? .monotoneCubic).label]
        if !curve.markers.isEmpty {
            parts.append(curve.markers.map { "\($0.label) \(Format.clock($0.second))" }.joined(separator: " / "))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 操作

    private func triggerImport() {
        #if os(macOS)
        Platform.pickAlogFile(onPick: { result in
            switch result {
            case .success(let url):
                let wasFollowing = central.followState == .active
                importError = central.importCurve(at: url)
                if importError == nil {
                    focusedCurveID = curves.curves.first?.id
                    statusMessage = wasFollowing ? "已导入曲线（正在跟随当前曲线，未自动切换）" : "已导入曲线"
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }, onCancel: {})
        #else
        showImporter = true
        #endif
    }

    private func openEditor(_ session: CurveEditorSession) {
        OrientationManager.shared.openCurveEditor(session: session, onSaved: { saved in
            focusedCurveID = saved.id
            statusMessage = "已保存曲线「\(saved.name)」"
        })
    }

    private func selectAsTarget(_ curve: RoastCurve) {
        if central.followState == .active, central.selectedCurve?.id != curve.id {
            confirmSwitch = curve
            return
        }
        central.selectedCurve = curve
        statusMessage = "已设为当前目标曲线「\(curve.name)」"
    }

    private func pullCloudCurves() {
        pullingCloud = true
        statusMessage = nil
        let url = settings.hubURL
        let token = settings.hubToken
        Task {
            do {
                let remote = try await HubSync.fetchCurves(baseURL: url, token: token)
                if remote.isEmpty {
                    statusMessage = "云端目前没有曲线"
                } else {
                    for curve in remote.reversed() { curves.upsert(curve) }
                    if let newest = remote.first {
                        focusedCurveID = newest.id
                        if central.followState != .active { central.selectedCurve = newest }
                    }
                    statusMessage = "已同步 \(remote.count) 条云端曲线"
                }
            } catch {
                statusMessage = "拉取失败：\(error.localizedDescription)"
            }
            pullingCloud = false
        }
    }

    private func delete(_ curve: RoastCurve) {
        if central.followState == .active, central.selectedCurve?.id == curve.id {
            central.stopFollowing()
        }
        if central.selectedCurve?.id == curve.id {
            central.selectedCurve = nil
        }
        curves.remove(curve)
        if focusedCurveID == curve.id {
            focusedCurveID = curves.curves.first?.id
        }
    }
}
