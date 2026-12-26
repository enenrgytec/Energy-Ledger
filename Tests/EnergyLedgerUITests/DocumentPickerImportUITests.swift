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
                      "系统文档选择器未显示 legacy_real_export.json")
        // 等远程文档选择器视图与缩略图加载稳定（iOS 26 偶发：文件已可见但首击被过渡动画吞掉）
        usleep(1_000_000)
        attachScreenshot(app, name: "01-document-picker-with-legacy-json")
        // iOS 26 文档选择器里点 StaticText 只高亮不选中：直接点它所在的 Cell
        // （label 形如 “legacy_real_export.json, json”）。Documents 里同时放着校园卡截图（2.7 种子）时
        // 网格有两项，按 label 找 Cell 仍稳定命中；每次重试都重新查询元素（点后 Cell 快照可能失效）。
        var previewShown = false
        for attempt in 0..<5 {
            let fileCell = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "legacy_real_export")).firstMatch
            if fileCell.exists && fileCell.isHittable {
                let offset = attempt % 2 == 0 ? CGVector(dx: 0.5, dy: 0.5) : CGVector(dx: 0.5, dy: 0.32)
                fileCell.coordinate(withNormalizedOffset: offset).tap()
            } else if fileName.exists {
                fileName.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            usleep(700_000)
            previewShown = waitForPreviewOrAlert(app, timeout: 6)
            if previewShown || app.alerts.firstMatch.exists { break }
        }
        if !previewShown && app.alerts.firstMatch.exists {
            failForAlert(app, prefix: "选择文件后弹出导入错误提示")
            return
        }
        if !previewShown {
            attachScreenshot(app, name: "02-after-tap-no-preview")
            attachText(app.debugDescription, name: "02-after-tap-hierarchy")
            let pickerStillVisible = fileName.exists
            let alertTexts = app.alerts.staticTexts.allElementsBoundByIndex.map { $0.label }
            XCTFail("选择文件后未进入恢复预览（选择器仍停留=\(pickerStillVisible)，弹窗=\(alertTexts)）")
            return
        }
        attachScreenshot(app, name: "02-legacy-json-restore-preview")

        // 5) 恢复预览统计：真实旧版 JSON 的 1116 笔账单、23 个分类
        let countLabel = app.staticTexts["1116 笔"].firstMatch
        XCTAssertTrue(scrollTo(countLabel, in: app, maxSwipes: 8), "恢复预览未显示 1116 笔账单")
        let categoryLabel = app.staticTexts["23 个"].firstMatch
        XCTAssertTrue(scrollTo(categoryLabel, in: app, maxSwipes: 4), "恢复预览未显示 23 个分类")
        attachScreenshot(app, name: "03-restore-preview-counts")

        // 6) 选择「完整覆盖恢复」并执行
        let replaceSegment = app.buttons["完整覆盖恢复"].firstMatch
        XCTAssertTrue(scrollTo(replaceSegment, in: app, maxSwipes: 10), "找不到「完整覆盖恢复」选项")
        replaceSegment.tap()

        let startButton = app.buttons["开始恢复"].firstMatch
        XCTAssertTrue(scrollTo(startButton, in: app, maxSwipes: 12), "找不到「开始恢复」按钮")
        startButton.tap()

        // 7) 恢复完成报告：全部验证通过
        let doneBar = app.navigationBars["恢复完成"].firstMatch
        XCTAssertTrue(doneBar.waitForExistence(timeout: 45), "恢复未在预期时间内完成")
        let passed = app.staticTexts["全部通过"].firstMatch
        XCTAssertTrue(passed.waitForExistence(timeout: 10), "恢复后校验未全部通过")
        attachScreenshot(app, name: "04-legacy-json-restore-report")
    }

    // MARK: - 工具

    private func waitForPreviewOrAlert(_ app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let bar = app.navigationBars["恢复预览"].firstMatch
        let header = app.staticTexts["恢复预览（真实内容统计）"].firstMatch
        let title = app.staticTexts["恢复预览"].firstMatch
        let alert = app.alerts.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if bar.exists || header.exists || title.exists { return true }
            if alert.exists { return false }
            usleep(200_000)
        }
        return false
    }

    private func failForAlert(_ app: XCUIApplication, prefix: String) {
        let texts = app.alerts.staticTexts.allElementsBoundByIndex.map { $0.label }
        attachScreenshot(app, name: "02-import-error-alert")
        attachText(app.debugDescription, name: "02-import-error-hierarchy")
        XCTFail("\(prefix)：\(texts)")
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachText(_ text: String, name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int) -> Bool {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }
}
