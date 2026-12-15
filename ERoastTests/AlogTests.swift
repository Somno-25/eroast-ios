import XCTest
@testable import ERoast

final class AlogTests: XCTestCase {

    private func record() -> RoastRecord {
        var record = RoastRecord(startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                 deviceName: "E-Meter230 BLE",
                                 beanName: " preset_direct ",
                                 weightInGrams: 100,
                                 samples: (0...120).map {
            RoastSample(second: $0, beanTemp: 80 + Double($0), targetTemp: 150)
        })
        record.events = [
            RoastEvent(second: 90, beanTemp: 170, kind: .firstCrack),
            RoastEvent(second: 120, beanTemp: 200, kind: .drop),
        ]
        return record
    }

    func testWriterProducesWhatTheReaderTakes() throws {
        let data = try AlogWriter.data(for: record())
        let imported = try AlogReader.read(data)

        XCTAssertEqual(imported.beans, " preset_direct ")
        XCTAssertEqual(imported.beanTemperatures.count, 121)
        XCTAssertEqual(imported.beanTemperatures.first ?? 0, 80, accuracy: 0.001)
        XCTAssertEqual(imported.beanTemperatures.last ?? 0, 200, accuracy: 0.001)
        XCTAssertEqual(imported.markers.map(\.label), ["一爆", "出豆"])
        XCTAssertEqual(imported.markers.map(\.second), [90, 120])

        let object = try XCTUnwrap(AlogReader.parse(String(decoding: data, as: UTF8.self)) as? [String: Any])
        XCTAssertEqual(object["specialevents"] as? [Int], [90, 120])
        XCTAssertEqual(object["specialeventsStrings"] as? [String], ["一爆", "出豆"])
        let computed = try XCTUnwrap(object["computed"] as? [String: Any])
        XCTAssertEqual(computed["FCs_time"] as? Int, 90)
        XCTAssertEqual(computed["FCs_BT"] as? Double ?? 0, 170, accuracy: 0.001)
        XCTAssertEqual(computed["DROP_time"] as? Int, 120)
        XCTAssertEqual(computed["finishphasetime"] as? Int, 30)
        XCTAssertEqual(computed["weightin"] as? Double ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(object["samplinginterval"] as? Int, 1)
        XCTAssertEqual(object["roastisodate"] as? String, Format.isoDate(Date(timeIntervalSince1970: 1_700_000_000)))
    }

    func testReadsPythonStyleDictionary() throws {
        let text = """
        {'recording_version': '3.0.2', 'beans': '耶加雪菲', 'timex': [0, 1, 2],
         'temp1': [100, 110, 120], 'temp2': [80.0, 85.5, 91],
         'flag': True, 'other': False, 'empty': None, 'note': 'it is fine'}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beans, "耶加雪菲")
        XCTAssertEqual(imported.beanTemperatures, [80, 85.5, 91])
    }

    func testConvertsPythonLiteralsOutsideStringsOnly() {
        let text = "{'a': True, 'b': 'True None', 'c': None, 'd': False}"
        let fixed = AlogReader.convertPythonLiterals(text)
        XCTAssertEqual(fixed, "{'a': true, 'b': 'True None', 'c': null, 'd': false}")
    }

    func testInterpolatesWhenSamplingIntervalIsNotOneSecond() throws {
        let text = """
        {"timex": [0, 2, 4], "temp2": [100, 110, 120], "beans": "x"}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beanTemperatures.count, 5)
        XCTAssertEqual(imported.beanTemperatures, [100, 105, 110, 115, 120])
    }

