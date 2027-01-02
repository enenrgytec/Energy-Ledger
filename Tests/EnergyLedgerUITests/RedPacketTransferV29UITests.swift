import XCTest

/// 2.9 真实界面验证（iOS 26 模拟器，日期无关，不依赖软键盘/搜索输入）：
/// 通过 ENERGYLEDGER_UITEST_SEED_V29=1 让 App 把 Documents/v29_fixtures 下两张用户真实截图走
/// 「Apple Vision OCR → 专用解析器 → 统一入账」写入 SwiftData（RESET=1 后库内仅这 2 笔），
/// 在账单列表同时断言两行：商户、金额、分类 + 方向副标题，且无「金额待补充」与「待核实」。
final class RedPacketTransferV29UITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testRealRedPacketAndLargeTransferShowAsPostedIncomeWithoutPendingAmount() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-setup_guide_shown", "YES"]
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_V29"] = "1"
        app.launchEnvironment["ENERGYLEDGER_UITEST_SEED_RESET"] = "1"
        app.launch()

        let billsTab = app.tabBars.buttons["账单"].firstMatch
        requireV29(billsTab.waitForExistence(timeout: 40), "启动后未出现账单 Tab", app: app)
        billsTab.tap()

        let redMerchant = app.staticTexts["计1王振"].firstMatch
        let transferMerchant = app.staticTexts["微信收款"].firstMatch

        // 等待两张真实截图完成 Vision OCR 并自动入库（账单列表实时刷新）
        let ready = waitUntil(timeout: 90) {
            redMerchant.exists && transferMerchant.exists
                && self.amountExists(app, containing: "0.86")
                && self.amountExists(app, containing: "520.00")
        }
        requireV29(ready, "两张真实截图未完成 OCR 自动入账（计1王振 0.86 / 微信收款 520.00）", app: app)

        // 红包行：红包收入 · HH:mm · 收入；不能取列表金额或误判支出
        requireV29(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "红包收入", "· 收入")
        ).firstMatch.exists, "红包账单应显示「红包收入」与「收入」方向", app: app)

        // 大额转账行：转账收入 · 09:24 · 收入（09:24 来自收款时间 09:24:10）
        requireV29(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "转账收入", "09:24")
        ).firstMatch.exists, "大额转账账单应显示「转账收入」与收款时间 09:24", app: app)

        // 有效金额必须直接入账：无金额待补充、无待核实角标
        requireV29(app.staticTexts.matching(NSPredicate(format: "label == %@", "金额待补充")).count == 0, "明确金额不得显示金额待补充", app: app)
        requireV29(app.staticTexts.matching(NSPredicate(format: "label == %@", "待核实")).count == 0, "金额有效交易不得进入待核实", app: app)

        attachV29(app, name: "v29-01-redpacket-and-transfer-income-ledger")
    }

    // MARK: - Helpers

    private func amountExists(_ app: XCUIApplication, containing digits: String) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", digits)).firstMatch.exists
    }

    private func waitUntil(timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            usleep(500_000)
        }
        return predicate()
    }

    private func attachV29(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func requireV29(_ condition: Bool, _ message: String, app: XCUIApplication) {
        if condition { return }
        let tree = String(app.debugDescription.prefix(6000))
        let attachment = XCTAttachment(string: tree)
        attachment.name = "v29-failure-hierarchy"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail("\(message)\n层级：\(tree)")
    }
}
