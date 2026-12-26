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
        // 2.7.1 统一粒度：日 = 24 个小时点；周 = 周一到周日 7 天；月 = 当月自然周（裁切在当月内）；年 = 12 个月。
        let day = StatisticsService.chartPoints(transactions: [tx], period: .day, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(day.count, 24)
        XCTAssertEqual(day.map(\.label), (0..<24).map { String(format: "%02d时", $0) })
        XCTAssertEqual(day[18].expense, 10, accuracy: 0.001, "captureDate 为 18:25")
        XCTAssertEqual(day[18].transactionCount, 1)
        XCTAssertEqual(day[18].drilldownTitle, "2026年12月24日 18:00–18:59")
        XCTAssertEqual(day[0].expense, 0, accuracy: 0.001)
        XCTAssertEqual(day[0].periodType, .hour)

        let week = StatisticsService.chartPoints(transactions: [tx], period: .week, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.map(\.label), ["周一", "周二", "周三", "周四", "周五", "周六", "周日"])
        XCTAssertEqual(week.filter { $0.expense > 0 }.count, 1)
        XCTAssertEqual(week[3].expense, 10, accuracy: 0.001, "2026-12-24 是周四")
        XCTAssertEqual(week[3].drilldownTitle, "2026年12月24日（星期四）")
        XCTAssertEqual(week[3].periodType, .day)
        XCTAssertEqual(week.first?.start, FinanceCalculationService.weekInterval(for: TestFixtures.captureDate, calendar: cal).start)

        let month = StatisticsService.chartPoints(transactions: [tx], period: .month, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(month.count, 5, "2026-12 从周二开始，当月自然周为 5 桶（首尾裁切到当月）")
        XCTAssertEqual(month.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周"])
        XCTAssertEqual(month[3].expense, 10, accuracy: 0.001, "12-24 落在第4周（12/21 - 12/27）")
        XCTAssertEqual(month[3].drilldownTitle, "2026年12月 第4周（12月21日 - 12月27日）")
        XCTAssertEqual(month[3].periodType, .week)
        XCTAssertEqual(month[4].endDate, cal.startOfDay(for: StatisticsTests.utc8Date(2027, 1, 1, cal)))

        let year = StatisticsService.chartPoints(transactions: [tx], period: .year, anchor: TestFixtures.captureDate, calendar: cal)
        XCTAssertEqual(year.count, 12)
        XCTAssertEqual(year.map(\.label), (1...12).map { "\($0)月" })
        XCTAssertEqual(year[11].expense, 10, accuracy: 0.001)
        XCTAssertEqual(year[11].drilldownTitle, "2026年12月")

        // 2024 闰年 2 月：2/1 周四 → 当月自然周 5 桶（末桶裁切到 2/29，end 为 3/1 00:00）
        let leap = StatisticsService.chartPoints(transactions: [], period: .month,
                                                 anchor: StatisticsTests.utc8Date(2024, 2, 15, cal), calendar: cal)
        XCTAssertEqual(leap.count, 5)
        XCTAssertEqual(leap.last?.endDate, cal.startOfDay(for: StatisticsTests.utc8Date(2024, 3, 1, cal)))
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
