import XCTest
@testable import ERoast

final class CurveEditorEngineTests: XCTestCase {

    func testPCHIPPreservesMonotonicityWithoutOvershoot() {
        // 含陡峭爬温后突然平缓的典型全热风拐点，普通三次样条此处易过冲，PCHIP 必须严格单调无回勾
        let points: [RoastCurve.ControlPoint] = [
            .init(second: 0, temperature: 25),
            .init(second: 120, temperature: 140),
            .init(second: 240, temperature: 185),
            .init(second: 480, temperature: 220),
            .init(second: 600, temperature: 222),
            .init(second: 660, temperature: 222),
        ]
        let temps = CurveEditorEngine.sample(controlPoints: points, interpolation: .monotoneCubic)
        XCTAssertEqual(temps.count, 661)
        XCTAssertEqual(temps.first ?? -1, 25.0, accuracy: 0.1)
        XCTAssertEqual(temps.last ?? -1, 222.0, accuracy: 0.1)

        for sec in 1..<temps.count {
            XCTAssertGreaterThanOrEqual(temps[sec], temps[sec - 1], "第 \(sec) 秒出现虚假回落（过冲）")
        }
        // 平段（600..660）必须严格贴合 222℃，绝不向上鼓包
        for sec in 600...660 {
            XCTAssertEqual(temps[sec], 222.0, accuracy: 0.1)
        }
    }

    func testLinearInterpolationMatchesSegmentEndpoints() {
        let points: [RoastCurve.ControlPoint] = [
            .init(second: 0, temperature: 30),
            .init(second: 100, temperature: 130),
            .init(second: 200, temperature: 180),
        ]
        let temps = CurveEditorEngine.sample(controlPoints: points, interpolation: .linear)
        XCTAssertEqual(temps.count, 201)
        XCTAssertEqual(temps[50], 80.0, accuracy: 0.1)
        XCTAssertEqual(temps[150], 155.0, accuracy: 0.1)
    }

    func testRDPExtractionPreservesAnchorsAndLimitsPointCount() {
        let template = CurveEditorEngine.Template.kenyaSOE
        let raw = CurveEditorEngine.sample(controlPoints: template.controlPoints, interpolation: .monotoneCubic)
        let markers: [RoastCurve.Marker] = [
            .init(second: 275, label: "脱水"),
            .init(second: 485, label: "一爆"),
            .init(second: 630, label: "出豆"),
        ]

        let extracted = CurveEditorEngine.extractControlPoints(from: raw, markers: markers, maxPoints: 10)
        XCTAssertLessThanOrEqual(extracted.count, 10)
        XCTAssertEqual(extracted.first?.second, 0)
        XCTAssertEqual(extracted.last?.second, 630)
        XCTAssertTrue(extracted.contains { $0.second == 275 && $0.markerLabel == "脱水" })
        XCTAssertTrue(extracted.contains { $0.second == 485 && $0.markerLabel == "一爆" })
        XCTAssertTrue(extracted.contains { $0.second == 630 && $0.markerLabel == "出豆" })

        // 重新用 PCHIP 采样后与原曲线最大误差应保持在可控范围内
        let rebuilt = CurveEditorEngine.sample(controlPoints: extracted, interpolation: .monotoneCubic)
        XCTAssertEqual(rebuilt.count, raw.count)
        let maxError = zip(raw, rebuilt).map { abs($0 - $1) }.max() ?? 999
        XCTAssertLessThan(maxError, 3.0)
    }

    func testStallDetectionFlagsFlatDevelopmentSegment() {
        let smoothPoints = CurveEditorEngine.Template.kenyaSOE.controlPoints
        let smoothTemps = CurveEditorEngine.sample(controlPoints: smoothPoints, interpolation: .monotoneCubic)
        let smoothRoR = CurveEditorEngine.predictedRoR(from: smoothTemps)
        let smoothMetrics = CurveEditorEngine.metrics(controlPoints: smoothPoints, temperatures: smoothTemps, ror: smoothRoR)
        XCTAssertFalse(smoothMetrics.hasStallRisk)
        XCTAssertEqual(smoothMetrics.firstCrackSecond, 485)
        XCTAssertEqual(smoothMetrics.developmentSeconds, 145)

        // 构造一爆后 60 秒完全平直失速
        var stalledPoints = smoothPoints
        stalledPoints[stalledPoints.count - 2].temperature = 221.6
        stalledPoints[stalledPoints.count - 1].temperature = 221.6
        let stalledTemps = CurveEditorEngine.sample(controlPoints: stalledPoints, interpolation: .monotoneCubic)
        let stalledRoR = CurveEditorEngine.predictedRoR(from: stalledTemps)
        let stalledMetrics = CurveEditorEngine.metrics(controlPoints: stalledPoints, temperatures: stalledTemps, ror: stalledRoR)
        XCTAssertTrue(stalledMetrics.hasStallRisk)
    }

