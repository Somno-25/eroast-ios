import Foundation

/// 一条目标曲线：每一秒对应的豆温，下标就是秒数
struct RoastCurve: Codable, Equatable, Identifiable {
    struct Marker: Codable, Equatable, Identifiable {
        var second: Int
        var label: String
        var id: String { "\(second)-\(label)" }
    }

    var id: UUID
    var name: String
    var createdAt: Date
    var beanName: String
    var temperatures: [Double]
    var markers: [Marker]

    init(id: UUID = UUID(),
         name: String,
         createdAt: Date = Date(),
         beanName: String = "",
         temperatures: [Double],
         markers: [Marker] = []) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.beanName = beanName
        self.temperatures = temperatures
        self.markers = markers
    }

    var durationSeconds: Int { max(0, temperatures.count - 1) }

    func target(at second: Int) -> Double? {
        guard second >= 0, second < temperatures.count else { return nil }
        return temperatures[second]
    }

    /// 用一锅的记录生成曲线（取豆温）
    static func from(record: RoastRecord) -> RoastCurve {
        var temperatures = [Double]()
        temperatures.reserveCapacity(record.durationSeconds + 1)
        var index = 0
        for second in 0...record.durationSeconds {
            while index < record.samples.count, record.samples[index].second < second {
                index += 1
            }
            if index < record.samples.count, record.samples[index].second == second {
                temperatures.append(record.samples[index].beanTemp)
            } else if let last = temperatures.last {
                temperatures.append(last)
            } else if let first = record.samples.first {
                temperatures.append(first.beanTemp)
            }
        }
        return RoastCurve(
            name: record.beanName.isEmpty ? "记录 \(Format.day(record.startedAt))" : record.beanName,
            createdAt: Date(),
            beanName: record.beanName,
            temperatures: temperatures,
            markers: record.events.map { Marker(second: $0.second, label: $0.kind.label) }
        )
    }
}

/// 从 .alog 文件里读出来的内容
struct ImportedAlog {
    var title: String
    var beans: String
    var beanTemperatures: [Double]
    var markers: [RoastCurve.Marker] = []
}

/// 读取 Artisan 的 .alog 文件。新版 Artisan 写的是 JSON；旧版和部分工具写的是 Python 字典，
/// 单引号、True/False/None，官方小程序也是先修正再按 JSON 解析的。
enum AlogReader {
    enum ReaderError: Error, Equatable {
        case notText
        case notDictionary
        case noBeanTemperatures

        /// 给用户看的原因
        var message: String {
            switch self {
            case .notText: return "这个文件不是文本格式的 .alog。"
            case .notDictionary: return "这个文件不是 Artisan 的 .alog 文件。"
            case .noBeanTemperatures: return "文件里没有豆温数据（temp2）。"
            }
        }
    }

    static func read(_ data: Data) throws -> ImportedAlog {
        // Artisan 存的是 UTF-8，个别版本带 BOM 或存成 UTF-16
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ReaderError.notText
        }
        return try read(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
    }

