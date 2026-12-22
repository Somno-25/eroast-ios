import Foundation

/// 一条目标曲线：每一秒对应的豆温，下标就是秒数。
/// 编辑器通过 `controlPoints` + `interpolation` 采样生成 `temperatures` 与 `markers`，
/// 保持旧 JSON、HubSync 与逐秒 R9 跟随 100% 向后兼容。
struct RoastCurve: Codable, Equatable, Identifiable {
    struct Marker: Codable, Equatable, Identifiable {
        var second: Int
        var label: String
        var id: String { "\(second)-\(label)" }
    }

    struct ControlPoint: Codable, Equatable, Identifiable {
        var id: UUID
        var second: Int
        var temperature: Double
        var markerLabel: String?

        init(id: UUID = UUID(), second: Int, temperature: Double, markerLabel: String? = nil) {
            self.id = id
            self.second = second
            self.temperature = temperature
            self.markerLabel = markerLabel
        }
    }

    enum Interpolation: String, Codable, Equatable, CaseIterable {
        case monotoneCubic
        case linear

        var label: String {
            switch self {
            case .monotoneCubic: return "PCHIP 保形"
            case .linear: return "折线"
            }
        }
    }

    var id: UUID
    var name: String
    var createdAt: Date
    var beanName: String
    var greenBeanId: String?
    var temperatures: [Double]
    var markers: [Marker]
    var controlPoints: [ControlPoint]?
    var interpolation: Interpolation?
    var note: String?

    init(id: UUID = UUID(),
         name: String,
         createdAt: Date = Date(),
         beanName: String = "",
         greenBeanId: String? = nil,
         temperatures: [Double],
         markers: [Marker] = [],
         controlPoints: [ControlPoint]? = nil,
         interpolation: Interpolation? = nil,
         note: String? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.beanName = beanName
        self.greenBeanId = greenBeanId
        self.temperatures = temperatures
        self.markers = markers
        self.controlPoints = controlPoints
        self.interpolation = interpolation
        self.note = note
    }

    var durationSeconds: Int { max(0, temperatures.count - 1) }

    func target(at second: Int) -> Double? {
        guard second >= 0, second < temperatures.count else { return nil }
        return temperatures[second]
    }

