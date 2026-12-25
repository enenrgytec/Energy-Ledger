import XCTest
import SwiftData
@testable import EnergyLedger

final class StatisticsTests: XCTestCase {
    func testDecimalArithmeticHasNoBinaryRoundingError() {
        let a = Decimal(string: "0.10")!
        let b = Decimal(string: "0.20")!
        XCTAssertEqual(a + b, Decimal(string: "0.30"))
    }

    func testChartPointsCoverExpectedBuckets() {
        let tx = Transaction(amount: Decimal(string: "10.00")!, type: .expense, merchant: "测试",
                             transactionDate: TestFixtures.captureDate)
        let cal = TestFixtures.fixedCalendar
        // 2.2 统一自然周期：日 = 1 个点；周 = 周一到周日 7 个点；月 = 当月真实天数；年 = 12 个月。
        let day = StatisticsService.chartPoints(transactions: [tx], period: .day, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(day.count, 1)
        XCTAssertEqual(day[0].label, "12月24日")
        XCTAssertEqual(day[0].expense, 10, accuracy: 0.001)
        XCTAssertEqual(day[0].drilldownTitle, "2026年12月24日 账单")

        let week = StatisticsService.chartPoints(transactions: [tx], period: .week, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.map(\.label), ["周一", "周二", "周三", "周四", "周五", "周六", "周日"])
        XCTAssertEqual(week.filter { $0.expense > 0 }.count, 1)
        XCTAssertEqual(week[3].expense, 10, accuracy: 0.001, "2026-12-24 是周四")
        XCTAssertEqual(week[3].drilldownTitle, "12月24日 账单")
        XCTAssertEqual(week.first?.start, FinanceCalculationService.weekInterval(for: TestFixtures.captureDate, calendar: cal).start)

        let month = StatisticsService.chartPoints(transactions: [tx], period: .month, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(month.count, 31)
        XCTAssertEqual(month[23].label, "24")
        XCTAssertEqual(month[23].expense, 10, accuracy: 0.001)
        XCTAssertEqual(month[23].drilldownTitle, "12月24日 账单")

        let year = StatisticsService.chartPoints(transactions: [tx], period: .year, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(year.count, 12)
        XCTAssertEqual(year.map(\.label), (1...12).map { "\($0)月" })
        XCTAssertEqual(year[11].expense, 10, accuracy: 0.001)
        XCTAssertEqual(year[11].drilldownTitle, "2026年12月 账单")

        // 2024 闰年 2 月为 29 个点
        let leap = StatisticsService.chartPoints(transactions: [], period: .month,
                                                 anchor: StatisticsTests.utc8Date(2024, 2, 15, cal), calendar: cal)
        XCTAssertEqual(leap.count, 29)
    }

    static func utc8Date(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return calendar.date(from: comps)!
    }

    func testFailedAndPendingTransactionsExcluded() {
        let posted = Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "A",
                                 transactionDate: TestFixtures.captureDate, status: .posted)
        let failed = Transaction(amount: Decimal(string: "999.00")!, type: .expense, merchant: "B",
                                 transactionDate: TestFixtures.captureDate, status: .failed)
        let pending = Transaction(amount: Decimal(string: "888.00")!, type: .expense, merchant: "C",
                                  transactionDate: TestFixtures.captureDate, status: .pending)
        let summary = StatisticsService.summarize(
            transactions: [posted, failed, pending],
            categories: [],
            in: TestFixtures.captureDate.addingTimeInterval(-60)...TestFixtures.captureDate.addingTimeInterval(60),
            calendar: TestFixtures.fixedCalendar
        )
        XCTAssertEqual(summary.totalExpense, Decimal(string: "20.00"))
        XCTAssertEqual(summary.transactionCount, 1)
    }

    func testCSVExportImportRoundTrip() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        let tx = Transaction(amount: Decimal(string: "18.50")!, type: .expense, merchant: "测试,便利店",
                             transactionDate: TestFixtures.captureDate, status: .posted)
        context.insert(tx)
        try context.save()
        let data = ExportImportService.exportCSV(transactions: [tx], categories: [])
        XCTAssertTrue(String(data: data, encoding: .utf8)?.contains("\"测试,便利店\"") == true)

        try context.delete(model: Transaction.self)
        try context.save()
        let outcome = ExportImportService.importCSV(data: data, into: context)
        XCTAssertEqual(outcome.imported, 1)
        XCTAssertEqual(outcome.skipped, 0)
        let fetched = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertEqual(fetched.first?.amount, Decimal(string: "18.50"))
        XCTAssertEqual(fetched.first?.merchant, "测试,便利店")
    }
}
