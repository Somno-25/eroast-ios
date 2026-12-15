import SwiftUI
import UniformTypeIdentifiers

/// 顶栏导航：紧凑屏（iPhone / 窄分屏）为「烘焙」「记录」+ 曲线抽屉；
/// 宽屏（iPad 横屏 / MacBook）自动升级为「烘焙」「曲线」「记录」整屏横板三工作区，支持拖拽 `.alog` 导入与防息屏。
struct RootView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: Tab = .roast
    @State private var showDevices = false
    @State private var showSettings = false
    @State private var showCurves = false
    @State private var showDiagnostics = false
    @State private var importError: String?
    @State private var isDropTargeted = false
    @State private var isWideLayout = Platform.isMac
    #if os(macOS)
    @ObservedObject private var macUpdater = MacUpdater.shared
    #endif

    enum Tab {
        case roast
        case curves
        case records
    }

    init() {
        // 演示模式：按启动参数直接切到要截图的页面
        if Demo.screen == .records || Demo.screen == .record {
            _tab = State(initialValue: .records)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = LayoutMetrics.isWide(geo.size)
            VStack(spacing: 0) {
                header(isWide: isWide)
                if isWide { Hairline() }
                switch effectiveTab(isWide: isWide) {
                case .roast:
                    RoastView(
                        showDevices: $showDevices,
                        showCurves: $showCurves,
                        isWide: isWide,
                        onOpenCurvesWorkspace: isWide ? { withAnimation(.easeInOut(duration: 0.18)) { tab = .curves } } : nil
                    )
                case .curves:
                    CurvesWorkspaceView()
                case .records:
                    RecordsView(isWide: isWide)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .background(Theme.accent.opacity(0.08))
                        .overlay {
                            Text("松开导入 Artisan .alog 曲线")
                                .font(Theme.text(15, .semibold))
                                .foregroundStyle(Theme.fg)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(Capsule().fill(Theme.panel))
                        }
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedFiles(providers, isWide: isWide)
            }
            .onAppear { isWideLayout = isWide }
            .onChange(of: isWide) { _, newValue in isWideLayout = newValue }
        }
        .background(Theme.bg.ignoresSafeArea())
        .tint(Theme.fg)
        // 设备、设置和目标曲线统一使用跨平台适配面板
        .sheet(isPresented: $showDevices) {
            DeviceSheet(isPresented: $showDevices)
                .erSheetChrome(mediumDetent: true)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(isPresented: $showSettings) {
                showDiagnostics = true
            }
            .erSheetChrome()
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsSheet(isPresented: $showDiagnostics)
                .erSheetChrome()
        }
        .sheet(isPresented: $showCurves) {
            CurveSheet(isPresented: $showCurves) { session in
                OrientationManager.shared.openCurveEditor(session: session, onSheetDismissed: {
                    showCurves = false
                })
            }
            .erSheetChrome()
        }
        .onChange(of: central.isRecording) { _, recording in
            Platform.setIdleTimerDisabled(recording)
        }
        .onReceive(NotificationCenter.default.publisher(for: .eroastSwitchTab)) { note in
            if let target = note.object as? Tab {
                withAnimation(.easeInOut(duration: 0.18)) { tab = target }
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .eroastCheckUpdate)) { _ in
            showSettings = true
            Task { await macUpdater.checkForUpdates(silentIfUpToDate: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .eroastOpenSettings)) { _ in
            showSettings = true
        }
        #endif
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
        // 2) 在「文件」/ Finder 里用烘豆打开 .alog
        .onOpenURL { url in
            if handleLiveActivityURL(url) { return }
            importError = central.importCurve(at: url)
            if importError == nil {
                if isWideLayout {
                    tab = .curves
                } else {
                    showCurves = true
                }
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
        .task {
            central.start()
            #if os(macOS)
            macUpdater.autoCheckOnLaunchIfNeeded()
            #endif
            // 演示模式：启动后直接打开要截图的面板
            if let screen = Demo.screen {
                try? await Task.sleep(for: .milliseconds(700))
                switch screen {
                case .settings: showSettings = true
                case .curves:
                    #if os(macOS)
                    tab = .curves
                    #else
                    showCurves = true
                    #endif
                case .devices: showDevices = true
                case .editor:
                    OrientationManager.shared.openCurveEditor(session: .from(template: .kenyaSOE))
                default: break
                }
            }
        }
    }

    private func effectiveTab(isWide: Bool) -> Tab {
        if !isWide && tab == .curves { return .roast }
        return tab
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider], isWide: Bool) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            Task { @MainActor in
                importError = central.importCurve(at: url)
                if importError == nil {
                    if isWide {
                        tab = .curves
                    } else {
                        showCurves = true
                    }
                }
            }
        }
        return true
    }

    // MARK: - 顶栏

    private func header(isWide: Bool) -> some View {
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

            if isWide && Platform.isMac {
                Text("拖入 .alog 直接导入")
                    .font(Theme.text(11))
                    .foregroundStyle(Theme.fg3)
            }

            Spacer(minLength: 8)

            tabPicker(isWide: isWide)

            if isWide {
                if central.isRecording && tab != .roast {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { tab = .roast }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            Text("\(Format.temp(central.telemetry?.beanTemp))℃ · \(Format.clock(central.telemetry?.seconds))")
                                .font(Theme.number(12, .semibold))
                                .foregroundStyle(Theme.fg)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(
                            Capsule()
                                .fill(Theme.accent.opacity(0.14))
                                .overlay(Capsule().stroke(Theme.accent.opacity(0.35), lineWidth: 0.5))
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回实时烘焙监控")
                }
                Spacer(minLength: 8)
            }

            #if os(macOS)
            if let release = macUpdater.availableRelease {
                Button {
                    showSettings = true
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                        Text("更新 \(release.tag)")
                            .font(Theme.text(12, .medium))
                            .foregroundStyle(Theme.fg)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(Capsule().fill(Theme.fill))
                }
                .buttonStyle(.plain)
            }
            #endif

            IconButton(systemName: "gearshape") {
                showSettings = true
            }
            .accessibilityLabel("设置")
        }
        .padding(.horizontal, isWide ? 18 : 20)
        .padding(.top, isWide ? 10 : 12)
        .padding(.bottom, isWide ? 10 : 12)
        .background(isWide ? Theme.panel : Theme.bg)
    }

    private func tabPicker(isWide: Bool) -> some View {
        HStack(spacing: 2) {
            tabButton("烘焙", tab: .roast)
            if isWide {
                tabButton("曲线", tab: .curves)
            }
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

extension Notification.Name {
    static let eroastSwitchTab = Notification.Name("com.somno25.eroast.switchTab")
    static let eroastCheckUpdate = Notification.Name("com.somno25.eroast.checkUpdate")
    static let eroastOpenSettings = Notification.Name("com.somno25.eroast.openSettings")
}
