import CoreBluetooth
import Foundation

struct DiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
}

struct TelemetrySample: Identifiable, Equatable {
    var second: Int
    var beanTemp: Double
    var targetTemp: Double?
    var id: Int { second }
}

struct RegisterValue: Identifiable {
    let address: Int
    let value: UInt16?
    var id: Int { address }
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
}

/// 蓝牙相关常量。放在类外，系统回调里也能直接用。
enum ERoastConfig {
    static let serviceUUID = CBUUID(string: "FFE0")
    static let namePrefix = "E-METER"
    static let scanDuration: TimeInterval = 12
    static let connectTimeout: TimeInterval = 15
    static let lastDeviceIDKey = "lastDeviceID"
    static let lastDeviceNameKey = "lastDeviceName"
    static let temperatureOffsetKey = "temperatureOffset"
}

/// 烘豆机的蓝牙连接：扫描、连接、轮询寄存器。
///
/// 这一版只读取，界面上没有任何地方会调用 `writeRegister`。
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
        case lost(String)          // 意外断开，附带设备名
    }

    // MARK: - 给界面读的状态

    @Published private(set) var link: Link = .idle
    @Published private(set) var isScanning = false
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var registers: [Int: UInt16] = [:]
    @Published private(set) var telemetry: Telemetry?
    @Published private(set) var samples: [TelemetrySample] = []
    @Published private(set) var ror: Double?
    @Published private(set) var lastDataAt: Date?
    @Published private(set) var stats = LinkStats()

    // MARK: - 内部状态

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var parser = ModbusStreamParser()
    private var rorTracker = RoRTracker()

    private var wantsConnection = false
    private var autoScan = false
    private var pollTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var scanTimeoutTask: Task<Void, Never>?
    private var connectTimeoutTask: Task<Void, Never>?

    private struct PendingRead {
        let id: UUID
        let start: Int
        let continuation: CheckedContinuation<[UInt16], Error>
    }
    private var pendingRead: PendingRead?

    private struct PendingWrite {
        let address: Int
        let value: UInt16
        let continuation: CheckedContinuation<Void, Error>
    }
    private var pendingWrites: [PendingWrite] = []
    private var pendingWrite: PendingWrite?

    // MARK: - 设置

    var temperatureOffset: Double {
        UserDefaults.standard.double(forKey: ERoastConfig.temperatureOffsetKey)
    }

    var lastDeviceID: UUID? {
        UserDefaults.standard.string(forKey: ERoastConfig.lastDeviceIDKey).flatMap(UUID.init(uuidString:))
    }

    var lastDeviceName: String {
        UserDefaults.standard.string(forKey: ERoastConfig.lastDeviceNameKey) ?? ""
    }

    // MARK: - 生命周期

    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func scan() {
        guard let central else { return }
        guard central.state == .poweredOn else {
            autoScan = true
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
        for known in central.retrieveConnectedPeripherals(withServices: [ERoastConfig.serviceUUID]) {
            if let name = known.name, Self.matches(name: name) {
                devices.append(DiscoveredDevice(id: known.identifier, name: name, rssi: 0))
            }
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scanTimeoutTask?.cancel()
        let duration = ERoastConfig.scanDuration
        scanTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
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
    func connect(_ id: UUID) {
        guard let central, central.state == .poweredOn else { return }
        stopScan()
        guard let target = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        wantsConnection = true
        UserDefaults.standard.set(id.uuidString, forKey: ERoastConfig.lastDeviceIDKey)
        if let name = target.name {
            UserDefaults.standard.set(name, forKey: ERoastConfig.lastDeviceNameKey)
        }
        link = .connecting(target.name ?? "E-Meter")
        target.delegate = self
        peripheral = target
        central.connect(target, options: nil)
        connectTimeoutTask?.cancel()
        let timeout = ERoastConfig.connectTimeout
        connectTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, let pending = self.peripheral, case .connecting = self.link else { return }
            self.central?.cancelPeripheralConnection(pending)
            self.peripheral = nil
            self.link = .unavailable("连接超时，请确认烘豆机已通电，再试一次")
        }
    }

    func disconnect() {
        wantsConnection = false
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        stopPolling()
        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        registers.removeAll()
        link = .idle
    }

    func clearSamples() {
        samples.removeAll()
        rorTracker = RoRTracker()
        ror = nil
    }

    /// 温度补偿改了之后，用已读到的寄存器重新算一遍。
    func refreshOffset() {
        guard !registers.isEmpty else { return }
        consumeTelemetry()
    }

    // MARK: - 轮询

    private func startPolling() {
        stopPolling()
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.flushWrites()
                for (index, batch) in RegisterMap.batches.enumerated() {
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
                    let gap = index == RegisterMap.batches.count - 1 ? RegisterMap.cycleGap : RegisterMap.batchGap
                    try? await Task.sleep(nanoseconds: gap)
                }
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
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
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.failPendingRead(with: ClientError.timeout, id: id)
            }
        }
    }

    /// 写一个寄存器，等待设备原样回显后才返回。写入会排在下一批轮询之前执行。
    func writeRegister(address: Int, value: Int) async throws {
        guard value >= 0, value <= 0xFFFF else { throw ClientError.valueOutOfRange }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pendingWrites.append(PendingWrite(address: address, value: UInt16(value), continuation: continuation))
        }
    }

    private func flushWrites() async {
        while !pendingWrites.isEmpty {
            let write = pendingWrites.removeFirst()
            var sent = false
            var lastError: Error = ClientError.timeout
            for attempt in 0...RegisterMap.writeRetries {
                do {
                    try await sendWrite(write)
                    sent = true
                    break
                } catch {
                    lastError = error
                    if attempt < RegisterMap.writeRetries {
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
            }
            if sent {
                write.continuation.resume()
            } else {
                write.continuation.resume(throwing: lastError)
            }
        }
    }

    private func sendWrite(_ write: PendingWrite) async throws {
        guard writeChar != nil else { throw ClientError.notConnected }
        let timeout = RegisterMap.writeTimeout
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pendingWrite = PendingWrite(address: write.address, value: write.value, continuation: continuation)
            stats.sent += 1
            send(Modbus.writeSingleRequest(address: write.address, value: Int(write.value)))
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.failPendingWrite(with: ClientError.timeout)
            }
        }
    }

    private func send(_ frame: [UInt8]) {
        guard let peripheral, let writeChar else { return }
        let data = Data(frame)
        if writeChar.properties.contains(.write) {
            peripheral.writeValue(data, for: writeChar, type: .withResponse)
        } else {
            peripheral.writeValue(data, for: writeChar, type: .withoutResponse)
        }
    }

    // MARK: - 收到数据

    private func receive(_ bytes: [UInt8]) {
        parser.append(bytes)
        while let frame = parser.nextFrame() {
            stats.received += 1
            lastDataAt = Date()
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
        timeoutTask?.cancel()
        timeoutTask = nil
        pending.continuation.resume(returning: registers)
    }

    private func failPendingRead(with error: Error, id: UUID? = nil) {
        guard let pending = pendingRead else { return }
        if let id, pending.id != id { return }
        pendingRead = nil
        if case ClientError.timeout = error { stats.timeouts += 1 }
        pending.continuation.resume(throwing: error)
    }

    private func resolvePendingWrite(address: Int, value: UInt16) {
        guard let pending = pendingWrite, pending.address == address else { return }
        // 设备应答回显写入值；值对不上也当作失败，避免误以为已经生效
        guard pending.value == value else {
            failPendingWrite(with: ClientError.exception(code: 0))
            return
        }
        pendingWrite = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending.continuation.resume()
    }

    private func failPendingWrite(with error: Error) {
        guard let pending = pendingWrite else { return }
        pendingWrite = nil
        pending.continuation.resume(throwing: error)
    }

    private func consumeTelemetry() {
        let telemetry = Telemetry(registers: registers, temperatureOffset: temperatureOffset)
        self.telemetry = telemetry
        guard let second = telemetry.seconds else { return }
        rorTracker.resetIfRewound(to: second)
        if second < (samples.last?.second ?? 0) {
            samples.removeAll()
        }
        if let beanTemp = telemetry.beanTemp, samples.last?.second != second {
            samples.append(TelemetrySample(second: second, beanTemp: beanTemp, targetTemp: telemetry.targetTemp))
            rorTracker.add(second: second, beanTemp: beanTemp)
        }
        if samples.count > 20_000 {
            samples.removeFirst(samples.count - 20_000)
        }
        ror = second > 35 ? rorTracker.value : nil
    }

    // MARK: - 蓝牙状态处理

    nonisolated static func matches(name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix(ERoastConfig.namePrefix)
    }

    private func handleState(_ state: CBManagerState) {
        switch state {
        case .poweredOn:
            if case .unavailable = link { link = .idle }
            if autoScan { scan() }
        case .poweredOff:
            tearDown()
            link = .unavailable("手机蓝牙未开启，请在控制中心打开")
        case .unauthorized:
            link = .unavailable("未授予蓝牙权限，请到「设置 → 烘豆」里打开")
        case .unsupported:
            link = .unavailable("这台设备不支持低功耗蓝牙")
        default:
            break
        }
    }

    private func handleConnect(_ peripheral: CBPeripheral) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        peripheral.delegate = self
        self.peripheral = peripheral
        peripheral.discoverServices(nil)
    }

    private func handleDisconnect(_ peripheral: CBPeripheral, error: Error?) {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        tearDown()
        let name = peripheral.name ?? lastDeviceName
        if error != nil, wantsConnection {
            link = .lost(name)
        } else {
            link = .idle
        }
    }

    private func tearDown() {
        stopPolling()
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        registers.removeAll()
        telemetry = nil
        ror = nil
    }

    private func handleServices(_ peripheral: CBPeripheral) {
        // 官方 app 的做法：优先用 UUID 含 FFE 的服务
        let services = peripheral.services ?? []
        guard let service = services.first(where: { $0.uuid.uuidString.uppercased().contains("FFE") }) ?? services.first else {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    private func handleCharacteristics(_ service: CBService) {
        let characteristics = service.characteristics ?? []
        let writable = characteristics.first { $0.properties.contains(.write) }
            ?? characteristics.first { $0.properties.contains(.writeWithoutResponse) }
        let notifiable = characteristics.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
        guard let writable, let notifiable else {
            if let peripheral {
                central?.cancelPeripheralConnection(peripheral)
            }
            return
        }
        writeChar = writable
        notifyChar = notifiable
        peripheral?.setNotifyValue(true, for: notifiable)
    }

    private func handleNotificationState(_ characteristic: CBCharacteristic) {
        guard characteristic == notifyChar else { return }
        guard characteristic.isNotifying else {
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
            return
        }
        let name = peripheral?.name ?? lastDeviceName
        if !name.isEmpty {
            UserDefaults.standard.set(name, forKey: ERoastConfig.lastDeviceNameKey)
        }
        registers.removeAll()
        link = .ready(name)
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            let device = DiscoveredDevice(id: id, name: localName, rssi: rssi)
            if let index = self.devices.firstIndex(where: { $0.id == id }) {
                self.devices[index] = device
            } else {
                self.devices.append(device)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            self?.handleConnect(peripheral)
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
        guard error == nil else { return }
        Task { @MainActor [weak self] in
            self?.handleServices(peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        guard error == nil else { return }
        Task { @MainActor [weak self] in
            self?.handleCharacteristics(service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if error != nil {
                self.central?.cancelPeripheralConnection(peripheral)
                return
            }
            self.handleNotificationState(characteristic)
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
