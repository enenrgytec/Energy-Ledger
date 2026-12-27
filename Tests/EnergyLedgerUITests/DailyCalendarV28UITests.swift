import XCTest

/// 2.8 每日消费日历真实界面验证（iOS 26 模拟器）：
/// 启动环境 ENERGYLEDGER_UITEST_SEED_V28=1 + ENERGYLEDGER_UITEST_SEED_RESET=1 时，App 会将 Documents 中
/// 用户提供的两张真实截图走 Apple Vision OCR → 专用解析器 → 统一入账：
/// - 淘宝闪购：张正发茶餐厅（西青大学城店） 支出 ¥15.30（交易日=截图当日）
/// - 微信收款：微信收款 收入 ¥14.70（收款时间 2026-12-26 18:15:27）
/// 随后在统计页「每日消费日历」上轻点三类和日期单元格：支出日、收入日、零消费空白日，
/// 断言日期明细汇总与账单列表全部来自同一份 SwiftData 数据。
final class DailyCalendarV28UITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testCalendarTapOpensSameDayDetailsForExpenseIncomeAndEmptyDay() throws {
        let calendar = Calendar.current
        let now = Date()
        let todayComps = calendar.dateComponents([.year, .month, .day], from: now)
        guard todayComps.year == 2026, todayComps.month == 12, let todayDay = todayComps.day, todayDay != 26 else {
            throw XCTSkip("模拟器日期非 2026 年 12 月或恰为收款日 26 日，无法用同一月分离验证两笔真实截图")
        }

        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_V28"] = "1"
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_RESET"] = "1"
        app.launch()

        let statsTab = app.tabBars.buttons["统计"].firstMatch
        require(statsTab.waitForExistence(timeout: 40), "启动后未出现底部 Tab", app: app)
        statsTab.tap()

        // 每日消费日历位于统计页下方，LazyVGrid 单元格需要先滚动进入视口才会出现在辅助功能树
        var calendarReached = false
        for _ in 0..<16 {
            if app.buttons["calendar-day-\(todayDay)"].firstMatch.exists { calendarReached = true; break }
            drag(app, by: -220)
            usleep(250_000)
        }
        require(calendarReached, "统计页未显示每日消费日历单元格", app: app)

        // 等待两张真实截图完成 Vision OCR 并入库：当日日历格显示淘宝闪购支出 ¥15.30
        let todayCell = app.buttons["calendar-day-\(todayDay)"].firstMatch
        let seeded = (0..<30).contains { _ in
            if todayCell.exists && todayCell.label.contains("15.30") { return true }
            usleep(1_000_000)
            return false
        }
        require(seeded, "真实淘宝闪购截图 OCR 未入账：日历当日单元格为 \(todayCell.exists ? todayCell.label : "不存在")", app: app)

        // 一、轻点支出日：四位汇总 + 完整店铺名（含括号门店）
        require(bringIntoView(todayCell, in: app), "淘宝闪购当日日历格不可见", app: app)
        todayCell.tap()
        require(anyElement(app, label: "总支出 ¥15.30").waitForExistence(timeout: 10), "支出日详情缺少总支出 ¥15.30", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "支出日详情总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥-15.30").exists, "支出日详情净结余应为 ¥-15.30", app: app)
        require(anyElement(app, label: "交易笔数 1 笔").exists, "支出日详情交易笔数应为 1 笔", app: app)
        let title = app.staticTexts["drilldown-range-title"].firstMatch
        require(title.exists && title.label.contains("2026年12月\(todayDay)日"), "详情标题应为该自然日：\(title.label)", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "张正发茶餐厅（西青大学城店）")).firstMatch.exists,
                "支出日详情应显示完整店铺名", app: app)
        attachScreenshot(app, name: "v28-01-taobao-expense-day")
        app.buttons["完成"].firstMatch.tap()

        // 二、轻点微信收款日 12-26：收入 ¥14.70，支出 ¥0.00，不因「转账时间」误判支出
        let dec26Cell = app.buttons["calendar-day-26"].firstMatch
        require(bringIntoView(dec26Cell, in: app), "12月26日日历格不可见", app: app)
        require(dec26Cell.label.contains("¥0.00"), "12月26日无支出，日历热度标签应为 ¥0.00，实际 \(dec26Cell.label)", app: app)
        dec26Cell.tap()
        require(anyElement(app, label: "总收入 ¥14.70").waitForExistence(timeout: 10), "微信收款日详情缺少总收入 ¥14.70", app: app)
        require(anyElement(app, label: "总支出 ¥0.00").exists, "微信收款日详情总支出应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥14.70").exists, "微信收款日详情净结余应为 ¥14.70", app: app)
        require(anyElement(app, label: "交易笔数 1 笔").exists, "微信收款日详情交易笔数应为 1 笔", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "微信收款")).firstMatch.exists,
                "微信收款日详情应显示「微信收款」", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "18:15")).firstMatch.exists,
                "微信收款日详情时间应为 18:15:27", app: app)
        attachScreenshot(app, name: "v28-02-wechat-income-day")
        app.buttons["完成"].firstMatch.tap()

        // 三、空白日期同样可轻点（非 25、26、今日）
        let emptyDay = [20, 21, 22, 23].first { $0 != todayDay && $0 != 26 } ?? 20
        let emptyCell = app.buttons["calendar-day-\(emptyDay)"].firstMatch
        require(bringIntoView(emptyCell, in: app), "空白日期 \(emptyDay) 日历格不可见", app: app)
        emptyCell.tap()
        require(app.staticTexts["这一天还没有记账记录"].firstMatch.waitForExistence(timeout: 10),
                "空白日期应显示「这一天还没有记账记录」", app: app)
        require(anyElement(app, label: "总支出 ¥0.00").exists, "空白日期总支出应为 ¥0.00", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "空白日期总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥0.00").exists, "空白日期净结余应为 ¥0.00", app: app)
        require(anyElement(app, label: "交易笔数 0 笔").exists, "空白日期交易笔数应为 0 笔", app: app)
        attachScreenshot(app, name: "v28-03-empty-calendar-day")
    }

    // MARK: - Helpers

    private func anyElement(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 14) -> Bool {
        let screen = app.frame
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline && !element.exists { usleep(250_000) }
        for _ in 0..<maxSwipes {
            guard element.exists else {
                usleep(250_000)
                continue
            }
            let frame = element.frame
            if frame.width > 0, frame.height > 0,
               frame.minY >= screen.minY + 70, frame.maxY <= screen.maxY - 100 {
                return true
            }
            let delta: CGFloat = frame.midY < screen.midY ? 170 : -170
            drag(app, by: delta)
            usleep(300_000)
        }
        guard element.exists else { return false }
        let frame = element.frame
        return frame.width > 0 && frame.height > 0 && frame.maxY > screen.minY + 80 && frame.minY < screen.maxY - 100
    }

    /// 以屏幕中心附近为起点的小幅垂直拖动：正数内容下移（露出上方），负数内容上移（露出下方）。
    private func drag(_ app: XCUIApplication, by dy: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let end = start.withOffset(CGVector(dx: 0, dy: dy))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String, app: XCUIApplication,
                         file: StaticString = #filePath, line: UInt = #line) {
        if !condition() {
            attachScreenshot(app, name: "failure-screenshot-L\(line)")
            attachText(app.debugDescription, name: "failure-hierarchy-L\(line)")
            XCTFail(message, file: file, line: line)
        }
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
}
