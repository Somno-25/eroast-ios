import Foundation

/// 把烘豆记录同步到自建的 Cloudflare Coffee Hub（供 Gemini 等通过 MCP 联合分析）。
enum HubSync {
    enum SyncError: LocalizedError, Equatable {
        case notConfigured
        case invalidURL
        case insecureHTTP
        case unauthorized
        case server(Int, String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "请先在「设置 → AI 数据联动」里填写 Hub 地址"
            case .invalidURL: return "Hub 地址格式不正确"
            case .insecureHTTP: return "携带访问口令时必须使用 HTTPS 加密地址（仅本机或局域网调试允许 HTTP）"
            case .unauthorized: return "Token 校验失败（401），请核对设置里的口令"
            case .server(let code, let text): return "服务器返回 \(code)\(text.isEmpty ? "" : "：\(text)")"
            }
        }
    }

    static func normalizedBase(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if !trimmed.isEmpty, !trimmed.hasPrefix("http://"), !trimmed.hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        return trimmed
    }

    /// 校验并构造目标接口 URL：携带访问口令时拒绝向公网明文 HTTP 发送 Bearer Token。
    static func endpointURL(baseURL: String, path: String, token: String) throws -> URL {
        let base = normalizedBase(baseURL)
        guard !base.isEmpty else { throw SyncError.notConfigured }
        guard let url = URL(string: "\(base)\(path)"),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw SyncError.invalidURL
        }
        let hasToken = !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasToken, scheme == "http", !isLocalOrPrivateHost(host) {
            throw SyncError.insecureHTTP
        }
        return url
    }

    private static func isLocalOrPrivateHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    static func parseISO8601Date(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: raw) { return date }
        return ISO8601DateFormatter().date(from: raw)
    }

    static func testConnection(baseURL: String, token: String) async throws {
        let url = try endpointURL(baseURL: baseURL, path: "/api/roasts?limit=1", token: token)
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 { throw SyncError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.server(http.statusCode, String(body.prefix(120)))
        }
    }

    static func upload(_ record: RoastRecord, baseURL: String, token: String) async throws {
        let url = try endpointURL(baseURL: baseURL, path: "/api/roasts", token: token)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        request.httpBody = try encoder.encode(record)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 { throw SyncError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.server(http.statusCode, String(body.prefix(120)))
        }
    }

    struct HubGreenBean: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let origin: String?
        let process: String?
        let variety: String?
        let remainingGrams: Double?
        let notes: String?
    }

    private struct BeansResponse: Decodable {
        let beans: [HubGreenBean]
    }

    /// 拉取 brew-guide 同步到 Coffee Hub 的生豆库存
    static func fetchGreenBeans(baseURL: String, token: String) async throws -> [HubGreenBean] {
        let url = try endpointURL(baseURL: baseURL, path: "/api/beans?state=green&active=1", token: token)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return [] }
        if http.statusCode == 401 { throw SyncError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.server(http.statusCode, String(body.prefix(120)))
        }
        return try JSONDecoder().decode(BeansResponse.self, from: data).beans
    }

    private struct CurvesResponse: Decodable {
        let curves: [RoastCurve]
    }

    /// 从 Cloudflare Coffee Hub 拉取 AI 下发 / 云端保存的目标曲线。
    static func fetchCurves(baseURL: String, token: String) async throws -> [RoastCurve] {
        let url = try endpointURL(baseURL: baseURL, path: "/api/curves", token: token)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return [] }
        if http.statusCode == 401 { throw SyncError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw SyncError.server(http.statusCode, String(body.prefix(120)))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            // 非法日期退回纪元起点而非当前时间，避免异常时间戳篡占最新曲线置顶
            return parseISO8601Date(raw) ?? Date(timeIntervalSince1970: 0)
        }
        return try decoder.decode(CurvesResponse.self, from: data).curves
    }

    /// 生成可直接粘贴到 Gemini 网页端 / App 的结构化烘豆报告。
    static func markdownSummary(for record: RoastRecord, intervalSeconds: Int = 30) -> String {
        var lines: [String] = []
        lines.append("# 烘豆记录：\(record.beanName.isEmpty ? "未命名" : record.beanName)")
        if let gb = record.greenBeanName, !gb.isEmpty {
            lines.append("- 来源生豆：\(gb)")
        }
        lines.append("- 设备：\(record.deviceName.isEmpty ? "E-Meter" : record.deviceName)（全热风烘豆机）")
        lines.append("- 时间：\(Format.dateTime(record.startedAt))")
        lines.append("- 总时长：\(Format.clock(record.durationSeconds))")
        if let drop = record.dropTemperature {
            lines.append("- 出豆温度：\(Format.temp(drop)) ℃")
        }
        if let fc = record.firstCrack {
            let dev = record.developmentSeconds.map { Format.clock($0) } ?? "--"
            let dtr = record.developmentPercent.map { String(format: "%.1f%%", $0) } ?? "--"
            lines.append("- 一爆：\(Format.clock(fc.second)) @ \(Format.temp(fc.beanTemp)) ℃ | 发展 \(dev)（发展率 \(dtr)）")
            if let metrics = record.firstCrackMetrics {
                var extra: [String] = []
                if let pre = metrics.preCrackRoR { extra.append(String(format: "一爆前60s RoR %.1f ℃/min", pre)) }
                if let rise = metrics.postCrackTempRise { extra.append(String(format: "一爆后温升 %+.1f ℃", rise)) }
                if let avg = metrics.devRoRAvg, let lo = metrics.devRoRMin, let hi = metrics.devRoRMax {
                    extra.append(String(format: "发展段RoR均值 %.1f (%.1f~%.1f)", avg, lo, hi))
                }
                if !extra.isEmpty {
                    lines.append("- 一爆关键指标：\(extra.joined(separator: " | "))")
                }
            }
        }
        if record.weightInGrams != nil || record.weightOutGrams != nil {
            let wIn = record.weightInGrams.map { String(format: "%.1fg", $0) } ?? "--"
            let wOut = record.weightOutGrams.map { String(format: "%.1fg", $0) } ?? "--"
            let loss = record.weightLossPercent.map { String(format: "（失重率 %.1f%%）", $0) } ?? ""
            lines.append("- 重量：生豆 \(wIn) → 熟豆 \(wOut)\(loss)")
        }
        if !record.note.isEmpty {
            lines.append("- 备注：\(record.note)")
        }

        if !record.samples.isEmpty {
            let rorMap = Dictionary(
                RoRTracker.series(from: record.samples).map { ($0.second, $0.ror) },
                uniquingKeysWith: { _, last in last }
            )
            lines.append("\n## 曲线采样（每 \(intervalSeconds) 秒）")
            lines.append("| 时间 | 豆温(℃) | 目标(℃) | RoR(℃/min) | 火力(%) | 风力(%) |")
            lines.append("| --- | --- | --- | --- | --- | --- |")
            var lastShown = -intervalSeconds
            for (idx, sample) in record.samples.enumerated() {
                let isLast = idx == record.samples.count - 1
                if sample.second - lastShown >= intervalSeconds || isLast {
                    lastShown = sample.second
                    let rorText = rorMap[sample.second].map { String(format: "%.1f", $0) } ?? "--"
                    let targetText = sample.targetTemp.map { Format.temp($0) } ?? "--"
                    let fireText = sample.firePower.map { String(format: "%.0f", $0) } ?? "--"
                    let windText = sample.windPower.map { String(format: "%.0f", $0) } ?? "--"
                    lines.append("| \(Format.clock(sample.second)) | \(Format.temp(sample.beanTemp)) | \(targetText) | \(rorText) | \(fireText) | \(windText) |")
                }
            }
        }
        lines.append("\n请帮我结合全热风烘豆机的特点复盘这锅曲线，并给出下一锅的火风/出豆调整建议。")
        return lines.joined(separator: "\n")
    }
}
