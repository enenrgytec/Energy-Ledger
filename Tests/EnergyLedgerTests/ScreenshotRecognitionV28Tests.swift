import XCTest
import SwiftData
import Foundation
@testable import EnergyLedger

/// 2.8 专项：使用用户提供的两张真实截图走真实 Vision OCR → 专用解析器 → 统一入账 / 统一财务计算 / 日历详情。
/// 禁止以模拟文字代替真实图片 OCR；下方结构化文本仅用于补充验证方向优先级与日期边界。
final class ScreenshotRecognitionV28Tests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        let bundleURL = Bundle(for: ScreenshotRecognitionV28Tests.self).resourceURL?
            .appendingPathComponent("Fixtures/\(name)")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        let url = [bundleURL, sourceURL].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
        guard let url else {
            XCTFail("缺少真实截图样本 \(name)")
            throw XCTSkip("缺少真实截图样本 \(name)")
        }
        return try Data(contentsOf: url)
    }

    private func dateComponents(_ date: Date) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }

    // MARK: - 真实截图一：淘宝闪购

    func testTaobaoFlashRealScreenshotRecognizesStoreAndActualPayment() async throws {
        let data = try fixtureData("taobao_flash_order.png")
        let lines = try await OCRService.recognize(imageData: data)
        XCTAssertFalse(lines.isEmpty, "淘宝闪购真实截图 Vision OCR 无输出")
        let dump = lines.map(\.text).joined(separator: " | ")

        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: lines), .taobaoFlashOrder, "页面类型应为淘宝闪购；\(dump)")
        let parsed = TransactionParser.parse(lines: lines)
        XCTAssertEqual(parsed.amount, Decimal(string: "15.30"), "必须取「实付 ¥15.3」；\(dump)")
        XCTAssertEqual(parsed.direction, .expense, "淘宝闪购为消费订单；\(dump)")
        XCTAssertEqual(parsed.type, .expense)
        XCTAssertEqual(parsed.merchant, "张正发茶餐厅（西青大学城店）", "必须完整保留门店括号位置；\(dump)")
        XCTAssertEqual(parsed.platform, "淘宝闪购", "\(dump)")
        XCTAssertEqual(parsed.status, .posted, "\(dump)")
        XCTAssertTrue(parsed.autoPostable, "有效实付金额必须直接入账；\(dump)")
        for forbidden in ["复制", "联系商家", "再买一单", "订单已送达", "订单信息", "价格明细", "多单挑战", "评价"] {
            XCTAssertFalse((parsed.merchant ?? "").contains(forbidden), "商户不得含 \(forbidden)；\(dump)")
        }
        let result = ScreenshotRecognitionService.recognize(lines: lines, imageData: data)
        XCTAssertEqual(result.draft.sourceLabel, "淘宝闪购截图")
        XCTAssertEqual(result.draft.categoryHint, "餐饮美食")
        XCTAssertEqual(result.draft.amount, Decimal(string: "15.30"))
        XCTAssertEqual(result.draft.type, .expense)

        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        let saved = try ImageTransactionRecognitionService.recognizeAndSave(
            lines: lines, imageData: data, now: Date(), context: context
        )
        guard case .posted(let tx) = saved.outcome else {
            XCTFail("淘宝闪购识别后应直接入账，实际 \(saved.outcome.summary)；\(dump)")
            return
        }
        XCTAssertEqual(tx.amount, Decimal(string: "15.30"))
        XCTAssertEqual(tx.type, .expense)
        XCTAssertEqual(tx.merchant, "张正发茶餐厅（西青大学城店）")
        XCTAssertEqual(tx.source, "淘宝闪购截图")
        XCTAssertEqual(tx.platform, "淘宝闪购")
        let categories = CategoryRepository.fetchAll(in: context)
        XCTAssertEqual(categories.first { $0.id == tx.categoryID }?.name, "餐饮美食")
        let summary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: [tx], in: Date.distantPast...Date.distantFuture, calendar: .current
        )
        XCTAssertEqual(summary.totalExpense, Decimal(string: "15.30"))
        XCTAssertEqual(summary.totalIncome, 0)
        XCTAssertEqual(FinanceCalculationService.budgetExpenseNet(in: Date.distantPast...Date.distantFuture, transactions: [tx]), Decimal(string: "15.30"))
    }

    // MARK: - 真实截图二：微信收款

    func testWeChatReceiptRealScreenshotRecognizesIncomeAndReceiptTime() async throws {
        let data = try fixtureData("wechat_receipt.png")
        let lines = try await OCRService.recognize(imageData: data)
        XCTAssertFalse(lines.isEmpty, "微信收款真实截图 Vision OCR 无输出")
        let dump = lines.map(\.text).joined(separator: " | ")

        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: lines), .weChatTransferReceipt, "2.9 起含转账/收款时间的微信收款页归入转账收款解析器；\(dump)")
        let parsed = TransactionParser.parse(lines: lines)
        XCTAssertEqual(parsed.amount, Decimal(string: "14.70"), "主金额应为 ¥14.70，不得取零钱余额；\(dump)")
        XCTAssertEqual(parsed.direction, .income, "「你已收款，资金已存入零钱」必须判为收入；\(dump)")
        XCTAssertEqual(parsed.type, .income)
        XCTAssertEqual(parsed.merchant, "微信收款", "对方未知，不编造姓名；\(dump)")
        XCTAssertEqual(parsed.platform, "微信", "\(dump)")
        XCTAssertEqual(parsed.paymentMethod, "微信零钱", "\(dump)")
        XCTAssertEqual(parsed.status, .posted)
        XCTAssertTrue(parsed.autoPostable, "有效金额必须直接入账；\(dump)")
        guard let date = parsed.transactionDate else {
            XCTFail("应识别收款时间 2026-12-26 18:15:27；\(dump)")
            return
        }
        let comps = dateComponents(date)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 26)
        XCTAssertEqual(comps.hour, 18)
        XCTAssertEqual(comps.minute, 15)
        XCTAssertEqual(comps.second, 27, "必须取收款时间 18:15:27 而不是转账时间 18:15:21；\(dump)")

        let result = ScreenshotRecognitionService.recognize(lines: lines, imageData: data)
        XCTAssertEqual(result.draft.sourceLabel, "微信收款截图")
        XCTAssertEqual(result.draft.categoryHint, "转账收入", "2.9 起转账收款统一输出「转账收入」（2.8 允许 资金往来/转账收入）")
        XCTAssertEqual(result.draft.type, .income)
        XCTAssertEqual(result.draft.includeInBudget, false)

        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        let saved = try ImageTransactionRecognitionService.recognizeAndSave(
            lines: lines, imageData: data, now: Date(), context: context
        )
        guard case .posted(let tx) = saved.outcome else {
            XCTFail("微信收款应直接入账，实际 \(saved.outcome.summary)；\(dump)")
            return
        }
        XCTAssertEqual(tx.amount, Decimal(string: "14.70"))
        XCTAssertEqual(tx.type, .income)
        XCTAssertEqual(tx.source, "微信收款截图")
        XCTAssertEqual(tx.paymentMethod, "微信零钱")
        XCTAssertEqual(tx.includeInBudget, false)
        let categories = CategoryRepository.fetchAll(in: context)
        let categoryName = categories.first { $0.id == tx.categoryID }?.name
        XCTAssertTrue(categoryName == "转账收入" || categoryName == "资金往来", "收入不得落入支出分类，实际 \(categoryName ?? "nil")")
        let summary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: [tx], in: Date.distantPast...Date.distantFuture, calendar: .current
        )
        XCTAssertEqual(summary.totalIncome, Decimal(string: "14.70"))
        XCTAssertEqual(summary.totalExpense, 0)
        XCTAssertEqual(FinanceCalculationService.budgetExpenseNet(in: Date.distantPast...Date.distantFuture, transactions: [tx]), 0)
    }

    // MARK: - 两笔真实交易统一进入财务与日历

    @MainActor
    func testBothRealScreenshotsFeedUnifiedFinanceAndDailyCalendar() async throws {
        let taobaoData = try fixtureData("taobao_flash_order.png")
        let wechatData = try fixtureData("wechat_receipt.png")
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)

        let now = Date()
        let taobao = try await ScreenshotRecognitionService.recognizeAndSave(imageData: taobaoData, now: now, context: context)
        let wechat = try await ScreenshotRecognitionService.recognizeAndSave(imageData: wechatData, now: now, context: context)
        guard case .posted = taobao.outcome, case .posted = wechat.outcome else {
            XCTFail("两张真实截图均应自动入账")
            return
        }
        let all = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(all.count, 2)
        let rangeSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: all, in: Date.distantPast...Date.distantFuture, calendar: .current
        )
        XCTAssertEqual(rangeSummary.totalExpense, Decimal(string: "15.30"))
        XCTAssertEqual(rangeSummary.totalIncome, Decimal(string: "14.70"))
        XCTAssertEqual(rangeSummary.net, Decimal(string: "-0.60"))

        let vm = StatisticsViewModel()
        vm.bind(context)
        let calendar = Calendar.current
        let taobaoDay = calendar.startOfDay(for: now)
        let wechatDay = calendar.startOfDay(for: wechat.result.parsed.transactionDate!)
        let daily = FinanceCalculationService.dailyTotals(transactions: all, calendar: calendar)
        XCTAssertEqual(daily[taobaoDay]?.expense, Decimal(string: "15.30"))
        XCTAssertEqual(daily[wechatDay]?.income, Decimal(string: "14.70"))

        vm.select(day: taobaoDay, calendar: calendar)
        XCTAssertEqual(vm.drilldownTransactions.count, 1)
        XCTAssertEqual(vm.drilldownTransactions.first?.merchant, "张正发茶餐厅（西青大学城店）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "15.30"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownTitle, StatisticsService.dayDetailTitle(for: taobaoDay, calendar: calendar))

        vm.select(day: wechatDay, calendar: calendar)
        XCTAssertEqual(vm.drilldownTransactions.count, 1)
        XCTAssertEqual(vm.drilldownTransactions.first?.merchant, "微信收款")
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "14.70"))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
    }

    // MARK: - 统一方向优先级（结构化补充验证）

    func testExplicitIncomeSemanticsBeatTransferAndBalanceKeywords() {
        let lines = [
            TestFixtures.line("你已收款，资金已存入零钱", y: 0.75, height: 0.025),
            TestFixtures.line("¥14.70", y: 0.68, height: 0.055),
            TestFixtures.line("零钱余额", y: 0.60, height: 0.018),
            TestFixtures.line("转账时间 2026年12月26日 18:15:21", y: 0.52, height: 0.018),
            TestFixtures.line("收款时间 2026年12月26日 18:15:27", y: 0.47, height: 0.018)
        ]
        let result = TransactionDirectionClassifier.classify(lines: lines, status: .posted)
        XCTAssertEqual(result.direction, .income, "明确收入语义优先于转账时间/零钱")
        XCTAssertFalse(result.evidence.isEmpty)
        let parsed = WeChatReceiptParser.parse(lines: lines)
        XCTAssertEqual(parsed.amount, Decimal(string: "14.70"))
        XCTAssertEqual(parsed.direction, .income)
        let comps = dateComponents(parsed.transactionDate!)
        XCTAssertEqual(comps.second, 27)

        // 真实深色收款页 Vision OCR 会把 ¥ 误识别成「·」，仍须读到 14.70
        let misreadSymbolLines = [
            TestFixtures.line("你已收款，资金已存入零钱", y: 0.75, height: 0.025),
            TestFixtures.line("·14.70", y: 0.68, height: 0.055),
            TestFixtures.line("零钱余额", y: 0.60, height: 0.018),
            TestFixtures.line("转账时间", y: 0.52, height: 0.018),
            TestFixtures.line("2026年12月26日 18:15:21", y: 0.52, height: 0.018),
            TestFixtures.line("收款时间", y: 0.47, height: 0.018),
            TestFixtures.line("2026年12月26日 18:15:27", y: 0.47, height: 0.018)
        ]
        let misread = WeChatReceiptParser.parse(lines: misreadSymbolLines)
        XCTAssertEqual(misread.amount, Decimal(string: "14.70"), "¥ 被 OCR 成「·」时仍须识别主金额")
        XCTAssertEqual(dateComponents(misread.transactionDate!).second, 27, "标签与日期分列时仍须取收款时间")

        let expenseLines = [
            TestFixtures.line("你已付款", y: 0.80, height: 0.025),
            TestFixtures.line("付款金额 ¥18.50", y: 0.68, height: 0.040)
        ]
        XCTAssertEqual(TransactionDirectionClassifier.classify(lines: expenseLines, status: .posted).direction, .expense)
    }

    // MARK: - 日历自然日边界与空白日期

    @MainActor
    func testCalendarDaySelectionUsesLocalNaturalDayAndEmptyDay() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        let calendar = TestFixtures.fixedCalendar
        func date(_ day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
            var comps = DateComponents()
            comps.calendar = calendar
            comps.timeZone = calendar.timeZone
            comps.year = 2026
            comps.month = 12
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            comps.second = second
            return calendar.date(from: comps)!
        }
        let tx1 = Transaction(amount: Decimal(string: "2.00")!, type: .expense, merchant: "学一食堂二层15", transactionDate: date(25, hour: 0, minute: 0), status: .posted, isVerified: true, hasAmount: true)
        let tx2 = Transaction(amount: Decimal(string: "12.90")!, type: .expense, merchant: "美团外卖", transactionDate: date(25, hour: 23, minute: 59, second: 59), status: .posted, isVerified: true, hasAmount: true)
        let tx3 = Transaction(amount: Decimal(string: "100.00")!, type: .income, merchant: "生活费", transactionDate: date(26, hour: 0, minute: 0), status: .posted, isVerified: true, hasAmount: true, includeInBudget: false)
        context.insert(tx1); context.insert(tx2); context.insert(tx3)
        try context.save()

        let vm = StatisticsViewModel()
        vm.bind(context)

        vm.select(day: date(25, hour: 14, minute: 0), calendar: calendar)
        XCTAssertEqual(vm.drilldownTransactions.count, 2, "自然日包含 00:00:00 与 23:59:59，不含次日 00:00:00")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "14.90"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月25日 星期五")

        vm.select(day: date(20, hour: 9, minute: 0), calendar: calendar)
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, 0)
        XCTAssertEqual(vm.drilldownEmptyTitle, "这一天还没有记账记录")
        XCTAssertEqual(vm.drilldownTitle, "2026年12月20日 星期日")
    }
}
