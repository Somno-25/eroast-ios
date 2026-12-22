import XCTest

/// 曲线编辑器里最容易误改曲线的两步：点选节点、保存。
/// 坐标按节点标签的位置推算，不写死屏幕尺寸以外的数值；只在横屏 iPhone 上跑。
final class CurveEditorUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--demo-screen", "editor"]
        app.launch()
        XCTAssertTrue(app.buttons["保存"].waitForExistence(timeout: 20), "编辑器没有打开")
        Thread.sleep(forTimeInterval: 2)
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// 选中节点的温度输入框，形如「221.6℃」
    private func selectedTemperature() throws -> Double {
        let field = app.textFields.matching(NSPredicate(format: "value ENDSWITH %@", "℃")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let raw = try XCTUnwrap(field.value as? String)
        return try XCTUnwrap(Double(raw.replacingOccurrences(of: "℃", with: "")))
    }

    func testTapSelectsWithoutMovingAndDragMovesRelatively() throws {
        // 模板默认选中 8:05 的「一爆」节点（iPhone 17 横屏约在 369, 107 pt）
        let window = app.windows.firstMatch
        let node = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 369, dy: 107))
        let before = try selectedTemperature()
        let undo = app.buttons.matching(NSPredicate(format: "label == %@", "撤销")).firstMatch

        // 故意点偏约 14 pt：只选中，不改曲线，也不产生撤销
        let offCenter = node.withOffset(CGVector(dx: 10, dy: 10))
        offCenter.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try selectedTemperature(), before, accuracy: 0.01, "点选节点不应该改变温度")
        XCTAssertFalse(undo.isEnabled, "点选节点不应该产生撤销")

        // 从同一个偏点往下拖：按位移下降，而不是跳到手指位置
        offCenter.press(forDuration: 0.1, thenDragTo: offCenter.withOffset(CGVector(dx: 0, dy: 30)))
        Thread.sleep(forTimeInterval: 0.5)
        let after = try selectedTemperature()
        attachScreenshot("editor-after-drag")
        XCTAssertLessThan(after, before - 10, "拖动没有生效")
        XCTAssertGreaterThan(after, before - 60, "拖动幅度过大")
        XCTAssertTrue(undo.isEnabled)

        undo.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try selectedTemperature(), before, accuracy: 0.01, "一次撤销应回到拖动之前")
    }

    func testSaveAsksBeforeChangingTarget() throws {
        app.buttons["保存"].tap()
        let saveOnly = app.buttons["仅保存"].firstMatch
        XCTAssertTrue(saveOnly.waitForExistence(timeout: 5), "保存新曲线时没有询问是否设为目标")
        XCTAssertTrue(app.buttons["保存并设为目标曲线"].firstMatch.exists)
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot("editor-save-dialog")
        saveOnly.tap()

        // 回到烘焙页，目标曲线仍是原来那条
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "preset_direct")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10), "仅保存之后，目标曲线不应该改变")
    }
}
