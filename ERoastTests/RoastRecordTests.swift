import XCTest
@testable import ERoast

final class RoastRecordTests: XCTestCase {

    /// 每秒一个点，豆温从 60 ℃ 每秒升 0.2 ℃
    private func record(seconds: Int) -> RoastRecord {
        let samples = (0...seconds).map {
            RoastSample(second: $0, beanTemp: 60 + Double($0) * 0.2, targetTemp: 100, firePower: 50, windPower: 45)
        }
        return RoastRecord(startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                           deviceName: "E-Meter230 BLE",
                           samples: samples)
    }

    func testDevelopmentIsMeasuredFromFirstCrack() {
        var record = record(seconds: 600)
        record.events = [
            RoastEvent(second: 480, beanTemp: 196, kind: .firstCrack),
            RoastEvent(second: 600, beanTemp: 205, kind: .drop),
        ]
        XCTAssertEqual(record.durationSeconds, 600)
        XCTAssertEqual(record.developmentSeconds, 120)
        XCTAssertEqual(record.developmentPercent ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(record.dropTemperature ?? 0, 205, accuracy: 0.001)
        // 每秒升 0.2 ℃ → 12.0 ℃/min；一爆 196 ℃ → 出豆 205 ℃，温升 9.0 ℃
        let fc = try? XCTUnwrap(record.firstCrackMetrics)
        XCTAssertEqual(fc?.preCrackRoR ?? 0, 12.0, accuracy: 0.01)
        XCTAssertEqual(fc?.postCrackTempRise ?? 0, 9.0, accuracy: 0.01)
        XCTAssertEqual(fc?.devRoRAvg ?? 0, 12.0, accuracy: 0.01)
    }

    func testNoFirstCrackMeansNoDevelopment() {
        let record = record(seconds: 300)
        XCTAssertNil(record.developmentSeconds)
        XCTAssertNil(record.developmentPercent)
        // 没标记出豆时，出豆温度取最后一个点
        XCTAssertEqual(record.dropTemperature ?? 0, record.samples.last?.beanTemp ?? 0, accuracy: 0.001)
    }

    func testCurveFromRecordFillsMissingSeconds() {
        var record = record(seconds: 5)
        // 去掉第 2、4 秒，中间断了两段
        record.samples = record.samples.filter { $0.second != 2 && $0.second != 4 }
        record.beanName = "耶加雪菲"
        record.events = [RoastEvent(second: 3, beanTemp: 60.6, kind: .firstCrack)]

        let curve = RoastCurve.from(record: record)
        XCTAssertEqual(curve.name, "耶加雪菲")
        XCTAssertEqual(curve.temperatures.count, 6)
        XCTAssertEqual(curve.durationSeconds, 5)
        // 缺的那一秒沿用前一个值
        XCTAssertEqual(curve.target(at: 1) ?? 0, curve.target(at: 2) ?? 1, accuracy: 0.0001)
        XCTAssertEqual(curve.target(at: 3) ?? 0, 60.6, accuracy: 0.0001)
        XCTAssertNil(curve.target(at: 6))
        XCTAssertNil(curve.target(at: -1))
        XCTAssertEqual(curve.markers.map(\.label), ["一爆"])
        XCTAssertEqual(curve.markers.first?.second, 3)
    }

    func testCodableRoundTripKeepsEventsAndSamples() throws {
        var record = record(seconds: 10)
        record.beanName = "测试"
        record.weightInGrams = 120
        record.weightOutGrams = 102
        record.events = [RoastEvent(second: 5, beanTemp: 61, kind: .drying, note: "")]
        record.finished = false

        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(RoastRecord.self, from: data)
        XCTAssertEqual(decoded, record)
    }

    func testWeightLossPercentCalculation() {
        var record = record(seconds: 10)
        XCTAssertNil(record.weightLossPercent)
        record.weightInGrams = 100
        record.weightOutGrams = 85.5
        XCTAssertEqual(record.weightLossPercent ?? 0, 14.5, accuracy: 0.0001)
        // 熟豆重超过生豆重时不显示非法负失重
        record.weightOutGrams = 110
        XCTAssertNil(record.weightLossPercent)
    }

    func testAverageRoRComputesTrueMeanAcrossRoast() {
        // 前 60s 每秒升 0.3℃（18℃/min），后 60s 每秒升 0.1℃（6℃/min）
        // 末点瞬时 RoR 为 6.0，但全程均值显著高于 6.0
        var samples: [RoastSample] = []
        var temp = 100.0
        for sec in 0...120 {
            samples.append(RoastSample(second: sec, beanTemp: temp))
            temp += sec < 60 ? 0.3 : 0.1
        }
        let rec = RoastRecord(startedAt: Date(timeIntervalSince1970: 1_700_000_000), deviceName: "E-Meter", samples: samples)
        let avg = rec.averageRoR ?? 0
        XCTAssertGreaterThan(avg, 10.0)
        XCTAssertLessThan(avg, 14.0)
    }

    func testRetroactiveSetAndRemoveEventUpdatesTempAndRecalculatesDTR() {
        var rec = record(seconds: 600)
        rec.setEvent(.drop, at: 600)
        XCTAssertNil(rec.developmentPercent)

        // 复盘补标一爆在 480s：自动查豆温（60 + 480*0.2 = 156.0℃）并立刻算出 DTR = 20%
        rec.setEvent(.firstCrack, at: 480)
        XCTAssertEqual(rec.firstCrack?.second, 480)
        XCTAssertEqual(rec.firstCrack?.beanTemp ?? 0, 156.0, accuracy: 0.01)
        XCTAssertEqual(rec.developmentSeconds, 120)
        XCTAssertEqual(rec.developmentPercent ?? 0, 20.0, accuracy: 0.01)

        // 微调一爆到 450s：DTR 实时重算为 25%
        rec.setEvent(.firstCrack, at: 450)
        XCTAssertEqual(rec.firstCrack?.second, 450)
        XCTAssertEqual(rec.developmentPercent ?? 0, 25.0, accuracy: 0.01)

        // 移除一爆后发展率归 nil
        rec.removeEvent(.firstCrack)
        XCTAssertNil(rec.firstCrack)
        XCTAssertNil(rec.developmentPercent)
    }

    func testTrackingMetricsEvaluatesManualTightLaggingAndOvershoot() throws {
        // 1. 纯手动烘焙（无有效目标温）返回 nil
        let manual = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            samples: (0...60).map { RoastSample(second: $0, beanTemp: 100 + Double($0), targetTemp: nil) }
        )
        XCTAssertNil(manual.trackingMetrics)

        // 2. 紧贴目标线（±0.5℃）→ 无需调整
        let tight = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            samples: (0...60).map { RoastSample(second: $0, beanTemp: 120 + Double($0), targetTemp: 120.4 + Double($0)) }
        )
        let tightM = try XCTUnwrap(tight.trackingMetrics)
        XCTAssertLessThan(tightM.mae, 1.0)
        XCTAssertTrue(tightM.advice.contains("无需调 PID"))

