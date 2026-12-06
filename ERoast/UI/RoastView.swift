import SwiftUI

/// 主页面：实时读数 + 曲线 + 事件标记 + 曲线跟随。
/// 启动、停止、投豆、排豆仍然只在机器面板上操作；这里能改机器状态的只有「跟随曲线」。
struct RoastView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var showDevices: Bool
    @Binding var showCurves: Bool
    @State private var showSave = false

    /// 每秒跳一次，让「数据 N 秒前」保持准确
    @State private var tick = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private static let quickEvents: [RoastEventKind] = [.drying, .firstCrack, .firstCrackEnd, .secondCrack, .drop]

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var telemetry: Telemetry? {
        isReady ? central.telemetry : nil
    }

    /// 断开后保留已画的曲线，方便把这一锅保存下来
    private var hasChart: Bool {
        isReady || !central.samples.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                readouts
                if hasChart {
                    followBanner
                    if isReady {
                        controlCard
                    }
                    // 标记按钮要随手能点到，放在曲线上面，不用滚动
                    if central.isRecording {
                        recordingBar
                    }
                    chartSection
                } else {
                    emptyChart
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .onReceive(ticker) { _ in tick.toggle() }
        .task {
            // 演示模式：直接打开保存面板
            if Demo.screen == .save {
                try? await Task.sleep(for: .milliseconds(600))
                showSave = true
            }
        }
        .sheet(isPresented: $showSave) {
            SaveRecordSheet(record: central.liveRecord)
        }
    }

    // MARK: - 读数

    private var readouts: some View {
        let telemetry = telemetry
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.temp(telemetry?.beanTemp))
                    .font(Theme.number(76, .light))
                    .foregroundStyle(Theme.fg)
                Text("℃")
                    .font(Theme.text(20))
                    .foregroundStyle(Theme.fg3)
            }
            HStack(spacing: 28) {
                metric("计时", Format.clock(telemetry?.seconds))
                metric("升温率", isReady ? (central.ror.map { String(format: "%.1f", $0) } ?? "--") : "--", unit: "℃/min")
                metric("目标", Format.temp(telemetry?.targetTemp), unit: "℃")
            }
            if !isReady, let error = central.lastError {
                Text(error)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metric(_ title: String, _ value: String, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Theme.number(20, .medium))
                    .foregroundStyle(Theme.fg)
                if let unit {
                    Text(unit)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                }
            }
        }
    }

    // MARK: - 曲线跟随

    @ViewBuilder
    private var followBanner: some View {
        switch central.followState {
        case .idle:
            EmptyView()
        case .active:
            banner("正在跟随「\(central.selectedCurve?.name ?? "")」", symbol: "waveform.path") {
                CapsuleButton("停止", style: .danger) {
                    central.stopFollowing()
                }
                .frame(width: 72)
            }
        case .finished:
            banner("曲线已走完，已关闭 PID", symbol: "checkmark.circle") {
                CapsuleButton("知道了") {
                    central.dismissFollowNotice()
                }
                .frame(width: 84)
            }
        case .interrupted(let message):
            banner(message, symbol: "exclamationmark.circle") {
                CapsuleButton("知道了") {
                    central.dismissFollowNotice()
                }
                .frame(width: 84)
            }
        }
    }

    private func banner<Trailing: View>(_ text: String, symbol: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.fg)
            Text(text)
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill))
    }

    // MARK: - 曲线

    @ViewBuilder
    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoastChart(samples: central.samples,
                       showsTarget: settings.showsTargetLine && central.selectedCurve == nil,
                       curve: central.selectedCurve,
                       events: central.events)
            legend
            curveRow
            if isReady {
                parameters
            }
        }
    }

    private var emptyChart: some View {
        VStack(spacing: 10) {
            Text(central.isScanning ? "正在搜索烘豆机…" : "还没有连接烘豆机")
                .font(Theme.text(14, .medium))
                .foregroundStyle(Theme.fg)
            Text("连接后这里显示实时温度曲线")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg3)
            CapsuleButton("连接烘豆机", style: .primary) {
                showDevices = true
            }
            .frame(width: 140)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 240)
        .background(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .fill(Theme.fill.opacity(0.5))
        )
    }

    private var legend: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text("豆温").font(Theme.text(11)).foregroundStyle(Theme.fg3)
            }
            dashedLegend(central.selectedCurve == nil ? "目标" : "目标曲线")
            Spacer()
            Text(freshness)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
        }
    }

    private func dashedLegend(_ label: String) -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .foregroundStyle(Theme.fg3)
                .frame(width: 14, height: 0.5)
            Text(label).font(Theme.text(11)).foregroundStyle(Theme.fg3)
        }
    }

    private var freshness: String {
        guard isReady, let last = central.lastDataAt else { return "" }
        let age = Date().timeIntervalSince(last)
        if age < 3 { return "实时" }
        return "数据 \(Int(age)) 秒前"
    }

    /// 选中的目标曲线，点一下进入曲线面板（导入、选择、跟随）
    private var curveRow: some View {
        Button {
            showCurves = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "point.tapped.down.curvepath")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.fg2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("目标曲线")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg3)
                    Text(central.selectedCurve.map { "\($0.name) · \($0.durationSeconds / 60) 分 \($0.durationSeconds % 60) 秒" } ?? "导入 Artisan 曲线，或用一锅的记录生成")
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.fg3)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var parameters: some View {
        let telemetry = telemetry
        return VStack(spacing: 0) {
            DataRow(label: "火力", value: Format.percent(telemetry?.firePower) + " %")
            Hairline()
            DataRow(label: "风力", value: Format.percent(telemetry?.windPower) + " %")
            Hairline()
            DataRow(label: "PID", value: telemetry?.pidEnabled == true ? "开" : "关")
        }
    }

    // MARK: - 控制

    /// 启动烘焙、投豆、停止，以及火力、风力的加减。指令的顺序与官方 app 一致。
    private var controlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                CapsuleButton("启动烘焙") {
                    central.startRoasting()
                }
                CapsuleButton("投豆", style: .primary) {
                    central.charge()
                }
                CapsuleButton("停止", style: .danger) {
                    central.stopRoasting()
                }
            }
            HStack(alignment: .top, spacing: 20) {
                powerControl("火力", address: RegisterMap.Address.firePower, stepTenths: 50)
                powerControl("风力", address: RegisterMap.Address.windPower, stepTenths: 10)
            }
            Text("投豆会把计时清零；选中了目标曲线时，还会打开 PID 并开始跟随。火力每次加减 5 %，风力每次加减 1 %。")
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.5)))
    }

    private func powerControl(_ name: String, address: Int, stepTenths: Int) -> some View {
        let value = central.commandedValue(at: address).map { Double($0) / 10 }
        return VStack(alignment: .leading, spacing: 8) {
            Text(name)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg3)
            HStack(spacing: 10) {
                stepButton("minus") {
                    central.adjust(address, name: name, byTenths: -stepTenths)
                }
                Text(value.map { String(format: "%.1f %%", $0) } ?? "--")
                    .font(Theme.number(15, .medium))
                    .foregroundStyle(Theme.fg)
                    .frame(maxWidth: .infinity)
                stepButton("plus") {
                    central.adjust(address, name: name, byTenths: stepTenths)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func stepButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Theme.fill))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 记录与事件

    private var record: RoastRecord { central.liveRecord }

    private var recordingBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(Theme.accent).frame(width: 6, height: 6)
                    Text("记录中 · \(Format.clock(central.samples.last?.second))")
                        .font(Theme.text(13, .medium))
                        .foregroundStyle(Theme.fg)
                }
                Spacer()
                CapsuleButton("保存") {
                    showSave = true
                }
                .frame(width: 72)
            }
            HStack(spacing: 8) {
                ForEach(Self.quickEvents) { kind in
                    eventChip(kind)
                }
            }
            developmentLine
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.5)))
    }

    private func eventChip(_ kind: RoastEventKind) -> some View {
        let marked = record.event(kind) != nil
        return Button {
            central.markEvent(kind)
        } label: {
            Text(kind.label)
                .font(Theme.text(12, marked ? .medium : .regular))
                .foregroundStyle(marked ? Theme.bg : Theme.fg2)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(marked ? Theme.fg : Theme.fill))
        }
        .buttonStyle(.plain)
        .disabled(!isReady)
        .opacity(isReady ? 1 : 0.5)
    }

    /// 一爆之后显示发展时间和发展率
    @ViewBuilder
    private var developmentLine: some View {
        if let firstCrack = record.firstCrack {
            HStack(spacing: 14) {
                Text("一爆 \(Format.clock(firstCrack.second)) · \(Format.temp(firstCrack.beanTemp)) ℃")
                if let development = record.developmentSeconds {
                    Text("发展 \(Format.clock(development))")
                }
                if let percent = record.developmentPercent {
                    Text(String(format: "占比 %.0f %%", percent))
                }
                Spacer()
            }
            .font(Theme.text(12))
            .foregroundStyle(Theme.fg2)
        }
    }
}
