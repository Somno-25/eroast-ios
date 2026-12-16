import CoreBluetooth
import UniformTypeIdentifiers
import Foundation

struct DiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
}

struct LinkStats: Equatable {
    var sent = 0
    var received = 0
    var timeouts = 0
    var badFrames = 0
}

enum ClientError: Error, Equatable {
    case notConnected
    case busy
    case timeout
    case exception(code: UInt8)
    case valueOutOfRange
    case superseded

    /// 给用户看的原因
    var message: String {
        switch self {
        case .notConnected: return "没有连接烘豆机"
        case .busy: return "上一条指令还没有完成"
        case .timeout: return "烘豆机没有回应"
        case .exception(let code): return "烘豆机拒绝了这条指令（代码 \(code)）"
        case .valueOutOfRange: return "数值超出范围"
        case .superseded: return "已被更新的指令覆盖"
        }
    }
}

func errorText(_ error: Error) -> String {
    (error as? ClientError)?.message ?? error.localizedDescription
}

/// 控制区顶上的一行反馈：指令发出去了没有。
struct ControlFeedback: Equatable {
    enum State: Equatable {
        case sending
        case ok
        case failed
    }

    let state: State
    let text: String
}

/// 可读写到烘豆机的运行参数（R20–R24、R28–R29）。
struct MachineParams: Equatable {
    var pidCycle: Int           // ms, 1–10000
    var paramP: Int             // 0–100
    var paramI: Int             // 0–100
    var paramD: Int             // 0–100
    var windDelay: Double       // %, 0–100（×0.1，风力变化平滑延迟）
    var minWindPower: Double    // %, 0–100
    var hotPowerLimit: Double   // %, 0–100

    init(from telemetry: Telemetry?) {
        pidCycle = telemetry?.pidCycle ?? 1000
        paramP = telemetry?.paramP ?? 6
        paramI = telemetry?.paramI ?? 1
        paramD = telemetry?.paramD ?? 8
        windDelay = telemetry?.windDelay ?? 0
        minWindPower = telemetry?.minWindPower ?? 45
        hotPowerLimit = telemetry?.hotPowerLimit ?? 100
    }
}

/// 蓝牙相关常量。放在类外，系统回调里也能直接用。
enum ERoastConfig {
    /// 可能的服务 UUID：实机是 FFF 开头（写入特征 0000FFF3-…），官方代码的默认值里还出现过 FFE0
    static let serviceUUIDs = [CBUUID(string: "FFF0"), CBUUID(string: "FFE0")]
    static let namePrefix = "E-METER"
    static let scanDuration: TimeInterval = 12
    static let connectTimeout: TimeInterval = 30
    static let maxReconnectAttempts = 3
    static let lastDeviceIDKey = "lastDeviceID"
    static let lastDeviceNameKey = "lastDeviceName"
    static let selectedCurveKey = "selectedCurveID"
}

/// 高频诊断状态单独发布，避免每帧 BLE 收发触发烘焙主页面和图表重绘。
@MainActor
final class ERoastDiagnostics: ObservableObject {
    @Published var stats = LinkStats()
    @Published var log: [ERoastCentral.LogEvent] = []
    @Published var notes: [ERoastCentral.LogEvent] = []
    @Published var registers: [Int: UInt16] = [:]
    @Published var channelSummary: String = ""
    /// 固件 PID 4 步低温自动探测状态（仅在「应用日志」页展示，零主屏重绘开销）
    @Published var pidProbeRunning = false
    @Published var pidProbeStatus = ""
    @Published var pidProbeReport: String?
}

/// 独立隔离的 PID 在线校准状态容器（仅由校准向导页订阅，避免高频校准状态污染主屏渲染）。
@MainActor
final class PIDTunerController: ObservableObject {
    @Published private(set) var phase: PIDTunerEngine.Phase = .idle
    @Published private(set) var samples: [PIDTunerEngine.Sample] = []
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var activeWindPercent: Double = 55.0
    @Published private(set) var minSafeWindPercent: Double = 50.0
    @Published private(set) var statusNote: String?

    private var engine = PIDTunerEngine()

    var isRunning: Bool { phase.isRunning }
    var originalParams: MachineParams { engine.originalParams }

    fileprivate func start(
        config: PIDTunerEngine.Config,
        originalParams: MachineParams,
        hardwareMinWindPercent: Double?
    ) -> [PIDTunerEngine.Command] {
        let cmds = engine.start(
            config: config,
            originalParams: originalParams,
            hardwareMinWindPercent: hardwareMinWindPercent
        )
        statusNote = nil
        syncFromEngine()
        return cmds
    }

    fileprivate func tick(beanTemp: Double, currentFirePower: Double?, currentWindPower: Double?) -> [PIDTunerEngine.Command] {
        let cmds = engine.tick(beanTemp: beanTemp, currentFirePower: currentFirePower, currentWindPower: currentWindPower)
        syncFromEngine()
        return cmds
    }

    fileprivate func abort(reason: String, emergency: Bool) -> [PIDTunerEngine.Command] {
        let cmds = engine.abort(reason: reason, emergency: emergency)
        syncFromEngine()
        return cmds
    }

    fileprivate func abortOnDisconnect() {
        guard phase.isRunning else { return }
        _ = engine.abort(reason: "蓝牙连接已断开，校准已中止。请在烘豆机面板上确认已停火。", emergency: true)
        syncFromEngine()
    }

    func resetToIdle() {
        guard !phase.isRunning else { return }
        engine = PIDTunerEngine()
        statusNote = nil
        syncFromEngine()
    }

    fileprivate func setStatusNote(_ note: String?) {
        statusNote = note
    }

    private func syncFromEngine() {
        phase = engine.phase
        samples = engine.samples
        elapsedSeconds = engine.elapsedSeconds
        activeWindPercent = engine.activeWindPercent
        minSafeWindPercent = engine.minSafeWindPercent
    }
}

/// 烘豆机的蓝牙连接：扫描、连接、轮询寄存器，以及控制指令和曲线跟随。
///
/// 平时只读取；用户在「烘焙」页点了启动烘焙、投豆、排豆、停止、火力、风力，或者开始跟随后，才会写寄存器。
/// 控制指令的顺序与官方 app 一致（见 docs/eroast-protocol.md）。
/// 结构沿用 BeanCard 的 SupvanBLEPrinter：一个主线程类同时充当两边的代理，
/// 系统回调是 nonisolated 的，里面切回主线程再改状态。
@MainActor
final class ERoastCentral: NSObject, ObservableObject {
    static let shared = ERoastCentral()

    enum Link: Equatable {
        case idle
        case unavailable(String)   // 蓝牙没开 / 没权限等，附带给用户看的提示
        case scanning
        case connecting(String)
        case ready(String)
    }

    /// 连接过程走到哪一步。非 nil 表示正在连接。
    enum Stage: Equatable {
        case waitingForDevice       // 已发出连接请求，等设备应答
        case discoveringServices    // 已连上，读取服务与特征
        case enablingNotifications  // 开启数据通知
    }

    struct LogEvent: Identifiable, Equatable {
        let id: UUID
        let time: Date
        let text: String
    }

    // MARK: - 给界面读的状态

    @Published private(set) var link: Link = .idle
    @Published private(set) var stage: Stage?
    @Published private(set) var lastError: String?
    @Published private(set) var isScanning = false
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var telemetry: Telemetry?
    /// 烘豆途中意外断连时保留的最后一帧读数，避免主屏瞬间变 `--`
    @Published private(set) var lastDisconnectedTelemetry: Telemetry?
    /// 超过 4 秒未收到蓝牙回包时记录延迟秒数（0 表示实时正常）
    @Published private(set) var telemetryStaleSeconds = 0
    @Published private(set) var samples: [RoastSample] = []
    @Published private(set) var ror: Double?
    /// 静态配置寄存器（R16–R29）每次成功读回后递增，供设置页「从设备读取」感知刷新
    @Published private(set) var configRevision = 0

    /// 最近一条控制指令的反馈（发送中 / 已生效 / 没有成功），显示在控制区和设置页里
    @Published private(set) var controlFeedback: ControlFeedback?
    private var feedbackTask: Task<Void, Never>?

    /// 正在记录一锅（计时一开始走就自动开始记录，并自动存进「记录」）
    @Published private(set) var isRecording = false
    @Published private(set) var events: [RoastEvent] = []
    @Published private(set) var recordStartedAt: Date?

    enum FollowState: Equatable {
        case idle
        case active
        case finished            // 曲线走完，已自动关闭 PID
        case interrupted(String) // 连接断开或指令连续失败，机器上的 PID 可能仍开着
    }
    /// 曲线跟随的状态
    @Published private(set) var followState: FollowState = .idle
    /// 目标 RoR 接管控制（与曲线跟随互斥，开启后每秒按目标 RoR 动态推算目标豆温写给 R9）
    @Published private(set) var rorTakeoverActive = false
    @Published private(set) var rorCurrentTargetTemp: Double?
    @Published var targetRoR: Double = 6.0
    private var rorAnchorSecond: Int?
    private var rorAnchorTemp: Double?
    private var rorLastTargetTemp: Double?
    /// 界面上选中的目标曲线，显示为虚线
    @Published var selectedCurve: RoastCurve? {
        didSet {
            UserDefaults.standard.set(selectedCurve?.id.uuidString, forKey: ERoastConfig.selectedCurveKey)
            if isRecording { updateLiveActivity(force: true) }
        }
    }
    private var followCurveID: UUID?
    private var consecutiveWriteFailures = 0

    /// 诊断面板专用高频状态（通讯帧、操作日志、统计、原始寄存器表）
    let diagnostics = ERoastDiagnostics()
    /// 在线 PID 自整定专用状态（独立隔离，不影响烘焙主屏刷新）
    let pidTuner = PIDTunerController()
    private var pidProbeTask: Task<Void, Never>?

    // MARK: - 内部状态

    private var registers: [Int: UInt16] = [:]
    private var lastDataAt: Date?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var alternateWriteChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var notifyChars: [CBCharacteristic] = []
    private var didAttemptNotifyRecovery = false
    private var parser = ModbusStreamParser()
    private var recording = RoastRecordingState()
    private var automation = RoastAutomation()
    private let liveActivity = RoastActivityController()
    private var hubSyncedRecordID: UUID?
    private var hubSyncingRecordID: UUID?

    private var wantsConnection = false
    private var autoScan = false
    private var reconnectAttempts = 0
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var readTimeoutTask: Task<Void, Never>?
    private var writeTimeoutTask: Task<Void, Never>?
    private var scanTimeoutTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var connectAttemptID = UUID()
    private var discoveryTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?
    /// 上一次读超时或被写中断后的总线静默截止时间，防止迟到的旧 FC03 应答写串到下一批寄存器
    private var readCooldownUntil: Date?

    private enum DiscoveryStep {
        case services
        case characteristics
    }
    private var discoveryStep = DiscoveryStep.services
    private var discoveredService: CBService?

    private struct PendingRead {
        let id: UUID
        let start: Int
        let count: Int
        let continuation: CheckedContinuation<[UInt16], Error>
    }
    private var pendingRead: PendingRead?

    private struct PendingWrite {
        let id: UUID
        let address: Int
        let value: UInt16
        let continuation: CheckedContinuation<Void, Error>
    }
    private var pendingWrites: [PendingWrite] = []
    private var pendingWrite: PendingWrite?

    // MARK: - 设置与上次连接

    let settings = AppSettings.shared
    let roasts = RoastStore.shared
    let curves = CurveStore.shared

