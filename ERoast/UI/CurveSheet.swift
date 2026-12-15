import SwiftUI
import UniformTypeIdentifiers

/// 目标曲线面板：导入 Artisan 的 .alog、用记录生成曲线、选择曲线。
/// 选中一条就回到烘焙页；开始跟随是在烘焙页点「投豆」。
struct CurveSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var curves: CurveStore
    @Binding var isPresented: Bool
    /// 由 RootView 接管横屏全屏编辑器弹出，避免 Sheet 内嵌 FullScreenCover 的转屏冲突
    var onOpenEditor: ((CurveEditorSession) -> Void)? = nil

    @State private var showImporter = false
    @State private var confirmDelete: RoastCurve?
    @State private var confirmSwitch: RoastCurve?
    @State private var confirmClear = false
    @State private var importError: String?
    @State private var pullingCloud = false
    @State private var cloudMessage: String?

    /// 当前这一锅够长的话，可以拿它生成曲线
    private var canMakeFromRecord: Bool {
        central.liveRecord.samples.count >= 60
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "目标曲线") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    curveSection
                    Text("曲线是一串每秒的目标豆温。选中后回到烘焙页点「投豆」：计时清零，app 打开机器的 PID，并按烘豆机的计时每秒写入一次目标温度；走完整条曲线会自动关闭 PID。")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        // 文件选择器用 UIKit 的原生写法（与 BeanCard 相同）：放行全部文件，并让系统拷贝一份交给 app
        .sheet(isPresented: $showImporter) {
            NativeFilePicker(onPick: { result in
                showImporter = false
                switch result {
                case .success(let url):
                    central.note("文件选择器返回了 \(url.lastPathComponent)")
                    // 正在跟随时只入库不切曲线也不关闭 PID；非跟随时直接选中并回烘焙页
                    let wasFollowing = central.followState == .active
                    importError = central.importCurve(at: url)
                    if importError == nil {
                        if wasFollowing {
                            cloudMessage = "已导入曲线（正在跟随当前曲线，未自动切换）。"
                        } else {
                            isPresented = false
                        }
                    }
                case .failure(let error):
                    central.note("文件选择器出错：\(error.localizedDescription)")
                    importError = error.localizedDescription
                }
            }, onCancel: {
                showImporter = false
                central.note("文件选择器被取消")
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
                    isPresented = false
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
                isPresented = false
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

    // MARK: - 曲线列表

    private var curveSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "曲线", trailing: "\(curves.curves.count) 条")
            if let current = central.selectedCurve {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(central.followState == .active ? "正在跟随" : "当前目标曲线")
                            .font(Theme.text(11))
                            .foregroundStyle(central.followState == .active ? Theme.accent : Theme.fg3)
                        Text(current.name)
                            .font(Theme.text(13, .medium))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("切回手动") {
                        if central.followState == .active {
                            confirmClear = true
                        } else {
                            central.clearSelectedCurve()
                            isPresented = false
                        }
                    }
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.fg2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.panel))
                    .buttonStyle(PressFeedback())
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
            }
            if curves.curves.isEmpty {
                Text("还没有曲线。导入一份 Artisan 的 .alog 文件，或者烘完一锅后用它的记录生成。")
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(curves.curves) { curve in
                curveRow(curve)
            }
            HStack(spacing: 10) {
                Menu {
                    ForEach(CurveEditorEngine.Template.allCases) { template in
                        Button {
                            openEditor(.from(template: template))
                        } label: {
                            Text("\(template.title)（\(template.subtitle)）")
                        }
                    }
                } label: {
                    Text("+ 新建曲线")
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.bg)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(Capsule().fill(Theme.fg))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                CapsuleButton("导入 .alog") {
                    showImporter = true
                }
            }
            if canMakeFromRecord {
                HStack(spacing: 10) {
                    CapsuleButton("用当前这锅生成") {
                        makeCurve()
                    }
                    CapsuleButton("当前这锅抽点编辑") {
                        openEditor(.from(record: central.liveRecord))
                    }
                }
            }
            if !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty {
                CapsuleButton(pullingCloud ? "正在拉取云端曲线…" : "拉取云端 / AI 曲线", style: .primary, enabled: !pullingCloud) {
                    pullCloudCurves()
                }
            }
            if let cloudMessage {
                Text(cloudMessage)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("点「导入」后在「文件」里找到 .alog 就能导入；也可以在「文件」里长按 .alog，选「共享 → 烘豆」，或者把它拷贝到「我的 iPhone → 烘豆」文件夹，app 会自动导入。")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func curveRow(_ curve: RoastCurve) -> some View {
        let isSelected = central.selectedCurve?.id == curve.id
        return HStack(spacing: 12) {
            CurvePreview(curve: curve)
                .frame(width: 96)
            Button {
                select(curve)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(curve.name)
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Text(detail(curve))
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                        .lineLimit(2)
                    Text(isSelected ? "已选择" : "点一下选择")
                        .font(Theme.text(11))
                        .foregroundStyle(isSelected ? Theme.fg : Theme.fg3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFeedback())
            Button {
                openEditor(.from(curve: curve))
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.fg2)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                confirmDelete = curve
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.fg3)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private func detail(_ curve: RoastCurve) -> String {
        var parts = ["\(Format.clock(curve.durationSeconds)) · \(curve.temperatures.count) 个点"]
        if !curve.beanName.isEmpty { parts.append(curve.beanName) }
        if !curve.markers.isEmpty {
            parts.append(curve.markers.map { "\($0.label) \(Format.clock($0.second))" }.joined(separator: "、"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 操作

    /// 选中一条曲线并回到烘焙页；正在跟随时二次确认，避免误触直接关 PID
    private func select(_ curve: RoastCurve) {
        if central.followState == .active, central.selectedCurve?.id != curve.id {
            confirmSwitch = curve
            return
        }
        central.selectedCurve = curve
        isPresented = false
    }

    private func makeCurve() {
        let created = curves.add(from: central.liveRecord)
        if central.followState == .active {
            cloudMessage = "已用当前记录生成曲线「\(created.name)」（正在跟随当前曲线，未自动切换）。"
            return
        }
        central.selectedCurve = created
        isPresented = false
    }

    private func pullCloudCurves() {
        pullingCloud = true
        cloudMessage = nil
        let url = settings.hubURL
        let token = settings.hubToken
        Task {
            do {
                let remote = try await HubSync.fetchCurves(baseURL: url, token: token)
                if remote.isEmpty {
                    cloudMessage = "云端目前没有曲线。可以让 Gemini 调用 save_curve 下发一条新曲线。"
                } else {
                    for curve in remote.reversed() {
                        curves.upsert(curve)
                    }
                    if central.followState == .active {
                        cloudMessage = "已同步 \(remote.count) 条云端曲线（正在跟随当前曲线，未自动切换）。"
                    } else if let newest = remote.first {
                        central.selectedCurve = newest
                        cloudMessage = "已同步 \(remote.count) 条云端曲线，并选中「\(newest.name)」。"
                    }
                }
            } catch {
                cloudMessage = "拉取失败：\(error.localizedDescription)"
            }
            pullingCloud = false
        }
    }

    private func openEditor(_ session: CurveEditorSession) {
        onOpenEditor?(session)
    }

    private func delete(_ curve: RoastCurve) {
        if central.followState == .active, central.selectedCurve?.id == curve.id {
            central.stopFollowing()
        }
        if central.selectedCurve?.id == curve.id {
            central.selectedCurve = nil
        }
        curves.remove(curve)
    }
}
