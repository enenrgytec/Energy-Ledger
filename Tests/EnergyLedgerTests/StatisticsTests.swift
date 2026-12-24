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
        XCTAssertEqual(StatisticsService.chartPoints(transactions: [tx], period: .day, end: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar).count, 7)
        XCTAssertEqual(StatisticsService.chartPoints(transactions: [tx], period: .week, end: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar).count, 8)
        XCTAssertEqual(StatisticsService.chartPoints(transactions: [tx], period: .month, end: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar).count, 6)
        XCTAssertEqual(StatisticsService.chartPoints(transactions: [tx], period: .year, end: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar).count, 5)
    }

    func testFailedAndPendingTransactionsExcluded() {
        let posted = Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "A", status: .posted,
                                 transactionDate: TestFixtures.captureDate)
        let failed = Transaction(amount: Decimal(string: "999.00")!, type: .expense, merchant: "B", status: .failed,
                                 transactionDate: TestFixtures.captureDate)
        let pending = Transaction(amount: Decimal(string: "888.00")!, type: .expense, merchant: "C", status: .pending,
                                  transactionDate: TestFixtures.captureDate)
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
