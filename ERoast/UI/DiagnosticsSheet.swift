import SwiftUI

/// 独立的「连接诊断」页面（从「设置 → 连接诊断」进入）：
/// 顶部一眼看清连接健康度与一键复制完整报告；下方分「事件日志（人话）」与「底层报文（Hex + 寄存器）」两栏，
/// 把极客排错信息与日常「设备连接」页彻底解耦。
struct DiagnosticsSheet: View {
    @EnvironmentObject var central: ERoastCentral
    @Binding var isPresented: Bool

    @State private var section: DiagnosticsSectionTab = .events
    @State private var copied = false

    private var isReady: Bool {
        if case .ready = central.link { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "应用日志") { isPresented = false }
            DiagnosticsBody(
                diagnostics: central.diagnostics,
                linkText: linkStatusText,
                linkColor: linkStatusColor,
                isReady: isReady,
                section: $section,
                copied: $copied
            )
        }
    }

    private var linkStatusText: String {
        switch central.link {
        case .ready(let name): return name
        case .connecting: return "连接中"
        case .scanning: return "搜索中"
        case .unavailable: return "蓝牙不可用"
        case .idle: return "未连接"
        }
    }

    private var linkStatusColor: Color {
        switch central.link {
        case .ready: return Theme.green
        case .connecting, .scanning: return Theme.fg3
        default: return Theme.line2
        }
    }
}

/// 独立观察 `ERoastDiagnostics`，避免高频报文刷新牵连外部容器重绘。
private struct DiagnosticsBody: View {
    @ObservedObject var diagnostics: ERoastDiagnostics
    let linkText: String
    let linkColor: Color
    let isReady: Bool
    @Binding var section: DiagnosticsSectionTab
    @Binding var copied: Bool

    @State private var frozenLog: [ERoastCentral.LogEvent]?
    @State private var confirmStartProbe = false
    @State private var copiedProbe = false

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var successRateText: String {
        let sent = diagnostics.stats.sent
        guard sent > 0 else { return "--" }
        let ok = min(sent, diagnostics.stats.received)
        return String(format: "%.0f%%", (Double(ok) / Double(sent)) * 100.0)
    }

