import Combine
import Foundation

/// 把一堆 Codable 对象各存成一个 JSON 文件。记录和曲线各用一个实例。
@MainActor
final class FileStore<Item: Codable & Identifiable>: ObservableObject where Item.ID == UUID {
    @Published private(set) var items: [Item] = []
    @Published private(set) var lastError: String?

    private let directory: URL
    /// 新的排在前面
    private let isNewer: (Item, Item) -> Bool

    init(directoryName: String, isNewer: @escaping (Item, Item) -> Bool) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = documents.appendingPathComponent(directoryName, isDirectory: true)
        self.isNewer = isNewer
        load()
    }

    init(directory: URL, isNewer: @escaping (Item, Item) -> Bool) {
        self.directory = directory
        self.isNewer = isNewer
        load()
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    func load() {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            lastError = "创建数据目录失败：\(error.localizedDescription)"
        }
        let files: [URL]
        do {
            files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            lastError = "读取数据目录失败：\(error.localizedDescription)"
            items = []
            return
        }
        let decoder = JSONDecoder()
        // 与写入时的日期格式保持一致
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [Item] = []
        var corruptedCount = 0
        for file in files where file.pathExtension == "json" {
            do {
                let data = try Data(contentsOf: file)
                loaded.append(try decoder.decode(Item.self, from: data))
            } catch {
                corruptedCount += 1
            }
        }
        if corruptedCount > 0 {
            lastError = "有 \(corruptedCount) 份数据文件损坏未能加载"
        } else {
            lastError = nil
        }
        items = loaded.sorted(by: isNewer)
    }

    /// 有同样 id 的就替换，否则插入并维持 `isNewer` 排序不变量
    func upsert(_ item: Item) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        items.sort(by: isNewer)
        write(item)
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        let fileURL = url(for: item.id)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
            lastError = nil
        } catch {
            lastError = "删除本地文件失败：\(error.localizedDescription)"
        }
    }

    func item(with id: UUID) -> Item? {
        items.first { $0.id == id }
    }

    private func write(_ item: Item) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(item)
            try data.write(to: url(for: item.id), options: .atomic)
            lastError = nil
        } catch {
            lastError = "写入本地文件失败：\(error.localizedDescription)"
        }
    }
}

@MainActor
final class RoastStore: ObservableObject {
    static let shared = RoastStore()

    /// 新的锅排在前面
    private static func newer(_ a: RoastRecord, _ b: RoastRecord) -> Bool {
        a.startedAt > b.startedAt
    }

    private let files: FileStore<RoastRecord>
    private var cancellables = Set<AnyCancellable>()

    init(directory: URL? = nil) {
        files = directory.map { FileStore(directory: $0, isNewer: RoastStore.newer) }
            ?? FileStore(directoryName: "Roasts", isNewer: RoastStore.newer)
        // 列表有增减时通知用到这个 store 的界面
        files.objectWillChange.sink { [weak self] _ in
            // 同步转发（均在 MainActor，禁止包异步 Task 导致数组变更后才发通知引发删除闪退）
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }

    var roasts: [RoastRecord] { files.items }
    var lastError: String? { files.lastError }

    func item(with id: UUID) -> RoastRecord? { files.item(with: id) }

    func upsert(_ record: RoastRecord) { files.upsert(record) }
    func remove(_ record: RoastRecord) { files.remove(record) }

    func exportURL(for record: RoastRecord, as format: ExportFormat) throws -> URL {
        let data: Data
        switch format {
        case .alog:
            data = try AlogWriter.data(for: record)
        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(record)
        }
        let rawName = record.beanName.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n")
        let replaced = rawName
            .components(separatedBy: invalidChars)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let safeName = replaced.isEmpty ? "烘豆记录" : replaced
        let name = "\(safeName)-\(Format.isoDate(record.startedAt)).\(format.fileExtension)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum ExportFormat {
    case alog
    case json

    var fileExtension: String {
        switch self {
        case .alog: return "alog"
        case .json: return "json"
        }
    }
}

@MainActor
final class CurveStore: ObservableObject {
    static let shared = CurveStore()

    private static func newer(_ a: RoastCurve, _ b: RoastCurve) -> Bool {
        a.createdAt > b.createdAt
    }

    private let files: FileStore<RoastCurve>
    private var cancellables = Set<AnyCancellable>()

    init(directory: URL? = nil) {
        files = directory.map { FileStore(directory: $0, isNewer: CurveStore.newer) }
            ?? FileStore(directoryName: "Curves", isNewer: CurveStore.newer)
        files.objectWillChange.sink { [weak self] _ in
            // 同步转发（均在 MainActor，禁止包异步 Task 导致数组变更后才发通知引发删除闪退）
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
    }

    var curves: [RoastCurve] { files.items }
    var lastError: String? { files.lastError }

    func upsert(_ curve: RoastCurve) { files.upsert(curve) }
    func remove(_ curve: RoastCurve) { files.remove(curve) }

    /// 导入 .alog 文件，成功后保存并返回
    @discardableResult
    func importAlog(data: Data, suggestedName: String) throws -> RoastCurve {
        let imported = try AlogReader.read(data)
        let fallback = (suggestedName as NSString).deletingPathExtension
        let name = !imported.beans.isEmpty ? imported.beans
            : (!imported.title.isEmpty ? imported.title : fallback)
        let curve = RoastCurve(name: name,
                               beanName: imported.beans,
                               temperatures: imported.beanTemperatures,
                               markers: imported.markers)
        upsert(curve)
        return curve
    }

    /// 用一锅的记录生成曲线
    @discardableResult
    func add(from record: RoastRecord) -> RoastCurve {
        let curve = RoastCurve.from(record: record)
        upsert(curve)
        return curve
    }

    /// 导出曲线为 Artisan 3.x `.alog` 临时文件供共享或备份
    func exportURL(for curve: RoastCurve) throws -> URL {
        let data = try AlogWriter.data(for: curve)
        let rawName = curve.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n")
        let replaced = rawName
            .components(separatedBy: invalidChars)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let safeName = replaced.isEmpty ? "目标曲线" : replaced
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).alog")
        try data.write(to: url, options: .atomic)
        return url
    }
}
