import SwiftUI

/// 顶栏下面只有两个页面：「烘焙」和「记录」；设备、设置、目标曲线都是从底部弹出的面板。
struct RootView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: Tab = .roast
    @State private var showDevices = false
    @State private var showSettings = false
    @State private var showCurves = false
    @State private var curveEditorSession: CurveEditorSession?
    @State private var importError: String?

    enum Tab {
        case roast
        case records
    }

    init() {
        // 演示模式：按启动参数直接切到要截图的页面
        if Demo.screen == .records || Demo.screen == .record {
            _tab = State(initialValue: .records)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            switch tab {
            case .roast:
                RoastView(showDevices: $showDevices, showCurves: $showCurves)
            case .records:
                RecordsView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .tint(Theme.fg)
        // 设备、设置和目标曲线统一使用系统底部抽屉（24pt 圆角、无阴影）
        .sheet(isPresented: $showDevices) {
            DeviceSheet(isPresented: $showDevices)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(24)
                .presentationBackground(Theme.panel)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(isPresented: $showSettings) {
                showDevices = true
            }
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
            .presentationBackground(Theme.panel)
        }
        .sheet(isPresented: $showCurves) {
            CurveSheet(isPresented: $showCurves) { session in
                showCurves = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        curveEditorSession = session
                    }
                    #if os(iOS)
                    OrientationManager.shared.lockLandscape()
                    #endif
                }
            }
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(24)
            .presentationBackground(Theme.panel)
        }
        .fullScreenCover(item: $curveEditorSession) { session in
            CurveEditorView(session: session)
        }
        .onChange(of: scenePhase) { _, phase in
            // 切到后台时先把记录存一份，免得进程被结束后数据丢失
            if phase == .background { central.persistDraft() }
            // 回到前台时看看 app 的文件夹里有没有新的 .alog；没连上就去连上一次的烘豆机
            if phase == .active {
                central.importCurvesFromDocuments()
                central.connectRemembered()
            }
        }
        // 1) 灵动岛/锁屏实时活动深链（eroast://roast、eroast://mark/<kind>）
        // 2) 在「文件」里长按 .alog → 共享 → 烘豆
        .onOpenURL { url in
            if handleLiveActivityURL(url) { return }
            importError = central.importCurve(at: url)
            showCurves = importError == nil
        }
        .alert("导入失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .task {
            central.start()
            // 演示模式：启动后直接打开要截图的面板
            if let screen = Demo.screen {
                try? await Task.sleep(for: .milliseconds(700))
                switch screen {
                case .settings: showSettings = true
                case .curves: showCurves = true
                case .devices: showDevices = true
                case .editor: curveEditorSession = .from(template: .kenyaSOE)
                default: break
                }
            }
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                showDevices = true
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(deviceDot).frame(width: 6, height: 6)
                    Text(deviceText)
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(Theme.fill))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            tabPicker

            IconButton(systemName: "gearshape") {
                showSettings = true
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            tabButton("烘焙", tab: .roast)
            tabButton("记录", tab: .records)
        }
        .padding(3)
        .background(Capsule().fill(Theme.fill))
    }

    private func tabButton(_ title: String, tab selected: Tab) -> some View {
        let isSelected = tab == selected
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { tab = selected }
        } label: {
            Text(title)
                .font(Theme.text(13, isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Theme.bg : Theme.fg2)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Capsule().fill(isSelected ? Theme.fg : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var deviceText: String {
        switch central.link {
        case .ready(let name), .connecting(let name):
            return name
        case .scanning:
            return "搜索中…"
        case .unavailable:
            return "蓝牙不可用"
        case .idle:
            return central.lastDeviceName.isEmpty ? "连接设备" : central.lastDeviceName
        }
    }

    private var deviceDot: Color {
        switch central.link {
        case .ready: return Theme.green
        case .connecting, .scanning: return Theme.fg3
        default: return Theme.line2
        }
    }

    /// 处理灵动岛与锁屏实时活动深链：
    /// - `eroast://roast`：切回烘焙主屏
    /// - `eroast://mark/<kind>`：切回烘焙主屏并安全落点（只标记不取消，且仅允许安全阶段事件）
    private func handleLiveActivityURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "eroast" else { return false }
        tab = .roast
        showDevices = false
        showSettings = false
        showCurves = false
        if url.host?.lowercased() == "mark" {
            let raw = url.pathComponents.dropFirst().first ?? ""
            if let kind = RoastEventKind(rawValue: raw),
               [.drying, .firstCrack, .firstCrackEnd, .secondCrack].contains(kind) {
                central.markEventFromLiveActivity(kind)
            }
        }
        return true
    }
}
