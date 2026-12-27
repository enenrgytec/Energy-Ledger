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
        // iOS 26 的 UIDocumentPickerViewController 在图标网格下会间歇性吞掉 XCTest 点击：
        // 真实失败诊断显示连续多次点击 Cell 缩略图与文件名都未回调 didPickDocumentsAt，
        // 而源码与坐标完全相同的情况下其它运行一次即成功。
        // 因此这里不是单纯增加点击次数，而是「取消关闭 → 重新打开选择器」重置系统选择器内部状态，
        // 每轮在新选择器实例中轮换点击缩略图中心 / 整格中心，并在必要时点确认按钮。
        func openPicker() {
            let picker = app.otherElements["Browse View (Picker)"].firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 25), "系统文档选择器未弹出")
            usleep(1_500_000)
        }

        openPicker()
        attachScreenshot(app, name: "01-document-picker-with-legacy-json")
        var previewShown = false
        for round in 0..<3 {
            if round > 0 {
                let cancel = app.buttons["取消"].firstMatch
                if cancel.exists && cancel.isHittable {
                    cancel.tap()
                    usleep(1_000_000)
                }
                let reopen = app.buttons["导入旧版 JSON 备份"].firstMatch
                XCTAssertTrue(scrollTo(reopen, in: app, maxSwipes: 10), "重开选择器时找不到导入按钮")
                reopen.tap()
                openPicker()
                attachScreenshot(app, name: "01-reopen-document-picker-round-\(round)")
            }
            for attempt in 0..<4 {
                let fileName = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "legacy_real_export")).firstMatch
                XCTAssertTrue(fileName.waitForExistence(timeout: 10),
                              "系统文档选择器未显示 legacy_real_export.json")
                let fileCell = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "legacy_real_export")).firstMatch
                if fileCell.exists && fileCell.isHittable {
                    switch attempt % 3 {
                    case 0:  // 缩略图中心：y=216+0.25*189.7≈263.4，正落在 icon 框 220..304
                        fileCell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                    case 1:  // 整格中心
                        fileCell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    default:
                        fileCell.tap()
                    }
                } else {
                    fileName.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                usleep(700_000)
                if !waitForPreviewOrAlert(app, timeout: 4) && !app.alerts.firstMatch.exists {
                    // 某些 iOS 26 状态需再点一次「打开 / 选择」才回调 didPickDocumentsAt
                    for label in ["打开", "Open", "选择", "Choose", "选取"] {
                        let confirm = app.buttons[label].firstMatch
                        if confirm.exists && confirm.isHittable {
                            confirm.tap()
                            usleep(500_000)
                            break
                        }
                    }
                }
                previewShown = waitForPreviewOrAlert(app, timeout: 3)
                if previewShown || app.alerts.firstMatch.exists { break }
            }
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
