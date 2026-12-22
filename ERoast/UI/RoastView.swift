import SwiftUI

/// 主页面（对齐 Stitch 方案 A + 变体 1 视觉规范）：
/// 顶栏读数（大号豆温 + 右侧耗时/PID/实时RoR）→ 单行白卡（目标曲线 | RoR 接管）→
/// 大画幅温度曲线白卡（上下斜向引线旗标）→ 三线合一小图白卡 → 固定 5 列事件栏 → 底部胶囊控制坞。
struct RoastView: View {
    @EnvironmentObject var central: ERoastCentral
    @EnvironmentObject var settings: AppSettings
    @Binding var showDevices: Bool
    @Binding var showCurves: Bool
    /// 宽屏横板模式（iPad 横屏 / macOS 窗口）
    var isWide: Bool = false
    /// 宽屏下点击目标曲线直接切到「曲线库」工作区
    var onOpenCurvesWorkspace: (() -> Void)? = nil

    /// 正在输入的火力或风力寄存器地址（共用一个键盘「完成」按钮，避免出现两个）
    @FocusState private var focusedPowerAddress: Int?
    /// 点击键盘「完成」时递增，仅由 PowerField 响应提交，失焦不再误发半截输入
    @State private var powerCommitToken = 0
    /// 独立绑定到各触发按钮的确认弹窗状态，确保 iOS 26+ Liquid Glass 气泡紧贴所点按钮弹出，不遮挡顶部豆温
    @State private var confirmStop = false
    @State private var confirmDrop = false
    @State private var confirmReCharge = false
    @State private var confirmDisableAutoWind = false
    @State private var confirmDisableAutoDrop = false
    /// 主温度图与下方 RoR/火风小图共享的联动查点秒数
    @State private var scrubbedSecond: Double?

    /// 只放可以再点一次取消的阶段标记。「出豆」会立即结束本锅记录，由「排豆」落点，不放在这里
    private static let quickEvents: [RoastEventKind] = [.drying, .firstCrack, .firstCrackEnd, .secondCrack]

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    private var telemetry: Telemetry? {
        isReady ? central.telemetry : nil
    }

    /// 断连后保留最后一帧读数供主屏置灰展示，不瞬间清空成 `--`
    private var displayTelemetry: Telemetry? {
        telemetry ?? central.lastDisconnectedTelemetry
    }

    /// 当前实际生效的目标温度（优先 RoR 接管实时目标 → 跟随曲线当前秒目标 → 机器 R9 目标）
    private var activeTargetTemp: Double? {
        if central.rorTakeoverActive {
            return central.rorCurrentTargetTemp ?? displayTelemetry?.targetTemp
        }
        if central.followState == .active,
           let sec = displayTelemetry?.seconds,
           let curveTarget = central.selectedCurve?.target(at: sec) {
            return curveTarget
        }
        if displayTelemetry?.pidEnabled == true {
            return displayTelemetry?.targetTemp
        }
        return nil
    }

    private var deltaTemp: Double? {
        guard let bt = displayTelemetry?.beanTemp, let target = activeTargetTemp else { return nil }
        return bt - target
    }

    /// 烘焙途中断连：读数、控制按钮都留在原位置灰，不让界面塌掉
    private var isDisconnectedMidRoast: Bool {
        !isReady && central.lastDisconnectedTelemetry != nil
    }

    /// 烘焙中（含途中断连）突出「排豆」、弱化「投豆」
    private var isMidRoast: Bool { central.isRecording || isDisconnectedMidRoast }

    /// 断开后保留已画的曲线，这一锅已经自动存进「记录」
    private var hasChart: Bool {
        isReady || !central.samples.isEmpty
    }

    private var xMax: Int {
        RoastChart.xMax(samples: central.samples, curve: central.selectedCurve)
    }

    var body: some View {
        if isWide {
            wideBody
        } else {
            compactBody
        }
    }

    private func triggerStop() {
        if central.isRecording {
            confirmStop = true
        } else {
            central.stopRoasting()
        }
    }

