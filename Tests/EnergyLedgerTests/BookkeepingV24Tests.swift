import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.4：首页近 7 日趋势（强制 7 个自然日 + 统一财务口径 + 跨月/跨年/闰年 + 单击下钻 + 各种入账后刷新）、
/// 账单页日期分组标题的当日收支（替代已删除的顶部大卡片）与统一财务口径一致性。
final class BookkeepingV24Tests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    // MARK: - 夹具

    private func d(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return calendar.date(from: comps)!
    }

    private func ln(_ text: String, midY: CGFloat, x: CGFloat = 0.1, width: CGFloat = 0.5,
                    height: CGFloat = 0.03, confidence: Float = 0.96) -> OCRLine {
        OCRLine(text: text, confidence: confidence,
                boundingBox: CGRect(x: x, y: midY - height / 2, width: width, height: height))
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func tx(
        _ amount: String,
        _ type: TransactionType = .expense,
        merchant: String = "测试商户",
        at date: Date,
        status: TransactionStatus = .posted,
        hasAmount: Bool = true,
        includeInIncomeExpense: Bool? = nil,
        includeInBudget: Bool? = nil,
        verification: VerificationStatus? = nil,
        related: UUID? = nil
    ) -> Transaction {
        Transaction(
            amount: Decimal(string: amount)!,
            type: type,
            merchant: merchant,
            transactionDate: date,
            status: status,
            isVerified: true,
            hasAmount: hasAmount,
            relatedTransactionID: related,
            verificationStatus: verification,
            includeInIncomeExpense: includeInIncomeExpense,
            includeInBudget: includeInBudget
        )
    }

    private func spendings(_ points: [ChartPoint]) -> [Double] {
        points.map(\.expense)
    }

    private func assertSpendings(_ points: [ChartPoint], _ expected: [Double], _ message: String = "",
                                 accuracy: Double = 0.0001,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let prefix = message.isEmpty ? "" : "\(message)："
        XCTAssertEqual(points.count, expected.count, "\(prefix)数据点数量", file: file, line: line)
        for (index, value) in expected.enumerated() where index < points.count {
            XCTAssertEqual(points[index].expense, value, accuracy: accuracy, "\(prefix)第 \(index) 天支出", file: file, line: line)
        }
    }

    private func fixtureData(_ name: String) throws -> Data {
        let fileName = "\(name).xlsx"
        let bundleURL = Bundle(for: BookkeepingV24Tests.self).resourceURL?
            .appendingPathComponent("Fixtures/xlsx/\(fileName)")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/xlsx/\(fileName)")
        let url = [bundleURL, sourceURL].compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard let url else { throw XCTSkip("缺少 XLSX 夹具 \(fileName)，请运行 Tools/generate_xlsx_fixtures.py") }
        return try Data(contentsOf: url)
    }

    private func expectLedgerChange(_ body: () throws -> Void) rethrows {
        let exp = expectation(description: "ledgerTransactionsDidChange")
        let token = NotificationCenter.default.addObserver(forName: .ledgerTransactionsDidChange, object: nil, queue: nil) { _ in
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try body()
        wait(for: [exp], timeout: 2)
    }

    // MARK: - 区间：7 个自然日 [今天-6 天 00:00, 明天 00:00)

    func testSevenDayIntervalIsSevenNaturalDaysEndingToday() {
        let end = d(2026, 12, 25, 18, 30)
        let interval = FinanceCalculationService.sevenDayInterval(endingOn: end, calendar: calendar)
        XCTAssertEqual(interval.start, d(2026, 12, 19, 0, 0, 0))
        XCTAssertEqual(interval.end, d(2026, 12, 26, 0, 0, 0))
        XCTAssertEqual(interval.duration, 7 * 86_400, accuracy: 0.5)

        // 半开区间 `[start, end)` 经统一 closedRange 转换后：恰好在 00:00 的账单归属当天；次日 00:00 不属于本区间
        // （注意 DateInterval.contains 是闭区间语义，会包含 end，不能用它验证半开边界）
        let start = Transaction(amount: 1, type: .expense, merchant: "零点", transactionDate: d(2026, 12, 19, 0, 0, 0))
        let nextMidnight = Transaction(amount: 99, type: .expense, merchant: "次日零点", transactionDate: d(2026, 12, 26, 0, 0, 0))
        let lastInstant = Transaction(amount: 5, type: .expense, merchant: "当日晚", transactionDate: d(2026, 12, 25, 23, 59, 59))
        let window = FinanceCalculationService.closedRange(interval)
        XCTAssertTrue(window.contains(start.transactionDate))
        XCTAssertTrue(window.contains(lastInstant.transactionDate))
        XCTAssertFalse(window.contains(nextMidnight.transactionDate))
        // 与 StatisticsService 的实际筛选口径一致：次日 00:00 不计入本日/本窗口
        let counted = [start, nextMidnight, lastInstant].filter { window.contains($0.transactionDate) }
        XCTAssertEqual(counted.map(\.merchant), ["零点", "当日晚"])
        // 窗口外的前一日 23:59:59 也不属于
        XCTAssertFalse(window.contains(d(2026, 12, 18, 23, 59, 59)))

        // 跨年区间同样是按 Calendar 逐日推算（不是 168 小时）
        let crossYear = FinanceCalculationService.sevenDayInterval(endingOn: d(2027, 1, 3, 9), calendar: calendar)
        XCTAssertEqual(crossYear.start, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(crossYear.end, d(2027, 1, 4, 0, 0, 0))
    }

    // MARK: - 测试一：七天每天都有消费

    func testSevenDayTrendShowsAllSevenDaysWhenEveryDayHasSpending() {
        let end = d(2026, 12, 25, 18, 30)
        let amounts = ["10.00", "20.00", "30.00", "40.00", "50.00", "60.00", "70.00"]
        let transactions = (0..<7).map { offset in
            tx(amounts[offset], at: d(2026, 12, 19 + offset, 9 + offset))
        }
        let points = StatisticsService.sevenDayPoints(transactions: transactions, endingOn: end, calendar: calendar)

        XCTAssertEqual(points.count, 7)
        XCTAssertEqual(points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
        XCTAssertEqual(points.map(\.id), (19...25).map { String(format: "t-2026-12-%02d", $0) })
        assertSpendings(points, [10, 20, 30, 40, 50, 60, 70])
        XCTAssertEqual(points.map(\.income), Array(repeating: 0.0, count: 7))

        // 每个点覆盖恰好一个自然日 [00:00, 次日 00:00 - 1ms)，用于单击下钻与统计页一致
        for (index, point) in points.enumerated() {
            let day = 19 + index
            XCTAssertEqual(point.start, d(2026, 12, day, 0, 0, 0))
            let nextMidnight = d(2026, 12, day, 0, 0, 0).addingTimeInterval(86_400)
            XCTAssertEqual(point.end.timeIntervalSince(nextMidnight), -0.001, accuracy: 0.0005)
            XCTAssertEqual(point.drilldownTitle, "2026年12月\(day)日 账单")
        }
    }

    // MARK: - 测试二：只有今天有消费

    func testSevenDayTrendShowsSevenDatesAndZerosWhenOnlyTodayHasSpending() {
        let end = d(2026, 12, 25, 18, 30)
        let today = tx("9.00", at: d(2026, 12, 25, 10))
        let points = StatisticsService.sevenDayPoints(transactions: [today], endingOn: end, calendar: calendar)

        XCTAssertEqual(points.count, 7, "即使只有今天有账单，也必须输出 7 个数据点")
        XCTAssertEqual(points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
        assertSpendings(points, [0, 0, 0, 0, 0, 0, 9])
        XCTAssertEqual(points.last?.drilldownTitle, "2026年12月25日 账单")

        // 全库为空时同样是完整 7 天零值，不省略日期
        let empty = StatisticsService.sevenDayPoints(transactions: [], endingOn: end, calendar: calendar)
        XCTAssertEqual(empty.count, 7)
        XCTAssertEqual(empty.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
        assertSpendings(empty, [0, 0, 0, 0, 0, 0, 0])
    }

    // MARK: - 测试三：只有前三天有消费

    func testSevenDayTrendKeepsFirstThreeDaysAndZerosForRest() {
        let end = d(2026, 12, 25, 8)
        let transactions = [
            tx("25.00", at: d(2026, 12, 19, 12)),
            tx("12.50", at: d(2026, 12, 20, 12)),
            tx("38.00", at: d(2026, 12, 21, 12)),
            tx("100.00", .income, merchant: "工资", at: d(2026, 12, 20, 9)),
            tx("999.00", .expense, merchant: "窗口外", at: d(2026, 12, 18, 23, 59))
        ]
        let points = StatisticsService.sevenDayPoints(transactions: transactions, endingOn: end, calendar: calendar)

        XCTAssertEqual(points.count, 7)
        assertSpendings(points, [25, 12.5, 38, 0, 0, 0, 0])
        XCTAssertEqual(points[1].income, 100, accuracy: 0.0001, "收入单独统计，不能混入支出曲线")
        XCTAssertEqual(points[0].income, 0)
        XCTAssertEqual(points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
    }

    // MARK: - 测试四/五：跨月、跨年

    func testSevenDayTrendCrossesMonthAndYearBoundaries() {
        // 跨月（同年）：2026-11-26 ~ 2026-12-02
        let monthEnd = d(2026, 12, 2, 12)
        let monthPoints = StatisticsService.sevenDayPoints(transactions: [tx("18.00", at: d(2026, 11, 30, 23, 59, 59))], endingOn: monthEnd, calendar: calendar)
        XCTAssertEqual(monthPoints.map(\.label), ["11/26", "11/27", "11/28", "11/29", "11/30", "12/1", "12/2"])
        XCTAssertEqual(monthPoints.map(\.id), ["t-2026-11-26", "t-2026-11-27", "t-2026-11-28", "t-2026-11-29", "t-2026-11-30", "t-2026-12-01", "t-2026-12-02"])
        assertSpendings(monthPoints, [0, 0, 0, 0, 18, 0, 0])
        XCTAssertEqual(monthPoints[4].drilldownTitle, "2026年11月30日 账单")
        XCTAssertEqual(monthPoints[5].drilldownTitle, "2026年12月1日 账单")
        XCTAssertEqual(monthPoints[5].start, d(2026, 12, 1, 0, 0, 0))
        XCTAssertEqual(monthPoints[4].start, d(2026, 11, 30, 0, 0, 0))

        // 跨年：2026-12-28 ~ 2027-01-03
        let yearEnd = d(2027, 1, 3, 12)
        let transactions = [
            tx("3.00", at: d(2026, 12, 28, 0, 0, 0)),
            tx("5.00", at: d(2026, 12, 31, 23, 59, 59)),
            tx("66.00", at: d(2027, 1, 1, 0, 0, 0)),
            tx("7.00", at: d(2027, 1, 1, 0, 0, 1)),
            tx("99.00", at: d(2026, 12, 27, 23, 59, 59)),
            tx("88.00", at: d(2027, 1, 4, 0, 0, 0)),
            tx("500.00", .income, merchant: "年终奖", at: d(2026, 12, 31, 12))
        ]
        let points = StatisticsService.sevenDayPoints(transactions: transactions, endingOn: yearEnd, calendar: calendar)

        XCTAssertEqual(points.count, 7)
        XCTAssertEqual(points.map(\.label), ["12/28", "12/29", "12/30", "12/31", "1/1", "1/2", "1/3"])
        XCTAssertEqual(points.map(\.id), ["t-2026-12-28", "t-2026-12-29", "t-2026-12-30", "t-2026-12-31", "t-2027-01-01", "t-2027-01-02", "t-2027-01-03"])
        assertSpendings(points, [3, 0, 0, 5, 73, 0, 0], "12/31 23:59:59 归入 12/31；2027-01-01 00:00:00 与 00:00:01 归入 1/1；窗口外的不计入")
        XCTAssertEqual(points[3].income, 500, accuracy: 0.0001)
        XCTAssertEqual(points[3].drilldownTitle, "2026年12月31日 账单")
        XCTAssertEqual(points[4].drilldownTitle, "2027年1月1日 账单")
        XCTAssertEqual(points[6].drilldownTitle, "2027年1月3日 账单")
        XCTAssertEqual(points[0].start, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(points[6].end.addingTimeInterval(0.001), d(2027, 1, 4, 0, 0, 0))
    }

    // MARK: - 闰年 2 月

    func testSevenDayTrendHandlesLeapYearFebruary() {
        let leap = StatisticsService.sevenDayPoints(
            transactions: [tx("29.00", at: d(2024, 2, 29, 23))],
            endingOn: d(2024, 3, 1, 12), calendar: calendar
        )
        XCTAssertEqual(leap.count, 7)
        XCTAssertEqual(leap.map(\.label), ["2/24", "2/25", "2/26", "2/27", "2/28", "2/29", "3/1"])
        XCTAssertEqual(leap[5].id, "t-2024-02-29")
        assertSpendings(leap, [0, 0, 0, 0, 0, 29, 0])
        XCTAssertEqual(leap[5].start, d(2024, 2, 29, 0, 0, 0))
        XCTAssertEqual(leap[6].start, d(2024, 3, 1, 0, 0, 0))

        let normal = StatisticsService.sevenDayPoints(
            transactions: [tx("28.00", at: d(2026, 2, 28, 23))],
            endingOn: d(2026, 3, 1, 12), calendar: calendar
        )
        XCTAssertEqual(normal.map(\.label), ["2/23", "2/24", "2/25", "2/26", "2/27", "2/28", "3/1"])
        XCTAssertFalse(normal.contains { $0.label == "2/29" })
        assertSpendings(normal, [0, 0, 0, 0, 0, 28, 0])
    }

    // MARK: - 统一财务口径（收入/退款/转账/不计收支/不计预算/待核实/失败/待付款/无金额）

    func testSevenDayTrendUsesUnifiedFinanceRulesForIncomeRefundTransferAndExcluded() {
        let end = d(2026, 12, 25, 18)
        let day = d(2026, 12, 23, 9)
        let targetExpense = tx("100.00", at: day)
        let transactions: [Transaction] = [
            targetExpense,
            tx("20.00", at: d(2026, 12, 23, 10), includeInBudget: false),
            tx("30.00", .refund, merchant: "退款", at: d(2026, 12, 23, 11), status: .refunded, related: targetExpense.id),
            tx("500.00", .income, merchant: "工资", at: d(2026, 12, 23, 12)),
            tx("999.00", .transfer, merchant: "转账", at: d(2026, 12, 23, 13)),
            tx("50.00", at: d(2026, 12, 23, 14), includeInIncomeExpense: false, includeInBudget: false),
            tx("888.00", at: d(2026, 12, 23, 15), status: .failed),
            tx("777.00", at: d(2026, 12, 23, 16), status: .pending),
            tx("66.00", .unknown, at: d(2026, 12, 23, 17), verification: .needsReview),
            tx("44.00", at: d(2026, 12, 23, 18), hasAmount: false),
            tx("12.00", at: d(2026, 12, 23, 19), verification: .needsReview),
            // 退款大于支出的一天：净支出不为负
            tx("20.00", at: d(2026, 12, 22, 10)),
            tx("50.00", .refund, merchant: "超额退款", at: d(2026, 12, 22, 11), status: .refunded)
        ]
        let points = StatisticsService.sevenDayPoints(transactions: transactions, endingOn: end, calendar: calendar)

        XCTAssertEqual(points.count, 7)
        // 12/22 = index 3, 12/23 = index 4, 12/24 = index 5
        assertSpendings(points, [0, 0, 0, 0, 102, 0, 0])
        XCTAssertEqual(points[4].income, 500, accuracy: 0.0001, "退款不算收入、转账不算收入")
        XCTAssertEqual(points[3].income, 0)

        // 与统一财务服务逐项一致：expenseNet / statistics 日支出 / 预算口径
        let dayRange = FinanceCalculationService.dayRange(for: day, calendar: calendar)
        XCTAssertEqual(FinanceCalculationService.expenseNet(in: dayRange, transactions: transactions), Decimal(string: "102.00"))
        XCTAssertEqual(StatisticsService.dailyExpense(transactions: transactions, day: day, calendar: calendar), Decimal(string: "102.00"))
        let statSummary = FinanceCalculationService.summary(transactions: transactions, categories: [], in: dayRange, calendar: calendar)
        XCTAssertEqual(NSDecimalNumber(decimal: statSummary.totalExpense).doubleValue, points[4].expense, accuracy: 0.0001)
        XCTAssertEqual(NSDecimalNumber(decimal: statSummary.totalIncome).doubleValue, points[4].income, accuracy: 0.0001)

        // 「不计入预算」只影响预算口径：趋势按收支口径包含它；预算口径排除它
        XCTAssertEqual(FinanceCalculationService.budgetExpenseNet(in: dayRange, transactions: transactions), Decimal(string: "82.00"))
    }

    // MARK: - 测试六：删除某一天的全部账单

    @MainActor
    func testSevenDayTrendUpdatesAfterDeletingAllBillsOfOneDay() throws {
        let context = try makeContext()
        let end = d(2026, 12, 25, 18)
        let first = tx("5.50", at: d(2026, 12, 23, 9))
        let second = tx("7.00", at: d(2026, 12, 23, 15))
        let today = tx("9.00", at: d(2026, 12, 25, 10))
        for item in [first, second, today] { context.insert(item) }
        try context.save()

        let vm = DashboardViewModel()
        vm.bind(context, now: end, calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points[4].label, "12/23")
        XCTAssertEqual(vm.points[4].expense, 12.50, accuracy: 0.0001)

        // 删除 12/23 的第一笔：当日只剩 7.00
        expectLedgerChange { _ = try? TransactionService.delete(first, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[4].expense, 7.00, accuracy: 0.0001)

        // 删除 12/23 的第二笔：该日归零，但日期与数据点仍然保留
        expectLedgerChange { _ = try? TransactionService.delete(second, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points[4].label, "12/23")
        XCTAssertEqual(vm.points[4].expense, 0, accuracy: 0.0001)
        XCTAssertEqual(vm.points[6].expense, 9.00, accuracy: 0.0001, "其他日期不受影响")

        // 删除今天的全部账单后同样归零且保留 7 个日期
        expectLedgerChange { _ = try? TransactionService.delete(today, context: context) }
        vm.refresh(now: end, calendar: calendar)
        assertSpendings(vm.points, [0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(vm.points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
    }

    // MARK: - 测试七：导入 Excel 历史账单

    @MainActor
    func testDashboardTrendReflectsImportedExcelHistory() throws {
        let context = try makeContext()
        let data = try fixtureData("bank_simple")
        let result = try ExcelImportService.importXLSX(data: data, fileName: "bank_simple.xlsx", calendar: calendar, context: context)
        XCTAssertEqual(result.record.successRows, 3)

        // 银行夹具：2026-12-01 支出 58.20；12-05 收入 5000.00；12-06 支出 46.50
        let vm = DashboardViewModel()
        vm.bind(context, now: d(2026, 12, 7, 12), calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points.map(\.label), ["12/1", "12/2", "12/3", "12/4", "12/5", "12/6", "12/7"])
        XCTAssertEqual(vm.points[0].expense, 58.20, accuracy: 0.0001, "导入的 12-01 支出必须出现在历史趋势中")
        XCTAssertEqual(vm.points[4].expense, 0, accuracy: 0.0001)
        XCTAssertEqual(vm.points[4].income, 5000, accuracy: 0.0001, "导入的收入不能混入支出")
        XCTAssertEqual(vm.points[5].expense, 46.50, accuracy: 0.0001)
        XCTAssertEqual(vm.points[6].expense, 0, accuracy: 0.0001)
        XCTAssertEqual(vm.points.reduce(0) { $0 + $1.expense }, 104.70, accuracy: 0.0001)
    }

    // MARK: - 跨午夜 / 动态日期范围

    @MainActor
    func testDashboardTrendShiftsWindowAfterMidnightRefresh() throws {
        let context = try makeContext()
        let old = tx("11.00", at: d(2026, 12, 19, 11))
        let fresh = tx("13.00", at: d(2026, 12, 26, 0, 5))
        context.insert(old)
        context.insert(fresh)
        try context.save()

        let vm = DashboardViewModel()
        vm.bind(context, now: d(2026, 12, 25, 23, 50), calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
        XCTAssertEqual(vm.points[0].expense, 11, accuracy: 0.0001)

        // 跨过午夜（应用仍在运行）：刷新后日期范围整体后移一天，不沿用昨天的区间
        vm.refresh(now: d(2026, 12, 26, 0, 5), calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points.map(\.label), ["12/20", "12/21", "12/22", "12/23", "12/24", "12/25", "12/26"])
        XCTAssertEqual(vm.points[0].expense, 0, accuracy: 0.0001, "12/19 已滑出 7 日窗口")
        XCTAssertEqual(vm.points[5].expense, 0, accuracy: 0.0001)
        XCTAssertEqual(vm.points[6].expense, 13, accuracy: 0.0001, "新的今天 12/26 的账单进入窗口")
    }

    // MARK: - 单击数据点下钻

    @MainActor
    func testDashboardSingleTapDrilldownSelectsExactDayTransactions() throws {
        let context = try makeContext()
        let end = d(2026, 12, 25, 12)
        let morning = tx("30.00", merchant: "早餐店", at: d(2026, 12, 24, 9))
        let salary = tx("100.00", .income, merchant: "工资", at: d(2026, 12, 24, 10))
        let lateTransfer = tx("500.00", .transfer, merchant: "转账", at: d(2026, 12, 24, 23, 59, 59))
        let failed = tx("99.00", merchant: "失败", at: d(2026, 12, 24, 11), status: .failed)
        let pending = tx("77.00", merchant: "待付款", at: d(2026, 12, 24, 12), status: .pending)
        let noAmount = tx("50.00", merchant: "无金额", at: d(2026, 12, 24, 13), hasAmount: false)
        let today = tx("20.00", merchant: "今日", at: d(2026, 12, 25, 8))
        for item in [morning, salary, lateTransfer, failed, pending, noAmount, today] { context.insert(item) }
        try context.save()

        let vm = DashboardViewModel()
        vm.bind(context, now: end, calendar: calendar)
        let target = try XCTUnwrap(vm.points.first { $0.label == "12/24" })
        vm.select(point: target)

        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日 账单")
        XCTAssertEqual(Set(vm.drilldownTransactions.map(\.id)), Set([morning.id, salary.id, lateTransfer.id]))
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [lateTransfer.id, salary.id, morning.id], "按时间倒序")
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == today.id })
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == failed.id })
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == pending.id })
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == noAmount.id })

        // 单击今天：只返回今天账单
        let todayPoint = try XCTUnwrap(vm.points.last)
        vm.select(point: todayPoint)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月25日 账单")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [today.id])

        // 单击无消费日期：标题正确、列表为空
        let emptyPoint = try XCTUnwrap(vm.points.first { $0.label == "12/20" })
        vm.select(point: emptyPoint)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月20日 账单")
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
    }

    // MARK: - 各类入账/修改/删除后通知并刷新首页趋势

    @MainActor
    func testAllBookkeepingEntryPointsNotifyAndRefreshSevenDayTrend() throws {
        let context = try makeContext()
        let end = d(2026, 12, 25, 18)
        let vm = DashboardViewModel()
        vm.bind(context, now: end, calendar: calendar)
        assertSpendings(vm.points, [0, 0, 0, 0, 0, 0, 0])

        // 1. 手动记账
        var manual = ManualTransactionInput(amount: Decimal(string: "10.00")!, type: .expense, merchant: "手动商户",
                                            categoryID: nil, transactionDate: d(2026, 12, 25, 9),
                                            paymentMethod: nil, platform: nil, remark: nil)
        manual.applyRuleToFuture = false
        var manualTx: Transaction!
        expectLedgerChange { manualTx = try? TransactionService.saveManual(manual, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[6].expense, 10.00, accuracy: 0.0001)

        // 2. 截图 OCR 自动记账（模拟双击背板触发的同一条链路）
        let lines: [OCRLine] = [
            ln("支付成功", midY: 0.82),
            ln("收款方：校园超市", midY: 0.66),
            ln("¥12.90", midY: 0.52, height: 0.045),
            ln("2026-12-25 10:30", midY: 0.36)
        ]
        expectLedgerChange { _ = try? TransactionService.process(lines: lines, now: end, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[6].expense, 22.90, accuracy: 0.0001, "截图自动入账后趋势立即更新")

        // 3. 语音记账（统一入账服务）
        let voice = TransactionDraft(amount: Decimal(string: "15.00")!, type: .expense, merchant: "语音餐馆",
                                     categoryHint: "餐饮美食", transactionDate: d(2026, 12, 24, 12),
                                     paymentMethod: nil, platform: nil, remark: "午饭",
                                     originalDescription: nil, transactionIdentifier: nil, imageHash: nil,
                                     sourceKind: .voice)
        expectLedgerChange { _ = try? TransactionIngestionService.ingest([voice], now: end, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[5].expense, 15.00, accuracy: 0.0001)

        // 4. 照片识别记账（统一入账服务，带图片哈希）
        let photo = TransactionDraft(amount: Decimal(string: "8.00")!, type: .expense, merchant: "照片商户",
                                     categoryHint: nil, transactionDate: d(2026, 12, 23, 18),
                                     paymentMethod: nil, platform: nil, remark: nil,
                                     originalDescription: nil, transactionIdentifier: nil, imageHash: "v24-photo-hash",
                                     sourceKind: .photo)
        expectLedgerChange { _ = try? TransactionIngestionService.ingest([photo], now: end, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[4].expense, 8.00, accuracy: 0.0001)

        // 5. XLSX 导入（2026-12-01 的 58.20 在窗口外，但导入后首页应能看到它，且不破坏当前趋势）
        let bankData = try fixtureData("bank_simple")
        expectLedgerChange {
            _ = try? ExcelImportService.importXLSX(data: bankData, fileName: "bank_simple.xlsx",
                                                   calendar: calendar, context: context)
        }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points[6].expense, 22.90, accuracy: 0.0001)
        XCTAssertEqual(vm.points[5].expense, 15.00, accuracy: 0.0001)
        // 把窗口移到 12/07 验证导入的历史账单进入趋势
        vm.refresh(now: d(2026, 12, 7, 12), calendar: calendar)
        XCTAssertEqual(vm.points[0].expense, 58.20, accuracy: 0.0001)
        XCTAssertEqual(vm.points[5].expense, 46.50, accuracy: 0.0001)
        vm.refresh(now: end, calendar: calendar)

        // 6. 修改交易金额与方向
        var edit = manual
        edit.amount = Decimal(string: "30.00")!
        expectLedgerChange { _ = try? TransactionService.saveManual(edit, editing: manualTx, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[6].expense, 42.90, accuracy: 0.0001, "修改金额后趋势立即更新")

        edit.type = .income
        expectLedgerChange { _ = try? TransactionService.saveManual(edit, editing: manualTx, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[6].expense, 12.90, accuracy: 0.0001, "改为收入后不再计入支出曲线")
        XCTAssertEqual(vm.points[6].income, 30.00, accuracy: 0.0001)

        // 7. 删除账单
        expectLedgerChange { _ = try? TransactionService.delete(manualTx, context: context) }
        vm.refresh(now: end, calendar: calendar)
        XCTAssertEqual(vm.points[6].expense, 12.90, accuracy: 0.0001)
        XCTAssertEqual(vm.points[6].income, 0, accuracy: 0.0001)
        XCTAssertEqual(vm.points.count, 7)
    }
}
