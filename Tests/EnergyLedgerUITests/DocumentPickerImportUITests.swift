import XCTest

/// 2.5.1 真实系统文件选择器 UI 测试（iOS 26 模拟器）。
///
/// 流程：设置 → 备份与恢复 → 导入旧版 JSON 备份 → 在系统文档选择器
/// （UIDocumentPickerViewController，asCopy: true）中真实点击选中旧版 JSON 文件
/// → 确认进入恢复预览（1116 笔账单 / 23 个分类）→ 选择完整覆盖恢复并执行 → 查看恢复报告。
///
/// 测试前置（由 `ui-verify.yml` 完成）：把真实的 `Tests/Fixtures/legacy_real_export.json`
/// 复制到已安装 App 的 Documents 目录；启动环境变量 `ENERGYLEDGER_UITEST_IMPORT_DIRECTORY=1`
/// 让选择器直接打开该目录（正常使用时选择器从系统默认位置开始，由用户自行浏览）。
final class DocumentPickerImportUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testSystemDocumentPickerSelectsLegacyJSONShowsPreviewAndRestores() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launchEnvironment["ENERGYLEDGER_UITEST_IMPORT_DIRECTORY"] = "1"
        app.launch()

        // 1) 打开设置（首页右上角齿轮）
        let settingsButton = app.buttons["设置"].firstMatch
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 30), "首页未出现设置按钮")
        settingsButton.tap()

        // 2) 设置 → 数据管理 → 备份与恢复
        let restoreRow = app.staticTexts["备份与恢复"].firstMatch
        XCTAssertTrue(scrollTo(restoreRow, in: app, maxSwipes: 10), "设置页找不到「备份与恢复」")
        restoreRow.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].firstMatch.waitForExistence(timeout: 10),
                      "未进入备份与恢复页面")

        // 3) 点击「导入旧版 JSON 备份」→ 打开系统文档选择器
        let importButton = app.buttons["导入旧版 JSON 备份"].firstMatch
        XCTAssertTrue(scrollTo(importButton, in: app, maxSwipes: 10), "找不到「导入旧版 JSON 备份」按钮")
        importButton.tap()

        // 4) 在系统文件选择器中真实点击旧版 JSON 文件（此前会“可见但不灰却选不中”）
        let fileName = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "legacy_real_export")).firstMatch
        XCTAssertTrue(fileName.waitForExistence(timeout: 25),
                      "系统文档选择器未显示 legacy_real_export.json（详见测试附件截图与层级）")
        let pickerScreenshot = XCTAttachment(screenshot: app.screenshot())
        pickerScreenshot.name = "01-document-picker-with-legacy-json"
        pickerScreenshot.lifetime = .keepAlways
        add(pickerScreenshot)
        if !fileName.isHittable { app.swipeUp() }
        fileName.tap()

        // 5) 选中后进入恢复预览（不是立即覆盖数据库）
        let previewTitle = app.staticTexts["恢复预览"].firstMatch
        XCTAssertTrue(previewTitle.waitForExistence(timeout: 20), "选择文件后未进入恢复预览")
        let countLabel = app.staticTexts["1116 笔"].firstMatch
        XCTAssertTrue(scrollTo(countLabel, in: app, maxSwipes: 6), "恢复预览未显示 1116 笔账单")
        XCTAssertTrue(app.staticTexts["23 个"].firstMatch.exists, "恢复预览未显示 23 个分类")
        let previewScreenshot = XCTAttachment(screenshot: app.screenshot())
        previewScreenshot.name = "02-legacy-json-restore-preview"
        previewScreenshot.lifetime = .keepAlways
        add(previewScreenshot)

        // 6) 选择「完整覆盖恢复」并执行
        let replaceSegment = app.buttons["完整覆盖恢复"].firstMatch
        XCTAssertTrue(scrollTo(replaceSegment, in: app, maxSwipes: 8), "找不到「完整覆盖恢复」选项")
        replaceSegment.tap()

        let startButton = app.buttons["开始恢复"].firstMatch
        XCTAssertTrue(scrollTo(startButton, in: app, maxSwipes: 10), "找不到「开始恢复」按钮")
        startButton.tap()

        // 7) 恢复完成报告：全部验证通过
        XCTAssertTrue(app.navigationBars["恢复完成"].firstMatch.waitForExistence(timeout: 45),
                      "恢复未在预期时间内完成")
        let passed = app.staticTexts["全部通过"].firstMatch
        XCTAssertTrue(passed.waitForExistence(timeout: 10), "恢复后校验未全部通过")
        let reportScreenshot = XCTAttachment(screenshot: app.screenshot())
        reportScreenshot.name = "03-legacy-json-restore-report"
        reportScreenshot.lifetime = .keepAlways
        add(reportScreenshot)
    }

    // MARK: - 工具

    @discardableResult
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int) -> Bool {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }
}
