import XCTest

/// 2.7 真实界面回归（iOS 26 模拟器）。
///
/// 第一个测试通过 `ENERGYLEDGER_UITEST_SEED_CAMPUS=1` 让 App 在启动时把 Documents/campus_card_7.png
/// （真实校园卡流水截图）走与相册导入完全相同的「Vision OCR → 校园卡逐笔解析 → 批量入账」链路写入 SwiftData，
/// 再在真实界面上验证：账单页 7 笔与两日分组收支、首页 7 根柱顶金额、轻点柱形后的当日收支详情汇总、
/// 统计页分类下钻顶部三指标与账单列表。
/// 第二个测试验证「相册导入」页的四类内容入口与手动指定「校园卡流水识别」。
final class BookkeepingV27UITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: - 1. 校园卡七笔 → 账单页 / 首页柱顶金额 / 统计下钻汇总

    func testCampusCardSeededBillsShowInLedgerHomeTrendLabelsAndStatisticsSummary() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayComps = calendar.dateComponents([.year, .month, .day], from: today)
        guard todayComps.year == 2026, todayComps.month == 12, (24...30).contains(todayComps.day ?? 0) else {
            throw XCTSkip("模拟器当前日期 \(todayComps.year ?? 0)-\(todayComps.month ?? 0)-\(todayComps.day ?? 0) 不在 2026-12-24…30 内，无法用近 7 日窗口覆盖校园卡账单日")
        }

        // 真实截图中的 7 笔：12-25 两笔合计 ¥14.00，12-24 五笔合计 ¥11.55
        let seedAmounts: [(month: Int, day: Int, amount: Decimal)] = [
            (12, 24, Decimal(string: "11.55")!),
            (12, 25, Decimal(string: "14.00")!)
        ]
        var expectedDays: [(label: String, amount: Decimal, date: Date)] = []
        for offset in 0..<7 {
            let day = calendar.date(byAdding: .day, value: offset - 6, to: today) ?? today
            let comps = calendar.dateComponents([.month, .day], from: day)
            let label = "\(comps.month ?? 0)/\(comps.day ?? 0)"
            let amount = seedAmounts.first { $0.month == comps.month && $0.day == comps.day }?.amount ?? Decimal(0)
            expectedDays.append((label: label, amount: amount, date: day))
        }
        guard let target = expectedDays.last(where: { $0.amount > 0 }) else {
            throw XCTSkip("近 7 日窗口未包含 2026-12-24/25 的校园卡账单")
        }
        let targetComps = calendar.dateComponents([.year, .month, .day], from: target.date)
        let targetTitle = "\(targetComps.year ?? 2026)年\(targetComps.month ?? 12)月\(targetComps.day ?? 25)日 账单"
        let targetMerchant = (targetComps.day == 25) ? "学一食堂二层15" : "德士能公寓浴室"

        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_CAMPUS"] = "1"
        app.launch()

        // ---------- 账单页：真实写入数据库的 7 笔 ----------
        let billsTab = app.tabBars.buttons["账单"].firstMatch
        require(billsTab.waitForExistence(timeout: 40), "启动后未出现底部 Tab", app: app)
        billsTab.tap()

        let firstMerchant = app.staticTexts["学一食堂二层15"].firstMatch
        require(firstMerchant.waitForExistence(timeout: 60), "校园卡 7 笔未写入数据库并显示在账单页", app: app)
        attachScreenshot(app, name: "v27-01-ledger-campus-card-list")

        // 日期分组标题：左侧日期星期 + 右侧收入（绿）/支出（红）
        require(app.staticTexts["12月25日 星期五"].firstMatch.exists, "账单页缺少「12月25日 星期五」日期分组标题", app: app)
        require(anyElement(app, label: "当日收入 ¥0.00，支出 ¥14.00").exists, "12月25日分组右侧收支汇总不是「收入 ¥0.00 / 支出 ¥14.00」", app: app)
        require(app.staticTexts["学一食堂一层10"].firstMatch.exists, "账单页缺少 学一食堂一层10", app: app)

        let dec24Header = app.staticTexts["12月24日 星期四"].firstMatch
        require(bringIntoView(dec24Header, in: app), "账单页缺少「12月24日 星期四」日期分组标题", app: app)
        require(anyElement(app, label: "当日收入 ¥0.00，支出 ¥11.55").exists, "12月24日分组右侧收支汇总不是「收入 ¥0.00 / 支出 ¥11.55」", app: app)
        for merchant in ["德士能公寓浴室", "学一食堂一层5", "学一食堂一层3", "学一食堂一层26", "学一食堂一层13"] {
            require(bringIntoView(app.staticTexts[merchant].firstMatch, in: app), "账单页缺少商户「\(merchant)」", app: app)
        }
        attachScreenshot(app, name: "v27-02-ledger-campus-card-7-rows")

        // ---------- 首页：7 根柱顶金额（含零消费 ¥0.00） ----------
        app.tabBars.buttons["首页"].firstMatch.tap()
        let trendTitle = app.staticTexts["近 7 日消费趋势"].firstMatch
        require(bringIntoView(trendTitle, in: app, maxSwipes: 8), "首页找不到「近 7 日消费趋势」卡片", app: app)
        for point in expectedDays {
            let expectedLabel = "\(point.label) 支出 \(money(point.amount))"
            let barLabel = anyElement(app, label: expectedLabel)
            let found = bringIntoView(barLabel, in: app, maxSwipes: 4)
            require(found, "首页柱状图缺少柱顶金额标签「\(expectedLabel)」", app: app)
        }
        attachScreenshot(app, name: "v27-03-home-seven-day-bar-amount-labels")

        // ---------- 首页轻点柱形 → 当日收支详情（顶部三指标 + 全部账单） ----------
        let targetBar = anyElement(app, label: "\(target.label) 支出 \(money(target.amount))")
        require(targetBar.exists, "找不到目标柱顶金额标签 \(target.label)", app: app)
        targetBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let drillHeader = app.staticTexts["\(targetTitle) · 收支详情"].firstMatch
        require(drillHeader.waitForExistence(timeout: 10), "轻点柱形后未打开当日收支详情", app: app)
        require(anyElement(app, label: "总支出 \(money(target.amount))").exists, "当日详情顶部总支出应为 \(money(target.amount))", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "当日详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 \(money(-target.amount))").exists, "当日详情顶部净结余应为 \(money(-target.amount))", app: app)
        require(app.staticTexts[targetMerchant].firstMatch.waitForExistence(timeout: 5), "当日详情列表缺少账单「\(targetMerchant)」", app: app)
        attachScreenshot(app, name: "v27-04-home-trend-drilldown-summary")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(drillHeader, timeout: 8), "当日详情页未关闭", app: app)

        // ---------- 统计页：轻点分类 → 顶部总支出/总收入/净结余 + 该分类全部账单 ----------
        app.tabBars.buttons["统计"].firstMatch.tap()
        let categoryTitle = app.staticTexts["消费类别占比"].firstMatch
        require(bringIntoView(categoryTitle, in: app, maxSwipes: 8), "统计页找不到「消费类别占比」卡片", app: app)
        require(app.staticTexts["轻点分类查看账单"].firstMatch.exists, "统计页分类卡片缺少「轻点分类查看账单」提示", app: app)

        let foodRowByChild = app.buttons.containing(NSPredicate(format: "label == %@", "餐饮美食")).firstMatch
        let foodRowByLabel = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "餐饮美食")).firstMatch
        let foodRow = foodRowByChild.exists ? foodRowByChild : foodRowByLabel
        require(bringIntoView(foodRow, in: app, maxSwipes: 8), "统计页找不到「餐饮美食」分类行按钮", app: app)
        foodRow.tap()

        let monthTitle = "\(todayComps.year ?? 2026)年\(todayComps.month ?? 12)月"
        let statsHeader = app.staticTexts["餐饮美食 · \(monthTitle) · 收支详情"].firstMatch
        require(statsHeader.waitForExistence(timeout: 10), "轻点分类后未打开「餐饮美食 · \(monthTitle)」收支详情", app: app)
        // 餐饮美食 12 月 6 笔：2.00 + 12.00 + 2.50 + 2.50 + 0.80 + 5.00 = 24.80
        let foodExpense = Decimal(string: "24.80")!
        require(anyElement(app, label: "总支出 \(money(foodExpense))").exists, "分类详情顶部总支出应为 \(money(foodExpense))", app: app)
        require(anyElement(app, label: "总收入 ¥0.00").exists, "分类详情顶部总收入应为 ¥0.00", app: app)
        require(anyElement(app, label: "净结余 \(money(-foodExpense))").exists, "分类详情顶部净结余应为 \(money(-foodExpense))", app: app)
        require(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "共 6 笔账单")).firstMatch.exists, "分类详情未显示 6 笔账单", app: app)
        require(app.staticTexts["学一食堂二层15"].firstMatch.exists, "分类详情列表缺少 学一食堂二层15", app: app)
        attachScreenshot(app, name: "v27-05-statistics-category-drilldown-summary")
        app.buttons["完成"].firstMatch.tap()
        require(waitForDisappearance(statsHeader, timeout: 8), "分类详情页未关闭", app: app)
    }

    // MARK: - 2. 相册导入：四类内容入口 + 手动指定校园卡流水识别

    func testPhotoImportOffersCampusCardRecognitionTarget() {
        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launch()

        let billsTab = app.tabBars.buttons["账单"].firstMatch
        require(billsTab.waitForExistence(timeout: 40), "启动后未出现底部 Tab", app: app)
        billsTab.tap()

        let albumButton = app.buttons["相册导入"].firstMatch
        require(albumButton.waitForExistence(timeout: 20), "账单页找不到「相册导入」按钮", app: app)
        albumButton.tap()
        require(app.navigationBars["相册导入"].firstMatch.waitForExistence(timeout: 10), "未打开相册导入页面", app: app)

        // 四种内容类型 + 自动识别：必须全部在屏幕内可点击，不能被横向滚动藏在屏幕外
        for title in ["自动识别", "校园卡流水识别", "普通支付截图", "外卖订单", "普通消费小票"] {
            let chip = app.buttons[title].firstMatch
            require(chip.waitForExistence(timeout: 5), "识别类型入口缺少「\(title)」", app: app)
            require(chip.frame.minX >= app.frame.minX - 0.5 && chip.frame.maxX <= app.frame.maxX + 0.5,
                    "识别类型入口「\(title)」超出屏幕边界，用户看不到（frame=\(chip.frame)，screen=\(app.frame)）", app: app)
            require(chip.isHittable, "识别类型入口「\(title)」在屏幕内但不可点击", app: app)
        }
        require(app.buttons["从相册选择图片（最多 10 张）"].firstMatch.exists, "相册导入页缺少选择图片按钮", app: app)

        // 手动指定「校园卡流水识别」
        let campusOption = app.buttons["校园卡流水识别"].firstMatch
        campusOption.tap()
        let hint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "校园卡流水识别：一张截图可包含多笔交易")).firstMatch
        require(hint.waitForExistence(timeout: 5), "手动指定校园卡流水识别后提示文案未切换", app: app)
        attachScreenshot(app, name: "v27-06-photo-import-campus-card-target-selected")

        app.buttons["关闭"].firstMatch.tap()
        require(waitForDisappearance(hint, timeout: 6), "相册导入页未关闭", app: app)
    }

    // MARK: - 工具

    private func money(_ value: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let number = NSDecimalNumber(decimal: value)
        let text = formatter.string(from: number) ?? "0.00"
        return "¥" + text
    }

    private func anyElement(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// 把元素滚动到屏幕可见区域（避开顶部导航栏与底部 Tab 栏）。列表懒加载时先滚到元素出现，再看 frame。
    @discardableResult
    private func bringIntoView(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) -> Bool {
        let screen = app.frame
        for _ in 0..<maxSwipes {
            if element.exists {
                let frame = element.frame
                if frame.width > 0, frame.height > 0,
                   frame.minY > screen.minY + 60, frame.maxY < screen.maxY - 90 {
                    return true
                }
            }
            app.swipeUp()
            usleep(350_000)
        }
        guard element.exists else { return false }
        let frame = element.frame
        return frame.width > 0 && frame.height > 0 && frame.maxY > screen.minY + 80 && frame.minY < screen.maxY - 100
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
