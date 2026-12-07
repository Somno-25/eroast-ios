import SwiftUI

/// 主页面：曲线在最前面——读数、温度曲线和升温率/火力/风力三条小图、目标曲线、事件标记。
/// 启动烘焙、投豆、停止和火力、风力的加减固定在屏幕底部，烘豆时不用滚动就能点到。
struct RoastView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var showDevices: Bool
    @Binding var showCurves: Bool

    /// 每秒跳一次，让「数据 N 秒前」保持准确
    @State private var tick = false
    /// 正在输入的火力或风力寄存器地址（共用一个键盘「完成」按钮，避免出现两个）
    @FocusState private var focusedPowerAddress: Int?
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private static let quickEvents: [RoastEventKind] = [.drying, .firstCrack, .firstCrackEnd, .secondCrack, .drop]

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var telemetry: Telemetry? {
        isReady ? central.telemetry : nil
    }

    /// 断开后保留已画的曲线，这一锅已经自动存进「记录」
    private var hasChart: Bool {
        isReady || !central.samples.isEmpty
    }

    private var xMax: Int {
        RoastChart.xMax(samples: central.samples, curve: central.selectedCurve)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                readouts
                if hasChart {
                    followBanner
                    chartSection
                } else {
                    emptyChart
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isReady && hasChart {
                controlBar
            }
        }
        .onReceive(ticker) { _ in tick.toggle() }
    }

    // MARK: - 读数

    private var readouts: some View {
        let telemetry = telemetry
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.temp(telemetry?.beanTemp))
                    .font(Theme.number(60, .light))
                    .foregroundStyle(Theme.fg)
                Text("℃")
                    .font(Theme.text(20))
                    .foregroundStyle(Theme.fg3)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(central.isRecording ? Format.clock(telemetry?.seconds) : "--:--")
                        .font(Theme.number(28, .light))
                        .foregroundStyle(central.isRecording ? Theme.fg : Theme.fg3)
                    Text(central.isRecording ? "计时" : "待机")
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                }
            }
            if !isReady, let error = central.lastError {
                Text(error)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 曲线跟随

    @ViewBuilder
    private var followBanner: some View {
        switch central.followState {
        case .idle, .active:
            // 正在跟随时不再额外占一行横幅；状态直接体现在下方 PID 标签和目标曲线行里
            EmptyView()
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

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            curveRow
            if isReady {
                rorTakeoverBar
            }
            RoastChart(samples: central.samples,
                       showsTarget: settings.showsTargetLine && central.selectedCurve == nil,
                       curve: central.selectedCurve,
                       events: central.events)
            RoastLanes(samples: central.samples, xMax: xMax)
            legend
            if central.isRecording {
                recordingBar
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
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text("豆温").font(Theme.text(11)).foregroundStyle(Theme.fg3)
            }
            dashedLegend(central.selectedCurve == nil ? "目标" : "目标曲线")
            Spacer(minLength: 4)
            if isReady {
                Text("目标 \(Format.temp(telemetry?.targetTemp)) ℃")
                    .font(Theme.number(11))
                    .foregroundStyle(Theme.fg2)
                pidBadge
                if freshness != "" {
                    Text(freshness)
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                }
            }
        }
    }

    /// PID 状态胶囊：曲线跟随时点一下即可关闭 PID、切回手动控制，不再单独摆红色「停止跟随」按钮
    @ViewBuilder
    private var pidBadge: some View {
        let isOn = telemetry?.pidEnabled == true || central.followState == .active
        if central.followState == .active {
            Button {
                central.stopFollowing()
            } label: {
                Text("PID 开")
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.fg))
            }
            .buttonStyle(PressFeedback())
        } else {
            Text(isOn ? "PID 开" : "PID 关")
                .font(Theme.text(11))
                .foregroundStyle(isOn ? Theme.fg : Theme.fg3)
        }
    }

    private func dashedLegend(_ label: String) -> some View {
        HStack(spacing: 6) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 1))
                path.addLine(to: CGPoint(x: 14, y: 1))
            }
            .stroke(Theme.fg3, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
            .frame(width: 14, height: 2)
            Text(label).font(Theme.text(11)).foregroundStyle(Theme.fg3)
        }
    }

    private var freshness: String {
        guard isReady, let last = central.lastDataAt else { return "" }
        let age = Date().timeIntervalSince(last)
        if age < 3 { return "实时" }
        return "数据 \(Int(age)) 秒前"
    }

    /// 目标 RoR 接管条：未开启时紧凑单行按钮；开启后可直接 ±0.5 调节目标升温率并随时退出。
    private var rorTakeoverBar: some View {
        HStack(spacing: 8) {
            if central.rorTakeoverActive {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text("RoR 接管")
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.accent)
                Spacer(minLength: 4)
                Button { central.adjustTargetRoR(by: -0.5) } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.panel))
                }
                .buttonStyle(.plain)
                Text(String(format: "%.1f ℃/m", central.targetRoR))
                    .font(Theme.number(12, .semibold))
                    .foregroundStyle(Theme.fg)
                    .frame(width: 68)
                Button { central.adjustTargetRoR(by: 0.5) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.fg)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Theme.panel))
                }
                .buttonStyle(.plain)
                Button("退出") {
                    central.stopRoRTakeover()
                }
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.fg))
                .buttonStyle(PressFeedback())
            } else {
                Text("目标 RoR 接管")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg3)
                Text(String(format: "%.1f ℃/min", central.targetRoR))
                    .font(Theme.number(12, .medium))
                    .foregroundStyle(Theme.fg2)
                Spacer(minLength: 4)
                Button { central.adjustTargetRoR(by: -0.5) } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Theme.panel))
                }
                .buttonStyle(.plain)
                Button { central.adjustTargetRoR(by: 0.5) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.fg2)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Theme.panel))
                }
                .buttonStyle(.plain)
                Button("接管") {
                    central.startRoRTakeover()
                }
                .font(Theme.text(11, .medium))
                .foregroundStyle(Theme.fg)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.panel).overlay(Capsule().stroke(Theme.line2, lineWidth: 0.5)))
                .buttonStyle(PressFeedback())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.6)))
    }

    /// 选中的目标曲线，紧凑单行放在曲线图上方，永不被底部控制区挡住。
    private var curveRow: some View {
        Button {
            showCurves = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "point.tapped.down.curvepath")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(central.followState == .active ? Theme.accent : Theme.fg2)
                Text(central.followState == .active ? "跟随中" : "目标曲线")
                    .font(Theme.text(12))
                    .foregroundStyle(central.followState == .active ? Theme.accent : Theme.fg3)
                Text(central.selectedCurve.map { "\($0.name) · \(Format.clock($0.durationSeconds))" } ?? "选择或导入 .alog")
                    .font(Theme.text(13, .medium))
                    .foregroundStyle(Theme.fg)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.6)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }

    // MARK: - 控制

    /// 固定在底部：启动烘焙、投豆、停止，以及火力、风力的加减。指令的顺序与官方 app 一致。
    private var controlBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                CapsuleButton("启动", tint: sending("启动烘焙") ? Theme.accent : nil) {
                    central.startRoasting()
                }
                CapsuleButton("投豆", style: .primary, tint: sending("投豆") ? Theme.accent : nil) {
                    central.charge()
                }
                CapsuleButton("排豆", tint: sending("排豆") ? Theme.accent : nil) {
                    central.dropBeans()
                }
                CapsuleButton("停止", style: .danger, tint: sending("停止") ? Theme.accent : nil) {
                    central.stopRoasting()
                }
            }
            HStack(alignment: .top, spacing: 20) {
                powerControl("火力", address: RegisterMap.Address.firePower, stepTenths: 50)
                powerControl("风力", address: RegisterMap.Address.windPower, stepTenths: 10)
            }
            feedbackLine
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if focusedPowerAddress != nil {
                    Spacer()
                    Button("完成") {
                        focusedPowerAddress = nil
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            Rectangle()
                .fill(Theme.bg)
                .overlay(alignment: .top) { Hairline() }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// 这条指令是否正在等机器确认
    private func sending(_ prefix: String) -> Bool {
        guard let feedback = central.controlFeedback, feedback.state == .sending else { return false }
        return feedback.text.hasPrefix(prefix)
    }

    /// 最近一条指令的结果。高度固定，出现和消失时控制区不会跳动。
    @ViewBuilder
    private var feedbackLine: some View {
        let feedback = central.controlFeedback
        HStack(spacing: 6) {
            switch feedback?.state {
            case .sending:
                ProgressView()
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                Text("正在发送「\(feedback?.text ?? "")」…")
            case .ok:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.green)
                Text(feedback?.text ?? "")
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(Theme.red)
                Text(feedback?.text ?? "")
            case nil:
                Text("投豆会清零计时并开始跟随；排豆不会让机器停下，停机请点「停止」。")
            }
        }
        .font(Theme.text(11))
        .foregroundStyle(feedback?.state == .failed ? Theme.red : Theme.fg3)
        .lineLimit(1)
        .frame(height: 16, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: feedback)
    }

    private func powerControl(_ name: String, address: Int, stepTenths: Int) -> some View {
        let value = central.commandedValue(at: address).map { Double($0) / 10 }
        return VStack(alignment: .leading, spacing: 8) {
            Text(name)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            HStack(spacing: 10) {
                stepButton("minus") {
                    central.adjust(address, name: name, byTenths: -stepTenths)
                }
                PowerField(address: address, name: name, value: value, focusedAddress: $focusedPowerAddress)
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
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
    }

    // MARK: - 记录与事件

    private var record: RoastRecord { central.liveRecord }

    private var recordingBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 固定 5 列等宽单行：标记任何事件后按钮位置与宽度都不变，不再奇怪重排
            HStack(spacing: 6) {
                ForEach(Self.quickEvents) { kind in
                    eventChip(kind)
                }
            }
            developmentLine
        }
    }

    /// 同一种事件只记一次：标过的按钮显示时刻，再点一下取消。
    private func eventChip(_ kind: RoastEventKind) -> some View {
        let event = record.event(kind)
        return Button {
            central.markEvent(kind)
        } label: {
            VStack(spacing: 2) {
                Text(kind.label)
                    .font(Theme.text(12, event != nil ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(event.map { Format.clock($0.second) } ?? "--:--")
                    .font(Theme.number(10))
                    .opacity(event != nil ? 0.9 : 0.45)
            }
            .foregroundStyle(event != nil ? Theme.bg : Theme.fg2)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(event != nil ? Theme.fg : Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .disabled(!isReady)
        .opacity(isReady ? 1 : 0.5)
    }

    /// 一爆之后显示发展时间与发展率
    @ViewBuilder
    private var developmentLine: some View {
        if let firstCrack = record.firstCrack {
            HStack(spacing: 12) {
                Text("一爆 \(Format.clock(firstCrack.second)) · \(Format.temp(firstCrack.beanTemp)) ℃")
                if let development = record.developmentSeconds {
                    Text("发展 \(Format.clock(development))")
                }
                if let percent = record.developmentPercent {
                    Text(String(format: "发展率 %.1f %%", percent))
                }
                Spacer()
            }
            .font(Theme.number(12))
            .foregroundStyle(Theme.fg2)
        }
    }
}

/// 火力、风力的数值：点一下可以直接输入 0–100 的百分比，旁边的加减号仍然能用。
private struct PowerField: View {
    let address: Int
    let name: String
    /// 机器上现在的值（%）
    let value: Double?
    var focusedAddress: FocusState<Int?>.Binding
    @EnvironmentObject var central: ERoastCentral
    @State private var text = ""

    private var isFocused: Bool { focusedAddress.wrappedValue == address }

    private static func display(_ value: Double?) -> String {
        value.map { String(format: "%.1f %%", $0) } ?? "--"
    }

    private var placeholder: String {
        value.map { String(format: "%.1f", $0) } ?? "0–100"
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(.decimalPad)
            .focused(focusedAddress, equals: address)
            .multilineTextAlignment(.trailing)
            .font(Theme.number(15, .medium))
            .foregroundStyle(Theme.fg)
            .frame(maxWidth: .infinity)
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in
                if focused {
                    // 点击即清空直接输入新值，原值作为占位提示显示；不输入直接完成则保持原值不变
                    text = ""
                } else {
                    commit()
                }
            }
            .onChange(of: value) { _, newValue in
                // 没在输入时跟着机器的读数变
                if !isFocused { text = Self.display(newValue) }
            }
            .onAppear { text = Self.display(value) }
    }

    private func commit() {
        defer { text = Self.display(central.commandedValue(at: address).map { Double($0) / 10 }) }
        guard let percent = Double(text.trimmingCharacters(in: .whitespaces)), percent >= 0, percent <= 100 else { return }
        // 值没有变就不发指令
        if let value, abs(value - percent) < 0.05 { return }
        central.setPower(address, name: name, percent: percent)
    }
}
