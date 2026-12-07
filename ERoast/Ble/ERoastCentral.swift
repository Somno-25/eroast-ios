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

    /// 给用户看的原因
    var message: String {
        switch self {
        case .notConnected: return "没有连接烘豆机"
        case .busy: return "上一条指令还没有完成"
        case .timeout: return "烘豆机没有回应"
        case .exception(let code): return "烘豆机拒绝了这条指令（代码 \(code)）"
        case .valueOutOfRange: return "数值超出范围"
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
    var pidCycle: Int       // ms, 1–10000
    var paramP: Int         // 0–100
    var paramI: Int         // 0–100
    var paramD: Int         // 0–100
    var windDelay: Int      // 0–10000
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
    @Published private(set) var registers: [Int: UInt16] = [:]
    @Published private(set) var telemetry: Telemetry?
    @Published private(set) var samples: [RoastSample] = []
    @Published private(set) var ror: Double?

    /// 最近一条控制指令的反馈（发送中 / 已生效 / 没有成功），显示在控制区里
    @Published private(set) var controlFeedback: ControlFeedback?
    private var feedbackTask: Task<Void, Never>?

    /// 正在记录一锅（计时一开始走就自动开始记录，并自动存进「记录」）
    @Published private(set) var isRecording = false
    /// 这一段时间确实在烘豆：豆温在升。连上时计时已经在走、温度却一直不升的那些点
    /// （上一锅结束后计时没有清零）不算一锅，不会写进记录。
    private var recordingConfirmed = false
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
    @Published var targetRoR: Double = 6.0
    private var rorAnchorSecond: Int?
    private var rorAnchorTemp: Double?
    private var rorLastTargetTemp: Double?
    /// 界面上选中的目标曲线，显示为虚线
    @Published var selectedCurve: RoastCurve? {
        didSet { UserDefaults.standard.set(selectedCurve?.id.uuidString, forKey: ERoastConfig.selectedCurveKey) }
    }
    private var followCurveID: UUID?
    private var consecutiveWriteFailures = 0
    @Published private(set) var lastDataAt: Date?
    @Published private(set) var stats = LinkStats()
    @Published private(set) var log: [LogEvent] = []

    // MARK: - 内部状态

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var parser = ModbusStreamParser()
    private var rorTracker = RoRTracker()
    private var automation = RoastAutomation()
    /// 上一次轮询看到的硬件计时 R2，用来判断计时是否在走或被清零
    private var lastObservedSecond: Int?
    /// 已点击「排豆」但尚未点击「停止」：保留屏幕上的烘焙曲线，且不再把排豆后的余温/计时误判成新一锅
    private var awaitingStopAfterDrop = false

    private var wantsConnection = false
    private var autoScan = false
    private var reconnectAttempts = 0
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var readTimeoutTask: Task<Void, Never>?
    private var writeTimeoutTask: Task<Void, Never>?
    private var scanTimeoutTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var connectAttemptID = UUID()
    private var discoveryTask: Task<Void, Never>?
    private var settingsObserver: NSObjectProtocol?

    private enum DiscoveryStep {
        case services
        case characteristics
    }
    private var discoveryStep = DiscoveryStep.services
    private var discoveredService: CBService?

    private struct PendingRead {
        let id: UUID
        let start: Int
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
        central = CBCentralManager(delegate: self, queue: .main)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "--"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "--"
        appendLog("烘豆 \(version)（build \(build)）启动")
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
        events = DemoData.events()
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
        consumeTelemetry()
        lastDataAt = Date()
    }

    // MARK: - 扫描

    func scan() {
        guard let central else { return }
        guard central.state == .poweredOn else {
            autoScan = true
            lastError = central.state == .unauthorized
                ? "未授予蓝牙权限，请到「设置 → 烘豆」里打开"
                : "手机蓝牙未开启，请在控制中心打开"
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
        isAutoConnect = automatic
        // 同一台设备已经在连或已连上：不用重复发起。
        // 换另一台：先取消旧的，并把它从当前设备里移除，这样它迟到的断开回调会被忽略。
        if let previous = peripheral {
            if previous.identifier == id { return }
            self.peripheral = nil
            central.cancelPeripheralConnection(previous)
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

    func disconnect() {
        wantsConnection = false
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        stopPolling()
        if let peripheral {
            self.peripheral = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        writeChar = nil
        notifyChar = nil
        stage = nil
        lastError = nil
        registers.removeAll()
        telemetry = nil
        ror = nil
        linkLost()
        link = .idle
        appendLog("已断开")
    }

    /// 结束这次连接并说明原因，让界面回到可以重试的状态。
    private func fail(_ message: String) {
        wantsConnection = false
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        stopPolling()
        if let peripheral {
            self.peripheral = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        writeChar = nil
        notifyChar = nil
        registers.removeAll()
        telemetry = nil
        ror = nil
        linkLost()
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

    private var recordID = UUID()

    private var connectedName: String {
        if case .ready(let name) = link { return name }
        return lastDeviceName
    }

    /// 这一锅按着烘的那条曲线；记录用它当名称
    private var recordCurveID: UUID?

    /// 正在记录的这一锅
    private func makeRecord(finished: Bool) -> RoastRecord {
        // 跟着曲线烘的这一锅，直接用曲线的名称当记录名称
        let curveName = curves.curves.first { $0.id == recordCurveID }?.name
        return RoastRecord(id: recordID,
                           startedAt: recordStartedAt ?? Date(),
                           deviceName: connectedName,
                           beanName: curveName ?? "",
                           samples: samples,
                           events: events,
                           finished: finished)
    }

    /// 界面上正在显示的这一锅（还没保存时用）
    var liveRecord: RoastRecord { makeRecord(finished: true) }

    private func beginRecording(at second: Int = 0) {
        isRecording = true
        // 按烘豆机的计时倒推开始时刻
        recordStartedAt = Date().addingTimeInterval(-Double(max(0, second)))
        events = []
        recordID = UUID()
        automation.reset()
        if recordCurveID == nil { recordCurveID = followCurveID ?? selectedCurve?.id }
    }

    /// 标记一个事件（脱水、一爆、二爆、出豆）。同一种事件只会有一个：再点一下是取消标记。
    func markEvent(_ kind: RoastEventKind) {
        guard case .ready = link, let telemetry, let second = telemetry.seconds else { return }
        if let index = events.firstIndex(where: { $0.kind == kind }) {
            events.remove(at: index)
            appendLog("取消\(kind.label)的标记")
            saveProgress(finished: false)
            return
        }
        if !isRecording { beginRecording(at: second) }
        // 用户在标记事件，说明确实在烘豆
        recordingConfirmed = true
        events.append(RoastEvent(second: second, beanTemp: telemetry.beanTemp ?? 0, kind: kind))
        appendLog("标记\(kind.label) · \(Format.clock(second))")
        // 标了出豆，这一锅就算结束了
        saveProgress(finished: kind == .drop)
    }

    /// 把正在记的这一锅写进「记录」。同一锅始终是同一条记录，反复写入不会重复：
    /// 烘豆途中按「没有结束」存，标了出豆或计时清零时改成「已结束」。
    private func saveProgress(finished: Bool) {
        guard isRecording, recordingConfirmed else { return }
        let record = makeRecord(finished: finished)
        roasts.upsert(record)
        // 一锅结束时，如果配置了 Cloudflare Hub 且开启自动同步，则在后台上传一份
        if finished, settings.hubAutoSync, !settings.hubURL.trimmingCharacters(in: .whitespaces).isEmpty {
            let baseURL = settings.hubURL
            let token = settings.hubToken
            Task { @MainActor [weak self] in
                do {
                    try await HubSync.upload(record, baseURL: baseURL, token: token)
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

    private func resetRecording() {
        isRecording = false
        recordingConfirmed = false
        awaitingStopAfterDrop = false
        recordStartedAt = nil
        recordCurveID = followCurveID ?? selectedCurve?.id
        events = []
        samples = []
        rorTracker = RoRTracker()
        automation.reset()
        ror = nil
    }

    /// 连接断开：留下记录的草稿；跟随之中的话提示用户
    private func linkLost() {
        persistDraft()
        lastObservedSecond = nil
        isRecording = false
        if rorTakeoverActive {
            rorTakeoverActive = false
            rorAnchorSecond = nil
            rorAnchorTemp = nil
            rorLastTargetTemp = nil
        }
        if followState == .active {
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

    /// 启动烘焙。与官方 app 一致：先写当前风力，再写「启动」（R13=1）。
    func startRoasting() {
        performControl("启动烘焙") {
            var detail = ""
            if let wind = self.registers[RegisterMap.Address.windPower] {
                try await self.writeRegister(address: RegisterMap.Address.windPower, value: Int(wind))
                detail = "地址12=\(wind), "
            }
            try await self.writeRegister(address: RegisterMap.Address.startRoast, value: 1)
            return detail + "地址13=1"
        }
    }

    /// 投豆。与官方 app 一致：先写当前风力，把计时清零（R2=0）；
    /// 选中了目标曲线时再打开 PID，并从这一锅开始跟随。
    func charge() {
        let curve = selectedCurve
        performControl("投豆") {
            if let wind = self.registers[RegisterMap.Address.windPower] {
                try await self.writeRegister(address: RegisterMap.Address.windPower, value: Int(wind))
            }
            try await self.writeRegister(address: RegisterMap.Address.roastTime, value: 0)
            // 投豆：正式开始新一锅（先保存旧锅，再清零曲线与计时状态）
            if self.isRecording { self.saveProgress(finished: true) }
            self.resetRecording()
            self.beginRecording(at: 0)
            self.recordingConfirmed = true
            self.lastObservedSecond = 0
            if let curve {
                try await self.writeRegister(address: RegisterMap.Address.pid, value: 1)
                self.rorTakeoverActive = false
                self.followCurveID = curve.id
                self.consecutiveWriteFailures = 0
                self.followState = .active
                return "计时清零，打开 PID，开始跟随「\(curve.name)」"
            }
            return "计时清零（没有选择曲线，没有打开 PID）"
        }
    }

    /// 停止：让整台机器停下来。前两条与官方 app 的「停止」一致：写「停止」（R14=1），再关闭 PID（R15=0）。
    /// 烘豆途中机器收到后只是关掉火力、进入冷却，滚筒和风扇还在转；再写一次停止，机器才完全停下
    /// （2026-12-06 用户在实机上看到的顺序）。
    func stopRoasting() {
        performControl("停止") {
            try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
            try await self.writeRegister(address: RegisterMap.Address.pid, value: 0)
            try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 1)
            if self.followState == .active { self.followState = .idle }
            self.rorTakeoverActive = false
            // 点「停止」时保存本锅（若还未保存）并清空屏幕曲线，回到待机状态
            if self.isRecording {
                self.saveProgress(finished: true)
            }
            self.resetRecording()
            return "地址14=1，地址15=0，地址14=1"
        }
    }

    /// 排豆。与官方 app 一致：只写「排豆」（R14=2）。app 这边同时停止跟随（不再写目标温度），
    /// 并在记录里标出豆时刻。机器不会因此停下，要停机器再点「停止」。
    func dropBeans() {
        performControl("排豆") {
            try await self.writeRegister(address: RegisterMap.Address.stopOrDrop, value: 2)
            if self.followState == .active { self.followState = .idle }
            self.rorTakeoverActive = false
            if self.isRecording, !self.events.contains(where: { $0.kind == .drop }) {
                self.markEvent(.drop)
            }
            // 排豆后保留曲线供复盘，等用户点「停止」时再清空曲线；期间不再误判成新一锅
            self.isRecording = false
            self.awaitingStopAfterDrop = true
            return "地址14=2"
        }
    }

    /// 调节火力（每次 5 %）或风力（每次 1 %）。范围 0–100 %，与官方 app 一致。
    func adjust(_ address: Int, name: String, byTenths delta: Int) {
        let base = commandedValue(at: address)
        guard let base else { return }
        let next = min(RegisterMap.powerLimit, max(0, base + delta))
        if next == base {
            note("\(name)已是 \(next / 10) %，没有变化")
            return
        }
        commandValues[address] = next
        performControl("\(name)调到 \(String(format: "%.1f", Double(next) / 10)) %") {
            do {
                try await self.writeRegister(address: address, value: next)
            } catch {
                self.commandValues[address] = nil
                throw error
            }
            return "地址\(address)=\(next)"
        }
    }

    /// 把火力或风力直接设成一个百分比（0–100），由输入框调用。
    func setPower(_ address: Int, name: String, percent: Double) {
        let raw = Int((min(100, max(0, percent)) * 10).rounded())
        let base = commandedValue(at: address)
        if base == raw {
            showFeedback(.ok, "\(name)已经是 \(String(format: "%.1f", Double(raw) / 10)) %")
            return
        }
        commandValues[address] = raw
        performControl("\(name)设为 \(String(format: "%.1f", Double(raw) / 10)) %") {
            do {
                try await self.writeRegister(address: address, value: raw)
            } catch {
                self.commandValues[address] = nil
                throw error
            }
            return "地址\(address)=\(raw)"
        }
    }

    /// 把 PID 与保护参数写入烘豆机（逐条 FC06，与官方 app 一致）。
    func writeMachineParams(_ params: MachineParams) {
        let items: [(Int, Int)] = [
            (RegisterMap.Address.pidCycle, min(10_000, max(1, params.pidCycle))),
            (RegisterMap.Address.paramP, min(100, max(0, params.paramP))),
            (RegisterMap.Address.paramI, min(100, max(0, params.paramI))),
            (RegisterMap.Address.paramD, min(100, max(0, params.paramD))),
            (RegisterMap.Address.windDelay, min(10_000, max(0, params.windDelay))),
            (RegisterMap.Address.minWindPower, Int((min(100, max(0, params.minWindPower)) * 10).rounded())),
            (RegisterMap.Address.hotPowerLimit, Int((min(100, max(0, params.hotPowerLimit)) * 10).rounded())),
        ]
        performControl("写入机器参数") {
            for (address, value) in items {
                try await self.writeRegister(address: address, value: value)
            }
            return "P=\(params.paramP) I=\(params.paramI) D=\(params.paramD) 周期=\(params.pidCycle)ms"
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

    /// 开始跟随选中的曲线：打开 PID，之后烘豆机计时每走一秒，就把那一秒的目标温度写给机器。
    /// 返回 false 表示条件不满足，没有开始。
    @discardableResult
    func startFollowing() -> Bool {
        guard Demo.screen == nil, case .ready = link,
              let curve = selectedCurve, curve.durationSeconds > 0 else { return false }
        // 计时已经超过曲线长度时不开始（多半是上一锅的计时没清零），
        // 否则一开就取不到目标温度，会立刻显示「曲线已走完」
        if let second = telemetry?.seconds, second >= curve.durationSeconds {
            let message = "烘豆机的计时是 \(Format.clock(second))，已经超过这条曲线的长度 \(Format.clock(curve.durationSeconds))。请先在机器上把计时清零，再点「开始跟随」。"
            followState = .interrupted(message)
            appendLog(message)
            return false
        }
        appendLog("开始跟随「\(curve.name)」：当前计时 \(Format.clock(telemetry?.seconds ?? 0))，曲线长度 \(Format.clock(curve.durationSeconds))，共 \(curve.temperatures.count) 个点")
        followCurveID = curve.id
        consecutiveWriteFailures = 0
        followState = .active
        sendControl(.pidOn)
        if let second = telemetry?.seconds, second > 0 {
            sendTarget(second)
        }
        return true
    }

    /// 停止跟随并关闭 PID
    func stopFollowing() {
        guard followState == .active else { return }
        followState = .idle
        appendLog("停止跟随，关闭 PID")
        sendControl(.pidOff)
    }

    // MARK: - 目标 RoR 接管控制

    /// 开启目标 RoR 接管：关闭曲线跟随、打开 PID，按当前豆温 + 目标 RoR 每秒推算 R9 目标温度。
    func startRoRTakeover() {
        guard Demo.screen == nil, case .ready = link,
              let telemetry, let beanTemp = telemetry.beanTemp else { return }
        if followState == .active {
            followState = .idle
        }
        let sec = telemetry.seconds ?? 0
        rorAnchorSecond = sec
        rorAnchorTemp = beanTemp
        rorLastTargetTemp = beanTemp
        rorTakeoverActive = true
        consecutiveWriteFailures = 0
        appendLog(String(format: "开启目标 RoR 接管：%.1f ℃/min（锚点 %.1f ℃）", targetRoR, beanTemp))
        sendControl(.pidOn)
        sendRoRTarget(second: sec, beanTemp: beanTemp)
    }

    /// 退出目标 RoR 接管并关闭 PID。
    func stopRoRTakeover() {
        guard rorTakeoverActive else { return }
        rorTakeoverActive = false
        rorAnchorSecond = nil
        rorAnchorTemp = nil
        rorLastTargetTemp = nil
        appendLog("退出目标 RoR 接管，关闭 PID")
        sendControl(.pidOff)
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
                stopFollowing()
            }
            selectedCurve = curve
            appendLog("导入曲线「\(curve.name)」")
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
            } catch {
                self.appendLog("写入\(command.name)没有成功：\(errorText(error))")
                self.consecutiveWriteFailures += 1
                if self.consecutiveWriteFailures >= 3, self.followState == .active {
                    self.followState = .interrupted("连续 3 条指令没有得到烘豆机回应，已停止跟随。请在机器面板上确认 PID 已关闭。")
                }
            }
            if case .targetTemperature = command {
                self.pendingTargetWrites -= 1
            }
        }
    }

    /// 温度补偿改了之后，把已记录的豆温整体平移，再用最新读数刷新界面。
    func refreshOffset() {
        let offset = settings.temperatureOffset
        guard offset != currentOffset, !registers.isEmpty else { return }
        let shift = offset - currentOffset
        currentOffset = offset
        for index in samples.indices {
            samples[index].beanTemp += shift
        }
        rorTracker.shift(by: shift)
        consumeTelemetry()
    }

    private var currentOffset: Double = 0

    // MARK: - 轮询

    /// 有写请求排队后需要立即读一次静态参数（如写入 PID 参数后）
    private var needsConfigRefresh = true

    private func startPolling() {
        stopPolling()
        needsConfigRefresh = true
        let connectedAt = Date()
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var cycle = 0
            while !Task.isCancelled {
                // 静态配置寄存器（R16–R29）只在刚连上、刚改完参数或每 10 轮读一次，
                // 其余时间专心轮询实时寄存器（R2–R15），蓝牙空口占用减半，按钮几乎零冲突
                let includeConfig = self.needsConfigRefresh || (cycle % 10 == 0)
                self.needsConfigRefresh = false
                let roundBatches = includeConfig ? RegisterMap.batches : RegisterMap.liveBatches
                for (i, batch) in roundBatches.enumerated() {
                    if Task.isCancelled { break }
                    await self.waitWrites()
                    if Task.isCancelled { break }
                    do {
                        let values = try await self.readRegisters(start: batch.start, count: batch.count)
                        for (offset, value) in values.enumerated() {
                            self.registers[batch.start + offset] = value
                        }
                        self.consumeTelemetry()
                    } catch {
                        // 超时或异常应答：跳过这一批，下一轮再读
                    }
                    let isLast = i == roundBatches.count - 1
                    await self.pause(isLast ? RegisterMap.cycleGap : RegisterMap.batchGap)
                }
                cycle += 1
            }
        }
        // 心跳检测（与官方 app 一致）：每 5 秒检查一次，超过 20 秒没有收到任何通知就断开并按设置重连
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, case .ready = self.link else { return }
                let latest = self.lastDataAt ?? connectedAt
                if Date().timeIntervalSince(latest) >= 20, let peripheral = self.peripheral {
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
        guard pendingRead == nil else { throw ClientError.busy }
        let id = UUID()
        let timeout = RegisterMap.readTimeout
        return try await withCheckedThrowingContinuation { continuation in
            pendingRead = PendingRead(id: id, start: start, continuation: continuation)
            stats.sent += 1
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
                // 把队列里尚未发出的同地址旧写入合并掉，连点 +5% 只发最终值
                var kept: [PendingWrite] = []
                for queued in pendingWrites {
                    if queued.address == address {
                        queued.continuation.resume()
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

        // 若正好有一条 FC03 读帧在途，先礼让最多 250 ms 等它回完包，避免半双工串口撞包丢帧
        if pendingRead != nil {
            for _ in 0..<25 {
                if pendingRead == nil { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            if pendingRead != nil {
                failPendingRead(with: ClientError.busy)
            }
            // 给从站留 30 ms 总线静默间隔
            try? await Task.sleep(for: .milliseconds(30))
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
            stats.sent += 1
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

    /// 给用户看的操作记录：只记连接、导入这类关键步骤，不记每一帧的收发。
    /// 排查问题时可以整份复制出来。
    @Published private(set) var notes: [LogEvent] = []

    private func appendLog(_ text: String) {
        let event = LogEvent(id: UUID(), time: Date(), text: text)
        log.insert(event, at: 0)
        if log.count > 80 { log.removeLast(log.count - 80) }
        if !text.hasPrefix("→ "), !text.hasPrefix("← ") {
            notes.insert(event, at: 0)
            if notes.count > 200 { notes.removeLast(notes.count - 200) }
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
            stats.received += 1
            lastDataAt = Date()
            appendLog("← " + Self.hex(frame))
            let readStart = pendingRead?.start ?? -1
            switch Modbus.parse(frame, readStart: readStart) {
            case .success(.read(_, let registers)):
                resolvePendingRead(registers)
            case .success(.writeAck(let address, let value)):
                resolvePendingWrite(address: address, value: value)
            case .success(.exception(_, let code)):
                stats.badFrames += 1
                failPendingRead(with: ClientError.exception(code: code))
                failPendingWrite(with: ClientError.exception(code: code))
            case .failure:
                stats.badFrames += 1
            }
        }
    }

    private func resolvePendingRead(_ registers: [UInt16]) {
        guard let pending = pendingRead else { return }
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
        if case ClientError.timeout = error { stats.timeouts += 1 }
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
            commandValues[address] = nil
            telemetry = Telemetry(registers: registers, temperatureOffset: currentOffset)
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
        self.telemetry = telemetry
        guard let second = telemetry.seconds else { return }
        let prevObserved = lastObservedSecond
        lastObservedSecond = second

        let isHeating = (telemetry.firePower ?? 0) > 0 || telemetry.pidEnabled == true || Demo.screen != nil
        let clockTicking = prevObserved.map { second > $0 } ?? false
        let clockRewound = prevObserved.map { second < $0 } ?? false

        if clockRewound {
            // 机器面板或指令把计时清零：结束上一锅并准备新一锅
            saveProgress(finished: true)
            resetRecording()
            if isHeating {
                beginRecording(at: second)
            }
        } else if !isRecording, !awaitingStopAfterDrop, second > 0, isHeating, (clockTicking || Demo.screen != nil) {
            // 没通过 app 点投豆（如在机器面板启动或中途打开 app）：
            // 只有在计时确实在走且机器在加热（且不是刚排豆待停机）时，才自动进入烘焙记录
            resetRecording()
            beginRecording(at: second)
        }

        guard isRecording else {
            ror = nil
            return
        }

        rorTracker.resetIfRewound(to: second)
        if let beanTemp = telemetry.beanTemp, samples.last?.second != second {
            samples.append(RoastSample(second: second,
                                       beanTemp: beanTemp,
                                       targetTemp: telemetry.targetTemp,
                                       firePower: telemetry.firePower,
                                       windPower: telemetry.windPower))
            rorTracker.add(second: second, beanTemp: beanTemp)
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
                    currentWindRaw: registers[RegisterMap.Address.windPower]
                ) {
                    let percent = Double(windRaw) / 10
                    appendLog(String(format: "自动风力：调到 %.1f %%", percent))
                    Task { @MainActor [weak self] in
                        try? await self?.writeRegister(address: RegisterMap.Address.windPower, value: windRaw)
                    }
                }
                if recordingConfirmed,
                   let reason = automation.evaluateAutoDrop(
                    config: settings.autoDropConfig,
                    second: second,
                    beanTemp: beanTemp,
                    alreadyDropped: events.contains(where: { $0.kind == .drop })
                   ) {
                    appendLog("自动排豆：\(reason.description)")
                    dropBeans()
                }
            }
            if !recordingConfirmed, samples.count > 30,
               beanTemp - samples[samples.count - 31].beanTemp > 0.5 {
                // 半分钟内豆温升了，这是一锅
                recordingConfirmed = true
                saveProgress(finished: false)
            } else if recordingConfirmed, samples.count % 15 == 0 {
                // 烘豆途中每 15 秒存一次，app 被关掉也不会丢整锅
                saveProgress(finished: false)
            }
        }
        if samples.count > 20_000 {
            samples.removeFirst(samples.count - 20_000)
        }
        ror = second >= RoRTracker.minSpanSeconds ? rorTracker.value : nil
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
        case .unauthorized:
            fail("未授予蓝牙权限，请到「设置 → 烘豆」里打开")
        case .unsupported:
            fail("这台设备不支持低功耗蓝牙")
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
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        stopPolling()
        self.peripheral = nil
        writeChar = nil
        notifyChar = nil
        registers.removeAll()
        telemetry = nil
        ror = nil
        linkLost()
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
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, case .connecting = self.link else { return }
                self.connect(id)
            }
        } else {
            lastError = "连接断开：\(error.localizedDescription)"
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
        let writable = characteristics.first { $0.properties.contains(.write) }
            ?? characteristics.first { $0.properties.contains(.writeWithoutResponse) }
        let notifiable = characteristics.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
        guard let writable, let notifiable else {
            fail("没有找到可读写的数据通道（服务 \(service.uuid.uuidString)）")
            return
        }
        writeChar = writable
        notifyChar = notifiable
        stage = .enablingNotifications
        appendLog("写特征 \(writable.uuid.uuidString)，通知特征 \(notifiable.uuid.uuidString)")
        peripheral?.setNotifyValue(true, for: notifiable)
    }

    private func handleNotificationState(_ characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == notifyChar else { return }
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
        currentOffset = settings.temperatureOffset
        registers.removeAll()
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
            self?.handleNotificationState(characteristic, error: error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard error == nil else { return }
        let bytes = [UInt8](characteristic.value ?? Data())
        Task { @MainActor [weak self] in
            self?.receive(bytes)
        }
    }
}
