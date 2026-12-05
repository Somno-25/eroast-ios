import XCTest

/// 真的打开系统的文件选择器，从「我的 iPhone」里选一个 .alog 导入。
/// CI 会先把 ERoastUITests/fixtures/uitest.alog 放进模拟器的「文件」里。
final class ImportAlogUITests: XCTestCase {

    override func setUpWithError() throws {
        // 失败后也继续，把每一步的界面都打印出来
        continueAfterFailure = true
    }

    func testImportAlogFromFiles() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-screen", "curves"]
        app.launch()

        let importButton = app.buttons["导入 .alog"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 15), "没有出现「导入 .alog」按钮")
        importButton.tap()

        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10), "没有打开文件选择器")
        Thread.sleep(forTimeInterval: 2)
        dump(app, "刚打开")

        // iPhone 上先点「浏览」，再进「我的 iPhone」
        tapIfExists(app, "Browse")
        tapIfExists(app, "浏览")
        Thread.sleep(forTimeInterval: 2)
        dump(app, "点浏览后")

        tapIfExists(app, "On My iPhone")
        tapIfExists(app, "我的 iPhone")
        Thread.sleep(forTimeInterval: 2)
        dump(app, "进入我的 iPhone")

        let file = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "uitest"))
            .firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), "文件选择器里找不到 uitest.alog")
        print("FILE found enabled=\(file.isEnabled) hittable=\(file.isHittable) selected=\(file.isSelected) element=\(file.elementType.rawValue) label=\(file.label)")
        Thread.sleep(forTimeInterval: 2)
        file.tap()
        // 点了没反应（选择器还开着）就再点一次
        if !importButton.waitForExistence(timeout: 6) {
            print("RETRY 点了文件以后选择器还开着")
            if file.exists { file.tap() }
        }
        Thread.sleep(forTimeInterval: 3)
        // 把点完以后看到的状态打印出来，方便从 CI 日志里排查
        print("STATE 导入按钮还在=\(importButton.exists) 弹窗数=\(app.alerts.count) 导航栏数=\(app.navigationBars.count)")
        if app.alerts.count > 0 {
            print("STATE 弹窗：\(app.alerts.firstMatch.label) / \(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))")
        }
        for text in app.staticTexts.allElementsBoundByIndex.prefix(80) {
            print("TEXT \(text.label)")
        }
        dump(app, "点文件后")

        // 导入成功的话，曲线列表里会出现文件里的豆名，并且被选中
        let imported = app.staticTexts["UITest 耶加雪菲"].firstMatch
        XCTAssertTrue(imported.waitForExistence(timeout: 10), "点了文件以后没有导入：曲线列表里没有「UITest 耶加雪菲」")
    }

    private func tapIfExists(_ app: XCUIApplication, _ label: String) {
        let item = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
        guard item.exists else {
            print("TAP skip 「\(label)」：不存在")
            return
        }
        print("TAP 「\(label)」 enabled=\(item.isEnabled) hittable=\(item.isHittable)")
        item.tap()
    }

    /// 把界面上有文字的元素打印出来，从 CI 日志里能看到文件选择器里到底有什么
    private func dump(_ app: XCUIApplication, _ stage: String) {
        print("PICKER TREE [\(stage)] begin")
        var count = 0
        for line in app.debugDescription.split(separator: "\n") where line.contains("label:") {
            // 刚打开时后面的面板元素也在，只看按钮，避免太长
            if stage == "刚打开" && !line.contains("Button,") { continue }
            count += 1
            if count > 45 {
                print("…")
                break
            }
            print(String(line).trimmingCharacters(in: .whitespaces).prefix(220))
        }
        print("PICKER TREE end")
    }
}