    static func read(_ text: String) throws -> ImportedAlog {
        guard let object = parse(text) as? [String: Any] else {
            throw ReaderError.notDictionary
        }
        let values = (object["temp2"] as? [Any]) ?? (object["bt"] as? [Any]) ?? []
        let beanTemperatures = values.compactMap { value -> Double? in
            if let number = value as? NSNumber { return number.doubleValue }
            if let string = value as? String { return Double(string) }
            return nil
        }
        guard !beanTemperatures.isEmpty else { throw ReaderError.noBeanTemperatures }

        // 采样间隔不是 1 秒时，按时间轴插值成每秒一个点
        var temperatures = beanTemperatures
        if let rawTimes = object["timex"] as? [Any], rawTimes.count == beanTemperatures.count, rawTimes.count >= 2 {
            let seconds = rawTimes.compactMap { ($0 as? NSNumber)?.doubleValue }
            if seconds.count == beanTemperatures.count {
                let step = seconds[1] - seconds[0]
                if abs(step - 1) > 0.001, step > 0 {
                    let last = Int(seconds[seconds.count - 1].rounded(.up))
                    temperatures = (0...max(1, last)).map { second in
                        interpolate(seconds, beanTemperatures, at: Double(second))
                    }
                }
            }
        }

        // 解析 .alog 自带的事件标记（脱水 / 一爆 / 一爆末 / 二爆 / 出豆）
        let rawSeconds: [Double] = (object["timex"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        let markers = extractMarkers(from: object, timex: rawSeconds, maxSecond: max(0, temperatures.count - 1))

        return ImportedAlog(
            title: object["title"] as? String ?? "",
            beans: object["beans"] as? String ?? "",
            beanTemperatures: temperatures,
            markers: markers
        )
    }

    /// 优先从 computed（DRY_time / FCs_time / FCe_time / SCs_time / DROP_time）读取，
    /// 缺失时再从 Artisan 标准 timeindex 数组（[CHARGE, DRY, FCs, FCe, SCs, SCe, DROP, COOL]）回退读取。
    private static func extractMarkers(from object: [String: Any], timex: [Double], maxSecond: Int) -> [RoastCurve.Marker] {
        let computed = object["computed"] as? [String: Any]
        let timeindex = (object["timeindex"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []

        func numberValue(_ key: String) -> Int? {
            if let num = computed?[key] as? NSNumber { return Int(num.doubleValue.rounded()) }
            if let num = object[key] as? NSNumber { return Int(num.doubleValue.rounded()) }
            return nil
        }

        func secondFromTimeindex(_ slot: Int) -> Int? {
            guard slot < timeindex.count else { return nil }
            let idx = timeindex[slot]
            guard idx > 0 else { return nil }
            if idx < timex.count {
                return Int(timex[idx].rounded())
            }
            return idx
        }

        let specs: [(key: String, slot: Int, label: String)] = [
            ("DRY_time", 1, "脱水"),
            ("FCs_time", 2, "一爆"),
            ("FCe_time", 3, "一爆末"),
            ("SCs_time", 4, "二爆"),
            ("DROP_time", 6, "出豆"),
        ]

        var result: [RoastCurve.Marker] = []
        for spec in specs {
            if let sec = numberValue(spec.key) ?? secondFromTimeindex(spec.slot),
               sec > 0, (maxSecond == 0 || sec <= maxSecond) {
                result.append(RoastCurve.Marker(second: sec, label: spec.label))
            }
        }
        return result.sorted { $0.second < $1.second }
    }

    private static func interpolate(_ xs: [Double], _ ys: [Double], at x: Double) -> Double {
        guard x >= xs[0] else { return ys[0] }
        if x >= xs[xs.count - 1] { return ys[ys.count - 1] }
        var high = 1
        while high < xs.count, xs[high] < x { high += 1 }
        let low = high - 1
        let span = xs[high] - xs[low]
        guard span > 0 else { return ys[low] }
        let ratio = (x - xs[low]) / span
        return ys[low] + (ys[high] - ys[low]) * ratio
    }

    /// 先按 JSON 解析；不行再把 Python 字典的写法改成 JSON
    static func parse(_ text: String) -> Any? {
        if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), object is [String: Any] {
            return object
        }
        let fixed = convertPythonLiterals(text)
            .replacingOccurrences(of: "'", with: "\"")
        return try? JSONSerialization.jsonObject(with: Data(fixed.utf8))
    }

    /// 把字符串外面的 True / False / None 换成 JSON 的写法，引号里面的内容不动
    static func convertPythonLiterals(_ text: String) -> String {
        let pattern = "'(?:[^'\\\\]|\\\\.)*'|\\b(False|True|None)\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsText = text as NSString
        var result = ""
        var location = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            result += nsText.substring(with: NSRange(location: location, length: match.range.location - location))
            let piece = nsText.substring(with: match.range)
            if piece == "True" {
                result += "true"
            } else if piece == "False" {
                result += "false"
            } else if piece == "None" {
                result += "null"
            } else {
                result += piece
            }
            location = match.range.location + match.range.length
        }
        result += nsText.substring(from: location)
        return result
    }
}

/// 把一锅的记录写成 Artisan 3.x 通用的 .alog 文件（JSON 格式，字段与 Artisan 导出的一致）
enum AlogWriter {
    static let samplingInterval = 1

    static func data(for record: RoastRecord) throws -> Data {
        var object: [String: Any] = [
            "recording_version": "3.0.2",
            "version": "3.0.2",
            "mode": "C",
            "title": record.beanName.isEmpty ? "烘豆记录 \(Format.isoDate(record.startedAt))" : record.beanName,
            "beans": record.beanName,
            "roastertype": record.deviceName.isEmpty ? "E-Meter" : record.deviceName,
            "weight": [record.weightInGrams ?? 0, record.weightOutGrams ?? 0, "g"],
            "roastdate": Format.artisanDate(record.startedAt),
            "roastisodate": Format.isoDate(record.startedAt),
            "roasttime": Format.clockOfDay(record.startedAt),
            "roastepoch": Int(record.startedAt.timeIntervalSince1970),
            "roasttzoffset": TimeZone.current.secondsFromGMT(for: record.startedAt),
            "samplinginterval": samplingInterval,
            "xmin": 0,
            "xmax": record.durationSeconds,
            "ymin": 0,
            "ymax": 300,
            "zmin": 0,
            "zmax": 100,
            "phases": [String](),
            "etypes": [String](),
            "sourcetypes": [String](),
        ]

        var lastTarget: Double = 0
        var times: [Double] = []
        var targets: [Double] = []
        var beans: [Double] = []
        var index = 0
        for second in 0...record.durationSeconds {
            while index < record.samples.count, record.samples[index].second < second {
                index += 1
            }
            if index < record.samples.count, record.samples[index].second == second {
                let sample = record.samples[index]
                if let target = sample.targetTemp { lastTarget = target }
                times.append(Double(second))
                // temp1 在 Artisan 里是风温；这里没有风温探头，放目标温度，方便对照
                targets.append((lastTarget * 10).rounded() / 10)
                beans.append((sample.beanTemp * 10).rounded() / 10)
            }
        }
        object["timex"] = times
        object["temp1"] = targets
        object["temp2"] = beans

        var computed: [String: Any] = [
            "CHARGE_BT": record.samples.first?.beanTemp ?? 0,
            "DROP_time": record.durationSeconds,
            "DROP_ET": targets.last ?? 0,
            "DROP_BT": record.dropTemperature ?? 0,
            "totaltime": record.durationSeconds,
            "weightin": record.weightInGrams ?? 0,
            "weightout": record.weightOutGrams ?? 0,
            "weight_loss": record.weightLossPercent.map { ($0 * 10).rounded() / 10 } ?? 0,
        ]
        for (key, kind) in [("DRY", RoastEventKind.drying), ("FCs", .firstCrack), ("FCe", .firstCrackEnd), ("SCs", .secondCrack)] {
            if let event = record.event(kind) {
                computed["\(key)_time"] = event.second
                computed["\(key)_BT"] = (event.beanTemp * 10).rounded() / 10
            }
        }
        if let dry = record.event(.drying) {
            computed["dryphasetime"] = dry.second
        }
        if let dry = record.event(.drying), let firstCrack = record.firstCrack {
            computed["midphasetime"] = max(0, firstCrack.second - dry.second)
        }
        if let firstCrack = record.firstCrack {
            computed["finishphasetime"] = max(0, record.durationSeconds - firstCrack.second)
        }
        object["computed"] = computed
        for (key, value) in computed {
            object[key] = value
        }

        // 事件标记：Artisan 的 specialevents
        object["specialevents"] = record.events.map { $0.second }
        object["specialeventstype"] = record.events.map { _ in 0 }
        object["specialeventsvalue"] = record.events.map { _ in 0 }
        object["specialeventsStrings"] = record.events.map { $0.kind.label }

        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