    func testBatchTransformsPreserveConstraints() {
        let base = CurveEditorEngine.Template.kenyaSOE.controlPoints
        let shifted = CurveEditorEngine.shiftTemperatures(base, delta: 2.0, keepStart: true)
        XCTAssertEqual(shifted.first?.temperature ?? 0, base.first?.temperature ?? -1, accuracy: 0.01)
        XCTAssertEqual(shifted.last?.temperature ?? 0, (base.last?.temperature ?? 0) + 2.0, accuracy: 0.01)

        let stretched = CurveEditorEngine.stretchDevelopment(base, deltaSeconds: 15)
        XCTAssertEqual(stretched.first { $0.markerLabel == "一爆" }?.second, 485)
        XCTAssertEqual(stretched.last?.second, 645)

        var spiky = base
        spiky[4].temperature += 10
        let smoothed = CurveEditorEngine.smooth(spiky)
        XCTAssertLessThan(smoothed[4].temperature, spiky[4].temperature)
        XCTAssertEqual(smoothed.first?.temperature ?? 0, spiky.first?.temperature ?? -1, accuracy: 0.01)
        XCTAssertEqual(smoothed.last?.temperature ?? 0, spiky.last?.temperature ?? -1, accuracy: 0.01)
    }

    func testLegacyRoastCurveJSONDecodesWithoutOptionalEditorFields() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "旧版曲线",
          "createdAt": "2026-12-06T12:00:00Z",
          "beanName": "耶加雪菲",
          "temperatures": [25.0, 26.0, 27.5],
          "markers": [{"second": 2, "label": "出豆"}]
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RoastCurve.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.name, "旧版曲线")
        XCTAssertNil(decoded.controlPoints)
        XCTAssertNil(decoded.interpolation)
        XCTAssertNil(decoded.note)
    }

    func testCurveAlogWriterRoundTripsThroughAlogReader() throws {
        let curve = CurveEditorEngine.Template.kenyaSOE.makeCurve()
        let data = try AlogWriter.data(for: curve)
        let imported = try AlogReader.read(data)

        XCTAssertEqual(imported.beanTemperatures.count, curve.temperatures.count)
        XCTAssertEqual(imported.beanTemperatures.first ?? 0, curve.temperatures.first ?? -1, accuracy: 0.1)
        XCTAssertEqual(imported.beanTemperatures.last ?? 0, curve.temperatures.last ?? -1, accuracy: 0.1)
        XCTAssertEqual(imported.markers.map(\.label), ["脱水", "一爆", "出豆"])
        XCTAssertEqual(imported.markers.map(\.second), [275, 485, 630])
    }

    func testDirectTimeAndTemperatureInputParsing() {
        XCTAssertEqual(CurveEditorEngine.parseTimeInput("8:05"), 485)
        XCTAssertEqual(CurveEditorEngine.parseTimeInput("8：15"), 495)
        XCTAssertEqual(CurveEditorEngine.parseTimeInput("8.30"), 510)
        XCTAssertEqual(CurveEditorEngine.parseTimeInput("495"), 495)
        XCTAssertNil(CurveEditorEngine.parseTimeInput("8:65"))
        XCTAssertNil(CurveEditorEngine.parseTimeInput("abc"))

        XCTAssertEqual(CurveEditorEngine.parseTemperatureInput("221.6") ?? -1, 221.6, accuracy: 0.01)
        XCTAssertEqual(CurveEditorEngine.parseTemperatureInput("221,5℃") ?? -1, 221.5, accuracy: 0.01)
        XCTAssertEqual(CurveEditorEngine.parseTemperatureInput("350") ?? -1, CurveEditorEngine.editorMaxTemperature, accuracy: 0.01)
        XCTAssertNil(CurveEditorEngine.parseTemperatureInput(""))
    }

    func testAppVersionComparatorOrdersSemanticAndBuildNumbers() {
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteTag: "v0.9.1", currentVersion: "0.9.0", currentBuild: "96"))
        XCTAssertFalse(AppVersionComparator.isRemoteNewer(remoteTag: "v0.9.1", currentVersion: "0.9.1", currentBuild: "97"))
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteTag: "v0.9.1.98", currentVersion: "0.9.1", currentBuild: "97"))
        XCTAssertFalse(AppVersionComparator.isRemoteNewer(remoteTag: "v0.8.5.95", currentVersion: "0.9.0", currentBuild: "96"))
    }

    func testStretchDevelopmentNearMaxDurationPreservesTailNodesAndMarkers() {
        let points: [RoastCurve.ControlPoint] = [
            .init(second: 0, temperature: 160),
            .init(second: 1740, temperature: 195, markerLabel: "一爆"),
            .init(second: 1770, temperature: 205, markerLabel: "一爆末"),
            .init(second: 1790, temperature: 215, markerLabel: "出豆"),
        ]
        let stretched = CurveEditorEngine.stretchDevelopment(points, deltaSeconds: 60)
        // 所有尾节点必须保持严格递增且不撞秒被合并，标记完整保留
        XCTAssertEqual(stretched.count, 4)
        XCTAssertEqual(stretched[2].markerLabel, "一爆末")
        XCTAssertEqual(stretched[3].markerLabel, "出豆")
        XCTAssertLessThan(stretched[2].second, stretched[3].second)
        XCTAssertEqual(stretched[3].second, CurveEditorEngine.maxDurationSeconds)
    }

    // MARK: - 节点拖动

    func testNodeDragTapNearNodeDoesNotMoveIt() {
        var drag = CurveEditorEngine.NodeDrag(nodeID: UUID(), startSecond: 485, startTemperature: 221.6)
        XCTAssertNil(drag.update(dx: 0, dy: 0, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
        XCTAssertNil(drag.update(dx: 3, dy: -4, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
    }

    func testNodeDragStartsWithoutJumpAndMovesByRelativeOffset() throws {
        var drag = CurveEditorEngine.NodeDrag(nodeID: UUID(), startSecond: 485, startTemperature: 221.6)
        // 刚到阈值：节点保持原位
        let first = try XCTUnwrap(drag.update(dx: 0, dy: -6, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
        XCTAssertEqual(first.second, 485)
        XCTAssertEqual(first.temperature, 221.6, accuracy: 0.001)
        // 再上移 5 pt = 升 8 ℃，对齐到 0.5 ℃；时间不变
        let next = try XCTUnwrap(drag.update(dx: 0, dy: -11, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
        XCTAssertEqual(next.second, 485)
        XCTAssertEqual(next.temperature, 229.5, accuracy: 0.001)
        // 拖动开始后，回到阈值以内仍继续生效，可以拖回原位
        let back = try XCTUnwrap(drag.update(dx: 0, dy: -6, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
        XCTAssertEqual(back.temperature, 221.6, accuracy: 0.001)
    }

    func testNodeDragFastFirstEventIsNotSwallowed() throws {
        // 甩得很快时，第一个事件就可能远超阈值：只扣掉阈值那一段，其余位移照样生效
        var drag = CurveEditorEngine.NodeDrag(nodeID: UUID(), startSecond: 485, startTemperature: 220)
        let moved = try XCTUnwrap(drag.update(dx: 0, dy: 31, secondsPerPoint: 1.7, degreesPerPoint: 1.6))
        XCTAssertEqual(moved.second, 485)
        XCTAssertEqual(moved.temperature, 180, accuracy: 0.001)
    }

    func testNodeDragHorizontalKeepsTemperatureAndClampsRange() throws {
        var drag = CurveEditorEngine.NodeDrag(nodeID: UUID(), startSecond: 100, startTemperature: 221.6)
        _ = drag.update(dx: 10, dy: 0, secondsPerPoint: 2, degreesPerPoint: 1.6)
        let moved = try XCTUnwrap(drag.update(dx: 16, dy: 0.1, secondsPerPoint: 2, degreesPerPoint: 1.6))
        XCTAssertEqual(moved.second, 120)
        XCTAssertEqual(moved.temperature, 221.6, accuracy: 0.001)
        let high = try XCTUnwrap(drag.update(dx: 10, dy: -500, secondsPerPoint: 2, degreesPerPoint: 1.6))
        XCTAssertEqual(high.temperature, CurveEditorEngine.editorMaxTemperature)
    }

    func testNormalizedPreservesEarlierMarkerLabelOnSameSecondCollision() {
        let points: [RoastCurve.ControlPoint] = [
            .init(second: 0, temperature: 150),
            .init(second: 480, temperature: 195, markerLabel: "一爆"),
            .init(second: 480, temperature: 196, markerLabel: nil),
        ]
        let normalized = CurveEditorEngine.normalized(points)
        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[1].temperature, 196, accuracy: 0.01)
        XCTAssertEqual(normalized[1].markerLabel, "一爆")
    }
}