    private var issueCount: Int {
        diagnostics.stats.timeouts + diagnostics.stats.badFrames
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryGrid

                // 一键打包复制完整诊断报告，排查时无需人工翻看原始帧
                HStack(spacing: 10) {
                    CapsuleButton(copied ? "已复制应用日志" : "复制完整日志", style: .primary) {
                        Platform.copyToPasteboard(fullReport())
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                }

                // 固件 PID 公式低温自动探测（仅连接设备后可用，约 50 秒自动跑 4 组阶跃并还原原参数）
                if isReady || diagnostics.pidProbeReport != nil {
                    pidProbeCard
                }

                // 两段切换：人话事件日志 vs 底层报文/寄存器
                HStack(spacing: 2) {
                    tabButton("事件日志", active: section == .events) { section = .events }
                    tabButton("底层报文", active: section == .raw) { section = .raw }
                }
                .padding(3)
                .background(Capsule().fill(Theme.fill))

                if section == .events {
                    eventsList
                } else {
                    rawDetails
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
    }

    private var summaryGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return LazyVGrid(columns: cols, spacing: 10) {
            statTile(title: "设备状态", value: linkText, dot: linkColor)
            statTile(title: "应答率", value: "\(successRateText)（\(diagnostics.stats.received)/\(diagnostics.stats.sent)）")
            statTile(title: "超时 / 异常",
                     value: "\(diagnostics.stats.timeouts) / \(diagnostics.stats.badFrames)",
                     highlightRed: issueCount > 0)
            statTile(title: "数据通道", value: diagnostics.channelSummary.isEmpty ? "未建立" : diagnostics.channelSummary)
        }
    }

    private func statTile(title: String, value: String, dot: Color? = nil, highlightRed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(Theme.text(11))
                .foregroundStyle(Theme.fg3)
            HStack(spacing: 5) {
                if let dot {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                Text(value)
                    .font(Theme.number(13, .semibold))
                    .foregroundStyle(highlightRed ? Theme.red : Theme.fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
    }

    private func tabButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.text(12, active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.bg : Theme.fg2)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Theme.fg : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var eventsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if diagnostics.notes.isEmpty {
                Caption(text: "还没有连接或操作事件。")
                    .padding(.vertical, 16)
            } else {
                ForEach(diagnostics.notes.prefix(60)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.timeFormatter.string(from: event.time))
                            .font(Theme.number(11))
                            .foregroundStyle(Theme.fg3)
                            .fixedSize()
                        Text(event.text)
                            .font(Theme.text(12))
                            .foregroundStyle(event.text.contains("没有成功") || event.text.contains("失败") || event.text.contains("断开") ? Theme.red : Theme.fg2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 7)
                    Hairline()
                }
            }
        }
    }

    private var rawDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Modbus 报文帧")
                        .font(Theme.text(12, .medium))
                        .foregroundStyle(Theme.fg2)
                    Spacer()
                    Button(frozenLog == nil ? "暂停刷新" : "继续刷新") {
                        frozenLog = frozenLog == nil ? diagnostics.log : nil
                    }
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(Theme.fg)
                    .buttonStyle(.plain)
                }
                let events = frozenLog ?? diagnostics.log
                if events.isEmpty {
                    Caption(text: "还没有报文帧记录。")
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(events.prefix(40)) { event in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Self.timeFormatter.string(from: event.time))
                                    .foregroundStyle(Theme.fg3)
                                Text(event.text)
                                    .foregroundStyle(Theme.fg2)
                            }
                            .font(Theme.number(11))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill.opacity(0.65)))
                }
            }

            if isReady {
                DisclosureSection("原始寄存器 R0–R29") {
                    registerGrid
                }
            }
        }
    }

    private var registerGrid: some View {
        let count = RegisterMap.registerCount
        let rows = stride(from: 0, to: count, by: 2).map { $0 }
        return VStack(spacing: 0) {
            ForEach(rows, id: \.self) { base in
                HStack(spacing: 16) {
                    registerCell(base)
                    registerCell(base + 1)
                }
                if base + 2 < count { Hairline() }
            }
        }
    }

    private func registerCell(_ address: Int) -> some View {
        HStack {
            Text("R\(address)")
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg2)
            Spacer()
            Text(diagnostics.registers[address].map { String($0) } ?? "--")
                .font(Theme.number(12, .medium))
                .foregroundStyle(Theme.fg)
        }
        .padding(.vertical, 7)
    }

    private var pidProbeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if diagnostics.pidProbeRunning {
                    ProgressView().scaleEffect(0.7).frame(width: 14, height: 14)
                } else {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                Text("固件 PID 公式自动探测")
                    .font(Theme.text(13, .semibold))
                    .foregroundStyle(Theme.fg)
                Spacer()
                Text("约 50 秒 · 低温")
                    .font(Theme.number(11))
                    .foregroundStyle(Theme.fg3)
            }

            Text(diagnostics.pidProbeStatus.isEmpty
                 ? "在 120℃ 以下自动依次测试 4 组 P/I/D（6/0/0 → 12/0/0 → 6/5/0 → 6/0/15）对 +10℃ 阶跃的火力输出，结束后自动停火并还原原参数。"
                 : diagnostics.pidProbeStatus)
                .font(Theme.text(12))
                .foregroundStyle(Theme.fg2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if diagnostics.pidProbeRunning {
                    CapsuleButton("停止探测并停火", style: .danger) {
                        ERoastCentral.shared.stopPIDFirmwareProbe()
                    }
                } else if isReady {
                    CapsuleButton("开始 4 步自动探测", style: .secondary) {
                        confirmStartProbe = true
                    }
                    .confirmationDialog("将在低温下短暂启动加热并自动测试 4 组 PID（约 50 秒，结束后自动停火并还原原参数），是否开始？", isPresented: $confirmStartProbe, titleVisibility: .visible) {
                        Button("开始探测", role: .destructive) {
                            ERoastCentral.shared.startPIDFirmwareProbe()
                        }
                        Button("取消", role: .cancel) {}
                    }
                }
                if let report = diagnostics.pidProbeReport {
                    CapsuleButton(copiedProbe ? "已复制探测报告" : "复制探测报告", style: .primary) {
                        Platform.copyToPasteboard(report)
                        copiedProbe = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(2))
                            copiedProbe = false
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.fill.opacity(0.65))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        )
    }

    private func fullReport() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "--"
        let platformName = Platform.isMac ? "macOS" : "iOS/iPadOS"
        var lines: [String] = [
            "=== ERoast 应用日志 ===",
            "版本：v\(version)（\(platformName) \(ProcessInfo.processInfo.operatingSystemVersionString)）",
            "状态：\(linkText) · 通道：\(diagnostics.channelSummary.isEmpty ? "无" : diagnostics.channelSummary)",
            "统计：发送 \(diagnostics.stats.sent) · 接收 \(diagnostics.stats.received) · 超时 \(diagnostics.stats.timeouts) · 异常 \(diagnostics.stats.badFrames)",
            "",
        ]
        if let probe = diagnostics.pidProbeReport {
            lines.append(probe)
            lines.append("")
        }
        lines.append("--- 事件日志 ---")
        lines.append(contentsOf: diagnostics.notes.prefix(60).reversed().map {
            "\(Self.timeFormatter.string(from: $0.time))  \($0.text)"
        })
        lines.append("")
        lines.append("--- 最近报文 ---")
        lines.append(contentsOf: diagnostics.log.prefix(24).reversed().map {
            "\(Self.timeFormatter.string(from: $0.time))  \($0.text)"
        })
        return lines.joined(separator: "\n")
    }
}

private enum DiagnosticsSectionTab {
    case events
    case raw
}
