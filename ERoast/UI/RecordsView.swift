import Charts
import SwiftUI

/// 「记录」页：烘过的每一锅，点进去看曲线、统计，可以编辑、导出和生成曲线。
/// 刻意不订阅高频蓝牙 `ERoastCentral`，仅在动作闭包里调用 `ERoastCentral.shared`，避免列表与复盘面板每秒被重绘闪回顶部。
struct RecordsView: View {
    @EnvironmentObject var roasts: RoastStore
    var isWide: Bool = false

    @State private var path: [UUID] = []
    @State private var selectedID: UUID?
    @State private var searchText = ""

    private var filteredRoasts: [RoastRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return roasts.roasts }
        return roasts.roasts.filter {
            $0.beanName.localizedCaseInsensitiveContains(query)
                || $0.note.localizedCaseInsensitiveContains(query)
                || $0.deviceName.localizedCaseInsensitiveContains(query)
        }
    }

    private var activeSplitID: UUID? {
        if let selectedID, filteredRoasts.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return filteredRoasts.first?.id
    }

    var body: some View {
        if isWide {
            wideSplitBody
        } else {
            compactStackBody
        }
    }

    private var compactStackBody: some View {
        NavigationStack(path: $path) {
            Group {
                if roasts.roasts.isEmpty {
                    empty
                } else {
                    VStack(spacing: 0) {
                        searchField
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 8)
                        if filteredRoasts.isEmpty {
                            Text("没有匹配的记录")
                                .font(Theme.text(13))
                                .foregroundStyle(Theme.fg3)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            list
                        }
                    }
                    .background(Theme.bg)
                }
            }
            .erHideNavBar()
            .navigationDestination(for: UUID.self) { id in
                RoastDetailView(recordID: id)
            }
            .task {
                // 演示模式：直接打开第一锅的详情
                if Demo.screen == .record, let first = roasts.roasts.first, path.isEmpty {
                    path = [first.id]
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Theme.fg3)
            TextField("按豆名、备注或设备筛选…", text: $searchText)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.fg3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Theme.fill))
    }

    private var wideSplitBody: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                searchField

                if filteredRoasts.isEmpty {
                    Text(roasts.roasts.isEmpty ? "还没有烘焙记录" : "没有匹配的记录")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(filteredRoasts) { record in
                                let isSelected = activeSplitID == record.id
                                Button {
                                    selectedID = record.id
                                } label: {
                                    row(record)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? Theme.fill : Color.clear))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("删除这一锅", role: .destructive) {
                                        ERoastCentral.shared.noteRecordDeleted(record.id)
                                        roasts.remove(record)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 300)
            .background(Theme.panel)

            Rectangle()
                .fill(Theme.line)
                .frame(width: 0.5)

            if let id = activeSplitID {
                RoastDetailView(recordID: id, embeddedInSplit: true)
                    .id(id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                empty
            }
        }
        .background(Theme.bg)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Theme.fg3)
            Text("还没有记录")
                .font(Theme.text(14, .medium))
                .foregroundStyle(Theme.fg)
            Text("烘焙开始后自动记录，出豆或停机自动保存。")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg3)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List {
            ForEach(filteredRoasts) { record in
                NavigationLink(value: record.id) {
                    row(record)
                }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(Theme.line)
                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
            }
            .onDelete { offsets in
                let snapshot = filteredRoasts
                let removed = offsets.compactMap { $0 < snapshot.count ? snapshot[$0] : nil }
                for record in removed {
                    ERoastCentral.shared.noteRecordDeleted(record.id)
                    roasts.remove(record)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
    }

    private func row(_ record: RoastRecord) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.beanName.isEmpty ? "未命名" : record.beanName)
                    .font(Theme.text(15, .medium))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                Spacer()
                Text(Format.clock(record.durationSeconds))
                    .font(Theme.number(13, .medium))
                    .foregroundStyle(Theme.fg)
            }
            Text(subtitle(record))
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
                .lineLimit(1)
            HStack(spacing: 14) {
                if let firstCrack = record.firstCrack {
                    tag("一爆 \(Format.clock(firstCrack.second))")
                }
                if let percent = record.developmentPercent {
                    tag(String(format: "发展率 %.1f%%", percent))
                }
                if let loss = record.weightLossPercent {
                    tag(String(format: "失重 %.1f%%", loss))
                }
                tag(!record.finished ? "未结束" : "出豆 \(Format.temp(record.dropTemperature)) ℃")
            }
        }
    }

    private func subtitle(_ record: RoastRecord) -> String {
        var parts = [Format.dateTime(record.startedAt)]
        if let weight = record.weightInGrams {
            parts.append(weight == weight.rounded() ? "\(Int(weight)) 克" : String(format: "%.1f 克", weight))
        }
        if !record.note.isEmpty { parts.append(record.note) }
        return parts.joined(separator: " · ")
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(Theme.text(11))
            .foregroundStyle(Theme.fg2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Theme.fill))
    }
}

