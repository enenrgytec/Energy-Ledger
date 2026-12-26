import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.7.1 统计页面时间粒度 / 柱状图金额 / 点击交互专项测试（全部使用真实 SwiftData 账单 + 统一 FinanceCalculationService 口径）：
/// - 日 = 24 个小时桶（00时…23时），顶部是全天汇总，点某小时只看该小时；
/// - 周 = 周一至周日 7 天，顶部是整周汇总，点哪天只看当天（不再弹出整周）；
/// - 月 = 当月自然周（第1周…第N周，首尾跨月周裁切到当月），点某周只看该周在当月内的账单；
/// - 年 = 12 个月（1月…12月），顶部全年汇总，点某月只看该月；
/// - 每根柱子（支出 / 收入并列）都有 ¥ 两位小数金额标签，零金额显示 ¥0.00。
final class StatisticsV271Tests: XCTestCase {
    private var cal: Calendar { Calendar.current }

    // MARK: - 夹具

    private func d(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = cal
        comps.timeZone = cal.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return cal.date(from: comps)!
    }

    private func makeContext() throws -> ModelContext {
        LedgerDataCache.shared.resetForTesting()
        LedgerDataVersion.bump()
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
            includeInIncomeExpense: includeInIncomeExpense
        )
    }

    @MainActor
    private func persist(_ items: [Transaction], in context: ModelContext) throws -> [Transaction] {
        for item in items { context.insert(item) }
        try context.save()
        // 从真实数据库重新读取，后续统计全部基于已落库数据
        return TransactionRepository.fetchAll(in: context)
    }

    private func money(_ value: Decimal) -> String { MoneyFormatter.string(value) }

    private func assertMoneyLabels(_ point: ChartPoint, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(point.expenseLabel, money(point.expenseDecimal), file: file, line: line)
        XCTAssertEqual(point.incomeLabel, money(point.incomeDecimal), file: file, line: line)
        XCTAssertEqual(point.displayLabel, point.label, file: file, line: line)
        XCTAssertEqual(point.netBalance, point.incomeDecimal - point.expenseDecimal, file: file, line: line)
        XCTAssertLessThan(point.startDate, point.endDate, "时间桶必须有正向区间", file: file, line: line)
        for label in [point.expenseLabel, point.incomeLabel] {
            XCTAssertTrue(label.hasPrefix("¥"), "金额标签必须带 ¥：\(label)", file: file, line: line)
            XCTAssertNotNil(label.range(of: "^¥-?[0-9]+(,[0-9]{3})*\\.[0-9]{2}$", options: .regularExpression),
                            "金额标签必须两位小数：\(label)", file: file, line: line)
        }
    }

    // MARK: - 一、日统计：24 小时桶

    @MainActor
    func testDayStatisticsBuilds24HourBucketsWithExpenseIncomeAndFullDayTopSummary() throws {
        let context = try makeContext()
        let a = tx("30.00", merchant: "食堂A", at: d(2026, 12, 24, 9, 15))
        let b = tx("50.00", .income, merchant: "兼职", at: d(2026, 12, 24, 9, 40))
        let c = tx("12.50", merchant: "超市", at: d(2026, 12, 24, 14, 0))
        let r = tx("2.50", .refund, merchant: "超市", at: d(2026, 12, 24, 14, 10), status: .refunded, related: c.id)
        let e = tx("3.00", merchant: "夜宵", at: d(2026, 12, 24, 23, 59, 30))
        let transfer = tx("200.00", .transfer, merchant: "转账", at: d(2026, 12, 24, 10, 0))
        let unknown = tx("9.00", .unknown, merchant: "未知方向", at: d(2026, 12, 24, 10, 30))
        let failed = tx("999.00", merchant: "失败", at: d(2026, 12, 24, 11, 0), status: .failed)
        let pending = tx("888.00", merchant: "待付款", at: d(2026, 12, 24, 11, 10), status: .pending)
        let excluded = tx("77.00", merchant: "不计收支", at: d(2026, 12, 24, 7, 0), includeInIncomeExpense: false)
        let nextDay = tx("5.00", merchant: "次日", at: d(2026, 12, 25, 0, 0, 0))
        let fetched = try persist([a, b, c, r, e, transfer, unknown, failed, pending, excluded, nextDay], in: context)

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 12, 24, 12)
        vm.period = .day
        vm.refresh()

        XCTAssertEqual(vm.points.count, 24, "日统计必须按 24 小时划分")
        XCTAssertEqual(vm.points.map(\.label), (0..<24).map { String(format: "%02d时", $0) })
        XCTAssertTrue(vm.points.allSatisfy { $0.periodType == .hour })
        XCTAssertEqual(vm.points[0].startDate, d(2026, 12, 24, 0, 0, 0))
        XCTAssertEqual(vm.points[23].endDate, d(2026, 12, 25, 0, 0, 0))
        for index in 0..<24 {
            let start = cal.date(byAdding: .hour, value: index, to: d(2026, 12, 24, 0, 0, 0))!
            let end = cal.date(byAdding: .hour, value: index + 1, to: d(2026, 12, 24, 0, 0, 0))!
            XCTAssertEqual(vm.points[index].startDate, start, "第 \(index) 小时下界")
            XCTAssertEqual(vm.points[index].endDate, end, "第 \(index) 小时上界")
        }

        // 每小时分别统计支出与收入；零交易小时保留为 0
        XCTAssertEqual(vm.points[9].expenseDecimal, Decimal(string: "30.00")!)
        XCTAssertEqual(vm.points[9].incomeDecimal, Decimal(string: "50.00")!)
        XCTAssertEqual(vm.points[9].transactionCount, 2)
        XCTAssertEqual(vm.points[14].expenseDecimal, Decimal(string: "10.00")!, "14 时：12.50 减退款 2.50")
        XCTAssertEqual(vm.points[14].incomeDecimal, 0)
        XCTAssertEqual(vm.points[14].transactionCount, 2)
        XCTAssertEqual(vm.points[23].expenseDecimal, Decimal(string: "3.00")!)
        XCTAssertEqual(vm.points[0].expenseDecimal, 0)
        XCTAssertEqual(vm.points[0].incomeDecimal, 0)
        XCTAssertEqual(vm.points[0].transactionCount, 0)
        XCTAssertEqual(vm.points[7].expenseDecimal, 0, "不计收支账单不进入支出")
        XCTAssertEqual(vm.points[10].expenseDecimal, 0, "转账与方向未知不计入")
        XCTAssertEqual(vm.points[10].incomeDecimal, 0)
        XCTAssertEqual(vm.points[11].expenseDecimal, 0, "失败/待付款不计入")
        XCTAssertEqual(vm.points.reduce(Decimal(0)) { $0 + $1.expenseDecimal }, Decimal(string: "43.00")!)
        XCTAssertEqual(vm.points.reduce(Decimal(0)) { $0 + $1.incomeDecimal }, Decimal(string: "50.00")!)

        // 每根柱子（支出 + 收入）都有两位小数 ¥ 金额标签，零金额仍显示 ¥0.00
        for point in vm.points { assertMoneyLabels(point) }
        XCTAssertEqual(vm.points[0].expenseLabel, "¥0.00")
        XCTAssertEqual(vm.points[0].incomeLabel, "¥0.00")
        XCTAssertEqual(vm.points[9].expenseLabel, "¥30.00")
        XCTAssertEqual(vm.points[9].incomeLabel, "¥50.00")

        // 顶部是全天汇总（不是单小时）
        XCTAssertEqual(vm.rangeTitle, "2026年12月24日")
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "43.00")!)
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "50.00")!)
        XCTAssertEqual(vm.summary?.net, Decimal(string: "7.00")!)
        XCTAssertEqual(vm.summary?.transactionCount, 5)

        // 点击 09 时：只显示 09:00:00–09:59:59 的账单与汇总
        vm.select(point: vm.points[9])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日 09:00–09:59")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [b.id, a.id], "按时间倒序，仅 09 时两笔")
        XCTAssertEqual(vm.drilldownRange?.lowerBound, d(2026, 12, 24, 9, 0, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, d(2026, 12, 24, 10, 0, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "30.00")!)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "50.00")!)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "20.00")!)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 2)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, vm.points[9].expenseDecimal)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, vm.points[9].incomeDecimal)

        // 点击 14 时：支出 12.50 - 退款 2.50 = 10.00
        vm.select(point: vm.points[14])
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [r.id, c.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "10.00")!)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-10.00")!)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 2)

        // 点击 12 时（无账单）：空列表 + 0 汇总
        vm.select(point: vm.points[12])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日 12:00–12:59")
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 0)

        // 点击 10 时：列表含转账/方向未知账单，但统一财务口径不计入收支
        vm.select(point: vm.points[10])
        XCTAssertEqual(Set(vm.drilldownTransactions.map(\.id)), Set([transfer.id, unknown.id]))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 0)

        // 点击 07 时：不计收支账单可见但汇总为 0
        vm.select(point: vm.points[7])
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [excluded.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)

        // 每个小时桶与其闭区间汇总口径逐桶一致
        for point in vm.points {
            let expected = FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: point.range)
            XCTAssertEqual(point.expenseDecimal, expected.totalExpense, "\(point.label) 支出")
            XCTAssertEqual(point.incomeDecimal, expected.totalIncome, "\(point.label) 收入")
            XCTAssertEqual(point.transactionCount, expected.transactionCount, "\(point.label) 笔数")
            XCTAssertEqual(point.netBalance, expected.net, "\(point.label) 净结余")
        }
    }

    // MARK: - 二、周统计：周一到周日 7 天 + 点哪天只看当天

    @MainActor
    func testWeekStatisticsSplitsSevenWeekdaysAndTapFridayShowsOnlyFriday() throws {
        let context = try makeContext()
        let mon = tx("50.00", merchant: "周一", at: d(2026, 12, 21, 8))
        let wed = tx("20.00", merchant: "周三", at: d(2026, 12, 23, 10))
        let thuExpense = tx("30.00", merchant: "周四支出", at: d(2026, 12, 24, 9))
        let thuIncome = tx("100.00", .income, merchant: "周四收入", at: d(2026, 12, 24, 10))
        let fri = tx("14.00", merchant: "周五", at: d(2026, 12, 25, 9, 32))
        let sun = tx("5.00", merchant: "周日", at: d(2026, 12, 27, 20))
        let nextMon = tx("70.00", merchant: "下周一", at: d(2026, 12, 28, 8))
        let prevSun = tx("80.00", merchant: "上周日", at: d(2026, 12, 20, 20))
        let fetched = try persist([mon, wed, thuExpense, thuIncome, fri, sun, nextMon, prevSun], in: context)

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 12, 24, 12)
        vm.period = .week
        vm.refresh()

        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points.map(\.label), ["周一", "周二", "周三", "周四", "周五", "周六", "周日"])
        XCTAssertTrue(vm.points.allSatisfy { $0.periodType == .day })
        XCTAssertEqual(vm.points[0].startDate, d(2026, 12, 21, 0, 0, 0))
        XCTAssertEqual(vm.points[6].endDate, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(vm.points.map(\.expenseDecimal),
                       [Decimal(string: "50.00")!, 0, Decimal(string: "20.00")!, Decimal(string: "30.00")!,
                        Decimal(string: "14.00")!, 0, Decimal(string: "5.00")!])
        XCTAssertEqual(vm.points.map(\.incomeDecimal),
                       [0, 0, 0, Decimal(string: "100.00")!, 0, 0, 0])
        for point in vm.points { assertMoneyLabels(point) }
        XCTAssertEqual(vm.points[1].expenseLabel, "¥0.00")
        XCTAssertEqual(vm.points[1].incomeLabel, "¥0.00")
        XCTAssertEqual(vm.points[4].expenseLabel, "¥14.00")
        XCTAssertEqual(vm.points[3].incomeLabel, "¥100.00")

        // 顶部是整周汇总（周一至周日，不含上周日/下周一）
        XCTAssertEqual(vm.rangeTitle, "12月21日 - 12月27日")
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "119.00")!)
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00")!)
        XCTAssertEqual(vm.summary?.net, Decimal(string: "-19.00")!)

        // 点击周五：只显示 2026-12-25 当天，绝不能显示整周
        vm.select(point: vm.points[4])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月25日（星期五）")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [fri.id])
        XCTAssertEqual(vm.drilldownRange?.lowerBound, d(2026, 12, 25, 0, 0, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, d(2026, 12, 26, 0, 0, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "14.00")!)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-14.00")!)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 1)
        XCTAssertNotEqual(vm.drilldownSummary?.totalExpense, vm.summary?.totalExpense, "点击单日后汇总必须是单日而非整周")
        XCTAssertEqual(vm.drilldownSummary, FinanceCalculationService.calculateDailySummary(transactions: fetched, for: d(2026, 12, 25), calendar: cal))

        // 点击周四：当天两笔（支出 30 + 收入 100），仍不是整周
        vm.select(point: vm.points[3])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日（星期四）")
        XCTAssertEqual(Set(vm.drilldownTransactions.map(\.id)), Set([thuExpense.id, thuIncome.id]))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "30.00")!)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00")!)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "70.00")!)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 2)

        // 点击周六（无账单）：空列表 + 0 汇总，标题仍是当天
        vm.select(point: vm.points[5])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月26日（星期六）")
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)

        // 每个天桶与其闭区间 / 统一日汇总一致
        for point in vm.points {
            let expected = FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: point.range)
            XCTAssertEqual(point.expenseDecimal, expected.totalExpense, "\(point.label) 支出")
            XCTAssertEqual(point.incomeDecimal, expected.totalIncome, "\(point.label) 收入")
            XCTAssertEqual(point.expenseDecimal,
                           FinanceCalculationService.calculateDailySummary(transactions: fetched, for: point.startDate, calendar: cal).totalExpense)
        }
    }

    // MARK: - 三、月统计：按自然周 + 跨月周裁切到当月

    @MainActor
    func testMonthStatisticsGroupsByNaturalWeeksClippedToMonthBoundaries() throws {
        let context = try makeContext()
        let nov30 = tx("999.00", merchant: "上月", at: d(2026, 11, 30, 8))
        let dec1 = tx("10.00", merchant: "12-1", at: d(2026, 12, 1, 9))
        let dec6 = tx("5.00", merchant: "12-6", at: d(2026, 12, 6, 9))
        let dec7 = tx("7.00", merchant: "12-7", at: d(2026, 12, 7, 9))
        let dec31 = tx("40.00", merchant: "12-31", at: d(2026, 12, 31, 9))
        let jan1 = tx("888.00", merchant: "下年", at: d(2027, 1, 1, 9))
        let fetched = try persist([nov30, dec1, dec6, dec7, dec31, jan1], in: context)

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 12, 15, 12)
        vm.period = .month
        vm.refresh()

        // 2026-12-01 是周二：第1周 12/1–12/6、第2周 12/7–12/13、第3周 12/14–12/20、第4周 12/21–12/27、第5周 12/28–12/31
        XCTAssertEqual(vm.points.count, 5, "月统计必须按自然周分组，而不是按天")
        XCTAssertEqual(vm.points.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周"])
        XCTAssertTrue(vm.points.allSatisfy { $0.periodType == .week })
        XCTAssertEqual(vm.points[0].startDate, d(2026, 12, 1, 0, 0, 0), "首周裁切到当月 1 日")
        XCTAssertEqual(vm.points[0].endDate, d(2026, 12, 7, 0, 0, 0))
        XCTAssertEqual(vm.points[1].startDate, d(2026, 12, 7, 0, 0, 0))
        XCTAssertEqual(vm.points[1].endDate, d(2026, 12, 14, 0, 0, 0))
        XCTAssertEqual(vm.points[2].startDate, d(2026, 12, 14, 0, 0, 0))
        XCTAssertEqual(vm.points[2].endDate, d(2026, 12, 21, 0, 0, 0))
        XCTAssertEqual(vm.points[3].startDate, d(2026, 12, 21, 0, 0, 0))
        XCTAssertEqual(vm.points[3].endDate, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(vm.points[4].startDate, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(vm.points[4].endDate, d(2027, 1, 1, 0, 0, 0), "末周裁切到当月最后一天结束")

        // 跨月周只统计当前月内日期：11-30 的 999 与 1-1 的 888 都不计入
        XCTAssertEqual(vm.points.map(\.expenseDecimal),
                       [Decimal(string: "15.00")!, Decimal(string: "7.00")!, 0, 0, Decimal(string: "40.00")!])
        XCTAssertEqual(vm.points.map(\.incomeDecimal), [0, 0, 0, 0, 0])
        for point in vm.points { assertMoneyLabels(point) }
        XCTAssertEqual(vm.points[2].expenseLabel, "¥0.00")
        XCTAssertEqual(vm.points[2].incomeLabel, "¥0.00")

        // 顶部是整月汇总
        XCTAssertEqual(vm.rangeTitle, "2026年12月")
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "62.00")!)
        XCTAssertEqual(vm.summary?.totalIncome, 0)
        XCTAssertEqual(vm.summary?.net, Decimal(string: "-62.00")!)

        // 点击第1周：只显示 12/1–12/6 的账单（不含 11-30）
        vm.select(point: vm.points[0])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第1周（12月1日 - 12月6日）")
        XCTAssertEqual(vm.drilldownRange?.lowerBound, d(2026, 12, 1, 0, 0, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, d(2026, 12, 7, 0, 0, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(Set(vm.drilldownTransactions.map(\.id)), Set([dec1.id, dec6.id]))
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == nov30.id }, "上月账单不得漏入跨月周")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "15.00")!)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-15.00")!)
        XCTAssertEqual(vm.drilldownSummary?.transactionCount, 2)

        // 点击第5周：只显示 12/28–12/31 的账单（不含次年 1-1）
        vm.select(point: vm.points[4])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第5周（12月28日 - 12月31日）")
        XCTAssertEqual(vm.drilldownRange?.lowerBound, d(2026, 12, 28, 0, 0, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, d(2027, 1, 1, 0, 0, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec31.id])
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == jan1.id }, "下月账单不得漏入跨月周")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "40.00")!)

        // 每个周桶与其闭区间汇总一致
        for point in vm.points {
            let expected = FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: point.range)
            XCTAssertEqual(point.expenseDecimal, expected.totalExpense, "\(point.label) 支出")
            XCTAssertEqual(point.incomeDecimal, expected.totalIncome, "\(point.label) 收入")
            XCTAssertEqual(point.transactionCount, expected.transactionCount, "\(point.label) 笔数")
        }

        // 按日历实际周数：2021-02（2/1 周一）恰好 4 周；2026-03（3/1 周日）为 6 周（首尾裁切）
        let feb2021 = FinanceCalculationService.weeklySummariesInMonth(transactions: [], for: d(2021, 2, 10), calendar: cal)
        XCTAssertEqual(feb2021.count, 4)
        XCTAssertEqual(feb2021.first?.startDate, d(2021, 2, 1, 0, 0, 0))
        XCTAssertEqual(feb2021.last?.endDate, d(2021, 3, 1, 0, 0, 0))
        let mar2026 = FinanceCalculationService.weeklySummariesInMonth(transactions: [], for: d(2026, 3, 15), calendar: cal)
        XCTAssertEqual(mar2026.count, 6)
        XCTAssertEqual(mar2026.first?.startDate, d(2026, 3, 1, 0, 0, 0))
        XCTAssertEqual(mar2026.first?.endDate, d(2026, 3, 2, 0, 0, 0))
        XCTAssertEqual(mar2026.last?.startDate, d(2026, 3, 30, 0, 0, 0))
        XCTAssertEqual(mar2026.last?.endDate, d(2026, 4, 1, 0, 0, 0))
        let marPoints = StatisticsService.chartPoints(transactions: [], period: .month, anchor: d(2026, 3, 15), calendar: cal)
        XCTAssertEqual(marPoints.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周", "第6周"])
    }

    // MARK: - 四、年统计：12 个月

    @MainActor
    func testYearStatisticsBuildsTwelveMonthsAndTapMonthShowsOnlyThatMonth() throws {
        let context = try makeContext()
        let prevYear = tx("999.00", merchant: "上年", at: d(2025, 12, 31, 23))
        let jan = tx("100.00", merchant: "一月", at: d(2026, 1, 5, 9))
        let junIncome = tx("500.00", .income, merchant: "六月收入", at: d(2026, 6, 15, 10))
        let dec = tx("25.55", merchant: "十二月", at: d(2026, 12, 25, 9))
        let nextYear = tx("888.00", merchant: "下年", at: d(2027, 1, 1, 0, 0, 0))
        let fetched = try persist([prevYear, jan, junIncome, dec, nextYear], in: context)

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 6, 1, 12)
        vm.period = .year
        vm.refresh()

        XCTAssertEqual(vm.points.count, 12)
        XCTAssertEqual(vm.points.map(\.label), (1...12).map { "\($0)月" })
        XCTAssertTrue(vm.points.allSatisfy { $0.periodType == .month })
        XCTAssertEqual(vm.points[0].startDate, d(2026, 1, 1, 0, 0, 0))
        XCTAssertEqual(vm.points[11].endDate, d(2027, 1, 1, 0, 0, 0))
        XCTAssertEqual(vm.points.map(\.expenseDecimal),
                       [Decimal(string: "100.00")!, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, Decimal(string: "25.55")!])
        XCTAssertEqual(vm.points[5].incomeDecimal, Decimal(string: "500.00")!)
        XCTAssertEqual(vm.points.reduce(Decimal(0)) { $0 + $1.incomeDecimal }, Decimal(string: "500.00")!)
        for point in vm.points { assertMoneyLabels(point) }
        XCTAssertEqual(vm.points[1].expenseLabel, "¥0.00")
        XCTAssertEqual(vm.points[1].incomeLabel, "¥0.00")

        // 顶部是全年汇总（不含上一年/下一年）
        XCTAssertEqual(vm.rangeTitle, "2026年")
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "125.55")!)
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "500.00")!)
        XCTAssertEqual(vm.summary?.net, Decimal(string: "374.45")!)

        // 点击 12 月：只显示 2026-12 的账单
        vm.select(point: vm.points[11])
        XCTAssertEqual(vm.drilldownTitle, "2026年12月")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec.id])
        XCTAssertEqual(vm.drilldownRange?.lowerBound, d(2026, 12, 1, 0, 0, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, d(2027, 1, 1, 0, 0, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "25.55")!)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-25.55")!)
        XCTAssertEqual(vm.drilldownSummary, FinanceCalculationService.calculateMonthlySummary(transactions: fetched, for: d(2026, 12, 10), calendar: cal))

        // 点击 6 月：只有收入 500
        vm.select(point: vm.points[5])
        XCTAssertEqual(vm.drilldownTitle, "2026年6月")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [junIncome.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "500.00")!)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "500.00")!)

        // 点击 2 月（无账单）
        vm.select(point: vm.points[1])
        XCTAssertEqual(vm.drilldownTitle, "2026年2月")
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)

        for point in vm.points {
            let expected = FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: point.range)
            XCTAssertEqual(point.expenseDecimal, expected.totalExpense, "\(point.label) 支出")
            XCTAssertEqual(point.incomeDecimal, expected.totalIncome, "\(point.label) 收入")
            XCTAssertEqual(point.transactionCount, expected.transactionCount, "\(point.label) 笔数")
        }
    }

    // MARK: - 五、统一模型与汇总口径一致性（日/周/月/年）

    @MainActor
    func testChartBucketsSumToTopSummaryAndMatchUnifiedFinanceForEveryPeriod() throws {
        let context = try makeContext()
        let items: [Transaction] = [
            tx("88.00", merchant: "12-1", at: d(2026, 12, 1, 9)),
            tx("12.00", merchant: "12-21", at: d(2026, 12, 21, 9)),
            tx("30.00", merchant: "12-24", at: d(2026, 12, 24, 9)),
            tx("5.00", .refund, merchant: "12-24", at: d(2026, 12, 24, 9, 30), status: .refunded),
            tx("100.00", .income, merchant: "12-24", at: d(2026, 12, 24, 10)),
            tx("500.00", .transfer, merchant: "12-24", at: d(2026, 12, 24, 11)),
            tx("10.00", .unknown, merchant: "12-24", at: d(2026, 12, 24, 11, 30)),
            tx("15.00", merchant: "12-24", at: d(2026, 12, 24, 13), verification: .needsReview),
            tx("20.00", merchant: "12-24", at: d(2026, 12, 24, 14), includeInIncomeExpense: false),
            tx("999.00", merchant: "12-24", at: d(2026, 12, 24, 15), status: .failed),
            tx("888.00", merchant: "12-24", at: d(2026, 12, 24, 15, 30), status: .pending),
            tx("40.00", merchant: "12-31", at: d(2026, 12, 31, 9)),
            tx("777.00", merchant: "3月", at: d(2026, 3, 8, 9)),
            tx("999.00", merchant: "上月", at: d(2026, 11, 30, 9))
        ]
        let fetched = try persist(items, in: context)

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 12, 24, 12)
        let periods: [StatisticsPeriod] = [.day, .week, .month, .year]
        for period in periods {
            vm.period = period
            vm.refresh()
            let points = vm.points
            let top = try XCTUnwrap(vm.summary)
            XCTAssertFalse(points.isEmpty, "\(period) 不应为空")
            var expenseSum: Decimal = 0
            var incomeSum: Decimal = 0
            for point in points {
                let expected = FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: point.range)
                XCTAssertEqual(point.expenseDecimal, expected.totalExpense, "\(period) \(point.label) 支出")
                XCTAssertEqual(point.incomeDecimal, expected.totalIncome, "\(period) \(point.label) 收入")
                XCTAssertEqual(point.transactionCount, expected.transactionCount, "\(period) \(point.label) 笔数")
                XCTAssertEqual(point.netBalance, expected.net, "\(period) \(point.label) 净结余")
                XCTAssertEqual(point.expense, NSDecimalNumber(decimal: point.expenseDecimal).doubleValue, accuracy: 0.0001, "\(period) \(point.label) 绘图 Double 由 Decimal 转换")
                expenseSum += point.expenseDecimal
                incomeSum += point.incomeDecimal
                assertMoneyLabels(point)
            }
            XCTAssertEqual(expenseSum, top.totalExpense, "\(period) 所有柱状图支出之和必须等于顶部总支出")
            XCTAssertEqual(incomeSum, top.totalIncome, "\(period) 所有柱状图收入之和必须等于顶部总收入")
            XCTAssertEqual(top.totalExpense, FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: vm.currentRange).totalExpense, "\(period) 顶部汇总与统一财务同区间")
            XCTAssertEqual(top.totalIncome, FinanceCalculationService.calculateRangeSummary(transactions: fetched, in: vm.currentRange).totalIncome, "\(period) 顶部汇总与统一财务同区间")
        }
    }

    // MARK: - 六、横轴标签与金额格式

    @MainActor
    func testChartAxisLabelsAreShortAndAmountLabelsAlwaysTwoDecimalsIncludingZero() throws {
        let context = try makeContext()
        _ = try persist([tx("14.00", merchant: "周五", at: d(2026, 12, 25, 9))], in: context)
        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = d(2026, 12, 24, 12)

        let expected: [(StatisticsPeriod, [String])] = [
            (.day, (0..<24).map { String(format: "%02d时", $0) }),
            (.week, ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]),
            (.month, ["第1周", "第2周", "第3周", "第4周", "第5周"]),
            (.year, (1...12).map { "\($0)月" })
        ]
        for (period, labels) in expected {
            vm.period = period
            vm.refresh()
            XCTAssertEqual(vm.points.map(\.label), labels, "\(period) 横轴标签")
            XCTAssertEqual(vm.points.map(\.displayLabel), labels, "\(period) displayLabel")
            XCTAssertEqual(Set(vm.points.map(\.label)).count, labels.count, "\(period) 标签不重复")
            XCTAssertTrue(vm.points.contains { $0.expenseLabel == "¥0.00" }, "\(period) 零支出必须显示 ¥0.00")
            for point in vm.points {
                assertMoneyLabels(point)
                XCTAssertLessThanOrEqual(point.label.count, 4, "\(period) 横轴标签必须简短（不显示长日期区间）：\(point.label)")
            }
        }
        // 周五那根柱子金额正确
        vm.period = .week
        vm.refresh()
        XCTAssertEqual(vm.points[4].expenseLabel, "¥14.00")
        XCTAssertEqual(vm.points[4].incomeLabel, "¥0.00")
    }
}