        // 3. 持续落后 3.5℃ → 按实机比例带方向建议调小 P
        let lagging = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            samples: (0...60).map { RoastSample(second: $0, beanTemp: 116.5 + Double($0), targetTemp: 120 + Double($0)) }
        )
        let lagM = try XCTUnwrap(lagging.trackingMetrics)
        XCTAssertEqual(lagM.meanBias, -3.5, accuracy: 0.01)
        XCTAssertTrue(lagM.advice.contains("调小 P"))

        // 4. 出现 +4.5℃ 超调 → 按实机比例带方向建议调大 P 或增大 D
        let overshoot = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter",
            samples: (0...60).map { RoastSample(second: $0, beanTemp: 124.5 + Double($0), targetTemp: 120 + Double($0)) }
        )
        let overM = try XCTUnwrap(overshoot.trackingMetrics)
        XCTAssertEqual(overM.maxOvershoot, 4.5, accuracy: 0.01)
        XCTAssertTrue(overM.advice.contains("调大 P"))
    }

    func testPIDPresetCodableRoundTrip() throws {
        let preset = PIDPreset(name: "100g 浅烘", pidCycle: 1000, paramP: 5, paramI: 1, paramD: 10)
        let data = try JSONEncoder().encode([preset])
        let decoded = try JSONDecoder().decode([PIDPreset].self, from: data)
        XCTAssertEqual(decoded, [preset])
    }

    func testIsReadyForHubUploadRequiresMinimumDurationAndBothWeights() {
        // 不足 240 秒（即便已填生/熟豆重）不允许自动上传
        var shortRecord = record(seconds: 239)
        shortRecord.weightInGrams = 100
        shortRecord.weightOutGrams = 85
        XCTAssertFalse(shortRecord.isReadyForHubUpload)

        // 达到 240 秒但缺少生豆重或熟豆重
        var missingWeights = record(seconds: 240)
        XCTAssertFalse(missingWeights.isReadyForHubUpload)

        missingWeights.weightInGrams = 100
        XCTAssertFalse(missingWeights.isReadyForHubUpload)

        missingWeights.weightInGrams = nil
        missingWeights.weightOutGrams = 85
        XCTAssertFalse(missingWeights.isReadyForHubUpload)

        // 恰好 240 秒且生/熟豆重齐全 -> 允许上传
        var readyAtBoundary = record(seconds: 240)
        readyAtBoundary.weightInGrams = 100
        readyAtBoundary.weightOutGrams = 85.5
        XCTAssertTrue(readyAtBoundary.isReadyForHubUpload)

        // 正常完整锅次（600 秒 + 生/熟豆重齐全）-> 允许上传
        var fullRoast = record(seconds: 600)
        fullRoast.weightInGrams = 120
        fullRoast.weightOutGrams = 102
        XCTAssertTrue(fullRoast.isReadyForHubUpload)
    }

    func testBackwardCompatibleJSONDecodingAndGreenBeanRoundTrip() throws {
        // 1. 旧版 RoastRecord JSON（无 greenBeanId / greenBeanName）零迁移解码
        let legacyRecordJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "startedAt": 700000000,
          "deviceName": "E-Meter230 BLE",
          "beanName": "耶加雪菲 水洗",
          "weightInGrams": 100,
          "weightOutGrams": 86,
          "note": "旧格式记录",
          "samples": [
            { "second": 0, "beanTemp": 150.0 },
            { "second": 240, "beanTemp": 195.5 }
          ],
          "events": [],
          "finished": true
        }
        """
        let decodedLegacyRecord = try JSONDecoder().decode(RoastRecord.self, from: Data(legacyRecordJSON.utf8))
        XCTAssertEqual(decodedLegacyRecord.beanName, "耶加雪菲 水洗")
        XCTAssertNil(decodedLegacyRecord.greenBeanId)
        XCTAssertNil(decodedLegacyRecord.greenBeanName)
        XCTAssertTrue(decodedLegacyRecord.isReadyForHubUpload)

        // 2. 带 greenBeanId / greenBeanName 的 RoastRecord 编解码往返，并传递到 RoastCurve.from(record:)
        var boundRecord = record(seconds: 300)
        boundRecord.beanName = "瑰夏 日晒"
        boundRecord.greenBeanId = "gb-panama-01"
        boundRecord.greenBeanName = "巴拿马 翡翠庄园 瑰夏"
        boundRecord.weightInGrams = 100
        boundRecord.weightOutGrams = 85

        let encodedRecord = try JSONEncoder().encode(boundRecord)
        let decodedRecord = try JSONDecoder().decode(RoastRecord.self, from: encodedRecord)
        XCTAssertEqual(decodedRecord, boundRecord)
        XCTAssertEqual(decodedRecord.greenBeanId, "gb-panama-01")
        XCTAssertEqual(decodedRecord.greenBeanName, "巴拿马 翡翠庄园 瑰夏")

        let generatedCurve = RoastCurve.from(record: decodedRecord)
        XCTAssertEqual(generatedCurve.greenBeanId, "gb-panama-01")

        // 3. 旧版 RoastCurve JSON（无 greenBeanId）零迁移解码
        let legacyCurveJSON = """
        {
          "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
          "name": "老曲线",
          "createdAt": 700000000,
          "beanName": "巴西 喜拉多",
          "temperatures": [150.0, 151.0, 152.0],
          "markers": []
        }
        """
        let decodedLegacyCurve = try JSONDecoder().decode(RoastCurve.self, from: Data(legacyCurveJSON.utf8))
        XCTAssertEqual(decodedLegacyCurve.name, "老曲线")
        XCTAssertNil(decodedLegacyCurve.greenBeanId)

        // 4. 带 greenBeanId 的 RoastCurve 编解码往返
        let encodedCurve = try JSONEncoder().encode(generatedCurve)
        let decodedCurve = try JSONDecoder().decode(RoastCurve.self, from: encodedCurve)
        XCTAssertEqual(decodedCurve, generatedCurve)
        XCTAssertEqual(decodedCurve.greenBeanId, "gb-panama-01")
    }

    func testMergingEditableMetadataPreservesGreenBeanAndLiveSamples() {
        let live = RoastRecord(
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "E-Meter230",
            beanName: "旧名称",
            samples: [
                RoastSample(second: 0, beanTemp: 170),
                RoastSample(second: 60, beanTemp: 185),
                RoastSample(second: 120, beanTemp: 200)
            ]
        )
        var edited = live
        edited.samples = [RoastSample(second: 0, beanTemp: 170)]
        edited.greenBeanId = "gb-kenya-13"
        edited.greenBeanName = "肯尼亚 柏拉 AA+"
        edited.beanName = "肯尼亚 柏拉 AA+"
        edited.weightInGrams = 120
        edited.weightOutGrams = 104
        edited.note = "香气明显"

        let merged = live.mergingEditableMetadata(from: edited)
        XCTAssertEqual(merged.greenBeanId, "gb-kenya-13")
        XCTAssertEqual(merged.greenBeanName, "肯尼亚 柏拉 AA+")
        XCTAssertEqual(merged.displayBeanName, "肯尼亚 柏拉 AA+")
        XCTAssertEqual(merged.beanName, "肯尼亚 柏拉 AA+")
        XCTAssertEqual(merged.weightInGrams, 120)
        XCTAssertEqual(merged.weightOutGrams, 104)
        XCTAssertEqual(merged.note, "香气明显")
        XCTAssertEqual(merged.samples.count, 3)
    }
}
