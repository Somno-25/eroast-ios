import Charts
import SwiftUI

/// E-Meter230 在线 PID 自整定向导页（Brew Quiet 极简风格）：
/// 仅订阅独立隔离的 `ERoastCentral.shared.pidTuner`，包含安全自检配置、实时 4 阶段进度与温度/火力曲线、
/// 醒目急停按钮，以及校准完成后的参数对比与一键恢复原参数。
struct PIDTunerSheet: View {
    @ObservedObject private var tuner = ERoastCentral.shared.pidTuner
    @Binding var isPresented: Bool

    @State private var config = PIDTunerEngine.Config()
    @State private var confirmStart = false
    @State private var confirmCloseWhileRunning = false

    private var currentMinWindFloor: Double {
        max(PIDTunerEngine.minimumSafeWindPercent, ERoastCentral.shared.telemetry?.minWindPower ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch tuner.phase {
                    case .idle:
                        setupView
                    case .stabilizing, .relayOscillation, .probingScale, .verifying:
                        runningView
                    case .completed(let result):
                        completedView(result)
                    case .aborted(let reason, let emergency):
                        abortedView(reason: reason, emergency: emergency)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 28)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .interactiveDismissDisabled(tuner.isRunning)
        .onAppear {
            if config.windPercent < currentMinWindFloor {
                config.windPercent = currentMinWindFloor
            }
        }
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack {
            Text("在线校准 PID")
                .font(Theme.text(17, .semibold))
                .foregroundStyle(Theme.fg)
            Spacer()
            Button(tuner.isRunning ? "中止并关闭" : "完成") {
                if tuner.isRunning {
                    confirmCloseWhileRunning = true
                } else {
                    isPresented = false
                }
            }
            .font(Theme.text(14, .medium))
            .foregroundStyle(tuner.isRunning ? Theme.red : Theme.fg2)
            .buttonStyle(.plain)
            .confirmationDialog("校准仍在加热进行中，关闭将立即停火并恢复原参数。", isPresented: $confirmCloseWhileRunning, titleVisibility: .visible) {
                Button("立即停火并关闭", role: .destructive) {
                    ERoastCentral.shared.abortPIDTuning(reason: "用户关闭校准页，已自动停火。")
                    isPresented = false
                }
                Button("继续校准", role: .cancel) {}
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    // MARK: - 准备配置页

    private var setupView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("自动校准说明与安全保护")
                        .font(Theme.text(13, .semibold))
                        .foregroundStyle(Theme.fg)
                }
                Text("流程约 3–5 分钟：预热稳温 → 继电振荡识别热工特性（Ku/Tu）→ 探测固件标度 → 写入新参数闭环验证 45 秒 → 自动停火。")
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                Text("建议空机或装入廉价试机豆进行。全程启用 215℃ 硬上限停火、45 秒升温异常保护、8 分钟超时及蓝牙断连急停，且自动备份原参数支持一键还原。")
                    .font(Theme.text(11))
                    .foregroundStyle(Theme.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.fill.opacity(0.7))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
            )

            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "校准目标温度", subtitle: "建议设在 150–170 ℃（常用中段温区）") {
                    stepperControl(
                        valueText: String(format: "%.0f ℃", config.setpointTemp),
                        canDecrease: config.setpointTemp > 130,
                        canIncrease: config.setpointTemp < 185,
                        onDecrease: { config.setpointTemp = max(130, config.setpointTemp - 5) },
                        onIncrease: { config.setpointTemp = min(185, config.setpointTemp + 5) }
                    )
                }
                Hairline()
                SettingRow(title: "校准固定风力", subtitle: String(format: "不低于安全下限 %.0f %%（R28）", currentMinWindFloor)) {
                    stepperControl(
                        valueText: String(format: "%.0f %%", config.windPercent),
                        canDecrease: config.windPercent > currentMinWindFloor,
                        canIncrease: config.windPercent < 100,
                        onDecrease: { config.windPercent = max(currentMinWindFloor, config.windPercent - 5) },
                        onIncrease: { config.windPercent = min(100, config.windPercent + 5) }
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill.opacity(0.55)))

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(title: "调参风格")
                ForEach(PIDTunerEngine.Style.allCases) { style in
                    let active = config.style == style
                    Button {
                        config.style = style
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(style.title)
                                    .font(Theme.text(13, .semibold))
                                    .foregroundStyle(Theme.fg)
                                Text(style.subtitle)
                                    .font(Theme.text(11))
                                    .foregroundStyle(Theme.fg3)
                            }
                            Spacer()
                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(active ? Theme.accent : Theme.fg3)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(active ? Theme.fill : Theme.fill.opacity(0.4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(active ? Theme.accent.opacity(0.5) : Theme.line, lineWidth: 0.75)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let note = tuner.statusNote {
                Text(note)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            CapsuleButton("开始在线校准 PID", style: .primary) {
                confirmStart = true
            }
            .confirmationDialog("即将启动烘豆机加热并自动调节火力（约 3–5 分钟），请确保炉膛安全且有人看守。", isPresented: $confirmStart, titleVisibility: .visible) {
                Button("确认开始校准", role: .destructive) {
                    ERoastCentral.shared.startPIDTuning(config: config)
                }
                Button("取消", role: .cancel) {}
            }
            .padding(.top, 4)
        }
    }

    // MARK: - 校准进行中

    private var runningView: some View {
        let latest = tuner.samples.last
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProgressView()
                    .scaleEffect(0.85)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tuner.phase.title)
                        .font(Theme.text(14, .semibold))
                        .foregroundStyle(Theme.fg)
                    Text("已耗时 \(Format.clock(tuner.elapsedSeconds)) · 锁定风力 \(String(format: "%.0f%%", tuner.effectiveWindPercent))")
                        .font(Theme.number(12))
                        .foregroundStyle(Theme.fg3)
                }
                Spacer()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))