    func testReadsMarkersFromTimeindex() throws {
        let text = """
        {"beans": "水洗耶加", "timex": [0, 60, 180, 420, 500], "temp2": [120, 130, 160, 195, 205],
         "timeindex": [0, 2, 3, 0, 0, 0, 4, 0]}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.markers.map(\.label), ["脱水", "一爆", "出豆"])
        XCTAssertEqual(imported.markers.map(\.second), [180, 420, 500])
    }

    func testSlicesChargeToDropAndAlignsMarkers() throws {
        // 含 3 秒预热段（index 0..2）与 2 秒冷却段（index 8..9），CHARGE 在 index 3（t=30s），DROP 在 index 7（t=70s）
        let text = """
        {
          "beans": "预热测试",
          "timex": [0, 10, 20, 30, 40, 50, 60, 70, 80, 90],
          "temp2": [100, 120, 150, 185, 140, 165, 195, 208, 170, 120],
          "timeindex": [3, 5, 6, 0, 0, 0, 7, 0]
        }
        """
        let imported = try AlogReader.read(text)
        // 投豆(30s) 到 出豆(70s) 共 40 秒 → 41 个逐秒点
        XCTAssertEqual(imported.beanTemperatures.count, 41)
        XCTAssertEqual(imported.beanTemperatures.first ?? 0, 185, accuracy: 0.001)
        XCTAssertEqual(imported.beanTemperatures.last ?? 0, 208, accuracy: 0.001)
        XCTAssertEqual(imported.markers.map(\.label), ["脱水", "一爆", "出豆"])
        XCTAssertEqual(imported.markers.map(\.second), [20, 30, 40])
    }

    func testInterpolatesUnevenIntervalsEvenWhenFirstStepIsOneSecond() throws {
        let text = """
        {"timex": [0, 1, 3, 5], "temp2": [100, 102, 106, 110], "beans": "uneven"}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beanTemperatures.count, 6)
        XCTAssertEqual(imported.beanTemperatures[2], 104, accuracy: 0.001)
        XCTAssertEqual(imported.beanTemperatures[4], 108, accuracy: 0.001)
    }

    func testParsesPythonDictWithApostrophesAndDoubleQuotes() throws {
        let text = """
        {'beans': 'Ethiopia\\'s 20" Lot', 'timex': [0, 1], 'temp2': [180.0, 175.0], 'flag': True, 'none': None}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beans, "Ethiopia's 20\" Lot")
        XCTAssertEqual(imported.beanTemperatures, [180.0, 175.0])
    }

    func testReportsUnusableFiles() {
        XCTAssertThrowsError(try AlogReader.read("{not json")) { error in
            XCTAssertEqual(error as? AlogReader.ReaderError, .notDictionary)
        }
        XCTAssertThrowsError(try AlogReader.read("{\"beans\": \"x\"}")) { error in
            XCTAssertEqual(error as? AlogReader.ReaderError, .noBeanTemperatures)
        }
        XCTAssertThrowsError(try AlogReader.read("{\"temp2\": [\"a\"]}")) { error in
            XCTAssertEqual(error as? AlogReader.ReaderError, .noBeanTemperatures)
        }
        // 既不是合法的 UTF-8，长度也不是 UTF-16 的整数倍
        XCTAssertThrowsError(try AlogReader.read(Data([0xD8, 0x00, 0x00]))) { error in
            XCTAssertEqual(error as? AlogReader.ReaderError, .notText)
        }
    }

    func testConvertsFahrenheitModeToCelsius() throws {
        let text = """
        {"mode": "F", "beans": "US Profile", "timex": [0, 1], "temp2": [392.0, 410.0]}
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beanTemperatures.count, 2)
        XCTAssertEqual(imported.beanTemperatures[0], 200.0, accuracy: 0.01)
        XCTAssertEqual(imported.beanTemperatures[1], 210.0, accuracy: 0.01)
    }

    func testSkipsNullAndNonFiniteValuesWithoutShiftingTimeindex() throws {
        // 原始下标 1(null)、2("nan") 被过滤后，CHARGE(raw 3, t=30)、DRY(raw 4, t=40)、DROP(raw 5, t=50) 仍应精确对齐
        let text = """
        {
          "beans": "缺值对齐",
          "timex": [0, 10, 20, 30, 40, 50],
          "temp2": [100, null, "nan", 150, 185, 208],
          "timeindex": [3, 4, 0, 0, 0, 0, 5, 0]
        }
        """
        let imported = try AlogReader.read(text)
        XCTAssertEqual(imported.beanTemperatures.count, 21)
        XCTAssertEqual(imported.beanTemperatures.first ?? 0, 150, accuracy: 0.01)
        XCTAssertEqual(imported.beanTemperatures.last ?? 0, 208, accuracy: 0.01)
        XCTAssertEqual(imported.markers.map(\.label), ["脱水", "出豆"])
        XCTAssertEqual(imported.markers.map(\.second), [10, 20])
    }

    func testWriterHandlesEmptyAndNonFiniteRecordsSafely() throws {
        let empty = RoastRecord(startedAt: Date(timeIntervalSince1970: 1_700_000_000), deviceName: "E-Meter", beanName: "空记录")
        let emptyData = try AlogWriter.data(for: empty)
        XCTAssertFalse(emptyData.isEmpty)
        XCTAssertTrue(RoastCurve.from(record: empty).temperatures.isEmpty)

        let badCurve = RoastCurve(name: "脏值", temperatures: [150, .nan, .infinity, 200])
        let curveData = try AlogWriter.data(for: badCurve)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: curveData) as? [String: Any])
        let temps = try XCTUnwrap(parsed["temp2"] as? [Double])
        XCTAssertEqual(temps, [150, 0, 0, 200])
    }
}