    private func triggerDrop() {
        if central.isRecording {
            confirmDrop = true
        } else {
            central.dropBeans()
        }
    }

    private func triggerCharge() {
        if central.isRecording {
            confirmReCharge = true
        } else {
            central.charge()
        }
    }

    private func commitFocusedPower() {
        powerCommitToken &+= 1
        focusedPowerAddress = nil
    }

    private var compactBody: some View {
        Group {
            if hasChart {
                // 全屏自适应布局：主温度图自动吃满剩余纵向高度，彻底消除事件栏与底部控制区之间的大片空白
                VStack(alignment: .leading, spacing: 8) {
                    readouts
                    disconnectBanner
                    followBanner
                    automationBadges
                    chartSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        readouts
                        disconnectBanner
                        automationBadges
                        curveAndRoRBar
                        emptyChart
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if (isReady || isDisconnectedMidRoast) && hasChart {
                controlBar
            }
        }
    }

    // MARK: - iPad / Mac 整屏横板双栏工作台（左全幅双图+事件栏 | 右贴边控台）

    private var wideBody: some View {
        HStack(spacing: 0) {
            // 左主画布区
            VStack(alignment: .leading, spacing: 10) {
                disconnectBanner
                followBanner
                automationBadges
                if hasChart {
                    RoastChart(samples: central.samples,
                               showsTarget: central.rorTakeoverActive || (settings.showsTargetLine && central.selectedCurve == nil),
                               curve: central.selectedCurve,
                               events: central.events,
                               height: nil,
                               externalSelectedSecond: $scrubbedSecond)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.panel)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                        )
                        .layoutPriority(1)

                    RoastLanes(samples: central.samples, xMax: xMax, horizontal: true, selectedSecond: scrubbedSecond)

                    if isReady || !central.events.isEmpty {
                        recordingBar
                    }
                } else {
                    emptyChart
                        .frame(maxHeight: .infinity)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(Theme.line)
                .frame(width: 0.5)

            // 右侧全高控制栏（右手区操作绝不遮挡曲线）
            wideControlRail
                .frame(width: 332)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .erKeyboardDoneToolbar(visible: focusedPowerAddress != nil) {
            commitFocusedPower()
        }
    }

    private var wideControlRail: some View {
        let shown = displayTelemetry
        let isStale = !isReady && central.lastDisconnectedTelemetry != nil
        return VStack(alignment: .leading, spacing: 14) {
            // 顶部大号豆温 + 右侧计时 / PID / RoR（严格单行不折行）
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(isStale ? "最后豆温" : "实时豆温")
                            .font(Theme.text(11))
                            .foregroundStyle(isStale ? Theme.red : Theme.fg3)
                        if isReady && central.telemetryStaleSeconds >= 4 {
                            staleBadge
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(Format.temp(shown?.beanTemp))
                            .font(Theme.number(42, .light))
                            .foregroundStyle(isStale ? Theme.fg3 : Theme.fg)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: true, vertical: false)
                        Text("℃")
                            .font(Theme.text(15))
                            .foregroundStyle(Theme.fg3)
                            .fixedSize()
                    }
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 4) {
                    Text((central.isRecording || isStale) ? Format.clock(shown?.seconds) : "--:--")
                        .font(Theme.number(22, .medium))
                        .foregroundStyle(central.isRecording ? Theme.fg : Theme.fg3)
                        .lineLimit(1)
                        .fixedSize()
                    HStack(spacing: 5) {
                        if isReady { pidBadge }
                        Text(rorText)
                            .font(Theme.number(12, .medium))
                            .foregroundStyle(Theme.fg2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }

            liveMetricsStrip

            if !isReady, central.lastDisconnectedTelemetry == nil, let error = central.lastError {
                Text(error)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Hairline()

            // 目标曲线 & 目标 RoR 接管卡
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if let onOpenCurvesWorkspace {
                        onOpenCurvesWorkspace()
                    } else {
                        showCurves = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(central.followState == .active ? "正在跟随" : "目标曲线")
                            .font(Theme.text(12))
                            .foregroundStyle(central.followState == .active ? Theme.accent : Theme.fg3)
                        Spacer(minLength: 8)
                        Text(central.selectedCurve?.name ?? "选择 .alog")
                            .font(Theme.text(12, .medium))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.fg3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFeedback())

                Hairline()

                HStack(spacing: 8) {
                    Text("RoR 接管")
                        .font(Theme.text(12))
                        .foregroundStyle(central.rorTakeoverActive ? Theme.accent : Theme.fg2)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Button { central.adjustTargetRoR(by: -0.5) } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.fg)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Theme.panel))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("降低目标 RoR")
                        .disabled(!isReady)
                        Text(String(format: "%.1f", central.targetRoR))
                            .font(Theme.number(12, .semibold))
                            .foregroundStyle(Theme.fg)
                            .frame(width: 34)
                        Button { central.adjustTargetRoR(by: 0.5) } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.fg)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Theme.panel))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("提高目标 RoR")
                        .disabled(!isReady)
                    }
                    Button(central.rorTakeoverActive ? "退出" : "接管") {
                        if central.rorTakeoverActive {
                            central.stopRoRTakeover()
                        } else {
                            central.startRoRTakeover()
                        }
                    }
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(central.rorTakeoverActive ? Theme.bg : Theme.fg)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(central.rorTakeoverActive ? Theme.fg : Theme.panel))
                    .buttonStyle(PressFeedback())
                    .disabled(!isReady)
                }
                .opacity(isReady ? 1 : 0.45)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))

            // 2×2 核心机器控制胶囊（烘焙中突出「排豆」、弱化「投豆」，每个确认弹窗紧贴对应按钮弹出）
            let gridColumns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            LazyVGrid(columns: gridColumns, spacing: 10) {
                CapsuleButton("启动", enabled: isReady, tint: sending("启动烘焙") ? Theme.accent : nil) {
                    central.startRoasting()
                }
                CapsuleButton("投豆", style: isMidRoast ? .secondary : .primary, enabled: isReady, tint: sending("投豆") ? Theme.accent : nil) {
                    triggerCharge()
                }
                .confirmationDialog("重新投豆并开始新一锅？", isPresented: $confirmReCharge, titleVisibility: .visible) {
                    Button("重新投豆", role: .destructive) { central.charge() }
                    Button("取消", role: .cancel) {}
                }
                CapsuleButton("排豆", style: isMidRoast ? .primary : .secondary, enabled: isReady, tint: sending("排豆") ? Theme.accent : nil) {
                    triggerDrop()
                }
                .confirmationDialog("确认立即排豆？", isPresented: $confirmDrop, titleVisibility: .visible) {
                    dropDialogActions
                }
                CapsuleButton("停止", style: .danger, enabled: isReady, tint: sending("停止") ? Theme.accent : nil) {
                    triggerStop()
                }
                .confirmationDialog("确认停止烘焙？", isPresented: $confirmStop, titleVisibility: .visible) {
                    Button("确认停止", role: .destructive) { central.stopRoasting() }
                    Button("取消", role: .cancel) {}
                }
            }

            // 火力 / 风力独立步进卡
            VStack(spacing: 10) {
                widePowerCard("火力", address: RegisterMap.Address.firePower, stepTenths: 50)
                widePowerCard("风力", address: RegisterMap.Address.windPower, stepTenths: 10)
            }
            .opacity(isReady ? 1 : 0.45)

            Spacer(minLength: 4)

            Hairline()
            feedbackLine
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel)
    }

    private func widePowerCard(_ name: String, address: Int, stepTenths: Int) -> some View {
        let rawValue = central.commandedValue(at: address)
        let value = rawValue.map { Double($0) / 10 }
        let minRaw = (address == RegisterMap.Address.windPower) ? central.effectiveMinWindRaw : 0
        let canDecrease = isReady && (rawValue.map { $0 > minRaw } ?? false)
        let canIncrease = isReady && (rawValue.map { $0 < RegisterMap.powerLimit } ?? false)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.fg)
                if minRaw > 0 {
                    Text("最低保护 \(String(format: "%.0f", Double(minRaw) / 10))%")
                        .font(Theme.text(10))
                        .foregroundStyle(Theme.fg3)
                } else if address == RegisterMap.Address.firePower && (telemetry?.pidEnabled == true) {
                    Text("PID 闭环中")
                        .font(Theme.text(10))
                        .foregroundStyle(Theme.fg3)
                }
            }
            Spacer(minLength: 6)
            stepButton("minus", enabled: canDecrease) {
                central.adjust(address, name: name, byTenths: -stepTenths)
            }
            PowerField(address: address, name: name, value: value, focusedAddress: $focusedPowerAddress, commitToken: powerCommitToken)
                .disabled(!isReady)
            stepButton("plus", enabled: canIncrease) {
                central.adjust(address, name: name, byTenths: stepTenths)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
    }

    // MARK: - 顶部读数（左大号豆温，右耗时 + PID 胶囊 + 实时 RoR；含目标温 ΔT 与一爆后醒目 DTR）

    private var readouts: some View {
        let shown = displayTelemetry
        let isStale = !isReady && central.lastDisconnectedTelemetry != nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Format.temp(shown?.beanTemp))
                        .font(Theme.number(46, .light))
                        .foregroundStyle(isStale ? Theme.fg3 : Theme.fg)
                    Text("℃")
                        .font(Theme.text(16))
                        .foregroundStyle(Theme.fg3)
                    if isReady && central.telemetryStaleSeconds >= 4 {
                        staleBadge
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(central.isRecording ? "耗时" : (isStale ? "断连" : "待机"))
                            .font(Theme.text(11))
                            .foregroundStyle(isStale ? Theme.red : Theme.fg3)
                        Text((central.isRecording || isStale) ? Format.clock(shown?.seconds) : "--:--")
                            .font(Theme.number(22, .medium))
                            .foregroundStyle(central.isRecording ? Theme.fg : Theme.fg3)
                    }
                    HStack(spacing: 6) {
                        if isReady {
                            pidBadge
                        }
                        Text(rorText)
                            .font(Theme.number(12, .medium))
                            .foregroundStyle(Theme.fg2)
                    }
                }
            }
            liveMetricsStrip
            if !isReady, central.lastDisconnectedTelemetry == nil, let error = central.lastError {
                Text(error)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var staleBadge: some View {
        Text("延迟 \(central.telemetryStaleSeconds)s")
            .font(Theme.number(10, .semibold))
            .foregroundStyle(Theme.bg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.accent))
            .fixedSize()
    }

    @ViewBuilder
    private var liveMetricsStrip: some View {
        // 有曲线区时始终占位：目标温和 DTR 出现或消失时，下面的图表和按钮不跟着移动
        if hasChart {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text(central.rorTakeoverActive ? "接管目标" : "目标")
                        .font(Theme.text(11))
                        .foregroundStyle(Theme.fg3)
                    if let target = activeTargetTemp {
                        Text("\(Format.temp(target))℃")
                            .font(Theme.number(12, .semibold))
                            .foregroundStyle(Theme.fg)
                        if let delta = deltaTemp {
                            let isWideDelta = abs(delta) >= 2.5
                            Text(String(format: "Δ%+.1f℃", delta))
                                .font(Theme.number(11, .semibold))
                                .foregroundStyle(isWideDelta ? Theme.red : Theme.fg2)
                        }
                    } else {
                        Text("--")
                            .font(Theme.number(12, .medium))
                            .foregroundStyle(Theme.fg3)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    if let dtr = record.developmentPercent, let dev = record.developmentSeconds {
                        Text("DTR")
                            .font(Theme.text(11, .medium))
                            .foregroundStyle(Theme.accent)
                        Text(String(format: "%.1f%%", dtr))
                            .font(Theme.number(15, .semibold))
                            .foregroundStyle(Theme.accent)
                        Text("· \(Format.clock(dev))")
                            .font(Theme.number(12, .medium))
                            .foregroundStyle(Theme.fg2)
                    } else {
                        Text("DTR")
                            .font(Theme.text(11))
                            .foregroundStyle(Theme.fg3)
                        Text("--")
                            .font(Theme.number(12, .medium))
                            .foregroundStyle(Theme.fg3)
                    }
                }
            }
            .frame(height: 18)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill.opacity(0.65)))
        }
    }

    @ViewBuilder
    private var disconnectBanner: some View {
        if isDisconnectedMidRoast, let last = central.lastDisconnectedTelemetry {
            let wasHeating = (last.firePower ?? 0) > 0 || last.pidEnabled == true
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(wasHeating ? "蓝牙已断开，机器可能仍在加热" : "蓝牙已断开")
                        .font(Theme.text(13, .semibold))
                        .foregroundStyle(Theme.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(wasHeating ? "请到机身确认或停火。5 分钟内重连可续接本锅" : "请以机身状态为准。5 分钟内重连可续接本锅")
                        .font(Theme.text(12))
                        .foregroundStyle(Theme.fg)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                CapsuleButton("立即重连", style: .danger) {
                    if central.lastDeviceID != nil {
                        central.connectRemembered()
                    } else {
                        showDevices = true
                    }
                }
                .frame(width: 86)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.red.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.red.opacity(0.35), lineWidth: 0.75))
            )
        }
    }

    @ViewBuilder
    private var automationBadges: some View {
        if settings.autoWindEnabled || settings.autoDropEnabled {
            HStack(spacing: 8) {
                if settings.autoWindEnabled {
                    Button {
                        confirmDisableAutoWind = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "wind")
                                .font(.system(size: 10, weight: .medium))
                            Text(String(format: "自动风力 %.0f℃→%.0f%%", settings.autoWindTriggerTemp, settings.autoWindTargetPower))
                                .font(Theme.number(11, .medium))
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(0.6)
                        }
                        .foregroundStyle(Theme.fg2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Theme.fill))
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog("关闭「到温自动切风」？", isPresented: $confirmDisableAutoWind, titleVisibility: .visible) {
                        Button("立即关闭", role: .destructive) { settings.autoWindEnabled = false }
                        Button("保持开启", role: .cancel) {}
                    }
                }
                if settings.autoDropEnabled {
                    let dropSummary: String = {
                        var parts: [String] = []
                        if settings.autoDropTemp > 0 { parts.append(String(format: "%.0f℃", settings.autoDropTemp)) }
                        if settings.autoDropSeconds > 0 { parts.append(Format.clock(settings.autoDropSeconds)) }
                        return parts.isEmpty ? "已开启" : parts.joined(separator: " / ")
                    }()
                    Button {
                        confirmDisableAutoDrop = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .medium))
                            Text("自动排豆 \(dropSummary)")
                                .font(Theme.number(11, .medium))
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(0.7)
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(Theme.accent.opacity(0.12))
                                .overlay(Capsule().stroke(Theme.accent.opacity(0.35), lineWidth: 0.5))
                        )
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog("关闭「自动排豆」？", isPresented: $confirmDisableAutoDrop, titleVisibility: .visible) {
                        Button("立即关闭", role: .destructive) { settings.autoDropEnabled = false }
                        Button("保持开启", role: .cancel) {}
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var rorText: String {
        guard let ror = central.ror else { return "-- ℃/min" }
        return String(format: "%+.1f ℃/min", ror)
    }

    /// PID 状态胶囊按钮：点一下关闭 PID（退出跟随/RoR 接管），再点一下可重新开启 PID（已选曲线时自动续接跟随）
    private var pidBadge: some View {
        let isOn = telemetry?.pidEnabled == true || central.followState == .active || central.rorTakeoverActive
        return Button {
            central.togglePID()
        } label: {
            Text(isOn ? "PID 开" : "PID 关")
                .font(Theme.text(10, isOn ? .semibold : .medium))
                .foregroundStyle(isOn ? Theme.bg : Theme.fg2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isOn ? Theme.fg : Theme.fill)
                        .overlay(Capsule().stroke(isOn ? Color.clear : Theme.line2, lineWidth: 0.5))
                )
        }
        .buttonStyle(PressFeedback())
        .fixedSize()
    }

    // MARK: - 曲线跟随异常/结束提示

    @ViewBuilder
    private var followBanner: some View {
        switch central.followState {
        case .idle, .active:
            EmptyView()
        case .interrupted where isDisconnectedMidRoast:
            // 断连横幅已经说明要去机身确认；重连后再显示这条，提醒 PID 可能还开着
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
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.fg)
            Text(text)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.panel)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line2, lineWidth: 0.5))
        )
    }

    // MARK: - 曲线区（方案 A：单行曲线/RoR白卡 + 大画幅主图 + 三线合一小图 + 5列事件）

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            curveAndRoRBar
            RoastChart(samples: central.samples,
                       showsTarget: central.rorTakeoverActive || (settings.showsTargetLine && central.selectedCurve == nil),
                       curve: central.selectedCurve,
                       events: central.events,
                       height: nil,
                       externalSelectedSecond: $scrubbedSecond)
                .layoutPriority(1)
            RoastLanes(samples: central.samples, xMax: xMax, selectedSecond: scrubbedSecond)
            if isReady || !central.events.isEmpty {
                recordingBar
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// 方案 A：目标曲线 + 目标 RoR 接管合为紧凑单行白卡，给主图留出最大空间
    private var curveAndRoRBar: some View {
        HStack(spacing: 8) {
            Button {
                showCurves = true
            } label: {
                HStack(spacing: 5) {
                    Text(central.followState == .active ? "跟随" : "曲线")
                        .font(Theme.text(11))
                        .foregroundStyle(central.followState == .active ? Theme.accent : Theme.fg3)
                    Text(central.selectedCurve?.name ?? "选择 / 编辑曲线")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.fg3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFeedback())

            Spacer(minLength: 4)

            if isReady {
                Rectangle()
                    .fill(Theme.line2)
                    .frame(width: 0.5, height: 18)

                HStack(spacing: 6) {
                    Text("RoR")
                        .font(Theme.text(11))
                        .foregroundStyle(central.rorTakeoverActive ? Theme.accent : Theme.fg3)
                    Text(String(format: "%.1f", central.targetRoR))
                        .font(Theme.number(12, .semibold))
                        .foregroundStyle(Theme.fg)
                    HStack(spacing: 4) {
                        Button { central.adjustTargetRoR(by: -0.5) } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.fg)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Theme.fill))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("降低目标 RoR")
                        Button { central.adjustTargetRoR(by: 0.5) } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.fg)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Theme.fill))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("提高目标 RoR")
                    }
                    Button(central.rorTakeoverActive ? "退出" : "接管") {
                        if central.rorTakeoverActive {
                            central.stopRoRTakeover()
                        } else {
                            central.startRoRTakeover()
                        }
                    }
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(central.rorTakeoverActive ? Theme.bg : Theme.fg)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(central.rorTakeoverActive ? Theme.fg : Theme.fill))
                    .buttonStyle(PressFeedback())
                }
                .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.55)))
    }

    private var emptyChart: some View {
        VStack(spacing: 10) {
            Text(central.isScanning ? "正在搜索烘豆机…" : "还没有连接烘豆机")
                .font(Theme.text(14, .medium))
                .foregroundStyle(Theme.fg)
            Text("连接后显示实时曲线")
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg3)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                CapsuleButton("连接烘豆机", style: .primary) {
                    showDevices = true
                }
                .frame(width: 132)
                if !isWide {
                    CapsuleButton("曲线库") {
                        showCurves = true
                    }
                    .frame(width: 96)
                }
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 240)
        .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(Theme.fill.opacity(0.5)))
    }

    /// 「仅标记出豆」给在机身上手动排豆的情况用：不发指令，但会结束本锅记录，所以放在确认弹窗里
    @ViewBuilder
    private var dropDialogActions: some View {
        Button("确认排豆", role: .destructive) { central.dropBeans() }
        if central.canMarkEvents {
            Button("仅标记出豆并结束记录（不发指令）") { central.markEvent(.drop) }
        }
        Button("取消", role: .cancel) {}
    }

    // MARK: - 固定 4 列事件栏（Stitch 轻白卡 + 纯黑激活态）

    private var record: RoastRecord { central.liveRecord }

    private var recordingBar: some View {
        VStack(alignment: .center, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Self.quickEvents) { kind in
                    eventChip(kind)
                }
            }
            developmentLine
        }
    }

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
                Text(event.map { Format.clock($0.second) } ?? "--")
                    .font(Theme.number(10))
                    .opacity(event != nil ? 0.9 : 0.45)
            }
            .foregroundStyle(event != nil ? Theme.bg : Theme.fg2)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).fill(event != nil ? Theme.fg : Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .disabled(!central.canMarkEvents)
        .opacity(central.canMarkEvents ? 1 : 0.45)
    }

    /// 固定占一行高：标记一爆后文字出现时，上面那排标签不会被顶走
    private var developmentLine: some View {
        HStack(spacing: 10) {
            if let firstCrack = record.firstCrack {
                Text("一爆 \(Format.clock(firstCrack.second)) · \(Format.temp(firstCrack.beanTemp))℃")
            }
            if let drop = record.dropEvent {
                Text("出豆 \(Format.clock(drop.second)) · \(Format.temp(drop.beanTemp))℃")
            } else if let fcEnd = record.event(.firstCrackEnd) {
                Text("一爆末 \(Format.clock(fcEnd.second))")
            }
        }
        .font(Theme.number(11))
        .foregroundStyle(Theme.fg2)
        .lineLimit(1)
        .frame(height: 14)
    }

    // MARK: - 底部控制坞（Stitch 四胶囊 + 双白卡胶囊火风条）

    private var controlBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CapsuleButton("启动", tint: sending("启动烘焙") ? Theme.accent : nil) {
                    central.startRoasting()
                }
                CapsuleButton("投豆", style: isMidRoast ? .secondary : .primary, tint: sending("投豆") ? Theme.accent : nil) {
                    triggerCharge()
                }
                .confirmationDialog("重新投豆并开始新一锅？", isPresented: $confirmReCharge, titleVisibility: .visible) {
                    Button("重新投豆", role: .destructive) { central.charge() }
                    Button("取消", role: .cancel) {}
                }
                CapsuleButton("排豆", style: isMidRoast ? .primary : .secondary, tint: sending("排豆") ? Theme.accent : nil) {
                    triggerDrop()
                }
                .confirmationDialog("确认立即排豆？", isPresented: $confirmDrop, titleVisibility: .visible) {
                    dropDialogActions
                }
                CapsuleButton("停止", style: .danger, tint: sending("停止") ? Theme.accent : nil) {
                    triggerStop()
                }
                .confirmationDialog("确认停止烘焙？", isPresented: $confirmStop, titleVisibility: .visible) {
                    Button("确认停止", role: .destructive) { central.stopRoasting() }
                    Button("取消", role: .cancel) {}
                }
            }
            .disabled(!isReady)
            .opacity(isReady ? 1 : 0.4)
            // 断连时火力、风力没有读数可显示，收起这两行，把高度让给断连横幅
            if isReady {
                HStack(alignment: .top, spacing: 20) {
                    powerControl("火力", address: RegisterMap.Address.firePower, stepTenths: 50)
                    powerControl("风力", address: RegisterMap.Address.windPower, stepTenths: 10)
                }
                feedbackLine
            }
        }
        .erKeyboardDoneToolbar(visible: focusedPowerAddress != nil) {
            commitFocusedPower()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(alignment: .top) {
            Rectangle()
                .fill(Theme.bg)
                .overlay(alignment: .top) { Hairline() }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func powerControl(_ name: String, address: Int, stepTenths: Int) -> some View {
        let rawValue = central.commandedValue(at: address)
        let value = rawValue.map { Double($0) / 10 }
        let minRaw = (address == RegisterMap.Address.windPower) ? central.effectiveMinWindRaw : 0
        let canDecrease = rawValue.map { $0 > minRaw } ?? false
        let canIncrease = rawValue.map { $0 < RegisterMap.powerLimit } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(name)
                if minRaw > 0 {
                    Text("· 最低 \(String(format: "%.0f", Double(minRaw) / 10))%")
                } else if address == RegisterMap.Address.firePower && (telemetry?.pidEnabled == true) {
                    Text("· PID 闭环中")
                }
            }
            .font(Theme.text(11))
            .foregroundStyle(Theme.fg3)
            HStack(spacing: 8) {
                stepButton("minus", enabled: canDecrease) {
                    central.adjust(address, name: name, byTenths: -stepTenths)
                }
                PowerField(address: address, name: name, value: value, focusedAddress: $focusedPowerAddress, commitToken: powerCommitToken)
                stepButton("plus", enabled: canIncrease) {
                    central.adjust(address, name: name, byTenths: stepTenths)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func stepButton(_ symbol: String, enabled: Bool = true, label: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Theme.fill))
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityLabel(label.isEmpty ? (symbol == "minus" ? "减小" : "增大") : label)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private func sending(_ prefix: String) -> Bool {
        guard let feedback = central.controlFeedback, feedback.state == .sending else { return false }
        return feedback.text.hasPrefix(prefix)
    }

    private var feedbackLine: some View {
        let feedback = central.controlFeedback
        return HStack(spacing: 6) {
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
                Text(" ")
            }
        }
        .font(Theme.text(11))
        .foregroundStyle(feedback?.state == .failed ? Theme.red : Theme.fg3)
        .lineLimit(1)
        .frame(height: 15, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: feedback)
    }
}

/// 火力、风力的数值：点一下清空直接输入 0–100 的百分比，原值作为浅灰占位提示；
/// 仅在按回车或点键盘「完成」时下发，失焦自动还原原值，防止敲一半误触空白下发错误火力。
private struct PowerField: View {
    let address: Int
    let name: String
    let value: Double?
    var focusedAddress: FocusState<Int?>.Binding
    let commitToken: Int
    @EnvironmentObject var central: ERoastCentral
    @State private var text = ""

    private var isFocused: Bool { focusedAddress.wrappedValue == address }

    private static func display(_ value: Double?) -> String {
        value.map { String(format: "%.1f%%", $0) } ?? "--"
    }

    private var placeholder: String {
        value.map { String(format: "%.1f", $0) } ?? "0–100"
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .erKeyboardDecimal()
            .focused(focusedAddress, equals: address)
            .multilineTextAlignment(.center)
            .font(Theme.number(13, .medium))
            .foregroundStyle(Theme.fg)
            .frame(width: 50)
            .onSubmit(commit)
            .onChange(of: commitToken) { _, _ in
                if isFocused { commit() }
            }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    text = ""
                } else {
                    text = Self.display(central.commandedValue(at: address).map { Double($0) / 10 })
                }
            }
            .onChange(of: value) { _, newValue in
                if !isFocused { text = Self.display(newValue) }
            }
            .onAppear { text = Self.display(value) }
    }

    private func commit() {
        defer { text = Self.display(central.commandedValue(at: address).map { Double($0) / 10 }) }
        guard let percent = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              percent >= 0, percent <= 100 else { return }
        if let value, abs(value - percent) < 0.05 { return }
        central.setPower(address, name: name, percent: percent)
    }
}