            HStack(spacing: 10) {
                metricBox("实时豆温", latest.map { "\(Format.temp($0.beanTemp))℃" } ?? "--", accent: true)
                metricBox("阶段目标", latest?.targetTemp.map { "\(Format.temp($0))℃" } ?? "--", accent: false)
                metricBox("当前火力", latest.map { String(format: "%.0f%%", $0.firePower) } ?? "--", accent: false)
            }

            liveChart

            Text("校准中请勿在机身面板手动改参数；如需立刻中断，点击下方红色紧急停止键。")
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
                .fixedSize(horizontal: false, vertical: true)

            CapsuleButton("紧急停止并停火", style: .danger) {
                ERoastCentral.shared.abortPIDTuning(reason: "用户手动紧急停止，已停火并恢复原参数。", emergency: true)
            }
            .padding(.top, 4)
        }
    }

    // MARK: - 完成对比报告

    private func completedView(_ result: PIDTunerEngine.Result) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.green)
                    Text("校准完成，烘豆机已自动停火")
                        .font(Theme.text(14, .semibold))
                        .foregroundStyle(Theme.fg)
                }
                Text(result.summary)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))

            liveChart

            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: "参数对比（新参数已写入烘豆机）")
                    .padding(.bottom, 8)
                compareRow("比例 P (R21)", before: "\(result.originalParams.paramP)", after: "\(result.recommendedParams.paramP)")
                Hairline()
                compareRow("积分 I (R22)", before: "\(result.originalParams.paramI)", after: "\(result.recommendedParams.paramI)")
                Hairline()
                compareRow("微分 D (R23)", before: "\(result.originalParams.paramD)", after: "\(result.recommendedParams.paramD)")
                Hairline()
                compareRow("PID 周期 (R20)", before: "\(result.originalParams.pidCycle) ms", after: "\(result.recommendedParams.pidCycle) ms")
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill.opacity(0.6)))

            HStack(spacing: 10) {
                metricBox("验证超调", String(format: "%.1f ℃", result.verificationOvershoot), accent: result.verificationOvershoot <= 1.5)
                metricBox("稳态误差", String(format: "%.1f ℃", result.verificationSteadyMAE), accent: result.verificationSteadyMAE <= 1.2)
                metricBox("临界周期 Tu", String(format: "%.0f s", result.ultimatePeriod), accent: false)
            }

            if let note = tuner.statusNote {
                Text(note)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                CapsuleButton("恢复原参数") {
                    ERoastCentral.shared.restoreOriginalPIDParams()
                }
                CapsuleButton("保留新参数", style: .primary) {
                    ERoastCentral.shared.requestConfigRefresh()
                    tuner.resetToIdle()
                    isPresented = false
                }
            }
        }
    }

    // MARK: - 异常/中止页

    private func abortedView(reason: String, emergency: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: emergency ? "exclamationmark.triangle.fill" : "stop.circle.fill")
                        .foregroundStyle(Theme.red)
                    Text(emergency ? "安全保护已触发" : "已停止校准")
                        .font(Theme.text(14, .semibold))
                        .foregroundStyle(Theme.red)
                }
                Text(reason)
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.red.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.red.opacity(0.35), lineWidth: 0.75))
            )

            if !tuner.samples.isEmpty {
                liveChart
            }

            HStack(spacing: 10) {
                CapsuleButton("恢复原参数") {
                    ERoastCentral.shared.restoreOriginalPIDParams()
                }
                CapsuleButton("重新配置", style: .primary) {
                    tuner.resetToIdle()
                }
            }
        }
    }

    // MARK: - 共享图表与控件

    private var liveChart: some View {
        let samples = tuner.samples
        let maxX = max(60, samples.last?.elapsed ?? 60)
        let maxY = max(200.0, ((samples.map(\.beanTemp).max() ?? 180) + 15))
        return Chart {
            ForEach(samples) { s in
                LineMark(
                    x: .value("秒", s.elapsed),
                    y: .value("豆温", s.beanTemp),
                    series: .value("曲线", "豆温")
                )
                .foregroundStyle(Theme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2))
                if let target = s.targetTemp {
                    LineMark(
                        x: .value("秒", s.elapsed),
                        y: .value("豆温", target),
                        series: .value("曲线", "目标")
                    )
                    .foregroundStyle(Theme.fg3.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: 0...maxX)
        .chartYScale(domain: 0...maxY)
        .frame(height: 150)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.panel)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        )
    }

    private func metricBox(_ title: String, _ value: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.text(10))
                .foregroundStyle(Theme.fg3)
            Text(value)
                .font(Theme.number(15, .semibold))
                .foregroundStyle(accent ? Theme.accent : Theme.fg)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
    }

    private func compareRow(_ label: String, before: String, after: String) -> some View {
        HStack {
            Text(label)
                .font(Theme.text(13))
                .foregroundStyle(Theme.fg2)
            Spacer()
            Text(before)
                .font(Theme.number(13))
                .foregroundStyle(Theme.fg3)
            Image(systemName: "arrow.right")
                .font(.system(size: 10))
                .foregroundStyle(Theme.fg3)
            Text(after)
                .font(Theme.number(13, .semibold))
                .foregroundStyle(before == after ? Theme.fg : Theme.accent)
        }
        .padding(.vertical, 8)
    }

    private func stepperControl(
        valueText: String,
        canDecrease: Bool,
        canIncrease: Bool,
        onDecrease: @escaping () -> Void,
        onIncrease: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: onDecrease) {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.fg)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.panel))
            }
            .buttonStyle(.plain)
            .disabled(!canDecrease)
            .opacity(canDecrease ? 1 : 0.35)
            Text(valueText)
                .font(Theme.number(13, .medium))
                .foregroundStyle(Theme.fg)
                .frame(width: 56)
            Button(action: onIncrease) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.fg)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Theme.panel))
            }
            .buttonStyle(.plain)
            .disabled(!canIncrease)
            .opacity(canIncrease ? 1 : 0.35)
        }
    }
}
