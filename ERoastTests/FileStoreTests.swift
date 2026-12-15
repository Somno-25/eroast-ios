import XCTest
@testable import ERoast

final class FileStoreTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func record(_ name: String, at time: TimeInterval) -> RoastRecord {
        RoastRecord(startedAt: Date(timeIntervalSince1970: time), deviceName: "E-Meter", beanName: name)
    }

    @MainActor
    func testKeepsNewestFirstAndSurvivesRelaunch() {
        let store = RoastStore(directory: directory)
        let older = record("older", at: 1_000)
        let newer = record("newer", at: 2_000)
        store.upsert(older)
        store.upsert(newer)
        XCTAssertEqual(store.roasts.map(\.beanName), ["newer", "older"])

        // 用同一个目录再打开一次：相当于重新启动 app
        let reopened = RoastStore(directory: directory)
        XCTAssertEqual(reopened.roasts.map(\.beanName), ["newer", "older"])
        XCTAssertEqual(reopened.item(with: newer.id), newer)
        XCTAssertNil(reopened.item(with: UUID()))
    }

    @MainActor
    func testUpsertReplacesRecordWithSameID() {
        let store = RoastStore(directory: directory)
        var draft = record("", at: 1_000)
        draft.finished = false
        store.upsert(draft)

        draft.beanName = "耶加雪菲"
        draft.finished = true
        store.upsert(draft)
        XCTAssertEqual(store.roasts.count, 1)
        XCTAssertEqual(store.roasts.first?.beanName, "耶加雪菲")
        XCTAssertEqual(store.roasts.first?.finished, true)
    }

    @MainActor
    func testRemoveDeletesTheFile() throws {
        let store = RoastStore(directory: directory)
        let item = record("x", at: 1_000)
        store.upsert(item)
        store.remove(item)
        XCTAssertTrue(store.roasts.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertTrue(files.isEmpty)
    }

    @MainActor
    func testCurveStoreImportsAlogAndCreatesFromRecord() throws {
        let store = CurveStore(directory: directory)
        let alog = "{\"beans\": \"preset_direct\", \"temp2\": [100, 101.5, 103]}"
        let imported = try store.importAlog(data: Data(alog.utf8), suggestedName: "preset_direct.alog")
        XCTAssertEqual(imported.name, "preset_direct")
        XCTAssertEqual(imported.temperatures, [100, 101.5, 103])
        XCTAssertEqual(store.curves.map(\.id), [imported.id])

        // 没有 beans 时用标题，再没有就用文件名
        let byTitle = try store.importAlog(data: Data("{\"title\": \"深烘\", \"temp2\": [1]}".utf8), suggestedName: "a.alog")
        XCTAssertEqual(byTitle.name, "深烘")
        let byFile = try store.importAlog(data: Data("{\"temp2\": [1]}".utf8), suggestedName: "b.alog")
        XCTAssertEqual(byFile.name, "b")

        let sample = RoastSample(second: 0, beanTemp: 100)
        let made = store.add(from: RoastRecord(startedAt: Date(), deviceName: "E-Meter",
                                               beanName: "本锅", samples: [sample]))
        XCTAssertEqual(made.name, "本锅")
        XCTAssertEqual(made.temperatures, [100])
        XCTAssertEqual(store.curves.count, 4)
    }

    @MainActor
    func testExportWritesBothFormats() throws {
        let store = RoastStore(directory: directory)
        let item = record("耶加雪菲", at: 1_700_000_000)
        for format in [ExportFormat.alog, .json] {
            let url = try store.exportURL(for: item, as: format)
            XCTAssertEqual(url.pathExtension, format.fileExtension)
            let data = try Data(contentsOf: url)
            XCTAssertFalse(data.isEmpty)
        }
        let json = try store.exportURL(for: item, as: .json)
        // 存盘用的是 ISO 8601 日期
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RoastRecord.self, from: Data(contentsOf: json))
        XCTAssertEqual(decoded, item)
    }

    @MainActor
    func testOutOfOrderUpsertMaintainsNewestFirstOrder() {
        let store = RoastStore(directory: directory)
        let newer = record("newer", at: 2_000)
        let older = record("older", at: 1_000)
        let middle = record("middle", at: 1_500)
        store.upsert(newer)
        store.upsert(older)
        store.upsert(middle)
        XCTAssertEqual(store.roasts.map(\.beanName), ["newer", "middle", "older"])
    }

    @MainActor
    func testCorruptedJSONSetsLastErrorWithoutDroppingValidFiles() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let validStore = RoastStore(directory: directory)
        validStore.upsert(record("ok", at: 1_000))

        let brokenURL = directory.appendingPathComponent("broken.json")
        try Data("{broken json".utf8).write(to: brokenURL)

        let reopened = RoastStore(directory: directory)
        XCTAssertEqual(reopened.roasts.map(\.beanName), ["ok"])
        XCTAssertNotNil(reopened.lastError)
    }
}
