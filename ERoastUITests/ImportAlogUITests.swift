import XCTest

/// 真的打开系统的文件选择器，从「我的 iPhone」里选一个 .alog 导入。
/// CI 会先把 ERoastUITests/fixtures/uitest.alog 放进模拟器的「文件」里。
///
/// 文件选择器是系统另一个进程里的界面，切换和加载都比 app 自己的界面慢，
/// 所以每一步都等到目标出现再操作，没反应就重试。
final class ImportAlogUITests: XCTestCase {

    override func setUpWithError() throws {
        // 失败后也继续，把每一步的状态都打印出来
        continueAfterFailure = true
    }

    func testImportAlogFromFiles() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-screen", "curves"]
        app.launch()

        let importButton = app.buttons["导入 .alog"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 15), "没有出现「导入 .alog」按钮")
        Thread.sleep(forTimeInterval: 1)
        importButton.tap()

        let browse = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Browse")).firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 15), "没有打开文件选择器（没看到「Browse」）")
        Thread.sleep(forTimeInterval: 1)
        browse.tap()

        // 进「我的 iPhone」
        for name in ["On My iPhone", "我的 iPhone"] {
            let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
            if item.waitForExistence(timeout: 10) {
                print("TAP 「\(name)」 enabled=\(item.isEnabled) hittable=\(item.isHittable)")
                item.tap()
                break
            }
        }

        // 「我的 iPhone」里的测试文件；没出现就再进一次
        let file = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "uitest.alog"))
            .firstMatch
        var attempts = 0
        while !file.waitForExistence(timeout: 8) && attempts < 3 {
            attempts += 1
            print("RETRY 第 \(attempts) 次进入「我的 iPhone」")
            for name in ["On My iPhone", "我的 iPhone"] {
                let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
                if item.exists {
                    item.tap()
                    break
                }
            }
        }
        XCTAssertTrue(file.exists, "文件选择器里找不到 uitest.alog")
        print("FILE found enabled=\(file.isEnabled) hittable=\(file.isHittable) label=\(file.label)")

        // 点文件。选择器还开着就是没点上，再点
        var taps = 0
        repeat {
            taps += 1
            Thread.sleep(forTimeInterval: 2)
            file.tap()
        } while !importButton.waitForExistence(timeout: 6) && taps < 3
        print("STATE 点了 \(taps) 次；导入按钮可见=\(importButton.exists) 弹窗数=\(app.alerts.count)")
        if app.alerts.count > 0 {
            print("STATE 弹窗：\(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | "))")
        }
        for text in app.staticTexts.allElementsBoundByIndex.prefix(40) {
            print("TEXT \(text.label)")
        }

        // 导入成功的话，曲线列表里会出现文件里的豆名
        let imported = app.staticTexts["UITest 耶加雪菲"].firstMatch
        XCTAssertTrue(imported.waitForExistence(timeout: 10), "点了文件以后没有导入：曲线列表里没有「UITest 耶加雪菲」")
    }
}