/// 一锅的详情（不订阅 `ERoastCentral` 高频遥测，编辑信息、补标事件与选择对照曲线绝不被蓝牙轮询打断）
struct RoastDetailView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var roasts: RoastStore
    @EnvironmentObject var curves: CurveStore
    @Environment(\.dismiss) private var dismiss

    let recordID: UUID
    /// 宽屏分栏右侧嵌入展示时启用顶栏标题区与双列复盘布局
    var embeddedInSplit: Bool = false

    @State private var record: RoastRecord?
    @State private var exportURLs: [ExportFormat: URL] = [:]
    @State private var confirmDelete = false
    @State private var showComparisonPicker = false
    @State private var comparisonSnapshotCurves: [RoastCurve] = []
    @State private var comparisonSnapshotRoasts: [RoastRecord] = []
    @State private var curveMessage: String?
    @State private var saveTask: Task<Void, Never>?
    @State private var syncMessage: String?
    @State private var isSyncing = false
    @State private var copiedForGemini = false
    @State private var greenBeans: [HubSync.HubGreenBean] = []
    @State private var loadingGreenBeans = false
    @State private var weightInText = ""
    @State private var weightOutText = ""
    @State private var isDeleted = false
    /// 主副图联动查点秒数（拖动曲线同时显示 RoR/火风游标，且可一键套用到复盘补标事件）
    @State private var scrubbedSecond: Double?
    /// 复盘叠加对照曲线（可选目标曲线库或另一锅历史记录）
    @State private var comparisonCurve: RoastCurve?
    /// 正在补标或微调的事件类型
    @State private var editingEventKind: RoastEventKind?
    @State private var eventsModified = false

    private static let editableEventKinds: [RoastEventKind] = [.drying, .firstCrack, .firstCrackEnd, .secondCrack, .drop]

    private var isLiveActiveRecord: Bool {
        let central = ERoastCentral.shared
        return central.isRecording && central.liveRecord.id == recordID
    }

    var body: some View {
        Group {
            if let record {
                content(record)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle(title)
        .erInlineNavTitle()
        .toolbar {
            if !embeddedInSplit {
                ToolbarItem(placement: .destructiveAction) {
                    Button("删除") { confirmDelete = true }
                        .foregroundStyle(Theme.red)
                }
            }
        }
        .confirmationDialog("删除这一锅？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                isDeleted = true
                saveTask?.cancel()
                saveTask = nil
                let target = record
                if !embeddedInSplit { dismiss() }
                if let target {
                    ERoastCentral.shared.noteRecordDeleted(target.id)
                    // 等导航栈开始弹出后再从列表移除，避免详情页与列表同时刷新引发闪退
                    DispatchQueue.main.async {
                        roasts.remove(target)
                    }
                }
            }
        }
        .sheet(isPresented: $showComparisonPicker) {
            ComparisonPickerSheet(
                curves: comparisonSnapshotCurves,
                roasts: comparisonSnapshotRoasts,
                selectedName: comparisonCurve?.name,
                isPresented: $showComparisonPicker
            ) { picked in
                comparisonCurve = picked
            }
            .erSheetChrome()
        }
        .task {
            guard record == nil else { return }
            if let loaded = roasts.item(with: recordID) {
                record = loaded
                weightInText = Self.formatWeight(loaded.weightInGrams)
                weightOutText = Self.formatWeight(loaded.weightOutGrams)
                exportURLs = exportLinks(for: loaded)
            }
        }
        .onChange(of: record) { _, newRecord in
            guard !isDeleted, let newRecord, roasts.item(with: recordID) != nil else { return }
            // 防抖 400 ms，避免输入豆名/备注时每次按键都重写整份 JSON 和导出文件
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, !isDeleted else { return }
                saveEditableMetadata(from: newRecord)
            }
        }
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
            guard !isDeleted else { return }
            if let current = record {
                saveEditableMetadata(from: current)
            }
        }
    }

    /// 仅把用户可编辑字段合并回最新记录，避免烘豆进行中在详情页编辑时把新采样的曲线/事件回滚成旧快照。
    private func saveEditableMetadata(from edited: RoastRecord) {
        guard var latest = roasts.item(with: recordID) else { return }
        latest.beanName = edited.beanName
        latest.weightInGrams = edited.weightInGrams
        latest.weightOutGrams = edited.weightOutGrams
        latest.note = edited.note
        if eventsModified && !isLiveActiveRecord {
            latest.events = edited.events
        }
        roasts.upsert(latest)
        exportURLs = exportLinks(for: latest)
    }

    private func content(_ record: RoastRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: embeddedInSplit ? 20 : 26) {
                if embeddedInSplit {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(Theme.text(18, .semibold))
                                .foregroundStyle(Theme.fg)
                            Text(Format.dateTime(record.startedAt) + " · " + Format.clock(record.durationSeconds))
                                .font(Theme.number(12))
                                .foregroundStyle(Theme.fg3)
                        }
                        Spacer()
                        Button("删除") { confirmDelete = true }
                            .font(Theme.text(12, .medium))
                            .foregroundStyle(Theme.red)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Theme.fill))
                            .buttonStyle(.plain)
                    }
                }

                comparisonToolbar(for: record)

                RoastChart(samples: record.samples,
                           showsTarget: comparisonCurve == nil,
                           curve: comparisonCurve,
                           events: record.events,
                           height: embeddedInSplit ? 250 : 210,
                           externalSelectedSecond: $scrubbedSecond)
                RoastLanes(samples: record.samples,
                           xMax: RoastChart.xMax(samples: record.samples, curve: comparisonCurve),
                           horizontal: embeddedInSplit,
                           selectedSecond: scrubbedSecond)

                if !isLiveActiveRecord && !record.samples.isEmpty {
                    retroactiveEventsSection(record)
                }

                if embeddedInSplit {
                    HStack(alignment: .top, spacing: 24) {
                        stats(record)
                            .frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 22) {
                            editSection(record)
                            curveSection(record)
                            aiSection(record)
                            exportSection
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    stats(record)
                    editSection(record)
                    aiSection(record)
                    exportSection
                    curveSection(record)
                }
            }
            // 曲线上方要放事件名，多留一些空间，免得顶到导航栏
            .padding(.horizontal, 20)
            .padding(.top, embeddedInSplit ? 18 : 30)
            .padding(.bottom, 32)
        }
    }

    // MARK: - 复盘曲线叠加对照与事件补标

    private func comparisonToolbar(for record: RoastRecord) -> some View {
        HStack(spacing: 8) {
            Text("叠加对照")
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            Button {
                // 打开前先定格静态快照，防止弹窗滚动期间底层列表更新导致闪回顶部
                comparisonSnapshotCurves = curves.curves
                comparisonSnapshotRoasts = roasts.roasts.filter { $0.id != record.id && $0.samples.count >= 2 }
                showComparisonPicker = true
            } label: {
                HStack(spacing: 5) {
                    Text(comparisonCurve?.name ?? "选择曲线或历史锅次")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(comparisonCurve != nil ? Theme.accent : Theme.fg2)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.fill))
            }
            .buttonStyle(.plain)
            if comparisonCurve != nil {
                Button {
                    comparisonCurve = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.fg3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除对照曲线")
            }
            Spacer(minLength: 0)
        }
    }

    private func retroactiveEventsSection(_ record: RoastRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("复盘事件补标 / 微调")
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(Theme.fg3)
                Spacer()
                if editingEventKind != nil {
                    Button("收起") { editingEventKind = nil }
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg2)
                        .buttonStyle(.plain)
                }
            }
            HStack(spacing: 6) {
                ForEach(Self.editableEventKinds) { kind in
                    let event = record.event(kind)
                    let isEditing = editingEventKind == kind
                    Button {
                        if editingEventKind == kind {
                            editingEventKind = nil
                        } else {
                            editingEventKind = kind
                            if event == nil {
                                let defaultSec = scrubbedSecond.map { Int($0.rounded()) }
                                    ?? min(record.durationSeconds, max(1, record.durationSeconds / 2))
                                applyRetroactiveEvent(kind, at: defaultSec)
                            }
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Text(kind.label)
                                .font(Theme.text(11, event != nil ? .semibold : .medium))
                                .lineLimit(1)
                            Text(event.map { Format.clock($0.second) } ?? "+ 补标")
                                .font(Theme.number(10))
                                .opacity(event != nil ? 0.9 : 0.6)
                        }
                        .foregroundStyle(event != nil ? Theme.bg : Theme.fg2)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(event != nil ? Theme.fg : Theme.fill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(isEditing ? Theme.accent : Color.clear, lineWidth: 1.5)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            if let kind = editingEventKind, let event = record.event(kind) {
                HStack(spacing: 8) {
                    Text("\(kind.label) · \(Format.clock(event.second)) · \(Format.temp(event.beanTemp))℃")
                        .font(Theme.number(12, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    eventAdjustPill("-5s") { applyRetroactiveEvent(kind, at: event.second - 5) }
                    eventAdjustPill("-1s") { applyRetroactiveEvent(kind, at: event.second - 1) }
                    eventAdjustPill("+1s") { applyRetroactiveEvent(kind, at: event.second + 1) }
                    eventAdjustPill("+5s") { applyRetroactiveEvent(kind, at: event.second + 5) }
                    if let scrubbed = scrubbedSecond {
                        eventAdjustPill("用查点") { applyRetroactiveEvent(kind, at: Int(scrubbed.rounded())) }
                    }
                    Button("移除") {
                        eventsModified = true
                        update { $0.removeEvent(kind) }
                        editingEventKind = nil
                    }
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(Theme.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Theme.red.opacity(0.12)))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill.opacity(0.7)))
            }
        }
    }

    private func eventAdjustPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(Theme.number(11, .medium))
            .foregroundStyle(Theme.fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(Theme.panel))
            .buttonStyle(.plain)
    }

    private func applyRetroactiveEvent(_ kind: RoastEventKind, at second: Int) {
        eventsModified = true
        update { $0.setEvent(kind, at: second) }
    }

    // MARK: - 统计

    private func stats(_ record: RoastRecord) -> some View {
        VStack(spacing: 0) {
            DataRow(label: "开始", value: Format.dateTime(record.startedAt))
            Hairline()
            DataRow(label: "时长", value: Format.clock(record.durationSeconds))
            Hairline()
            DataRow(label: "入豆温度", value: Format.temp(record.samples.first?.beanTemp) + " ℃")
            Hairline()
            DataRow(label: "出豆温度", value: Format.temp(record.dropTemperature) + " ℃")
            if let drying = record.event(.drying) {
                Hairline()
                DataRow(label: "脱水", value: "\(Format.clock(drying.second)) · \(Format.temp(drying.beanTemp)) ℃")
            }
            if let firstCrack = record.firstCrack {
                Hairline()
                DataRow(label: "一爆", value: "\(Format.clock(firstCrack.second)) · \(Format.temp(firstCrack.beanTemp)) ℃")
            }
            if let end = record.event(.firstCrackEnd) {
                Hairline()
                DataRow(label: "一爆末", value: "\(Format.clock(end.second)) · \(Format.temp(end.beanTemp)) ℃")
            }
            if let secondCrack = record.event(.secondCrack) {
                Hairline()
                DataRow(label: "二爆", value: "\(Format.clock(secondCrack.second)) · \(Format.temp(secondCrack.beanTemp)) ℃")
            }
            if let development = record.developmentSeconds {
                Hairline()
                DataRow(label: "发展时间",
                        value: Format.clock(development) + (record.developmentPercent.map { String(format: "（发展率 %.1f %%）", $0) } ?? ""))
            }
            if let fc = record.firstCrackMetrics {
                if let pre = fc.preCrackRoR {
                    Hairline()
                    DataRow(label: "一爆前 60s RoR", value: String(format: "%.1f ℃/min", pre))
                }
                if let rise = fc.postCrackTempRise {
                    Hairline()
                    DataRow(label: "一爆后温升", value: String(format: "%+.1f ℃", rise))
                }
                if let avg = fc.devRoRAvg, let minVal = fc.devRoRMin, let maxVal = fc.devRoRMax {
                    Hairline()
                    DataRow(label: "发展段 RoR", value: String(format: "均值 %.1f（%.1f ~ %.1f）", avg, minVal, maxVal))
                }
            }
            if let ror = record.averageRoR {
                Hairline()
                DataRow(label: "平均升温率", value: String(format: "%.1f ℃/min", ror))
            }
            if let tracking = record.trackingMetrics {
                Hairline()
                VStack(alignment: .leading, spacing: 3) {
                    DataRow(
                        label: "跟线表现",
                        value: String(format: "均差 %.1f℃ · 偏置 %+.1f℃ · 超调 %.1f℃", tracking.mae, tracking.meanBias, tracking.maxOvershoot)
                    )
                    Text(tracking.advice)
                        .font(Theme.text(11))
                        .foregroundStyle(tracking.mae <= 1.5 && tracking.maxOvershoot <= 2.0 ? Theme.fg3 : Theme.accent)
                        .padding(.bottom, 6)
                }
            }
            if let loss = record.weightLossPercent {
                Hairline()
                DataRow(label: "失重率", value: String(format: "%.1f %%", loss))
            }
            Hairline()
            DataRow(label: "设备", value: record.deviceName.isEmpty ? "--" : record.deviceName)
            if !record.finished {
                Caption(text: "记录未正常结束（中途断开或退出）。")
                    .padding(.top, 8)
            }
        }
    }

    // MARK: - 编辑

    private func editSection(_ record: RoastRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: "信息")
                .padding(.bottom, 4)
            fieldRow("来源生豆") {
                HStack(spacing: 8) {
                    if !greenBeans.isEmpty {
                        Menu {
                            ForEach(greenBeans) { gb in
                                Button(gb.name) {
                                    update {
                                        $0.greenBeanId = gb.id
                                        $0.greenBeanName = gb.name
                                        if $0.beanName.isEmpty { $0.beanName = gb.name }
                                    }
                                }
                            }
                            if record.greenBeanId != nil {
                                Divider()
                                Button("清除绑定", role: .destructive) {
                                    update {
                                        $0.greenBeanId = nil
                                        $0.greenBeanName = nil
                                    }
                                }
                            }
                        } label: {
                            Text(record.greenBeanName?.isEmpty == false ? record.greenBeanName! : "选择生豆")
                                .font(Theme.text(13))
                                .foregroundStyle(record.greenBeanId != nil ? Theme.fg : Theme.fg3)
                                .lineLimit(1)
                        }
                    } else {
                        Text(record.greenBeanName?.isEmpty == false ? record.greenBeanName! : "未绑定")
                            .font(Theme.text(13))
                            .foregroundStyle(Theme.fg3)
                            .lineLimit(1)
                    }
                    Button(loadingGreenBeans ? "…" : "拉取") {
                        loadingGreenBeans = true
                        let url = settings.hubURL
                        let token = settings.hubToken
                        Task {
                            do {
                                greenBeans = try await HubSync.fetchGreenBeans(baseURL: url, token: token)
                            } catch {
                                syncMessage = error.localizedDescription
                            }
                            loadingGreenBeans = false
                        }
                    }
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .disabled(loadingGreenBeans || settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Hairline()
            fieldRow("豆名") {
                TextField("未命名", text: beanName)
                    .multilineTextAlignment(.trailing)
            }
            Hairline()
            fieldRow("生豆重量") {
                HStack(spacing: 4) {
                    TextField("—", text: $weightInText)
                        .erKeyboardDecimal()
                        .multilineTextAlignment(.trailing)
                        .onChange(of: weightInText) { _, newText in
                            let parsed = Self.parseWeight(newText)
                            if record.weightInGrams != parsed {
                                update { $0.weightInGrams = parsed }
                            }
                        }
                    Text("克").foregroundStyle(Theme.fg3)
                }
            }
            Hairline()
            fieldRow("熟豆重量") {
                HStack(spacing: 4) {
                    TextField("—", text: $weightOutText)
                        .erKeyboardDecimal()
                        .multilineTextAlignment(.trailing)
                        .onChange(of: weightOutText) { _, newText in
                            let parsed = Self.parseWeight(newText)
                            if record.weightOutGrams != parsed {
                                update { $0.weightOutGrams = parsed }
                            }
                        }
                    Text("克").foregroundStyle(Theme.fg3)
                }
            }
            Hairline()
            fieldRow("备注") {
                TextField("—", text: note, axis: .vertical)
                    .lineLimit(1...4)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func fieldRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label)
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg2)
            Spacer(minLength: 12)
            control()
                .font(Theme.text(14))
                .foregroundStyle(Theme.fg)
        }
        .padding(.vertical, 9)
    }

    /// 改这一锅的某个字段。只有它还在列表里时才写回，避免把已删除的记录又存回来。
    private func update(_ change: (inout RoastRecord) -> Void) {
        guard var updated = record, roasts.item(with: recordID) != nil else { return }
        change(&updated)
        record = updated
    }

    private var beanName: Binding<String> {
        Binding(
            get: { record?.beanName ?? "" },
            set: { value in update { $0.beanName = value } }
        )
    }

    private static func formatWeight(_ value: Double?) -> String {
        guard let value else { return "" }
        return value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private static func parseWeight(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let value = Double(cleaned), value >= 0 else { return nil }
        return (value * 10).rounded() / 10
    }

    private var note: Binding<String> {
        Binding(
            get: { record?.note ?? "" },
            set: { value in update { $0.note = value } }
        )
    }

    private var title: String {
        if let name = record?.beanName, !name.isEmpty { return name }
        return "记录"
    }

    // MARK: - AI 分析与云端同步

    private func aiSection(_ record: RoastRecord) -> some View {
        let hasHub = !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "AI 复盘")
            HStack(spacing: 10) {
                CapsuleButton(copiedForGemini ? "已复制报告" : "复制给 Gemini", style: .secondary) {
                    Platform.copyToPasteboard(HubSync.markdownSummary(for: record))
                    copiedForGemini = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedForGemini = false
                    }
                }
                if hasHub {
                    let canUpload = record.weightInGrams != nil && record.weightOutGrams != nil
                    CapsuleButton(isSyncing ? "上传中…" : "确认并上传 Hub", style: .primary, enabled: !isSyncing) {
                        guard canUpload else {
                            syncMessage = "请先填写生豆重量与熟豆重量（并选择来源生豆）后再上传。"
                            return
                        }
                        isSyncing = true
                        syncMessage = nil
                        let url = settings.hubURL
                        let token = settings.hubToken
                        Task {
                            do {
                                try await HubSync.upload(record, baseURL: url, token: token)
                                syncMessage = "已上传至 Coffee Hub"
                            } catch {
                                syncMessage = "上传失败：\(error.localizedDescription)"
                            }
                            isSyncing = false
                        }
                    }
                }
            }
            if let syncMessage {
                Text(syncMessage)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !hasHub {
                Text("在「设置 → AI 数据联动」填好 Cloudflare Hub 地址后，可以直接同步给 Gemini 网页端 MCP。")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
            }
        }
    }

    // MARK: - 导出

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "导出")
            HStack(spacing: 12) {
                if let url = exportURLs[.alog] {
                    exportLink("Artisan .alog", url: url)
                }
                if let url = exportURLs[.json] {
                    exportLink("JSON", url: url)
                }
            }
            Text(".alog 可以在电脑版 Artisan 里打开，和以前的烘焙记录放在一起对照。")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
        }
    }

    private func exportLink(_ title: String, url: URL) -> some View {
        ShareLink(item: url) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.doc")
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(Theme.text(13, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.fg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(Capsule().fill(Theme.fill))
        }
        .buttonStyle(.plain)
    }

    private func exportLinks(for record: RoastRecord) -> [ExportFormat: URL] {
        var links: [ExportFormat: URL] = [:]
        for format in [ExportFormat.alog, .json] {
            if let url = try? roasts.exportURL(for: record, as: format) {
                links[format] = url
            }
        }
        return links
    }

    // MARK: - 生成曲线

    private func curveSection(_ record: RoastRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "目标曲线")
            HStack(spacing: 10) {
                CapsuleButton("抽点编辑成曲线", style: .primary, enabled: record.samples.count >= 2) {
                    OrientationManager.shared.openCurveEditor(session: .from(record: record), onSaved: { saved in
                        if ERoastCentral.shared.selectedCurve?.id == saved.id {
                            curveMessage = "已保存并设为当前目标曲线「\(saved.name)」。"
                        } else {
                            curveMessage = "已保存曲线「\(saved.name)」，当前目标曲线没有改变。"
                        }
                    })
                }
                CapsuleButton("直接生成曲线", style: .secondary, enabled: record.samples.count >= 2) {
                    let created = curves.add(from: record)
                    let central = ERoastCentral.shared
                    if central.followState == .active {
                        curveMessage = "已保存曲线「\(created.name)」（正在跟随当前曲线，未自动切换）。"
                    } else {
                        central.selectedCurve = created
                        curveMessage = "已生成并选为当前目标曲线。回到「烘焙」页或打开「目标曲线」面板就可以开始跟随。"
                    }
                }
            }
            if let curveMessage {
                Text(curveMessage)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 独立隔离的复盘对照选择器：接收静态快照、不订阅任何高频状态，滚动列表绝不闪回顶部。
private struct ComparisonPickerSheet: View {
    let curves: [RoastCurve]
    let roasts: [RoastRecord]
    let selectedName: String?
    @Binding var isPresented: Bool
    let onSelect: (RoastCurve?) -> Void

    @State private var tab: PickerTab = .curves
    @State private var query = ""

    private enum PickerTab: String, CaseIterable {
        case curves = "目标曲线"
        case roasts = "历史记录"
    }

    private var filteredCurves: [RoastCurve] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return curves }
        return curves.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.beanName.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredRoasts: [RoastRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return roasts }
        return roasts.filter {
            $0.beanName.localizedCaseInsensitiveContains(q) || $0.note.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "选择对照曲线") { isPresented = false }

            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(PickerTab.allCases, id: \.self) { item in
                        let active = tab == item
                        Button {
                            tab = item
                        } label: {
                            Text(item.rawValue)
                                .font(Theme.text(12, active ? .semibold : .medium))
                                .foregroundStyle(active ? Theme.bg : Theme.fg2)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(Capsule().fill(active ? Theme.fg : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Capsule().fill(Theme.fill))

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.fg3)
                    TextField("按名称或备注筛选…", text: $query)
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.fg3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(Theme.fill))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Hairline()

            ScrollView {
                LazyVStack(spacing: 0) {
                    if selectedName != nil {
                        Button {
                            onSelect(nil)
                            isPresented = false
                        } label: {
                            HStack {
                                Text("关闭当前对照")
                                    .font(Theme.text(13, .medium))
                                    .foregroundStyle(Theme.red)
                                Spacer()
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.red)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Hairline().padding(.leading, 20)
                    }

                    switch tab {
                    case .curves:
                        if filteredCurves.isEmpty {
                            emptyHint(curves.isEmpty ? "曲线库里还没有目标曲线" : "没有匹配的目标曲线")
                        } else {
                            ForEach(filteredCurves) { curve in
                                pickerRow(
                                    title: curve.name,
                                    subtitle: "\(Format.clock(curve.durationSeconds)) · \(curve.beanName.isEmpty ? "\(curve.temperatures.count) 点" : curve.beanName)",
                                    selected: selectedName == curve.name
                                ) {
                                    onSelect(curve)
                                    isPresented = false
                                }
                                Hairline().padding(.leading, 20)
                            }
                        }
                    case .roasts:
                        if filteredRoasts.isEmpty {
                            emptyHint(roasts.isEmpty ? "没有其他可对比的历史记录" : "没有匹配的历史记录")
                        } else {
                            ForEach(filteredRoasts) { past in
                                let label = past.beanName.isEmpty
                                    ? Format.dateTime(past.startedAt)
                                    : "\(past.beanName)（\(Format.day(past.startedAt))）"
                                let sub = [
                                    Format.clock(past.durationSeconds),
                                    past.dropTemperature.map { "出豆 \(Format.temp($0))℃" },
                                    past.developmentPercent.map { String(format: "DTR %.1f%%", $0) },
                                ].compactMap { $0 }.joined(separator: " · ")
                                pickerRow(
                                    title: label,
                                    subtitle: sub,
                                    selected: selectedName == label
                                ) {
                                    var converted = RoastCurve.from(record: past)
                                    converted.name = label
                                    onSelect(converted)
                                    isPresented = false
                                }
                                Hairline().padding(.leading, 20)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear {
            if curves.isEmpty && !roasts.isEmpty {
                tab = .roasts
            }
        }
    }

    private func pickerRow(title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.text(14, .medium))
                        .foregroundStyle(selected ? Theme.accent : Theme.fg)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Theme.number(12))
                        .foregroundStyle(Theme.fg3)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(Theme.text(13))
            .foregroundStyle(Theme.fg3)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
    }
}
