import Foundation

/// 用户可调的设置，改动后立即写入本地。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let temperatureOffset = "temperatureOffset"
        static let showsTargetLine = "showsTargetLine"
        static let autoReconnect = "autoReconnect"
        static let allowsControl = "allowsControl"
        static let lastBeanName = "lastBeanName"
    }

    /** 允许向烘豆机发送指令（曲线跟随会写入目标温度和 PID 开关），默认关闭 */
    @Published var allowsControl: Bool {
        didSet { defaults.set(allowsControl, forKey: Key.allowsControl) }
    }

    /** 上次保存时填的豆名，保存下一锅时先填上 */
    var lastBeanName: String {
        get { defaults.string(forKey: Key.lastBeanName) ?? "" }
        set { defaults.set(newValue, forKey: Key.lastBeanName) }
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

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        temperatureOffset = defaults.double(forKey: Key.temperatureOffset)
        showsTargetLine = defaults.object(forKey: Key.showsTargetLine) as? Bool ?? true
        autoReconnect = defaults.object(forKey: Key.autoReconnect) as? Bool ?? true
        allowsControl = defaults.object(forKey: Key.allowsControl) as? Bool ?? false
    }
}