    /// 用一锅的记录生成曲线（取豆温）
    static func from(record: RoastRecord) -> RoastCurve {
        let validSamples = record.samples
            .filter { $0.second >= 0 && $0.beanTemp.isFinite }
            .sorted { $0.second < $1.second }
        var temperatures = [Double]()
        if let maxSecond = validSamples.last?.second {
            temperatures.reserveCapacity(maxSecond + 1)
            var index = 0
            for second in 0...maxSecond {
                while index < validSamples.count, validSamples[index].second < second {
                    index += 1
                }
                if index < validSamples.count, validSamples[index].second == second {
                    temperatures.append(validSamples[index].beanTemp)
                } else if let last = temperatures.last {
                    temperatures.append(last)
                } else if let first = validSamples.first {
                    temperatures.append(first.beanTemp)
                }
            }
        }
        return RoastCurve(
            name: record.beanName.isEmpty ? "记录 \(Format.day(record.startedAt))" : record.beanName,
            createdAt: Date(),
            beanName: record.beanName,
            greenBeanId: record.greenBeanId,
            temperatures: temperatures,
            markers: record.events.filter { $0.second >= 0 }.map { Marker(second: $0.second, label: $0.kind.label) }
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
        let isFahrenheit = (object["mode"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() == "F"
        let rawValues = (object["temp2"] as? [Any]) ?? (object["bt"] as? [Any]) ?? []
        let rawTimesAny = object["timex"] as? [Any]
        let hasAlignedTimes = rawTimesAny?.count == rawValues.count

        var rawTemps: [Double] = []
        var rawTimes: [Double] = []
        var validRawIndices: [Int] = []
        rawTemps.reserveCapacity(rawValues.count)
        validRawIndices.reserveCapacity(rawValues.count)
        if hasAlignedTimes { rawTimes.reserveCapacity(rawValues.count) }

        for index in rawValues.indices {
            let parsedTemp: Double?
            if let number = rawValues[index] as? NSNumber {
                parsedTemp = number.doubleValue
            } else if let string = rawValues[index] as? String {
                parsedTemp = Double(string)
            } else {
                parsedTemp = nil
            }
            guard let temp = parsedTemp, temp.isFinite else { continue }
            let celsius = isFahrenheit ? (temp - 32.0) * 5.0 / 9.0 : temp
            rawTemps.append(celsius)
            validRawIndices.append(index)
            if hasAlignedTimes, let time = (rawTimesAny?[index] as? NSNumber)?.doubleValue, time.isFinite {
                rawTimes.append(time)
            }
        }
        guard !rawTemps.isEmpty else { throw ReaderError.noBeanTemperatures }

        let alignedTimes = rawTimes.count == rawTemps.count ? rawTimes : []

        // Artisan 的 timeindex = [CHARGE, DRY, FCs, FCe, SCs, SCe, DROP, COOL]。
        // 若 rawValues 中存在 null/NaN 被跳过，将原始下标映射到清洗后的有效下标，防止事件与切片偏移。
        let rawTimeindex = (object["timeindex"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? []
        func mappedIndexAtOrAfter(_ rawIdx: Int) -> Int? {
            guard rawIdx >= 0 else { return nil }
            return validRawIndices.firstIndex(where: { $0 >= rawIdx })
        }
        func mappedIndexAtOrBefore(_ rawIdx: Int) -> Int? {
            guard rawIdx >= 0 else { return nil }
            return validRawIndices.lastIndex(where: { $0 <= rawIdx })
        }

        let chargeIndex: Int = {
            guard let rawIdx = rawTimeindex.first, let mapped = mappedIndexAtOrAfter(rawIdx) else { return 0 }
            return mapped
        }()
        let dropIndex: Int = {
            guard rawTimeindex.count > 6,
                  let mapped = mappedIndexAtOrBefore(rawTimeindex[6]),
                  mapped > chargeIndex else { return rawTemps.count - 1 }
            return mapped
        }()
        let timeindex: [Int] = rawTimeindex.enumerated().map { slot, rawIdx in
            if slot == 0 { return chargeIndex }
            if slot == 6 { return dropIndex }
            guard rawIdx > 0 else { return 0 }
            return mappedIndexAtOrAfter(rawIdx) ?? -1
        }

        let slicedTemps = Array(rawTemps[chargeIndex...dropIndex])
        let chargeTime: Double = alignedTimes.isEmpty ? Double(chargeIndex) : alignedTimes[chargeIndex]

        // 采样不是精确的 0, 1, 2, ... 秒网格时，按相对投豆的时间轴插值成每秒一个点
        var temperatures = slicedTemps
        if !alignedTimes.isEmpty, slicedTemps.count >= 2 {
            let relativeSeconds = alignedTimes[chargeIndex...dropIndex].map { $0 - chargeTime }
            let isExactOneSecondGrid = relativeSeconds.enumerated().allSatisfy { idx, sec in
                abs(sec - Double(idx)) <= 0.001
            }
            if !isExactOneSecondGrid, let lastTime = relativeSeconds.last, lastTime > 0 {
                let last = Int(lastTime.rounded(.up))
                if last <= 14_400 {
                    temperatures = (0...max(1, last)).map { second in
                        interpolate(relativeSeconds, slicedTemps, at: Double(second))
                    }
                }
            }
        }

        // 解析 .alog 自带的事件标记（脱水 / 一爆 / 一爆末 / 二爆 / 出豆），统一对齐到投豆后秒数
        let markers = extractMarkers(
            from: object,
            timeindex: timeindex,
            timex: alignedTimes,
            chargeIndex: chargeIndex,
            chargeTime: chargeTime,
            maxSecond: max(0, temperatures.count - 1)
        )

        return ImportedAlog(
            title: object["title"] as? String ?? "",
            beans: object["beans"] as? String ?? "",
            beanTemperatures: temperatures,
            markers: markers
        )
    }

    /// 优先从 computed（DRY_time / FCs_time / FCe_time / SCs_time / DROP_time，本身已相对 CHARGE 计秒）读取，
    /// 缺失时再从 Artisan 标准 timeindex 数组（[CHARGE, DRY, FCs, FCe, SCs, SCe, DROP, COOL]）回退并扣除 CHARGE 时间。
    private static func extractMarkers(
        from object: [String: Any],
        timeindex: [Int],
        timex: [Double],
        chargeIndex: Int,
        chargeTime: Double,
        maxSecond: Int
    ) -> [RoastCurve.Marker] {
        let computed = object["computed"] as? [String: Any]

        func numberValue(_ key: String) -> Int? {
            if let num = computed?[key] as? NSNumber { return Int(num.doubleValue.rounded()) }
            if let num = object[key] as? NSNumber { return Int(num.doubleValue.rounded()) }
            return nil
        }

        func secondFromTimeindex(_ slot: Int) -> Int? {
            guard slot < timeindex.count else { return nil }
            let idx = timeindex[slot]
            guard idx > chargeIndex else { return nil }
            if idx < timex.count {
                return Int((timex[idx] - chargeTime).rounded())
            }
            return idx - chargeIndex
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

    /// 先按 JSON 解析；不行再把 Python 字典的写法改成 JSON（正确处理字符串内的单/双引号与转义）
    static func parse(_ text: String) -> Any? {
        if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), object is [String: Any] {
            return object
        }
        let fixed = pythonDictToJSON(text)
        return try? JSONSerialization.jsonObject(with: Data(fixed.utf8))
    }

    /// 把 Python 字典字面量安全转成 JSON：
    /// - 单引号字符串转双引号，保留内容里的 `'`，转义未转义的 `"`；
    /// - 字符串外的 `True` / `False` / `None` 转成 `true` / `false` / `null`；
    /// - 字符串外的元组括号 `(` / `)` 转成 `[` / `]`。
    static func pythonDictToJSON(_ text: String) -> String {
        let withLiterals = convertPythonLiterals(text)
        var out = ""
        out.reserveCapacity(withLiterals.count + 32)

        enum Quote { case none, single, double }
        var quote: Quote = .none
        var escaped = false

        for ch in withLiterals {
            switch quote {
            case .none:
                if ch == "'" {
                    quote = .single
                    out.append("\"")
                } else if ch == "\"" {
                    quote = .double
                    out.append("\"")
                } else if ch == "(" {
                    out.append("[")
                } else if ch == ")" {
                    out.append("]")
                } else {
                    out.append(ch)
                }
            case .single:
                if escaped {
                    if ch == "'" {
                        out.append("'")
                    } else if ch == "\"" || ch == "\\" || ch == "/" || ch == "b" || ch == "f" || ch == "n" || ch == "r" || ch == "t" || ch == "u" {
                        out.append("\\")
                        out.append(ch)
                    } else {
                        out.append("\\\\")
                        out.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "'" {
                    quote = .none
                    out.append("\"")
                } else if ch == "\"" {
                    out.append("\\\"")
                } else {
                    out.append(ch)
                }
            case .double:
                if escaped {
                    out.append("\\")
                    out.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    quote = .none
                    out.append("\"")
                } else {
                    out.append(ch)
                }
            }
        }
        return out
    }

    /// 把字符串外面的 True / False / None 换成 JSON 的写法，引号里面的内容不动
    static func convertPythonLiterals(_ text: String) -> String {
        let pattern = "'(?:[^'\\\\]|\\\\.)*'|\"(?:[^\"\\\\]|\\\\.)*\"|\\b(False|True|None)\\b"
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

    private static func safeRoundedTenth(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (value * 10).rounded() / 10
    }

    private static func safeFinite(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return value
    }

    static func data(for record: RoastRecord) throws -> Data {
        let duration = max(0, record.durationSeconds)
        var object: [String: Any] = [
            "recording_version": "3.0.2",
            "version": "3.0.2",
            "mode": "C",
            "title": record.beanName.isEmpty ? "烘豆记录 \(Format.isoDate(record.startedAt))" : record.beanName,
            "beans": record.beanName,
            "roastertype": record.deviceName.isEmpty ? "E-Meter" : record.deviceName,
            "weight": [safeFinite(record.weightInGrams), safeFinite(record.weightOutGrams), "g"],
            "roastdate": Format.artisanDate(record.startedAt),
            "roastisodate": Format.isoDate(record.startedAt),
            "roasttime": Format.clockOfDay(record.startedAt),
            "roastepoch": Int(record.startedAt.timeIntervalSince1970),
            "roasttzoffset": TimeZone.current.secondsFromGMT(for: record.startedAt),
            "samplinginterval": samplingInterval,
            "xmin": 0,
            "xmax": duration,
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
        let validSamples = record.samples
            .filter { $0.second >= 0 && $0.beanTemp.isFinite }
            .sorted { $0.second < $1.second }
        if !validSamples.isEmpty {
            var index = 0
            for second in 0...duration {
                while index < validSamples.count, validSamples[index].second < second {
                    index += 1
                }
                if index < validSamples.count, validSamples[index].second == second {
                    let sample = validSamples[index]
                    if let target = sample.targetTemp, target.isFinite { lastTarget = target }
                    times.append(Double(second))
                    // temp1 在 Artisan 里是风温；这里没有风温探头，放目标温度，方便对照
                    targets.append(safeRoundedTenth(lastTarget))
                    beans.append(safeRoundedTenth(sample.beanTemp))
                }
            }
        }
        object["timex"] = times
        object["temp1"] = targets
        object["temp2"] = beans

        var computed: [String: Any] = [
            "CHARGE_BT": safeFinite(validSamples.first?.beanTemp),
            "DROP_time": duration,
            "DROP_ET": targets.last ?? 0,
            "DROP_BT": safeFinite(record.dropTemperature),
            "totaltime": duration,
            "weightin": safeFinite(record.weightInGrams),
            "weightout": safeFinite(record.weightOutGrams),
            "weight_loss": record.weightLossPercent.map(safeRoundedTenth) ?? 0,
        ]
        for (key, kind) in [("DRY", RoastEventKind.drying), ("FCs", .firstCrack), ("FCe", .firstCrackEnd), ("SCs", .secondCrack)] {
            if let event = record.event(kind) {
                computed["\(key)_time"] = max(0, event.second)
                computed["\(key)_BT"] = safeRoundedTenth(event.beanTemp)
            }
        }
        if let dry = record.event(.drying) {
            computed["dryphasetime"] = max(0, dry.second)
        }
        if let dry = record.event(.drying), let firstCrack = record.firstCrack {
            computed["midphasetime"] = max(0, firstCrack.second - dry.second)
        }
        if let firstCrack = record.firstCrack {
            computed["finishphasetime"] = max(0, duration - firstCrack.second)
        }
        object["computed"] = computed
        for (key, value) in computed {
            object[key] = value
        }

        // 事件标记：Artisan 的 specialevents
        object["specialevents"] = record.events.map { max(0, $0.second) }
        object["specialeventstype"] = record.events.map { _ in 0 }
        object["specialeventsvalue"] = record.events.map { _ in 0 }
        object["specialeventsStrings"] = record.events.map { $0.kind.label }

        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// 把一条目标曲线写成 Artisan 3.x 通用的 .alog 文件，便于电脑端复盘、备份或分享。
    static func data(for curve: RoastCurve) throws -> Data {
        let count = curve.temperatures.count
        let duration = curve.durationSeconds
        let times = (0..<count).map { Double($0) }
        let temps = curve.temperatures.map(safeRoundedTenth)
        let title = curve.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "目标曲线 \(Format.isoDate(curve.createdAt))"
            : curve.name
        let beans = curve.beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? title : curve.beanName

        var object: [String: Any] = [
            "recording_version": "3.0.2",
            "version": "3.0.2",
            "mode": "C",
            "title": title,
            "beans": beans,
            "roastertype": "E-Meter",
            "roastdate": Format.artisanDate(curve.createdAt),
            "roastisodate": Format.isoDate(curve.createdAt),
            "roasttime": Format.clockOfDay(curve.createdAt),
            "roastepoch": Int(curve.createdAt.timeIntervalSince1970),
            "roasttzoffset": TimeZone.current.secondsFromGMT(for: curve.createdAt),
            "samplinginterval": samplingInterval,
            "xmin": 0,
            "xmax": duration,
            "ymin": 0,
            "ymax": 300,
            "zmin": 0,
            "zmax": 100,
            "timex": times,
            "temp1": temps,
            "temp2": temps,
            "phases": [String](),
            "etypes": [String](),
            "sourcetypes": [String](),
        ]

        // 标准 timeindex = [CHARGE, DRY, FCs, FCe, SCs, SCe, DROP, COOL]
        var timeindex = [0, 0, 0, 0, 0, 0, max(0, count - 1), 0]
        var computed: [String: Any] = [
            "CHARGE_BT": temps.first ?? 0,
            "DROP_time": duration,
            "DROP_BT": temps.last ?? 0,
            "DROP_ET": temps.last ?? 0,
            "totaltime": duration,
        ]
        let labelMap: [(label: String, key: String, slot: Int)] = [
            ("脱水", "DRY", 1),
            ("一爆", "FCs", 2),
            ("一爆末", "FCe", 3),
            ("二爆", "SCs", 4),
            ("出豆", "DROP", 6),
        ]
        for spec in labelMap {
            if let marker = curve.markers.first(where: { $0.label == spec.label }),
               marker.second >= 0, marker.second < count {
                timeindex[spec.slot] = marker.second
                computed["\(spec.key)_time"] = marker.second
                computed["\(spec.key)_BT"] = temps[marker.second]
            }
        }
        if let dry = curve.markers.first(where: { $0.label == "脱水" }) {
            computed["dryphasetime"] = dry.second
            if let fc = curve.markers.first(where: { $0.label == "一爆" }) {
                computed["midphasetime"] = max(0, fc.second - dry.second)
            }
        }
        if let fc = curve.markers.first(where: { $0.label == "一爆" }) {
            computed["finishphasetime"] = max(0, duration - fc.second)
        }

        object["timeindex"] = timeindex
        object["computed"] = computed
        for (key, value) in computed {
            object[key] = value
        }
        object["specialevents"] = curve.markers.map(\.second)
        object["specialeventstype"] = curve.markers.map { _ in 0 }
        object["specialeventsvalue"] = curve.markers.map { _ in 0 }
        object["specialeventsStrings"] = curve.markers.map(\.label)

        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
