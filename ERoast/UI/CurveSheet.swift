import SwiftUI
import UniformTypeIdentifiers

/// 目标曲线面板：导入 Artisan 的 .alog、用记录生成曲线、选择曲线，以及开始/停止跟随。
struct CurveSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var curves: CurveStore
    @Binding var isPresented: Bool

    @State private var showImporter = false
    @State private var confirmFollow = false
    @State private var confirmDelete: RoastCurve?
    @State private var importError: String?

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    /// 当前这一锅够长的话，可以拿它生成曲线
    private var canMakeFromRecord: Bool {
        central.liveRecord.samples.count >= 60
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "目标曲线") { isPresented = false }
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    followSection
                    curveSection
                    Text("曲线是一串每秒的目标豆温。跟随开始后，app 按烘豆机的计时每秒写入一次目标温度，并打开机器的 PID；走完整条曲线会自动关闭 PID。启动、投豆、停止和排豆仍然在机器面板上操作。")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
        }
        // .alog 是系统不认识的扩展名，在「文件」里会被置灰；声明成我们自己的类型，
        // 再放宽到任意文件，保证一定能选中
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType(importedAs: "com.somno25.alog"), .plainText, .json, .data, .item],
                      allowsMultipleSelection: false) { result in
            importCurve(result)
        }
        .confirmationDialog("开始跟随这条曲线？", isPresented: $confirmFollow, titleVisibility: .visible) {
            Button("开始跟随") {
                _ = central.startFollowing()
            }
        } message: {
            Text("app 会打开烘豆机的 PID，并从当前计时处开始，每秒写入「\(central.selectedCurve?.name ?? "")」的目标温度。请先投豆，并把计时清零。")
        }
        .confirmationDialog("删除「\(confirmDelete?.name ?? "")」？", isPresented: Binding(
            get: { confirmDelete != nil },
            set: { if !$0 { confirmDelete = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let curve = confirmDelete { delete(curve) }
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

    // MARK: - 跟随

    private var followSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "跟随", trailing: central.selectedCurve.map { "已选 \($0.name)" })
            if settings.allowsControl {
                if central.followState == .active {
                    CapsuleButton("停止跟随，关闭 PID", style: .danger) {
                        central.stopFollowing()
                    }
                    Text("正在跟随「\(central.selectedCurve?.name ?? "")」。要结束请点上面的按钮；直接断开蓝牙或退出 app，机器上的 PID 可能仍然开着。")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg2)
                } else {
                    CapsuleButton("开始跟随", style: .primary,
                                  enabled: isReady && central.selectedCurve != nil) {
                        confirmFollow = true
                    }
                    if !isReady {
                        Caption(text: "需要先连接烘豆机")
                    } else if central.selectedCurve == nil {
                        Caption(text: "先在下面选择一条曲线")
                    } else {
                        Caption(text: "按当前计时开始；如果计时还没清零，请先在机器上清零并投豆")
                    }
                }
            } else {
                Text("还没有允许发送指令。打开下面的开关后，才能让 app 按曲线向烘豆机写入目标温度。")
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingRow(title: "允许向烘豆机发送指令",
                       subtitle: settings.allowsControl ? "跟随曲线时会写入目标温度和 PID 开关" : "关闭时只读取数据") {
                Toggle("", isOn: $settings.allowsControl)
                    .labelsHidden()
                    .tint(Theme.fg)
            }
        }
    }

    // MARK: - 曲线列表

    private var curveSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "曲线", trailing: "\(curves.curves.count) 条")
            if curves.curves.isEmpty {
                Text("还没有曲线。导入一份 Artisan 的 .alog 文件，或者烘完一锅后用它的记录生成。")
                    .font(Theme.text(13))
                    .foregroundStyle(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(curves.curves) { curve in
                curveRow(curve)
            }
            HStack(spacing: 12) {
                CapsuleButton("导入 .alog") {
                    showImporter = true
                }
                CapsuleButton("用当前这锅生成", enabled: canMakeFromRecord) {
                    makeCurve()
                }
            }
        }
    }

    private func curveRow(_ curve: RoastCurve) -> some View {
        let isSelected = central.selectedCurve?.id == curve.id
        return HStack(spacing: 12) {
            CurvePreview(curve: curve)
                .frame(width: 96)
            Button {
                if central.followState == .active, isSelected {
                    // 正在跟随的就是它：换曲线之前先停
                    central.stopFollowing()
                }
                central.selectedCurve = curve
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

    private func importCurve(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let curve = try curves.importAlog(data: data, suggestedName: url.lastPathComponent)
            if central.followState == .active {
                central.stopFollowing()
            }
            central.selectedCurve = curve
        } catch let error as AlogReader.ReaderError {
            switch error {
            case .notText: importError = "这个文件不是文本格式的 .alog。"
            case .notDictionary: importError = "这个文件不是 Artisan 的 .alog 文件。"
            case .noBeanTemperatures: importError = "文件里没有豆温数据（temp2）。"
            }
        } catch {
            importError = error.localizedDescription
        }
    }

    private func makeCurve() {
        if central.followState == .active {
            central.stopFollowing()
        }
        central.selectedCurve = curves.add(from: central.liveRecord)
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

/// 保存当前这一锅：豆名、重量、备注。保存后可以导出成 Artisan 的 .alog，或者生成目标曲线。
struct SaveRecordSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    /// 打开时的快照
    let record: RoastRecord

    @State private var beanName = ""
    @State private var weightGrams: Double?
    @State private var note = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section("这一锅") {
                    LabeledContent("时长") { Text(Format.clock(record.durationSeconds)) }
                    LabeledContent("出豆温度") { Text(Format.temp(record.dropTemperature) + " ℃") }
                    if let firstCrack = record.firstCrack {
                        LabeledContent("一爆") {
                            Text("\(Format.clock(firstCrack.second)) · \(Format.temp(firstCrack.beanTemp)) ℃")
                        }
                    }
                    if let percent = record.developmentPercent {
                        LabeledContent("发展占比") { Text(String(format: "%.0f %%", percent)) }
                    }
                }
                Section("豆子") {
                    TextField("豆名，例如 埃塞俄比亚 耶加雪菲", text: $beanName)
                    TextField("重量（克）", value: $weightGrams, format: .number)
                        .keyboardType(.decimalPad)
                }
                Section("备注") {
                    TextField("烘焙日期、风味、下次要调整的地方", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("保存这一锅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        settings.lastBeanName = beanName
                        central.saveRecording(beanName: beanName, weightGrams: weightGrams, note: note)
                        dismiss()
                    }
                    .disabled(record.samples.isEmpty)
                }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            beanName = settings.lastBeanName
        }
    }
}
