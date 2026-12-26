import XCTest

/// 2.7.1 统计页面真实界面验证（iOS 26 模拟器）：
/// 用 `ENERGYLEDGER_UITEST_SEED_CAMPUS=1` + `ENERGYLEDGER_UITEST_SEED_RESET=1` 让 App 在启动时清空账单并把
/// Documents/campus_card_7.png（真实校园卡流水截图）走「Vision OCR → 校园卡逐笔解析 → 批量入账」写入数据库（7 笔）：
/// 12-25 09:32 -12.00、11:57 -2.00（合计 14.00）；12-24 08:27 -5.00、08:28 -0.80、08:29:10 -2.50、08:29:25 -2.50、23:32 -0.75（合计 11.55）。
/// 随后在真实界面上验证：
/// - 趋势柱通过「支出 / 收入」选项卡切换，一次只画一组柱、柱顶显示该指标金额（不并列双柱）；
/// - 日统计 24 小时柱 + 柱顶金额 + 点 09 时只看 09 时账单、点 11 时只看 11 时账单；
/// - 周统计 7 天柱 + 点周五只看 12-25（不是整周）、点周四只看 12-24；
/// - 月统计按自然周 5 根柱 + 点第4周只看 12/21–12/27 的 7 笔；
/// - 年统计 12 个月柱 + 点 12 月只看 2026-12 的 7 笔。
final class StatisticsV271UITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testStatisticsGranularityChartLabelsAndDrilldownForDayWeekMonthYear() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayComps = calendar.dateComponents([.year, .month, .day], from: today)
        guard todayComps.year == 2026, todayComps.month == 12, let todayDay = todayComps.day else {
            throw XCTSkip("模拟器日期 \(todayComps.year ?? 0)-\(todayComps.month ?? 0)-\(todayComps.day ?? 0) 不在 2026 年 12 月，无法用同一月验证日/周/月/年四档统计")
        }
        var dec25Comps = DateComponents()
        dec25Comps.calendar = calendar
        dec25Comps.timeZone = calendar.timeZone
        dec25Comps.year = 2026
        dec25Comps.month = 12
        dec25Comps.day = 25
        let dec25 = try XCTUnwrap(calendar.date(from: dec25Comps))

        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_CAMPUS"] = "1"
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_RESET"] = "1"
        app.launch()

        let statsTab = app.tabBars.buttons["统计"].firstMatch
        require(statsTab.waitForExistence(timeout: 40), "启动后未出现底部 Tab", app: app)
        statsTab.tap()

        // ---------- 一、日统计：24 小时柱，锚点移到 2026-12-25 ----------
        require(selectPeriod(app, "日"), "统计页找不到「日」周期切换按钮", app: app)
        let dayDelta = calendar.dateComponents([.day], from: dec25, to: today).day ?? 0
        if dayDelta > 0 {
            for _ in 0..<dayDelta { app.buttons["上一周期"].firstMatch.tap() }
        } else if dayDelta < 0 {
            for _ in 0..<(-dayDelta) { app.buttons["下一周期"].firstMatch.tap() }
        }
        let dayTitle = app.staticTexts["2026年12月25日"].firstMatch
        require(dayTitle.waitForExistence(timeout: 20), "日统计锚点未移动到 2026年12月25日", app: app)

        // 默认「支出」选项卡：09 时柱 ¥12.00（种子账单 09:32 -12.00）；同时等待种子 OCR 入库完成
        let hour9Expense = anyElement(app, label: "09时 支出 ¥12.00")
        require(bringIntoView(hour9Expense, in: app, maxSwipes: 12), "日统计 09 时柱顶缺少「¥12.00」金额标签", app: app)
        // 24 个小时桶全部存在（含零消费小时 ¥0.00 与两端 00时 / 23时），当前选项卡只渲染支出柱
        for label in ["00时 支出 ¥0.00", "11时 支出 ¥2.00", "15时 支出 ¥0.00", "23时 支出 ¥0.00"] {
            require(anyElement(app, label: label).exists, "日统计 24 小时支出柱缺少「\(label)」", app: app)
        }
        require(bringIntoView(anyElement(app, label: "23时 支出 ¥0.00"), in: app, maxSwipes: 6), "日统计 23 时柱不可见", app: app)
        attachScreenshot(app, name: "v271-01-day-24hour-expense-tab")

        // 切到「收入」选项卡：每个小时桶都显示收入金额（种子无收入，均为 ¥0.00），支出柱不再同时渲染
        require(selectMetric(app, "收入"), "趋势卡找不到「收入」选项卡", app: app)
        for label in ["00时 收入 ¥0.00", "09时 收入 ¥0.00", "11时 收入 ¥0.00", "23时 收入 ¥0.00"] {
            require(anyElement(app, label: label).exists, "日统计收入选项卡缺少「\(label)」", app: app)
        }
        require(!anyElement(app, label: "09时 支出 ¥12.00").exists, "收入选项卡不应同时显示支出柱标签", app: app)
        attachScreenshot(app, name: "v271-01b-day-income-tab")
        require(selectMetric(app, "支出"), "趋势卡找不到「支出」选项卡", app: app)
        require(bringIntoView(hour9Expense, in: app, maxSwipes: 6), "切回支出选项卡后 09 时柱不可见", app: app)

        // 点 09 时柱：只显示 09:00–09:59 的 1 笔（学一食堂一层10），不是当天全部
        require(bringIntoView(hour9Expense, in: app, maxSwipes: 4), "09 时柱滚动后不可见", app: app)
        hour9Expense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let hour9Header = app.staticTexts["2026年12月25日 09:00–09:59 · 收支详情"].firstMatch
        require(hour9Header.waitForExistence(timeout: 10), "轻点 09 时柱未打开该小时收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥12.00").exists, "09 时详情顶部总支出应为 ¥12.00", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "09 时详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥-12.00").exists, "09 时详情顶部净结余应为 ¥-12.00", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 1 笔账单")).firstMatch.exists,
                "09 时详情应显示 1 笔账单", app: app)
        require(app.staticTexts["学一食堂一层10"].firstMatch.exists, "09 时详情缺少 09:32 的 学一食堂一层10", app: app)
        attachScreenshot(app, name: "v271-02-day-09hour-drilldown")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(hour9Header, timeout: 8), "09 时详情页未关闭", app: app)

        // 点 11 时柱：只显示 11:00–11:59 的 1 笔（学一食堂二层15）
        let hour11Expense = anyElement(app, label: "11时 支出 ¥2.00")
        require(bringIntoView(hour11Expense, in: app, maxSwipes: 4), "11 时柱不可见", app: app)
        hour11Expense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let hour11Header = app.staticTexts["2026年12月25日 11:00–11:59 · 收支详情"].firstMatch
        require(hour11Header.waitForExistence(timeout: 10), "轻点 11 时柱未打开该小时收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥2.00").exists, "11 时详情顶部总支出应为 ¥2.00", app: app)
        require(app.staticTexts["学一食堂二层15"].firstMatch.exists, "11 时详情缺少 11:57 的 学一食堂二层15", app: app)
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(hour11Header, timeout: 8), "11 时详情页未关闭", app: app)

        // ---------- 二、周统计：周一至周日 7 天柱，锚点仍为 12-25（12/21–12/27） ----------
        require(selectPeriod(app, "周"), "统计页找不到「周」周期切换按钮", app: app)
        require(app.staticTexts["12月21日 - 12月27日"].firstMatch.waitForExistence(timeout: 15), "周统计区间不是 12月21日 - 12月27日", app: app)
        let friExpense = anyElement(app, label: "周五 支出 ¥14.00")
        require(bringIntoView(friExpense, in: app, maxSwipes: 12), "周统计周五柱顶缺少「¥14.00」金额标签", app: app)
        for label in ["周一 支出 ¥0.00", "周四 支出 ¥11.55", "周六 支出 ¥0.00", "周日 支出 ¥0.00"] {
            require(anyElement(app, label: label).exists, "周统计 7 天支出柱缺少「\(label)」", app: app)
        }
        attachScreenshot(app, name: "v271-03-week-7days-bar-amount-labels")

        // 切「收入」选项卡验证周维度同样只画单指标柱
        require(selectMetric(app, "收入"), "周统计找不到「收入」选项卡", app: app)
        for label in ["周一 收入 ¥0.00", "周四 收入 ¥0.00", "周五 收入 ¥0.00", "周日 收入 ¥0.00"] {
            require(anyElement(app, label: label).exists, "周统计收入选项卡缺少「\(label)」", app: app)
        }
        require(!anyElement(app, label: "周五 支出 ¥14.00").exists, "周统计收入选项卡不应同时显示支出柱", app: app)
        require(selectMetric(app, "支出"), "周统计找不到「支出」选项卡", app: app)
        require(bringIntoView(friExpense, in: app, maxSwipes: 6), "周统计切回支出后周五柱不可见", app: app)

        // 点周五柱：只显示 2026-12-25 当天 2 笔，绝不能显示整周
        require(bringIntoView(friExpense, in: app, maxSwipes: 4), "周五柱滚动后不可见", app: app)
        friExpense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let friHeader = app.staticTexts["2026年12月25日（星期五） · 收支详情"].firstMatch
        require(friHeader.waitForExistence(timeout: 10), "轻点周五柱未打开 2026年12月25日（星期五） 收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥14.00").exists, "周五详情顶部总支出应为 ¥14.00", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "周五详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥-14.00").exists, "周五详情顶部净结余应为 ¥-14.00", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 2 笔账单")).firstMatch.exists,
                "周五详情应只有 2 笔账单（不是整周 7 笔）", app: app)
        require(app.staticTexts["学一食堂二层15"].firstMatch.exists, "周五详情缺少 学一食堂二层15", app: app)
        require(app.staticTexts["学一食堂一层10"].firstMatch.exists, "周五详情缺少 学一食堂一层10", app: app)
        attachScreenshot(app, name: "v271-04-week-friday-drilldown")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(friHeader, timeout: 8), "周五详情页未关闭", app: app)

        // 点周四柱：只显示 2026-12-24 当天 5 笔
        let thuExpense = anyElement(app, label: "周四 支出 ¥11.55")
        require(bringIntoView(thuExpense, in: app, maxSwipes: 4), "周四柱不可见", app: app)
        thuExpense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let thuHeader = app.staticTexts["2026年12月24日（星期四） · 收支详情"].firstMatch
        require(thuHeader.waitForExistence(timeout: 10), "轻点周四柱未打开 2026年12月24日（星期四） 收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥11.55").exists, "周四详情顶部总支出应为 ¥11.55", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 5 笔账单")).firstMatch.exists,
                "周四详情应只有 5 笔账单", app: app)
        require(app.staticTexts["学一食堂一层13"].firstMatch.exists, "周四详情缺少 学一食堂一层13", app: app)
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(thuHeader, timeout: 8), "周四详情页未关闭", app: app)

        // ---------- 三、月统计：按自然周 5 根柱（跨月周裁切到 12 月） ----------
        require(selectPeriod(app, "月"), "统计页找不到「月」周期切换按钮", app: app)
        require(app.staticTexts["2026年12月"].firstMatch.waitForExistence(timeout: 15), "月统计区间不是 2026年12月", app: app)
        let week4Expense = anyElement(app, label: "第4周 支出 ¥25.55")
        require(bringIntoView(week4Expense, in: app, maxSwipes: 12), "月统计第4周柱顶缺少「¥25.55」金额标签", app: app)
        for label in ["第1周 支出 ¥0.00", "第2周 支出 ¥0.00", "第3周 支出 ¥0.00", "第5周 支出 ¥0.00"] {
            require(anyElement(app, label: label).exists, "月统计自然周支出柱缺少「\(label)」", app: app)
        }
        attachScreenshot(app, name: "v271-05-month-weekly-bar-amount-labels")
        require(selectMetric(app, "收入"), "月统计找不到「收入」选项卡", app: app)
        for label in ["第1周 收入 ¥0.00", "第4周 收入 ¥0.00", "第5周 收入 ¥0.00"] {
            require(anyElement(app, label: label).exists, "月统计收入选项卡缺少「\(label)」", app: app)
        }
        require(!anyElement(app, label: "第4周 支出 ¥25.55").exists, "月统计收入选项卡不应同时显示支出柱", app: app)
        require(selectMetric(app, "支出"), "月统计找不到「支出」选项卡", app: app)
        require(bringIntoView(week4Expense, in: app, maxSwipes: 6), "月统计切回支出后第4周柱不可见", app: app)

        // 点第4周柱：只显示 12/21–12/27 的 7 笔
        require(bringIntoView(week4Expense, in: app, maxSwipes: 4), "第4周柱滚动后不可见", app: app)
        week4Expense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let week4Header = app.staticTexts["2026年12月 第4周（12月21日 - 12月27日） · 收支详情"].firstMatch
        require(week4Header.waitForExistence(timeout: 10), "轻点第4周柱未打开该周收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥25.55").exists, "第4周详情顶部总支出应为 ¥25.55", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "第4周详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥-25.55").exists, "第4周详情顶部净结余应为 ¥-25.55", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 7 笔账单")).firstMatch.exists,
                "第4周详情应显示 7 笔账单", app: app)
        require(app.staticTexts["学一食堂二层15"].firstMatch.exists, "第4周详情缺少 学一食堂二层15", app: app)
        require(app.staticTexts["德士能公寓浴室"].firstMatch.exists, "第4周详情缺少 德士能公寓浴室", app: app)
        attachScreenshot(app, name: "v271-06-month-week4-drilldown")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(week4Header, timeout: 8), "第4周详情页未关闭", app: app)

        // ---------- 四、年统计：12 个月柱 ----------
        require(selectPeriod(app, "年"), "统计页找不到「年」周期切换按钮", app: app)
        require(app.staticTexts["2026年"].firstMatch.waitForExistence(timeout: 15), "年统计区间不是 2026年", app: app)
        let decExpense = anyElement(app, label: "12月 支出 ¥25.55")
        require(bringIntoView(decExpense, in: app, maxSwipes: 12), "年统计 12 月柱顶缺少「¥25.55」金额标签", app: app)
        for label in ["1月 支出 ¥0.00", "6月 支出 ¥0.00", "11月 支出 ¥0.00"] {
            require(anyElement(app, label: label).exists, "年统计 12 个月支出柱缺少「\(label)」", app: app)
        }
        attachScreenshot(app, name: "v271-07-year-12months-bar-amount-labels")
        require(selectMetric(app, "收入"), "年统计找不到「收入」选项卡", app: app)
        for label in ["1月 收入 ¥0.00", "6月 收入 ¥0.00", "12月 收入 ¥0.00"] {
            require(anyElement(app, label: label).exists, "年统计收入选项卡缺少「\(label)」", app: app)
        }
        require(!anyElement(app, label: "12月 支出 ¥25.55").exists, "年统计收入选项卡不应同时显示支出柱", app: app)
        require(selectMetric(app, "支出"), "年统计找不到「支出」选项卡", app: app)
        require(bringIntoView(decExpense, in: app, maxSwipes: 6), "年统计切回支出后 12 月柱不可见", app: app)

        // 点 12 月柱：只显示 2026-12 的 7 笔
        require(bringIntoView(decExpense, in: app, maxSwipes: 4), "12 月柱滚动后不可见", app: app)
        decExpense.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let decHeader = app.staticTexts["2026年12月 · 收支详情"].firstMatch
        require(decHeader.waitForExistence(timeout: 10), "轻点 12 月柱未打开 2026年12月 收支详情", app: app)
        require(anyElement(app, label: "总支出 ¥25.55").exists, "12 月详情顶部总支出应为 ¥25.55", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "12 月详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 ¥-25.55").exists, "12 月详情顶部净结余应为 ¥-25.55", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 7 笔账单")).firstMatch.exists,
                "12 月详情应显示 7 笔账单", app: app)
        require(app.staticTexts["学一食堂二层15"].firstMatch.exists, "12 月详情缺少 学一食堂二层15", app: app)
        attachScreenshot(app, name: "v271-08-year-december-drilldown")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(decHeader, timeout: 8), "12 月详情页未关闭", app: app)
    }

    // MARK: - 工具

    private func anyElement(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// 切到指定统计周期：先把页面滚回顶部，再点分段控件按钮。
    private func selectPeriod(_ app: XCUIApplication, _ title: String) -> Bool {
        let screen = app.frame
        for _ in 0..<10 {
            let seg = app.segmentedControls.buttons[title].firstMatch
            if seg.exists, seg.isHittable, seg.frame.minY > screen.minY + 60, seg.frame.maxY < screen.maxY - 80 {
                seg.tap()
                usleep(400_000)
                return true
            }
            let btn = app.buttons[title].firstMatch
            if btn.exists, btn.isHittable, btn.frame.minY > screen.minY + 60, btn.frame.maxY < screen.maxY - 80 {
                btn.tap()
                usleep(400_000)
                return true
            }
            app.swipeDown()
            usleep(300_000)
        }
        return false
    }

    /// 切换趋势柱的「支出 / 收入」选项卡：分段控件在图表卡片内，必要时双向小幅拖动使其可见。
    private func selectMetric(_ app: XCUIApplication, _ title: String) -> Bool {
        let button = app.segmentedControls.buttons[title].firstMatch
        let screen = app.frame
        for _ in 0..<12 {
            if button.exists, button.isHittable,
               button.frame.minY > screen.minY + 60, button.frame.maxY < screen.maxY - 80 {
                button.tap()
                usleep(400_000)
                return true
            }
            let delta: CGFloat = button.exists && button.frame.midY < screen.midY ? 170 : -170
            drag(app, by: delta)
            usleep(300_000)
        }
        return false
    }

    /// 把元素滚动到屏幕可见区域（避开顶部导航栏与底部 Tab 栏）。
    /// 双向小幅拖动：切换统计周期后内容高度变化会让滚动位置偏移，元素可能在屏幕上方或下方，
    /// 只朝一个方向滑动会把页面推到底部而错失目标。
    @discardableResult
    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 12) -> Bool {
        let screen = app.frame
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline && !element.exists { usleep(250_000) }
        for _ in 0..<maxSwipes {
            guard element.exists else {
                usleep(250_000)
                continue
            }
            let frame = element.frame
            if frame.width > 0, frame.height > 0 {
                if frame.minY >= screen.minY + 70 && frame.maxY <= screen.maxY - 100 { return true }
                let delta: CGFloat = frame.midY < screen.midY ? 170 : -170
                drag(app, by: delta)
            }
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

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            usleep(250_000)
        }
        return !element.exists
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