    var lastDeviceID: UUID? {
        UserDefaults.standard.string(forKey: ERoastConfig.lastDeviceIDKey).flatMap(UUID.init(uuidString:))
    }

    var lastDeviceName: String {
        UserDefaults.standard.string(forKey: ERoastConfig.lastDeviceNameKey) ?? ""
    }

    /// 连接过程中显示的进度文字
    var stageText: String {
        switch stage {
        case .waitingForDevice: return "等待设备应答"
        case .discoveringServices: return "读取服务"
        case .enablingNotifications: return "开启数据通知"
        case nil: return ""
        }
    }

    // MARK: - 生命周期

    func start() {
        // 演示模式（CI 截图用）：不碰蓝牙
        if let screen = Demo.screen {
            startDemo(screen)
            return
        }
        guard central == nil else { return }
        liveActivity.onDiagnostic = { [weak self] message in
            self?.appendLog(message)
        }
        liveActivity.cleanupStaleOnLaunch()
        central = CBCentralManager(delegate: self, queue: .main)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "--"
        appendLog("烘豆 v\(version) 启动")
        importCurvesFromDocuments()
        // 上次选中的曲线还在的话，继续显示它
        if selectedCurve == nil,
           let id = UserDefaults.standard.string(forKey: ERoastConfig.selectedCurveKey).flatMap(UUID.init(uuidString:)),
           let curve = curves.curves.first(where: { $0.id == id }) {
            selectedCurve = curve
        }
        // 温度补偿改了之后，用已读到的寄存器重新算一遍
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshOffset()
            }
        }
    }

    // MARK: - 演示模式

    private var demoSecond = 0
    private var demoTask: Task<Void, Never>?

    /// 用假数据填满界面：先铺好到 DemoData.now 的曲线和几锅记录，再每秒往下走
    private func startDemo(_ screen: Demo.Screen) {
        if roasts.roasts.isEmpty {
            for record in DemoData.records() { roasts.upsert(record) }
        }
        if curves.curves.isEmpty {
            for curve in DemoData.curves() { curves.upsert(curve) }
        }
        selectedCurve = curves.curves.first { $0.name == "preset_direct" } ?? curves.curves.first

        guard screen != .empty, screen != .devices else {
            if screen == .devices {
                devices = [
                    DiscoveredDevice(id: UUID(), name: "E-Meter230 BLE", rssi: -52),
                    DiscoveredDevice(id: UUID(), name: "E-Meter230 BLE", rssi: -87),
                ]
            }
            return
        }

        link = .ready(DemoData.deviceName)
        currentOffset = settings.temperatureOffset
        for second in 0...DemoData.now {
            applyDemo(second)
        }
        recording.setDemoEvents(DemoData.events())
        syncRecordingPublished()
        if screen == .roast {
            // 截图里能看到控制区的反馈样式
            controlFeedback = ControlFeedback(state: .ok, text: "火力调到 65.0 %：机器已确认")
        }
        if screen == .following {
            followCurveID = selectedCurve?.id
            followState = .active
        }
        demoTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                // 被取消的任务不会停在这里，会继续往下执行
                guard !Task.isCancelled, let self else { return }
                self.applyDemo(self.demoSecond + 1)
            }
        }
    }

    private func applyDemo(_ second: Int) {
        demoSecond = second
        registers = DemoData.registers(at: second)
        diagnostics.registers = registers
        consumeTelemetry()
        lastDataAt = Date()
    }

    // MARK: - 扫描

    func scan() {
        guard let central else { return }
        guard central.state == .poweredOn else {
            switch central.state {
            case .unknown, .resetting:
                autoScan = true
                lastError = nil
            case .unauthorized:
                autoScan = true
                let msg = "未授予蓝牙权限，请到「设置 → 烘豆」里打开"
                lastError = msg
                link = .unavailable(msg)
            case .unsupported:
                let msg = "这台设备不支持低功耗蓝牙"
                lastError = msg
                link = .unavailable(msg)
            case .poweredOff:
                autoScan = true
                let msg = "手机蓝牙未开启，请在控制中心打开"
                lastError = msg
                link = .unavailable(msg)
            case .poweredOn:
                break
            @unknown default:
                autoScan = true
            }
            return
        }
        autoScan = false
        devices.removeAll()
        isScanning = true
        switch link {
        case .ready, .connecting:
            break
        default:
            link = .scanning
        }
        // 已经被系统连着的设备也要列出来（例如从后台回来之后）
        for known in central.retrieveConnectedPeripherals(withServices: ERoastConfig.serviceUUIDs) {
            if let name = known.name, Self.matches(name: name) {
                devices.append(DiscoveredDevice(id: known.identifier, name: name, rssi: 0))
            }
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimeoutTask?.cancel()
        let duration = ERoastConfig.scanDuration
        scanTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            // 被取消的旧计时器不能去停掉新一轮搜索
            guard !Task.isCancelled else { return }
            self?.stopScan()
        }
    }

    func stopScan() {
        guard isScanning else { return }
        central?.stopScan()
        isScanning = false
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        if link == .scanning { link = .idle }
    }

    // MARK: - 连接

    /// 连接一台设备。automatic 为 true 表示是 app 自己发起的（启动时或回到前台时
    /// 连接上一次的烘豆机），超时时的提示不同。
    func connect(_ id: UUID, automatic: Bool = false) {
        guard let central, central.state == .poweredOn else { return }
        stopScan()
        reconnectTask?.cancel()
        reconnectTask = nil
        isAutoConnect = automatic
        // 同一台设备已经在连或已连上：不用重复发起。
        // 换另一台：先完整收尾旧连接，并把 peripheral 清空，避免旧连接迟到的回调干扰新连接。
        if let previous = peripheral {
            if previous.identifier == id { return }
            teardownConnection(cancelPrevious: previous)
        }
        guard let target = central.retrievePeripherals(withIdentifiers: [id]).first else {
            lastError = "系统里找不到这台设备，请重新搜索后再连"
            return
        }
        let name = target.name ?? lastDeviceName
        wantsConnection = true
        lastError = nil
        stage = .waitingForDevice
        link = .connecting(name)
        UserDefaults.standard.set(id.uuidString, forKey: ERoastConfig.lastDeviceIDKey)
        if !name.isEmpty {
            UserDefaults.standard.set(name, forKey: ERoastConfig.lastDeviceNameKey)
        }
        target.delegate = self
        peripheral = target
        appendLog("连接 \(name)")
        central.connect(target, options: nil)
        startConnectTimer()
    }

    /// 完整清理当前连接的轮询、特征、寄存与记录状态（断开、失败、切设备共用）。
    private func teardownConnection(cancelPrevious target: CBPeripheral? = nil) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        stopPolling()
        let toCancel = target ?? peripheral
        if let toCancel {
            // 断开前主动关闭通知订阅，防止 macOS bluetoothd 缓存陈旧的 CCCD 状态导致下次重连收不到回包
            for ch in notifyChars where ch.isNotifying {
                toCancel.setNotifyValue(false, for: ch)
            }
        }
        peripheral = nil
        if let toCancel {
            central?.cancelPeripheralConnection(toCancel)
        }
        writeChar = nil
        alternateWriteChar = nil
        notifyChar = nil
        notifyChars.removeAll()
        diagnostics.channelSummary = ""
        lastDataAt = nil
        telemetryStaleSeconds = 0
        didAttemptNotifyRecovery = false
        commandValues.removeAll()
        pendingTargetWrites = 0
        if recording.isRecording || !recording.samples.isEmpty, let snapshot = telemetry {
            lastDisconnectedTelemetry = snapshot
        }
        pidTuner.abortOnDisconnect()
        if diagnostics.pidProbeRunning {
            pidProbeTask?.cancel()
            pidProbeTask = nil
            diagnostics.pidProbeRunning = false
            diagnostics.pidProbeStatus = "蓝牙已断开，探测中止（请在机身确认停火）"
        }
        registers.removeAll()
        diagnostics.registers.removeAll()
        telemetry = nil
        ror = nil
        linkLost()
    }

    func disconnect() {
        wantsConnection = false
        teardownConnection()
        lastDisconnectedTelemetry = nil
        liveActivity.endImmediately()
        stage = nil
        lastError = nil
        link = .idle
        appendLog("已断开")
    }

    /// 结束这次连接并说明原因，让界面回到可以重试的状态。
    private func fail(_ message: String) {
        wantsConnection = false
        teardownConnection()
        stage = nil
        link = .idle
        lastError = message
        appendLog(message)
    }

    private func startConnectTimer() {
        connectTimeoutTask?.cancel()
        let timeout = ERoastConfig.connectTimeout
        let attempt = UUID()
        connectAttemptID = attempt
        connectTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            // 被取消的任务不会停在这里，会继续往下执行；必须先确认自己没有被取消，
            // 而且仍然是这一次连接，否则会把刚连上的设备误判成超时并断开。
            guard !Task.isCancelled, let self, self.connectAttemptID == attempt, self.stage != nil else { return }
            if self.isAutoConnect {
                self.fail("没有找到上一次连接的烘豆机（\(Int(timeout)) 秒内没有连上）。打开烘豆机后点「连接」。")
            } else {
                self.fail("\(Int(timeout)) 秒内没有连上（停在「\(self.stageText)」）。"
                    + "请确认烘豆机已通电，并且没有连着其他手机或 app，然后重试。")
            }
        }
    }

    // MARK: - 自动连接

    private var isAutoConnect = false

    /// 连接过一次之后，app 启动时和回到前台时都会自己去连那一台，不用再点。
    @discardableResult
    func connectRemembered() -> Bool {
        guard settings.autoReconnect, Demo.screen == nil, let central, central.state == .poweredOn,
              link == .idle, !isScanning, let id = lastDeviceID else { return false }
        connect(id, automatic: true)
        return true
    }

    // MARK: - 记录

    private var connectedName: String {
        if case .ready(let name) = link { return name }
        return lastDeviceName
    }

    private var activeCurveIDForNewRoast: UUID? {
        followState == .active ? (followCurveID ?? selectedCurve?.id) : selectedCurve?.id
    }

    /// 当前是否允许在主界面点击事件打标（仅在已连接且正在记录一锅时可用，防止待机或排豆后误触）
    var canMarkEvents: Bool {
        guard case .ready = link else { return false }
        return recording.isRecording
    }

    private func syncRecordingPublished() {
        if isRecording != recording.isRecording { isRecording = recording.isRecording }
        if samples != recording.samples { samples = recording.samples }
        if events != recording.events { events = recording.events }
        if recordStartedAt != recording.recordStartedAt { recordStartedAt = recording.recordStartedAt }
        if ror != recording.ror { ror = recording.ror }
    }

    /// 正在记录的这一锅
    private func makeRecord(finished: Bool) -> RoastRecord {
        let curveName = curves.curves.first { $0.id == recording.recordCurveID }?.name
        return recording.buildRecord(
            finished: finished,
            deviceName: connectedName,
            curveName: curveName,
            existing: roasts.item(with: recording.recordID)
        )
    }

    /// 界面上正在显示的这一锅（还没保存时用）
    var liveRecord: RoastRecord { makeRecord(finished: true) }

    /// 用户在「记录」页删除了一条记录；如果正是当前在记的这锅，避免 15 秒自动保存又写回来。
    func noteRecordDeleted(_ id: UUID) {
        recording.noteRecordDeleted(id)
    }

    /// 标记一个事件（脱水、一爆、二爆、出豆）。同一种事件只会有一个：再点一下是取消标记。
    func markEvent(_ kind: RoastEventKind) {
        guard case .ready = link, let telemetry, let second = telemetry.seconds else { return }
        let isHeating = (telemetry.firePower ?? 0) > 0 || telemetry.pidEnabled == true || Demo.screen != nil
        let action = recording.toggleEvent(
            kind,
            second: second,
            beanTemp: telemetry.beanTemp ?? 0,
            isHeating: isHeating,
            defaultCurveID: activeCurveIDForNewRoast
        )
        syncRecordingPublished()
        switch action {
        case .ignored:
            return
        case .saved(let finished, let log):
            appendLog(log)
            if finished {
                saveRecord(finished: true)
            } else {
                saveProgress(finished: false)
            }
            updateLiveActivity(finished: finished, force: true)
        }
    }

    /// 供锁屏实时活动快捷按钮调用：只落点、不误取消，防止连点把刚标好的阶段取消掉。
    func markEventFromLiveActivity(_ kind: RoastEventKind) {
        guard [.drying, .firstCrack, .firstCrackEnd, .secondCrack].contains(kind) else { return }
        guard case .ready = link, recording.isRecording else { return }
        if recording.events.contains(where: { $0.kind == kind }) {
            showFeedback(.ok, "\(kind.label)已标记")
            updateLiveActivity(force: true)
            return
        }
        markEvent(kind)
        showFeedback(.ok, "已标记\(kind.label)")
    }

    /// 设置页切换「灵动岛与锁屏实时活动」开关时立即同步。
    func syncLiveActivityPreference() {
        if !settings.liveActivityEnabled {
            liveActivity.endImmediately()
            return
        }
        if recording.isRecording, case .ready = link {
            updateLiveActivity(force: true)
        }
    }

    private func liveActivityTitle() -> String {
        if let existing = roasts.item(with: recording.recordID),
           !existing.beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing.beanName
        }
        if let curve = curves.curves.first(where: { $0.id == recording.recordCurveID }) ?? selectedCurve,
           !curve.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return curve.name
        }
        return connectedName.isEmpty ? "E-Meter 烘豆" : connectedName
    }

    private func activeLiveCurve() -> RoastCurve? {
        if let id = recording.recordCurveID, let matched = curves.curves.first(where: { $0.id == id }) {
            return matched
        }
        return selectedCurve
    }

    private func updateLiveActivity(
        linkOverride: RoastActivityAttributes.LinkStatus? = nil,
        finished: Bool = false,
        force: Bool = false
    ) {
        guard Demo.screen == nil else { return }
        let linkState: RoastActivityAttributes.LinkStatus = {
            if let linkOverride { return linkOverride }
            if case .ready = link { return .connected }
            if case .connecting = link { return .reconnecting }
            return .disconnected
        }()

        let elapsed = telemetry?.seconds
            ?? recording.interruptedSecond
            ?? recording.samples.last?.second
            ?? 0
        let beanTemp = telemetry?.beanTemp ?? recording.samples.last?.beanTemp
        let curve = activeLiveCurve()
        let curveTarget = curve?.target(at: elapsed)
        let targetTemp = curveTarget ?? telemetry?.targetTemp ?? recording.samples.last?.targetTemp
        let pidOn = (telemetry?.pidEnabled == true) || followState == .active || rorTakeoverActive

        liveActivity.sync(
            roastID: recording.recordID,
            title: liveActivityTitle(),
            linkState: linkState,
            elapsedSeconds: elapsed,
            beanTemp: beanTemp,
            targetTemp: targetTemp,
            ror: recording.ror,
            firePower: telemetry?.firePower ?? recording.samples.last?.firePower,
            windPower: telemetry?.windPower ?? recording.samples.last?.windPower,
            pidEnabled: pidOn,
            samples: recording.samples,
            events: recording.events,
            curve: curve,
            finished: finished,
            enabled: settings.liveActivityEnabled,
            force: force
        )
    }

    /// 把正在记的这一锅写进「记录」。同一锅始终是同一条记录，反复写入不会重复：
    /// 烘豆途中按「没有结束」存，标了出豆或计时清零时改成「已结束」。
    private func saveProgress(finished: Bool) {
        guard recording.canSaveProgress else { return }
        saveRecord(finished: finished)
    }

    private func saveRecord(finished: Bool) {
        guard !recording.recordDeletedByUser else { return }
        saveRecord(snapshot: recording.snapshot(), finished: finished)
    }

    private func saveRecord(snapshot: RoastRecordingState.FinishedSnapshot, finished: Bool) {
        let curveName = curves.curves.first { $0.id == snapshot.curveID }?.name
        let record = snapshot.buildRecord(
            finished: finished,
            deviceName: connectedName,
            curveName: curveName,
            existing: roasts.item(with: snapshot.recordID)
        )
        roasts.upsert(record)
        // 一锅结束时，如果配置了 Cloudflare Hub 且开启自动同步，则在后台上传一份（成功后再标记已同步，失败可重试）
        if finished,
           hubSyncedRecordID != record.id,
           hubSyncingRecordID != record.id,
           settings.hubAutoSync,
           !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty {
            hubSyncingRecordID = record.id
            let baseURL = settings.hubURL
            let token = settings.hubToken
            Task { @MainActor [weak self] in
                defer {
                    if self?.hubSyncingRecordID == record.id {
                        self?.hubSyncingRecordID = nil
                    }
                }
                do {
                    try await HubSync.upload(record, baseURL: baseURL, token: token)
                    self?.hubSyncedRecordID = record.id
                    self?.appendLog("已自动同步本锅记录到云端 Hub")
                } catch {
                    self?.appendLog("自动同步云端 Hub 失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 切到后台或连接断开时先存一份，免得进程被结束后数据丢失
    func persistDraft() {
        saveProgress(finished: false)
    }

    private func clearRoRTakeover() {
        rorTakeoverActive = false
        rorAnchorSecond = nil
        rorAnchorTemp = nil
        rorLastTargetTemp = nil
        rorCurrentTargetTemp = nil
    }

    /// 清除当前选中的目标曲线并切回纯手动烘焙（如正在跟随会先关闭 PID）。
    func clearSelectedCurve() {
        if followState == .active {
            stopFollowing()
        }
        selectedCurve = nil
        appendLog("已清除目标曲线，切回纯手动模式")
    }

    /// 连接断开：留下记录的草稿；短时间重连可续接同一锅；跟随之中的话提示用户
    private func linkLost() {
        let shouldPersist = recording.handleLinkLost()
        if shouldPersist {
            saveRecord(finished: false)
        }
        syncRecordingPublished()
        clearRoRTakeover()
        if followState == .active {
            followCurveID = nil
            followState = .interrupted("连接断开，已停止跟随。烘豆机上的 PID 可能仍然开着，请在机器面板上确认。")
        }
    }

    // MARK: - 机器控制

    /// 刚发出去、机器还没回报的新值（寄存器地址 → 原始值）。连点几下时在此基础上继续加减。
    private var commandValues: [Int: Int] = [:]

    /// 界面上显示的火力/风力原始值（×0.1 %）：优先用刚发出的新值
    func commandedValue(at address: Int) -> Int? {
        commandValues[address] ?? self.registers[address].map(Int.init)
    }

    /// 当前加热状态下固件对风力 R12 强制维持的硬件下限（×0.1 %）；待机时为 0。
    var effectiveMinWindRaw: Int {
        RegisterMap.effectiveMinWindRaw(telemetry: telemetry)
    }

    /// 启动/投豆时要写入 R12 的初始风力（×0.1 %）：
    /// 启用了「启动/投豆预设初始风力」或「自动风力」时用配置的初始风力（且不低于 R28），否则沿用机器当前风力。
    private var initialWindRawForStart: Int? {
        if settings.startWindEnabled || settings.autoWindEnabled {
            let configured = Int((min(100, max(0, settings.autoWindStartPower)) * 10).rounded())
            let minWind = telemetry?.minWindPower.map { Int((min(100, max(0, $0)) * 10).rounded()) } ?? 0
            return max(configured, minWind)
        }
        return registers[RegisterMap.Address.windPower].map(Int.init)
    }

    /// 启动烘焙。与官方 app 一致：先写初始/当前风力，再写「启动」（R13=1）。
    func startRoasting() {
        let initialWind = initialWindRawForStart
        performControl("启动烘焙") {
            var detail = ""
            if let wind = initialWind {
                try await self.writeRegister(address: RegisterMap.Address.windPower, value: wind)
                detail = "地址12=\(wind), "
            }
            try await self.writeRegister(address: RegisterMap.Address.startRoast, value: 1)
            return detail + "地址13=1"
        }
    }

    /// 投豆。与官方 app 一致：先写初始/当前风力，把计时清零（R2=0）；
    /// 选中了目标曲线时再打开 PID，并从这一锅开始跟随。
    func charge() {
        let curve = selectedCurve
        let initialWind = initialWindRawForStart
        performControl("投豆") {
            if let wind = initialWind {
                try await self.writeRegister(address: RegisterMap.Address.windPower, value: wind)
            }
            if curve == nil, (self.followState == .active || self.rorTakeoverActive) {
                try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
            }
            try await self.writeRegister(address: RegisterMap.Address.roastTime, value: 0)
            // 投豆：计时清零确认后在同一 MainActor 回合内立刻切换新锅，避免轮询插队误判回卷
            if self.recording.canSaveProgress {
                self.saveRecord(finished: true)
            }
            self.registers[RegisterMap.Address.roastTime] = 0
            self.diagnostics.registers = self.registers
            let zeroedTelemetry = Telemetry(registers: self.registers, temperatureOffset: self.currentOffset)
            if zeroedTelemetry != self.telemetry {
                self.telemetry = zeroedTelemetry
            }
            self.clearRoRTakeover()
            self.lastDisconnectedTelemetry = nil
            self.followCurveID = curve?.id
            self.automation.reset()
            self.recording.startNewRoast(at: 0, curveID: curve?.id, confirmed: true)
            self.syncRecordingPublished()
            if let curve {
                do {
                    try await self.writeRegister(address: RegisterMap.Address.pid, value: 1)
                } catch {
                    self.followCurveID = nil
                    if self.followState == .active { self.followState = .idle }
                    self.updateLiveActivity(force: true)
                    throw NSError(
                        domain: "ERoast",
                        code: 101,
                        userInfo: [NSLocalizedDescriptionKey: "计时已清零，但打开 PID 失败，请手动点击「PID 关」开启"]
                    )
                }
                self.consecutiveWriteFailures = 0
                self.followState = .active
                self.updateLiveActivity(force: true)
                return "计时清零，打开 PID，开始跟随「\(curve.name)」"
            }
            if self.followState == .active { self.followState = .idle }
            self.updateLiveActivity(force: true)
            return "计时清零（没有选择曲线，没有打开 PID）"
        }
    }

    /// 停止：让整台机器停下来。前两条与官方 app 的「停止」一致：写「停止」（R14=1），再关闭 PID（R15=0）。
    /// 烘豆途中机器收到后只是关掉火力、进入冷却，滚筒和风扇还在转；再写一次停止，机器才完全停下
    /// （2026-12-06 用户在实机上看到的顺序）。
    func stopRoasting() {
        performControl("停止") {
            try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
            // 首条停火指令一旦确认，无论后续收尾写入是否超时，都必须退出跟随/RoR 接管，防止继续下发 R9
            if self.followState == .active { self.followState = .idle }
            self.followCurveID = nil
            self.clearRoRTakeover()
            self.lastDisconnectedTelemetry = nil
            var partialWarning: String?
            do {
                try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
            } catch {
                partialWarning = "已发出停火指令，但二次停机确认超时，请检查机身面板"
            }
            // 点「停止」时保存本锅（若还未保存）并清空屏幕曲线，回到待机状态
            if self.recording.canSaveProgress {
                self.saveRecord(finished: true)
            }
            self.recording.reset(defaultCurveID: self.selectedCurve?.id)
            self.automation.reset()
            self.syncRecordingPublished()
            self.liveActivity.endImmediately()
            if let partialWarning {
                throw NSError(domain: "ERoast", code: 102, userInfo: [NSLocalizedDescriptionKey: partialWarning])
            }
            return "地址14=1，地址15=0，地址14=1"
        }
    }

    /// 排豆。与官方 app 一致：只写「排豆」（R14=2）。app 这边同时停止跟随（不再写目标温度），
    /// 并在记录里标出豆时刻。机器不会因此停下，要停机器再点「停止」。
    func dropBeans(onFailure: (() -> Void)? = nil) {
        performControl("排豆") {
            do {
                try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 2)
            } catch {
                onFailure?()
                throw error
            }
            if self.followState == .active { self.followState = .idle }
            self.followCurveID = nil
            self.clearRoRTakeover()
            let shouldSave = self.recording.finishByDropButton(
                second: self.telemetry?.seconds,
                beanTemp: self.telemetry?.beanTemp
            )
            self.syncRecordingPublished()
            if shouldSave {
                self.saveRecord(finished: true)
            }
            self.updateLiveActivity(finished: true, force: true)
            return "地址14=2"
        }
    }

    /// 调节火力（每次 5 %）或风力（每次 1 %）。风力加热中受机器最低风力 R28 下限约束。
    func adjust(_ address: Int, name: String, byTenths delta: Int) {
        let base = commandedValue(at: address)
        guard let base else { return }
        let minRaw = (address == RegisterMap.Address.windPower) ? effectiveMinWindRaw : 0
        let next = RegisterMap.steppedPowerRaw(base: base, delta: delta, minRaw: minRaw)
        if next == base {
            if address == RegisterMap.Address.windPower, minRaw > 0, delta < 0 {
                requestConfigRefresh()
                showFeedback(.failed, "风力已达最低风力 \(String(format: "%.0f", Double(minRaw) / 10)) %（可在「设备」→ 机器参数调低）")
            } else {
                note("\(name)已是 \(String(format: "%.1f", Double(next) / 10)) %，没有变化")
            }
            return
        }
        if address == RegisterMap.Address.windPower {
            noteManualWindChange()
        }
        commandValues[address] = next
        performControl("\(name)调到 \(String(format: "%.1f", Double(next) / 10)) %") {
            do {
                try await self.writeRegister(address: address, value: next)
            } catch ClientError.superseded {
                throw ClientError.superseded
            } catch {
                if self.commandValues[address] == next {
                    self.commandValues[address] = nil
                }
                throw error
            }
            return "地址\(address)=\(next)"
        }
    }

    /// 把火力或风力直接设成一个百分比（0–100），由输入框调用。风力加热中拒绝低于 R28 的越界写入。
    func setPower(_ address: Int, name: String, percent: Double) {
        let raw = Int((min(100, max(0, percent)) * 10).rounded())
        let minRaw = (address == RegisterMap.Address.windPower) ? effectiveMinWindRaw : 0
        if address == RegisterMap.Address.windPower, minRaw > 0, raw < minRaw {
            requestConfigRefresh()
            showFeedback(.failed, "风力不能低于机器最低风力 \(String(format: "%.0f", Double(minRaw) / 10)) %（可在「设备」→ 机器参数调低）")
            return
        }
        let base = commandedValue(at: address)
        if base == raw {
            showFeedback(.ok, "\(name)已经是 \(String(format: "%.1f", Double(raw) / 10)) %")
            return
        }
        if address == RegisterMap.Address.windPower {
            noteManualWindChange()
        }
        commandValues[address] = raw
        performControl("\(name)设为 \(String(format: "%.1f", Double(raw) / 10)) %") {
            do {
                try await self.writeRegister(address: address, value: raw)
            } catch ClientError.superseded {
                throw ClientError.superseded
            } catch {
                if self.commandValues[address] == raw {
                    self.commandValues[address] = nil
                }
                throw error
            }
            return "地址\(address)=\(raw)"
        }
    }

    private func noteManualWindChange() {
        guard recording.isRecording, !automation.manualWindOverride else { return }
        automation.noteManualWindAdjustment()
        if settings.autoWindEnabled {
            appendLog("手动调节风力，本锅暂停自动风力")
        }
    }

    /// 启动在线 PID 自整定流程（仅在已连接且未烘焙记录时允许，自动备份原参数）。
    func startPIDTuning(config: PIDTunerEngine.Config) {
        guard Demo.screen == nil, case .ready = link else {
            pidTuner.setStatusNote("请先连接烘豆机后再开始 PID 校准。")
            return
        }
        guard !isRecording else {
            pidTuner.setStatusNote("当前正在烘焙记录中，请等本锅结束并冷却后再校准 PID。")
            return
        }
        guard !pidTuner.isRunning else { return }
        let snapshot = MachineParams(from: telemetry)
        if followState == .active {
            followState = .idle
            followCurveID = nil
        }
        clearRoRTakeover()
        let commands = pidTuner.start(
            config: config,
            originalParams: snapshot,
            hardwareMinWindPercent: telemetry?.minWindPower
        )
        appendLog(String(format: "开始全自动风火 PID 校准：目标 %.0f ℃ · 风力下限 %.0f %% · 风格 %@（原参数 P=%d I=%d D=%d）",
                         config.setpointTemp, pidTuner.minSafeWindPercent, config.style.title,
                         snapshot.paramP, snapshot.paramI, snapshot.paramD))
        executePIDTunerCommands(commands)
    }

    /// 紧急停止或手动中止 PID 校准：立刻停火关 PID，并在必要时还原原参数。
    func abortPIDTuning(reason: String = "用户已手动停止校准，机器已停火。", emergency: Bool = false) {
        let commands = pidTuner.abort(reason: reason, emergency: emergency)
        if !commands.isEmpty {
            appendLog("PID 校准中止：\(reason)")
            executePIDTunerCommands(commands)
        }
    }

    /// 校准完成后一键恢复校准前备份的原始 PID 参数。
    func restoreOriginalPIDParams() {
        let original = pidTuner.originalParams
        writeMachineParams(original)
        pidTuner.setStatusNote("已将原参数（P=\(original.paramP) · I=\(original.paramI) · D=\(original.paramD)）写回烘豆机。")
        requestConfigRefresh()
    }

    private func executePIDTunerCommands(_ commands: [PIDTunerEngine.Command]) {
        guard Demo.screen == nil, case .ready = link else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for command in commands {
                do {
                    switch command {
                    case .startHeating(let windRaw, let fireRaw):
                        try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                        try await self.writeRegister(address: RegisterMap.Address.windPower, value: windRaw)
                        try await self.writeRegister(address: RegisterMap.Address.startRoast, value: 1)
                        try await self.writeRegister(address: RegisterMap.Address.firePower, value: fireRaw)
                    case .setFirePower(let raw):
                        try await self.writeRegister(address: RegisterMap.Address.firePower, value: raw)
                    case .setWindPower(let raw):
                        try await self.writeRegister(address: RegisterMap.Address.windPower, value: raw)
                    case .enablePID(let targetRaw):
                        try await self.writeRegister(address: RegisterMap.Address.targetTemp, value: targetRaw)
                        try await self.writeRegister(address: RegisterMap.Address.pid, value: 1)
                    case .writePIDParams(let params):
                        try await self.writeRegister(address: RegisterMap.Address.pidCycle, value: params.pidCycle)
                        try await self.writeRegister(address: RegisterMap.Address.paramP, value: params.paramP)
                        try await self.writeRegister(address: RegisterMap.Address.paramI, value: params.paramI)
                        try await self.writeRegister(address: RegisterMap.Address.paramD, value: params.paramD)
                        self.appendLog("PID 校准写入候选参数：周期=\(params.pidCycle)ms P=\(params.paramP) I=\(params.paramI) D=\(params.paramD)")
                    case .setTargetTemp(let raw):
                        try await self.writeRegister(address: RegisterMap.Address.targetTemp, value: raw)
                    case .stopHeating:
                        try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
                        try? await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                        try? await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
                        self.appendLog("PID 校准结束，已发出停火停机指令")
                    case .restoreOriginalParams(let original):
                        try await self.writeRegister(address: RegisterMap.Address.pidCycle, value: original.pidCycle)
                        try await self.writeRegister(address: RegisterMap.Address.paramP, value: original.paramP)
                        try await self.writeRegister(address: RegisterMap.Address.paramI, value: original.paramI)
                        try await self.writeRegister(address: RegisterMap.Address.paramD, value: original.paramD)
                        self.appendLog("PID 校准已恢复原参数：P=\(original.paramP) I=\(original.paramI) D=\(original.paramD)")
                    }
                } catch {
                    self.appendLog("PID 校准写寄存器失败：\(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - 固件 PID 特性自动探测（应用日志页专用：4 步低温阶跃，自动停火并还原原参数）

    func startPIDFirmwareProbe() {
        guard Demo.screen == nil, case .ready = link else {
            diagnostics.pidProbeStatus = "请先连接烘豆机后再运行探测"
            return
        }
        guard !isRecording, !pidTuner.isRunning, !diagnostics.pidProbeRunning else {
            diagnostics.pidProbeStatus = "当前正在烘焙或校准中，无法启动探测"
            return
        }
        if let bt = telemetry?.beanTemp, bt >= 120.0 {
            diagnostics.pidProbeStatus = String(format: "当前豆温 %.1f℃ 偏高，请冷却至 120℃ 以下再测", bt)
            return
        }

        let originalParams = MachineParams(from: telemetry)
        let safeWindRaw = max(550, effectiveMinWindRaw, Int(((telemetry?.minWindPower ?? 45.0) * 10).rounded()))
        let deviceLabel = connectedName.isEmpty ? "E-Meter" : connectedName

        diagnostics.pidProbeRunning = true
        diagnostics.pidProbeReport = nil
        diagnostics.pidProbeStatus = "正在备份原参数并启动低温探测…"
        appendLog("开始固件 PID 4 步自动探测（原参数 周期=\(originalParams.pidCycle)ms P=\(originalParams.paramP) I=\(originalParams.paramI) D=\(originalParams.paramD)）")

        pidProbeTask?.cancel()
        pidProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var reportLines: [String] = [
                "=== E-Meter 固件 PID 特性探测报告 ===",
                "设备：\(deviceLabel)",
                "原参数：R20=\(originalParams.pidCycle)ms, R21(P)=\(originalParams.paramP), R22(I)=\(originalParams.paramI), R23(D)=\(originalParams.paramD), R28=\(String(format: "%.0f", originalParams.minWindPower))%, R29=\(String(format: "%.0f", originalParams.hotPowerLimit))%",
                "测试风力：\(String(format: "%.0f", Double(safeWindRaw) / 10.0))%（全程硬上限 150℃）",
                "",
            ]

            let cases: [(label: String, p: Int, i: Int, d: Int, duration: Int)] = [
                ("1/4 P基准 (P=6, I=0, D=0)", 6, 0, 0, 8),
                ("2/4 P加倍 (P=12, I=0, D=0)", 12, 0, 0, 8),
                ("3/4 I积分 (P=6, I=5, D=0)", 6, 5, 0, 10),
                ("4/4 D微分 (P=6, I=0, D=15)", 6, 0, 15, 10),
            ]

            var abortedReason: String?
            do {
                try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                try await self.writeRegister(address: RegisterMap.Address.windPower, value: safeWindRaw)
                try await self.writeRegister(address: RegisterMap.Address.startRoast, value: 1)
                try await self.writeRegister(address: RegisterMap.Address.firePower, value: 0)

                for testCase in cases {
                    if Task.isCancelled { abortedReason = "用户手动中止"; break }
                    guard case .ready = self.link else { abortedReason = "蓝牙连接断开"; break }
                    if let bt = self.telemetry?.beanTemp, bt >= 150.0 {
                        abortedReason = String(format: "豆温达到安全上限 %.1f℃", bt)
                        break
                    }

                    // 每轮先关 PID 停火 2 秒清零固件内部积分器
                    self.diagnostics.pidProbeStatus = "重置积分中 → 准备 \(testCase.label)…"
                    try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                    try await self.writeRegister(address: RegisterMap.Address.firePower, value: 0)
                    try await Task.sleep(for: .seconds(2))

                    if Task.isCancelled { abortedReason = "用户手动中止"; break }

                    // 写入本轮探测 PID 参数（周期固定 1000ms）
                    try await self.writeRegister(address: RegisterMap.Address.pidCycle, value: 1000)
                    try await self.writeRegister(address: RegisterMap.Address.paramP, value: testCase.p)
                    try await self.writeRegister(address: RegisterMap.Address.paramI, value: testCase.i)
                    try await self.writeRegister(address: RegisterMap.Address.paramD, value: testCase.d)

                    let bt0 = self.telemetry?.beanTemp ?? 30.0
                    let target = min(140.0, (bt0 + 10.0).rounded())
                    let targetRaw = Int((target * 10.0).rounded())
                    try await self.writeRegister(address: RegisterMap.Address.targetTemp, value: targetRaw)
                    try await self.writeRegister(address: RegisterMap.Address.pid, value: 1)

                    reportLines.append("--- \(testCase.label) | 起始BT=\(String(format: "%.1f", bt0))℃ 目标R9=\(String(format: "%.1f", target))℃ ---")
                    reportLines.append("t(s) | BT(℃) | R9(℃) | ΔT(℃) | Fire%(R11) | Wind%(R12) | PID(R15)")

                    for sec in 1...testCase.duration {
                        self.diagnostics.pidProbeStatus = "\(testCase.label)（\(sec)/\(testCase.duration)s）"
                        try await Task.sleep(for: .seconds(1))
                        if Task.isCancelled { abortedReason = "用户手动中止"; break }
                        guard case .ready = self.link else { abortedReason = "蓝牙连接断开"; break }
                        let t = self.telemetry
                        let bt = t?.beanTemp ?? 0
                        let r9 = t?.targetTemp ?? target
                        let fire = t?.firePower ?? 0
                        let wind = t?.windPower ?? 0
                        let pidFlag = (t?.pidEnabled == true) ? 1 : 0
                        reportLines.append(String(format: "%2ds  | %5.1f | %5.1f | %+5.1f | %6.1f     | %5.1f      | %d",
                                                  sec, bt, r9, r9 - bt, fire, wind, pidFlag))
                        if bt >= 150.0 {
                            abortedReason = String(format: "豆温达到安全上限 %.1f℃", bt)
                            break
                        }
                    }
                    reportLines.append("")
                    if abortedReason != nil { break }
                }
            } catch {
                if !Task.isCancelled {
                    abortedReason = "通讯异常：\(error.localizedDescription)"
                } else {
                    abortedReason = "用户手动中止"
                }
            }

            // 无论完成、取消还是异常，始终先停火再恢复原始 PID 参数
            if case .ready = self.link {
                self.diagnostics.pidProbeStatus = "正在停火并恢复原始 PID 参数…"
                try? await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
                try? await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
                try? await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
                try? await self.writeRegister(address: RegisterMap.Address.pidCycle, value: originalParams.pidCycle)
                try? await self.writeRegister(address: RegisterMap.Address.paramP, value: originalParams.paramP)
                try? await self.writeRegister(address: RegisterMap.Address.paramI, value: originalParams.paramI)
                try? await self.writeRegister(address: RegisterMap.Address.paramD, value: originalParams.paramD)
                self.requestConfigRefresh()
            }

            if let abortedReason {
                reportLines.append("结果：中止（\(abortedReason)），已停火并尝试恢复原参数。")
                self.diagnostics.pidProbeStatus = "已中止：\(abortedReason)（已停火并恢复原参数）"
                self.appendLog("固件 PID 探测中止：\(abortedReason)")
            } else {
                reportLines.append("结果：4 步探测全部完成，已自动停火并恢复原参数。")
                self.diagnostics.pidProbeStatus = "探测完成（已停火并恢复原参数），点下方复制报告即可分析"
                self.appendLog("固件 PID 4 步自动探测完成，已恢复原参数")
            }
            self.diagnostics.pidProbeReport = reportLines.joined(separator: "\n")
            self.diagnostics.pidProbeRunning = false
            self.pidProbeTask = nil
        }
    }

    func stopPIDFirmwareProbe() {
        pidProbeTask?.cancel()
    }

    /// 把发生变化的 PID 与保护参数写入烘豆机（逐条 FC06，仅写变更项，避免误覆写未改动的寄存器）。
    func writeMachineParams(_ params: MachineParams) {
        let desired: [(Int, Int)] = [
            (RegisterMap.Address.pidCycle, min(10_000, max(1, params.pidCycle))),
            (RegisterMap.Address.paramP, min(100, max(0, params.paramP))),
            (RegisterMap.Address.paramI, min(100, max(0, params.paramI))),
            (RegisterMap.Address.paramD, min(100, max(0, params.paramD))),
            (RegisterMap.Address.windDelay, Int((min(100, max(0, params.windDelay)) * 10).rounded())),
            (RegisterMap.Address.minWindPower, Int((min(100, max(0, params.minWindPower)) * 10).rounded())),
            (RegisterMap.Address.hotPowerLimit, Int((min(100, max(0, params.hotPowerLimit)) * 10).rounded())),
        ]
        let changed = desired.filter { address, value in
            registers[address].map(Int.init) != value
        }
        guard !changed.isEmpty else {
            showFeedback(.ok, "写入机器参数：参数与设备当前一致")
            return
        }
        performControl("写入机器参数") {
            for (address, value) in changed {
                try await self.writeRegister(address: address, value: value)
            }
            return changed.map { "R\($0.0)=\($0.1)" }.joined(separator: " ")
        }
    }

    /// 执行一个操作里的几条写入，并在控制区显示进度：发送中 → 已生效 / 没有成功。
    private func performControl(_ name: String, _ writes: @escaping @MainActor () async throws -> String?) {
        // 演示模式只看界面，不写任何东西
        guard Demo.screen == nil, case .ready = link else { return }
        feedbackTask?.cancel()
        controlFeedback = ControlFeedback(state: .sending, text: name)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let detail = try await writes()
                self.note("\(name)成功：\(detail ?? "")")
                self.showFeedback(.ok, "\(name)：机器已确认")
            } catch ClientError.superseded {
                // 连点被后续更新的值合并覆盖：不误报成功也不覆盖新指令的反馈
            } catch {
                self.note("\(name)没有成功：\(errorText(error))")
                self.showFeedback(.failed, "\(name)没有成功：\(errorText(error))")
            }
        }
    }

    /// 显示一条反馈，过几秒后收起。发送中的提示留得久一些，网络慢时也看得见。
    private func showFeedback(_ state: ControlFeedback.State, _ text: String) {
        feedbackTask?.cancel()
        controlFeedback = ControlFeedback(state: state, text: text)
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(state == .failed ? 8 : 2.5))
            // 被取消的任务不会停在这里，会继续往下执行
            guard !Task.isCancelled, let self, self.controlFeedback?.state == state else { return }
            self.controlFeedback = nil
        }
    }

    // MARK: - 曲线跟随

    /// 停止跟随并关闭 PID
    func stopFollowing() {
        guard followState == .active else { return }
        followState = .idle
        followCurveID = nil
        appendLog("停止跟随，关闭 PID")
        sendControl(.pidOff)
        if isRecording { updateLiveActivity(force: true) }
    }

    /// 双向切换 PID：
    /// - 当前开启时：退出曲线跟随 / 目标 RoR 接管并写入 R15=0；
    /// - 当前关闭时：若已选目标曲线且当前计时仍在曲线时长内，打开 PID（R15=1）并从当前秒无缝续接跟随；否则直接打开机器 PID。
    func togglePID() {
        guard Demo.screen == nil, case .ready = link else { return }
        let isOn = (telemetry?.pidEnabled == true) || followState == .active || rorTakeoverActive
        if isOn {
            if followState == .active {
                stopFollowing()
            } else if rorTakeoverActive {
                stopRoRTakeover()
            } else {
                appendLog("手动关闭 PID")
                sendControl(.pidOff)
                if isRecording { updateLiveActivity(force: true) }
            }
            return
        }

        let currentSecond = telemetry?.seconds ?? 0
        if let curve = selectedCurve, let target = curve.target(at: currentSecond) {
            followCurveID = curve.id
            followState = .active
            consecutiveWriteFailures = 0
            appendLog(String(format: "重新开启 PID 并续接跟随「%@」（%d 秒 → %.1f ℃）", curve.name, currentSecond, target))
            sendControl(.pidOn)
            sendControl(.targetTemperature(Int((target * 10).rounded())))
            if isRecording { updateLiveActivity(force: true) }
        } else {
            appendLog("手动开启 PID")
            sendControl(.pidOn)
            if isRecording { updateLiveActivity(force: true) }
        }
    }

    // MARK: - 目标 RoR 接管控制

    /// 开启目标 RoR 接管：关闭曲线跟随、打开 PID，按当前豆温 + 目标 RoR 每秒推算 R9 目标温度。
    func startRoRTakeover() {
        guard Demo.screen == nil, case .ready = link,
              let telemetry, let beanTemp = telemetry.beanTemp else { return }
        if followState == .active {
            followState = .idle
            followCurveID = nil
        }
        let sec = telemetry.seconds ?? 0
        rorAnchorSecond = sec
        rorAnchorTemp = beanTemp
        rorLastTargetTemp = beanTemp
        rorCurrentTargetTemp = beanTemp
        rorTakeoverActive = true
        consecutiveWriteFailures = 0
        appendLog(String(format: "开启目标 RoR 接管：%.1f ℃/min（锚点 %.1f ℃）", targetRoR, beanTemp))
        sendControl(.pidOn)
        sendRoRTarget(second: sec, beanTemp: beanTemp)
        if isRecording { updateLiveActivity(force: true) }
    }

    /// 退出目标 RoR 接管并关闭 PID。
    func stopRoRTakeover() {
        guard rorTakeoverActive else { return }
        rorTakeoverActive = false
        rorAnchorSecond = nil
        rorAnchorTemp = nil
        rorLastTargetTemp = nil
        rorCurrentTargetTemp = nil
        appendLog("退出目标 RoR 接管，关闭 PID")
        sendControl(.pidOff)
        if isRecording { updateLiveActivity(force: true) }
    }

    /// 接管途中平滑调整目标 RoR（以当前目标温度重新锚定，不产生阶跃跳变）。
    func adjustTargetRoR(by delta: Double) {
        let next = min(25.0, max(0.0, ((targetRoR + delta) * 2).rounded() / 2))
        guard abs(next - targetRoR) > 0.01 else { return }
        targetRoR = next
        if rorTakeoverActive, let sec = telemetry?.seconds, let bt = telemetry?.beanTemp {
            rorAnchorSecond = sec
            rorAnchorTemp = rorLastTargetTemp ?? bt
            appendLog(String(format: "目标 RoR 调为 %.1f ℃/min", targetRoR))
        }
    }

    private func sendRoRTarget(second: Int, beanTemp: Double) {
        let anchorSec = rorAnchorSecond ?? second
        let anchorTemp = rorAnchorTemp ?? beanTemp
        let elapsed = max(0, second - anchorSec)
        var target = anchorTemp + (targetRoR / 60.0) * Double(elapsed)
        // 防止目标温超前实测豆温过多导致 PID 积分饱和（最多领先 8 ℃）
        target = min(target, beanTemp + 8.0)
        target = min(250.0, max(0.0, target))
        rorLastTargetTemp = target
        rorCurrentTargetTemp = target
        sendControl(.targetTemperature(Int((target * 10).rounded())))
    }

    /// 导入一份 Artisan 的 .alog 并选为当前曲线。成功返回 nil，失败返回给用户看的原因。
    /// 文件选择器和「文件」里的共享菜单（打开方式 → 烘豆）都走这里。
    @discardableResult
    func importCurve(at url: URL) -> String? {
        note("收到文件 \(url.lastPathComponent)（\(url.path)）")
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            note("读到 \(data.count) 字节，文件类型 \(UTType(filenameExtension: url.pathExtension)?.identifier ?? "未知")")
            let curve = try curves.importAlog(data: data, suggestedName: url.lastPathComponent)
            if followState == .active {
                // 正在跟随时只入库，不切换当前选中曲线、不中断 PID
                appendLog("导入曲线「\(curve.name)」（正在跟随当前曲线，未自动切换）")
            } else {
                selectedCurve = curve
                appendLog("导入曲线「\(curve.name)」")
            }
            return nil
        } catch let error as AlogReader.ReaderError {
            note("导入失败：\(error.message)")
            return error.message
        } catch {
            note("导入失败：\(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    /// 往通讯记录里写一条
    func note(_ text: String) {
        appendLog(text)
    }

    /// 收起「已停止」的提示
    func dismissFollowNotice() {
        switch followState {
        case .finished, .interrupted: followState = .idle
        case .idle, .active: break
        }
    }

    private enum ControlCommand {
        case pidOn
        case pidOff
        case targetTemperature(Int)

        var address: Int {
            switch self {
            case .pidOn, .pidOff: return RegisterMap.Address.pid
            case .targetTemperature: return RegisterMap.Address.targetTemp
            }
        }

        var value: Int {
            switch self {
            case .pidOn: return 1
            case .pidOff: return 0
            case .targetTemperature(let raw): return raw
            }
        }

        var name: String {
            address == RegisterMap.Address.pid ? "PID" : "目标温度"
        }
    }

    private func sendTarget(_ second: Int) {
        guard let curve = curves.curves.first(where: { $0.id == followCurveID }) else {
            endFollowing(log: "曲线被删除，停止跟随")
            return
        }
        guard let target = curve.target(at: second) else {
            endFollowing(log: "曲线走完，停止跟随并关闭 PID")
            return
        }
        // 寄存器是 0.1 ℃ 一个单位，上限 300 ℃
        sendControl(.targetTemperature(Int((min(300, max(0, target)) * 10).rounded())))
    }

    private func endFollowing(log message: String) {
        followState = .finished
        followCurveID = nil
        appendLog(message)
        sendControl(.pidOff)
    }

    /// 还在排队或等待应答的目标温度写入。机器没有回应时不堆积旧指令，等下一秒的新值。
    private var pendingTargetWrites = 0

    private func sendControl(_ command: ControlCommand) {
        // 演示模式只看界面，不写任何东西
        guard Demo.screen == nil else { return }
        if case .targetTemperature = command {
            guard pendingTargetWrites == 0 else { return }
            pendingTargetWrites += 1
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.writeRegister(address: command.address, value: command.value)
                self.consecutiveWriteFailures = 0
            } catch ClientError.superseded {
                // 被更新的目标温覆盖，不计失败
            } catch {
                self.appendLog("写入\(command.name)没有成功：\(errorText(error))")
                self.consecutiveWriteFailures += 1
                if self.consecutiveWriteFailures >= 3, self.followState == .active {
                    self.followCurveID = nil
                    self.followState = .interrupted("连续 3 条指令没有得到烘豆机回应，已停止跟随。请在机器面板上确认 PID 已关闭。")
                }
            }
            if case .targetTemperature = command {
                self.pendingTargetWrites = max(0, self.pendingTargetWrites - 1)
            }
        }
    }

    /// 温度补偿改了之后，把已记录的豆温与事件点整体平移，再用最新读数刷新界面。
    func refreshOffset() {
        let offset = settings.temperatureOffset
        guard offset != currentOffset, !registers.isEmpty else { return }
        let shift = offset - currentOffset
        currentOffset = offset
        recording.shiftTemperature(by: shift)
        syncRecordingPublished()
        consumeTelemetry()
    }

    private var currentOffset: Double = 0

    // MARK: - 轮询

    /// 有写请求排队后或用户点「从设备读取」时，立即在下一轮读取静态参数（R16–R29）
    private var needsConfigRefresh = true

    func requestConfigRefresh() {
        needsConfigRefresh = true
    }

    private func startPolling() {
        stopPolling()
        needsConfigRefresh = true
        didAttemptNotifyRecovery = false
        lastDataAt = nil
        let connectedAt = Date()
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 给 BLE-UART 模块留 150 ms 完成 CCCD 通知就绪，避免首帧读包被丢弃
            try? await Task.sleep(for: .milliseconds(150))
            var cycle = 0
            while !Task.isCancelled {
                // 静态配置寄存器（R16–R29）只在刚连上、刚改完参数、手动刷新或每 10 轮读一次，
                // 其余时间专心轮询实时寄存器（R2–R15），蓝牙空口占用减半，按钮几乎零冲突
                let includeConfig = self.needsConfigRefresh || (cycle % 10 == 0)
                self.needsConfigRefresh = false
                let roundBatches = includeConfig ? RegisterMap.batches : RegisterMap.liveBatches
                let liveBatchLastIndex = RegisterMap.liveBatches.count - 1
                var receivedLiveBatch = false
                for (i, batch) in roundBatches.enumerated() {
                    if Task.isCancelled { break }
                    await self.waitWrites()
                    if Task.isCancelled { break }
                    do {
                        let values = try await self.readRegisters(start: batch.start, count: batch.count)
                        for (offset, value) in values.enumerated() {
                            self.registers[batch.start + offset] = value
                        }
                        self.diagnostics.registers = self.registers
                        if batch.start >= 16 {
                            self.configRevision &+= 1
                            let updated = Telemetry(registers: self.registers, temperatureOffset: self.currentOffset)
                            if updated != self.telemetry {
                                self.telemetry = updated
                            }
                        } else {
                            receivedLiveBatch = true
                        }
                    } catch {
                        // 超时或异常应答：跳过这一批，下一轮再读
                    }
                    // 等实时双批（R2–R8 与 R9–R15）都跑完再统一消费一帧，避免混合新计时与旧火力/PID 误开幽灵锅
                    if i == liveBatchLastIndex, receivedLiveBatch {
                        self.consumeTelemetry()
                    }
                    let isLast = i == roundBatches.count - 1
                    await self.pause(isLast ? RegisterMap.cycleGap : RegisterMap.batchGap)
                }
                cycle += 1
            }
        }
        // 心跳检测 + 延迟提示 + macOS 通知通道自愈：
        // - 连上 4 秒仍 0 回包时自动重刷全部通知 CCCD（false→true）并切换备用写特征（如 FFF1↔FFF3）；
        // - 超过 4 秒无新数据在主屏给出延迟警示；
        // - 超过 20 秒没有收到任何通知则断开并按设置重连。
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, case .ready = self.link else { return }
                let now = Date()
                if let last = self.lastDataAt {
                    let lag = Int(now.timeIntervalSince(last))
                    let stale = lag >= 4 ? lag : 0
                    if self.telemetryStaleSeconds != stale {
                        self.telemetryStaleSeconds = stale
                    }
                    if self.pidTuner.isRunning, lag >= 8 {
                        self.abortPIDTuning(reason: "蓝牙读数超过 8 秒未更新，已中止校准。请在烘豆机面板确认停火。", emergency: true)
                    }
                }
                if self.lastDataAt == nil,
                   !self.didAttemptNotifyRecovery,
                   now.timeIntervalSince(connectedAt) >= 4,
                   let peripheral = self.peripheral {
                    self.didAttemptNotifyRecovery = true
                    self.appendLog("4 秒未收到回包，重刷通知订阅并尝试备用写通道")
                    for ch in self.notifyChars {
                        peripheral.setNotifyValue(false, for: ch)
                    }
                    if let alt = self.alternateWriteChar {
                        let prev = self.writeChar
                        self.writeChar = alt
                        self.alternateWriteChar = prev
                        let notifyNames = self.notifyChars.map(\.uuid.uuidString).joined(separator: ", ")
                        self.diagnostics.channelSummary = "写 \(alt.uuid.uuidString) · 收 \(notifyNames)"
                        self.appendLog("切换写特征为 \(alt.uuid.uuidString)")
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, self.peripheral?.identifier == peripheral.identifier else { return }
                    for ch in self.notifyChars {
                        peripheral.setNotifyValue(true, for: ch)
                    }
                    continue
                }
                let latest = self.lastDataAt ?? connectedAt
                if now.timeIntervalSince(latest) >= 20, let peripheral = self.peripheral {
                    self.appendLog("超过 20 秒没有收到烘豆机数据，断开连接")
                    self.central?.cancelPeripheralConnection(peripheral)
                    self.handleDisconnect(peripheral, error: ClientError.timeout)
                    return
                }
            }
        }
    }

    /// 有指令在发时，读取先让路
    private func waitWrites() async {
        while !Task.isCancelled, isFlushing || !pendingWrites.isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// 批与批之间的间隔。期间来了控制指令就提前结束，让指令先发。
    private func pause(_ gap: UInt64) async {
        var remaining = gap
        while remaining > 0, !Task.isCancelled {
            let slice = min(remaining, UInt64(40_000_000))
            do { try await Task.sleep(nanoseconds: slice) } catch { return }
            remaining -= slice
            if isFlushing || !pendingWrites.isEmpty { return }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        readTimeoutTask?.cancel()
        readTimeoutTask = nil
        writeTimeoutTask?.cancel()
        writeTimeoutTask = nil
        failPendingRead(with: ClientError.notConnected)
        failPendingWrite(with: ClientError.notConnected)
        let writes = pendingWrites
        pendingWrites.removeAll()
        for write in writes {
            write.continuation.resume(throwing: ClientError.notConnected)
        }
        parser.reset()
    }

    func readRegisters(start: Int, count: Int) async throws -> [UInt16] {
        guard peripheral != nil, writeChar != nil else { throw ClientError.notConnected }
        // 若上一条读刚超时或被写打断，先静默一小段让可能迟到的旧 FC03 帧在 pendingRead == nil 时被丢弃
        if let cooldown = readCooldownUntil {
            let remaining = cooldown.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            readCooldownUntil = nil
        }
        guard peripheral != nil, writeChar != nil else { throw ClientError.notConnected }
        guard pendingRead == nil else { throw ClientError.busy }
        let id = UUID()
        let timeout = RegisterMap.readTimeout
        return try await withCheckedThrowingContinuation { continuation in
            pendingRead = PendingRead(id: id, start: start, count: count, continuation: continuation)
            diagnostics.stats.sent += 1
            send(Modbus.readRequest(start: start, count: count))
            readTimeoutTask?.cancel()
            readTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                self?.failPendingRead(with: ClientError.timeout, id: id)
            }
        }
    }

    /// 写一个寄存器，等待设备原样回显后才返回。
    /// - 同一可覆盖寄存器（火力/风力/目标温）连点时自动合并队列，直接发最终目标值；
    /// - 不粗暴打断正在回复的 FC03 读帧，避免半双工 Modbus 串口撞包导致 2 秒超时。
    func writeRegister(address: Int, value: Int) async throws {
        guard value >= 0, value <= 0xFFFF else { throw ClientError.valueOutOfRange }
        let coalescable = address == RegisterMap.Address.firePower
            || address == RegisterMap.Address.windPower
            || address == RegisterMap.Address.targetTemp
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if coalescable {
                // 把队列里尚未发出的同地址旧写入合并掉，连点 +5% 只发最终值；旧任务标记 superseded 不误报成功
                var kept: [PendingWrite] = []
                for queued in pendingWrites {
                    if queued.address == address {
                        queued.continuation.resume(throwing: ClientError.superseded)
                    } else {
                        kept.append(queued)
                    }
                }
                pendingWrites = kept
            }
            pendingWrites.append(PendingWrite(id: UUID(), address: address, value: UInt16(value), continuation: continuation))
            Task { @MainActor [weak self] in await self?.flushWrites() }
        }
    }

    /// 同一时刻只有一个地方在发写入，避免两条指令的应答混在一起
    private var isFlushing = false

    private func flushWrites() async {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }

        // 若正好有一条 FC03 读帧在途，先礼让最多 400 ms 等它回完包，避免半双工串口撞包及迟到帧写串
        if pendingRead != nil {
            for _ in 0..<40 {
                if pendingRead == nil { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            if pendingRead != nil {
                failPendingRead(with: ClientError.busy)
            }
            // 给从站留 40 ms 总线静默间隔
            try? await Task.sleep(for: .milliseconds(40))
        }

        while let write = pendingWrites.first {
            pendingWrites.removeFirst()
            var sent = false
            var lastError: Error = ClientError.timeout
            for attempt in 0...RegisterMap.writeRetries {
                do {
                    try await sendWrite(write)
                    sent = true
                    break
                } catch {
                    lastError = error
                    // 已经断开就不必重试了
                    if case ClientError.notConnected = error { break }
                    if attempt < RegisterMap.writeRetries {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            }
            if sent {
                if write.address >= 16 { needsConfigRefresh = true }
                write.continuation.resume()
            } else {
                write.continuation.resume(throwing: lastError)
            }
            // 多条连续写入之间留 100 ms 间隔，既让机器状态机完成切换，又保持手感跟手
            if sent, !pendingWrites.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func sendWrite(_ write: PendingWrite) async throws {
        guard peripheral != nil, writeChar != nil else { throw ClientError.notConnected }
        let id = UUID()
        let timeout = RegisterMap.writeTimeout
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pendingWrite = PendingWrite(id: id, address: write.address, value: write.value, continuation: continuation)
            diagnostics.stats.sent += 1
            send(Modbus.writeSingleRequest(address: write.address, value: Int(write.value)))
            writeTimeoutTask?.cancel()
            writeTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                self?.failPendingWrite(with: ClientError.timeout, id: id)
            }
        }
    }

    private func send(_ frame: [UInt8]) {
        guard let peripheral, let writeChar else { return }
        appendLog("→ " + Self.hex(frame))
        let data = Data(frame)
        // Modbus RTU 已有应用层回显确认，优先用 writeWithoutResponse 省掉一层 BLE 写应答往返延迟
        if writeChar.properties.contains(.writeWithoutResponse) {
            peripheral.writeValue(data, for: writeChar, type: .withoutResponse)
        } else {
            peripheral.writeValue(data, for: writeChar, type: .withResponse)
        }
    }

    static func hex(_ frame: [UInt8]) -> String {
        frame.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private func appendLog(_ text: String) {
        let event = LogEvent(id: UUID(), time: Date(), text: text)
        diagnostics.log.insert(event, at: 0)
        if diagnostics.log.count > 80 { diagnostics.log.removeLast(diagnostics.log.count - 80) }
        if !text.hasPrefix("→ "), !text.hasPrefix("← ") {
            diagnostics.notes.insert(event, at: 0)
            if diagnostics.notes.count > 200 { diagnostics.notes.removeLast(diagnostics.notes.count - 200) }
        }
    }

    /// 把 app 自己文件夹（「文件 → 我的 iPhone → 烘豆」）里的 .alog 全部导入。
    /// 这条路不经过系统的文件选择器，选择器里选不了文件时可以用它。
    func importCurvesFromDocuments() {
        let manager = FileManager.default
        let documents = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let names = try? manager.contentsOfDirectory(atPath: documents.path) else { return }
        let alogs = names.filter { $0.lowercased().hasSuffix(".alog") }
        guard !alogs.isEmpty else { return }
        let importedFolder = documents.appendingPathComponent("已导入", isDirectory: true)
        try? manager.createDirectory(at: importedFolder, withIntermediateDirectories: true)
        for name in alogs {
            let url = documents.appendingPathComponent(name)
            appendLog("在 app 的文件夹里找到 \(name)")
            let error = importCurve(at: url)
            if error == nil {
                // 挪进「已导入」，下次不再重复导入
                let target = importedFolder.appendingPathComponent(name)
                try? manager.removeItem(at: target)
                try? manager.moveItem(at: url, to: target)
            }
        }
    }

    // MARK: - 收到数据

    private func receive(_ bytes: [UInt8]) {
        parser.append(bytes)
        while let frame = parser.nextFrame() {
            diagnostics.stats.received += 1
            lastDataAt = Date()
            if telemetryStaleSeconds != 0 {
                telemetryStaleSeconds = 0
            }
            if lastDisconnectedTelemetry != nil {
                lastDisconnectedTelemetry = nil
            }
            appendLog("← " + Self.hex(frame))
            let readStart = pendingRead?.start ?? -1
            switch Modbus.parse(frame, readStart: readStart) {
            case .success(.read(_, let registers)):
                resolvePendingRead(registers)
            case .success(.writeAck(let address, let value)):
                resolvePendingWrite(address: address, value: value)
            case .success(.exception(let function, let code)):
                diagnostics.stats.badFrames += 1
                let err = ClientError.exception(code: code)
                if function == Modbus.FunctionCode.readHolding.rawValue {
                    failPendingRead(with: err)
                } else if function == Modbus.FunctionCode.writeSingle.rawValue {
                    failPendingWrite(with: err)
                } else {
                    failPendingRead(with: err)
                    failPendingWrite(with: err)
                }
            case .failure:
                diagnostics.stats.badFrames += 1
            }
        }
    }

    private func resolvePendingRead(_ registers: [UInt16]) {
        guard let pending = pendingRead else { return }
        guard registers.count == pending.count else {
            diagnostics.stats.badFrames += 1
            return
        }
        pendingRead = nil
        readTimeoutTask?.cancel()
        readTimeoutTask = nil
        pending.continuation.resume(returning: registers)
    }

    private func failPendingRead(with error: Error, id: UUID? = nil) {
        guard let pending = pendingRead else { return }
        if let id, pending.id != id { return }
        pendingRead = nil
        readTimeoutTask?.cancel()
        readTimeoutTask = nil
        if case ClientError.timeout = error {
            diagnostics.stats.timeouts += 1
            readCooldownUntil = Date().addingTimeInterval(0.35)
        } else if case ClientError.busy = error {
            readCooldownUntil = Date().addingTimeInterval(0.35)
        }
        pending.continuation.resume(throwing: error)
    }

    private func resolvePendingWrite(address: Int, value: UInt16) {
        guard let pending = pendingWrite, pending.address == address else { return }
        // 设备应答回显写入值；值对不上也当作失败，避免误以为已经生效
        guard pending.value == value else {
            failPendingWrite(with: ClientError.exception(code: 0), id: pending.id)
            return
        }
        pendingWrite = nil
        writeTimeoutTask?.cancel()
        writeTimeoutTask = nil
        // 设备已回显确认：立即把新值同步到寄存器表并刷新界面，不等下一轮轮询回读
        if address == RegisterMap.Address.firePower
            || address == RegisterMap.Address.windPower
            || address == RegisterMap.Address.targetTemp
            || address == RegisterMap.Address.pid {
            registers[address] = value
            diagnostics.registers = registers
            commandValues[address] = nil
            let updated = Telemetry(registers: registers, temperatureOffset: currentOffset)
            if updated != telemetry {
                telemetry = updated
            }
        }
        pending.continuation.resume()
    }

    private func failPendingWrite(with error: Error, id: UUID? = nil) {
        guard let pending = pendingWrite else { return }
        if let id, pending.id != id { return }
        pendingWrite = nil
        writeTimeoutTask?.cancel()
        writeTimeoutTask = nil
        pending.continuation.resume(throwing: error)
    }

    private func consumeTelemetry() {
        // 机器回报的值追上了刚发出的值，就不再显示那个临时值
        for (address, value) in commandValues where registers[address] == UInt16(value) {
            commandValues[address] = nil
        }
        let telemetry = Telemetry(registers: registers, temperatureOffset: currentOffset)
        if self.telemetry != telemetry {
            self.telemetry = telemetry
        }
        // 在线 PID 校准运行期间独占遥测消费，屏蔽烘焙记录、曲线跟随与自动排豆，防止生成假锅次
        if pidTuner.isRunning {
            if let beanTemp = telemetry.beanTemp {
                let cmds = pidTuner.tick(
                    beanTemp: beanTemp,
                    currentFirePower: telemetry.firePower,
                    currentWindPower: telemetry.windPower
                )
                if case .completed(let result) = pidTuner.phase {
                    settings.windThermalProfile = result.thermalProfile
                    appendLog(String(format: "已保存风力热敏档案：+10%% 风力约降温 %.1f ℃，等效补火 +%.1f %%",
                                     result.thermalProfile.tempDropPer10PctWind,
                                     result.thermalProfile.fireCompensationPer10PctWind))
                }
                if !cmds.isEmpty {
                    executePIDTunerCommands(cmds)
                }
            }
            return
        }
        // 固件 PID 探测期间同样屏蔽烘焙记录，防止生成假锅次
        if diagnostics.pidProbeRunning {
            return
        }
        guard let second = telemetry.seconds else { return }
        let isHeating = (telemetry.firePower ?? 0) > 0 || telemetry.pidEnabled == true || Demo.screen != nil

        let outcome = recording.consume(
            second: second,
            beanTemp: telemetry.beanTemp,
            targetTemp: telemetry.targetTemp,
            firePower: telemetry.firePower,
            windPower: telemetry.windPower,
            isHeating: isHeating,
            isDemo: Demo.screen != nil,
            defaultCurveID: activeCurveIDForNewRoast
        )
        if let previous = outcome.finishedPrevious {
            saveRecord(snapshot: previous, finished: true)
        }
        if outcome.ignoredImplausibleJump {
            appendLog("忽略异常计时跳变（R2=\(second)）")
            return
        }
        if outcome.startedNewRoast {
            automation.reset()
        }
        if outcome.resumedRoast {
            appendLog("已自动续接断连前的同一锅记录")
        }
        syncRecordingPublished()
        if recording.isRecording {
            updateLiveActivity(force: outcome.startedNewRoast || outcome.resumedRoast)
        } else if !recording.awaitingStopAfterDrop, liveActivity.isActive {
            liveActivity.endImmediately()
        }

        if outcome.appendedSample, let beanTemp = telemetry.beanTemp {
            if followState == .active, second > 0 {
                sendTarget(second)
            } else if rorTakeoverActive {
                sendRoRTarget(second: second, beanTemp: beanTemp)
            }
            if Demo.screen == nil, second > 0 {
                if let windRaw = automation.evaluateAutoWind(
                    config: settings.autoWindConfig,
                    second: second,
                    beanTemp: beanTemp,
                    currentWindRaw: registers[RegisterMap.Address.windPower],
                    minWindRaw: effectiveMinWindRaw
                ) {
                    let percent = Double(windRaw) / 10
                    let message = String(format: "自动风力已调到 %.0f %%", percent)
                    appendLog(message)
                    showFeedback(.ok, message)
                    Task { @MainActor [weak self] in
                        try? await self?.writeRegister(address: RegisterMap.Address.windPower, value: windRaw)
                    }
                }
                if recording.recordingConfirmed,
                   let reason = automation.evaluateAutoDrop(
                    config: settings.autoDropConfig,
                    second: second,
                    beanTemp: beanTemp,
                    alreadyDropped: recording.events.contains(where: { $0.kind == .drop })
                   ) {
                    appendLog("自动排豆：\(reason.description)")
                    dropBeans { [weak self] in
                        self?.automation.noteAutoDropFailed(at: second)
                        self?.appendLog("自动排豆写入失败，2 秒后自动重试")
                    }
                }
            }
            if outcome.shouldSaveProgress {
                saveProgress(finished: false)
            }
        }
    }

    // MARK: - 蓝牙状态处理

    nonisolated static func matches(name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix(ERoastConfig.namePrefix)
    }

    private func handleState(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if case .unavailable = link { link = .idle }
            // 蓝牙一开就先去连上一次的烘豆机；连不上再按原来的流程搜索
            if connectRemembered() {
                autoScan = false
                return
            }
            if autoScan { scan() }
        case .poweredOff:
            fail("手机蓝牙已关闭")
            link = .unavailable("手机蓝牙已关闭")
        case .unauthorized:
            fail("未授予蓝牙权限，请到「设置 → 烘豆」里打开")
            link = .unavailable("未授予蓝牙权限")
        case .unsupported:
            fail("这台设备不支持低功耗蓝牙")
            link = .unavailable("不支持蓝牙")
        default:
            break
        }
    }

    private func handleConnect(_ peripheral: CBPeripheral) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        peripheral.delegate = self
        self.peripheral = peripheral
        stage = .discoveringServices
        discoveryStep = .services
        discoveredService = nil
        appendLog("已连上，读取服务")
        startDiscoveryWatchdog()
        startConnectTimer()
    }

    /// 连上后分两步读取：先读服务，再读数据通道。每一步 8 秒没有回应就换一种方式重读，两次都不行才报错。
    private func startDiscoveryWatchdog() {
        discoveryTask?.cancel()
        discoveryTask = Task { @MainActor [weak self] in
            // 官方 app 在连上后等 500 ms 再读服务；这里也稍等一下再发第一个请求
            try? await Task.sleep(for: .milliseconds(600))
            var attempts = 0
            while !Task.isCancelled {
                guard let self, self.stage == .discoveringServices, let peripheral = self.peripheral else { return }
                if attempts >= 2 {
                    self.fail(self.discoveryStep == .services
                        ? "设备已连上，但没有提供任何蓝牙服务。可以在 iPhone 的「设置 → 蓝牙」里忽略这台设备，并开关一次蓝牙后重试。"
                        : "设备已连上，但没有回应读取数据通道的请求。可以在 iPhone 的「设置 → 蓝牙」里忽略这台设备后重试。")
                    return
                }
                attempts += 1
                switch self.discoveryStep {
                case .services:
                    self.appendLog(attempts == 1 ? "读取全部服务" : "没有回应，重新读取服务")
                    peripheral.discoverServices(nil)
                case .characteristics:
                    self.appendLog(attempts == 1 ? "读取数据通道" : "没有回应，重新读取数据通道")
                    if let service = self.discoveredService {
                        peripheral.discoverCharacteristics(nil, for: service)
                    }
                }
                try? await Task.sleep(for: .seconds(8))
            }
        }
    }

    private func handleDisconnect(_ peripheral: CBPeripheral, error: Error?) {
        // 已经不是当前这台设备（比如取消旧连接后迟到的回调），忽略
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        teardownConnection(cancelPrevious: nil)
        stage = nil
        link = .idle
        guard let error, wantsConnection else { return }
        appendLog("连接断开：\(error.localizedDescription)")
        // 意外断开：按设置决定是否自动重连
        if settings.autoReconnect, reconnectAttempts < ERoastConfig.maxReconnectAttempts, let id = lastDeviceID {
            reconnectAttempts += 1
            let attempt = reconnectAttempts
            lastError = "连接断开，正在第 \(attempt) 次重连…"
            link = .connecting(peripheral.name ?? lastDeviceName)
            if recording.interruptedSecond != nil {
                updateLiveActivity(linkOverride: .reconnecting, force: true)
            }
            reconnectTask?.cancel()
            reconnectTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, case .connecting = self.link, self.peripheral == nil else { return }
                self.connect(id)
            }
        } else {
            lastError = "连接断开：\(error.localizedDescription)"
            if recording.interruptedSecond != nil {
                updateLiveActivity(linkOverride: .disconnected, force: true)
            }
        }
    }

    private func handleServices(_ peripheral: CBPeripheral, error: Error?) {
        if let error {
            fail("读取服务失败：\(error.localizedDescription)")
            return
        }
        // 与官方 app 一致：优先用 UUID 含 FFF 或 FFE 的服务，找不到就用第一个服务。
        // 实机的写入特征是 0000FFF3-…，所以不能只认 FFE0。
        let services = peripheral.services ?? []
        appendLog(services.isEmpty ? "服务：（无）" : "服务：\(services.map { $0.uuid.uuidString }.joined(separator: ", "))")
        guard let service = services.first(where: { service in
            let uuid = service.uuid.uuidString.uppercased()
            return uuid.contains("FFF") || uuid.contains("FFE")
        }) ?? services.first else {
            // 没有任何服务：等 watchdog 在 8 秒后重读，两次都不行才报错
            return
        }
        discoveredService = service
        discoveryStep = .characteristics
        startDiscoveryWatchdog()
    }

    private func handleCharacteristics(_ service: CBService, error: Error?) {
        if let error {
            fail("读取特征失败：\(error.localizedDescription)")
            return
        }
        let characteristics = service.characteristics ?? []
        appendLog(characteristics.isEmpty
            ? "特征：（无）"
            : "特征：" + characteristics.map { characteristic in
                var props: [String] = []
                if characteristic.properties.contains(.write) { props.append("write") }
                if characteristic.properties.contains(.writeWithoutResponse) { props.append("writeNoResponse") }
                if characteristic.properties.contains(.notify) { props.append("notify") }
                if characteristic.properties.contains(.indicate) { props.append("indicate") }
                return "\(characteristic.uuid.uuidString)[\(props.joined(separator: ","))]"
            }.joined(separator: ", "))
        let writables = characteristics.filter {
            $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
        }
        let writable = writables.first { $0.properties.contains(.write) } ?? writables.first
        let altWritable = writables.first { $0.uuid != writable?.uuid }
        let notifiables = characteristics.filter {
            $0.properties.contains(.notify) || $0.properties.contains(.indicate)
        }
        guard let writable, let primaryNotify = notifiables.first else {
            fail("没有找到可读写的数据通道（服务 \(service.uuid.uuidString)）")
            return
        }
        writeChar = writable
        alternateWriteChar = altWritable
        notifyChar = primaryNotify
        notifyChars = notifiables
        stage = .enablingNotifications
        let notifyNames = notifiables.map(\.uuid.uuidString).joined(separator: ", ")
        diagnostics.channelSummary = "写 \(writable.uuid.uuidString) · 收 \(notifyNames)"
        appendLog("写特征 \(writable.uuid.uuidString)，通知特征 \(notifyNames)")
        // 同时订阅服务内全部通知特征（如 FFF1 与 FFF2），防止不同系统/固件把回包发在副通知通道
        for ch in notifiables {
            peripheral?.setNotifyValue(true, for: ch)
        }
    }

    private func handleNotificationState(_ characteristic: CBCharacteristic, error: Error?) {
        guard notifyChars.contains(where: { $0.uuid == characteristic.uuid }) else { return }
        // 已进入 ready 状态后的自愈重订阅回调不再重复初始化轮询
        if case .ready = link {
            if let error {
                appendLog("通知重订阅返回异常（\(characteristic.uuid.uuidString)）：\(error.localizedDescription)")
            }
            return
        }
        guard characteristic.uuid == notifyChar?.uuid else { return }
        if let error {
            fail("开启数据通知失败：\(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else {
            fail("设备没有接受数据通知")
            return
        }
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        reconnectAttempts = 0
        lastError = nil
        currentOffset = settings.temperatureOffset
        registers.removeAll()
        diagnostics.registers.removeAll()
        stage = nil
        let name = peripheral?.name ?? lastDeviceName
        if !name.isEmpty {
            UserDefaults.standard.set(name, forKey: ERoastConfig.lastDeviceNameKey)
        }
        link = .ready(name)
        appendLog("已连接 \(name)，开始读取")
        startPolling()
    }
}

// MARK: - CoreBluetooth 代理

extension ERoastCentral: CBCentralManagerDelegate, CBPeripheralDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            self?.handleState(state)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let rssi = RSSI.intValue
        let id = peripheral.identifier
        guard ERoastCentral.matches(name: localName) else { return }
        let advertised = ((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? [])
            .map(\.uuidString)
            .joined(separator: ", ")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let device = DiscoveredDevice(id: id, name: localName, rssi: rssi)
            if !self.devices.contains(where: { $0.id == id }) {
                self.appendLog("发现 \(localName) · 信号 \(rssi) dBm · 广播服务：\(advertised.isEmpty ? "（未带）" : advertised)")
            }
            if let index = self.devices.firstIndex(where: { $0.id == id }) {
                self.devices[index] = device
            } else {
                self.devices.append(device)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self, peripheral.identifier == self.peripheral?.identifier else { return }
            self.handleConnect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor [weak self] in
            self?.handleDisconnect(peripheral, error: error ?? ClientError.notConnected)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor [weak self] in
            self?.handleDisconnect(peripheral, error: error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, peripheral.identifier == self.peripheral?.identifier else { return }
            self.handleServices(peripheral, error: error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, peripheral.identifier == self.peripheral?.identifier else { return }
            self.handleCharacteristics(service, error: error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, peripheral.identifier == self.peripheral?.identifier else { return }
            self.handleNotificationState(characteristic, error: error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard error == nil else { return }
        let bytes = [UInt8](characteristic.value ?? Data())
        Task { @MainActor [weak self] in
            guard let self, peripheral.identifier == self.peripheral?.identifier else { return }
            self.receive(bytes)
        }
    }
}
