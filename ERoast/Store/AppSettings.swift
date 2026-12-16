import Foundation

/// 用户可调的设置，改动后立即写入本地。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let temperatureOffset = "temperatureOffset"
        static let showsTargetLine = "showsTargetLine"
        static let autoReconnect = "autoReconnect"
        static let startWindEnabled = "startWindEnabled"
        static let autoWindEnabled = "autoWindEnabled"
        static let autoWindTriggerTemp = "autoWindTriggerTemp"
        static let autoWindStartPower = "autoWindStartPower"
        static let autoWindTargetPower = "autoWindTargetPower"
        static let autoDropEnabled = "autoDropEnabled"
        static let autoDropSeconds = "autoDropSeconds"
        static let autoDropTemp = "autoDropTemp"
        static let hubURL = "hubURL"
        static let hubToken = "hubToken"
        static let hubAutoSync = "hubAutoSync"
        static let liveActivityEnabled = "liveActivityEnabled"
        static let windThermalProfile = "windThermalProfile"
    }

    /** 豆温整体偏移（℃），用来校准探头 */
    @Published var temperatureOffset: Double {
        didSet { defaults.set(temperatureOffset, forKey: Key.temperatureOffset) }
    }

    /** 曲线上是否叠加目标温度虚线 */
    @Published var showsTargetLine: Bool {
        didSet { defaults.set(showsTargetLine, forKey: Key.showsTargetLine) }
    }

    /** 意外断开后自动重连（最多 3 次） */
    @Published var autoReconnect: Bool {
        didSet { defaults.set(autoReconnect, forKey: Key.autoReconnect) }
    }

    /** 启动/投豆时自动写入初始风力（不锁下限，烘豆中可自由加减） */
    @Published var startWindEnabled: Bool {
        didSet { defaults.set(startWindEnabled, forKey: Key.startWindEnabled) }
    }

    /** 到温自动切风：低于触发豆温用初始风力，达到后切到目标风力 */
    @Published var autoWindEnabled: Bool {
        didSet { defaults.set(autoWindEnabled, forKey: Key.autoWindEnabled) }
    }
    @Published var autoWindTriggerTemp: Double {
        didSet { defaults.set(autoWindTriggerTemp, forKey: Key.autoWindTriggerTemp) }
    }
    @Published var autoWindStartPower: Double {
        didSet { defaults.set(autoWindStartPower, forKey: Key.autoWindStartPower) }
    }
    @Published var autoWindTargetPower: Double {
        didSet { defaults.set(autoWindTargetPower, forKey: Key.autoWindTargetPower) }
    }

    /** 自动排豆：达到触发时间或触发豆温时自动发排豆指令 */
    @Published var autoDropEnabled: Bool {
        didSet { defaults.set(autoDropEnabled, forKey: Key.autoDropEnabled) }
    }
    @Published var autoDropSeconds: Int {
        didSet { defaults.set(autoDropSeconds, forKey: Key.autoDropSeconds) }
    }
    @Published var autoDropTemp: Double {
        didSet { defaults.set(autoDropTemp, forKey: Key.autoDropTemp) }
    }

    /** Cloudflare Coffee Hub 同步配置（供 Gemini MCP 联合分析） */
    @Published var hubURL: String {
        didSet { defaults.set(hubURL, forKey: Key.hubURL) }
    }
    @Published var hubToken: String {
        didSet {
            KeychainStore.write(hubToken, account: Key.hubToken)
            // 清理早期版本明文写入 UserDefaults 的旧口令
            if defaults.object(forKey: Key.hubToken) != nil {
                defaults.removeObject(forKey: Key.hubToken)
            }
        }
    }
    @Published var hubAutoSync: Bool {
        didSet { defaults.set(hubAutoSync, forKey: Key.hubAutoSync) }
    }

    /** 烘豆时在灵动岛和锁屏实时活动展示豆温、微曲线与发展率 */
    @Published var liveActivityEnabled: Bool {
        didSet { defaults.set(liveActivityEnabled, forKey: Key.liveActivityEnabled) }
    }

    /** 在线 PID 校准测得的实机风力-火力热敏档案（供后续智能自动风力与风火前馈复用） */
    @Published var windThermalProfile: WindThermalProfile? {
        didSet {
            if let profile = windThermalProfile,
               let data = try? JSONEncoder().encode(profile) {
                defaults.set(data, forKey: Key.windThermalProfile)
            } else {
                defaults.removeObject(forKey: Key.windThermalProfile)
            }
        }
    }

    var autoWindConfig: RoastAutomation.AutoWindConfig {
        RoastAutomation.AutoWindConfig(
            enabled: autoWindEnabled,
            triggerTemp: autoWindTriggerTemp,
            startPower: autoWindStartPower,
            targetPower: autoWindTargetPower
        )
    }

    var autoDropConfig: RoastAutomation.AutoDropConfig {
        RoastAutomation.AutoDropConfig(
            enabled: autoDropEnabled,
            triggerSeconds: autoDropSeconds,
            triggerTemp: autoDropTemp
        )
    }

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        temperatureOffset = defaults.double(forKey: Key.temperatureOffset)
        showsTargetLine = defaults.object(forKey: Key.showsTargetLine) as? Bool ?? true
        autoReconnect = defaults.object(forKey: Key.autoReconnect) as? Bool ?? true
        startWindEnabled = defaults.object(forKey: Key.startWindEnabled) as? Bool ?? false
        autoWindEnabled = defaults.object(forKey: Key.autoWindEnabled) as? Bool ?? false
        autoWindTriggerTemp = defaults.object(forKey: Key.autoWindTriggerTemp) as? Double ?? 150
        autoWindStartPower = defaults.object(forKey: Key.autoWindStartPower) as? Double ?? 60
        autoWindTargetPower = defaults.object(forKey: Key.autoWindTargetPower) as? Double ?? 80
        autoDropEnabled = defaults.object(forKey: Key.autoDropEnabled) as? Bool ?? false
        autoDropSeconds = defaults.object(forKey: Key.autoDropSeconds) as? Int ?? 0
        autoDropTemp = defaults.object(forKey: Key.autoDropTemp) as? Double ?? 210
        hubURL = defaults.string(forKey: Key.hubURL) ?? ""
        if let storedToken = KeychainStore.read(account: Key.hubToken) {
            hubToken = storedToken
            if defaults.object(forKey: Key.hubToken) != nil {
                defaults.removeObject(forKey: Key.hubToken)
            }
        } else if let legacyToken = defaults.string(forKey: Key.hubToken), !legacyToken.isEmpty {
            // 无缝迁移老版本存于 UserDefaults 的明文口令至 Keychain
            hubToken = legacyToken
            if KeychainStore.write(legacyToken, account: Key.hubToken) {
                defaults.removeObject(forKey: Key.hubToken)
            }
        } else {
            hubToken = ""
        }
        hubAutoSync = defaults.object(forKey: Key.hubAutoSync) as? Bool ?? true
        liveActivityEnabled = defaults.object(forKey: Key.liveActivityEnabled) as? Bool ?? true
        if let data = defaults.data(forKey: Key.windThermalProfile),
           let decoded = try? JSONDecoder().decode(WindThermalProfile.self, from: data) {
            windThermalProfile = decoded
        } else {
            windThermalProfile = nil
        }
    }
}
