import XCTest
import SwiftData
@testable import EnergyLedger

final class RefundTests: XCTestCase {
    func testFindExactSameAmountOriginalExpense() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        let original = Transaction(amount: Decimal(string: "36.50")!, type: .expense, merchant: "某便利店",
                                   platform: "支付宝", transactionDate: TestFixtures.captureDate.addingTimeInterval(-600))
        let other = Transaction(amount: Decimal(string: "99.00")!, type: .expense, merchant: "某便利店",
                                platform: "支付宝", transactionDate: TestFixtures.captureDate.addingTimeInterval(-300))
        context.insert(original)
        context.insert(other)
        let found = TransactionService.findRelatedOriginalExpense(
            amount: Decimal(string: "36.50")!, merchant: "某便利店", platform: "支付宝",
            date: TestFixtures.captureDate, existing: [original, other]
        )
        XCTAssertEqual(found?.id, original.id)
    }

    func testPartialRefundLinksNearestSameMerchant() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        let original = Transaction(amount: Decimal(string: "100.00")!, type: .expense, merchant: "某餐厅",
                                   platform: "微信支付", transactionDate: TestFixtures.captureDate.addingTimeInterval(-3600))
        context.insert(original)
        let found = TransactionService.findRelatedOriginalExpense(
            amount: Decimal(string: "20.00")!, merchant: "某餐厅", platform: "微信支付",
            date: TestFixtures.captureDate, existing: [original]
        )
        XCTAssertEqual(found?.id, original.id)
    }

    func testRefundIsNotCountedAsIncomeAndReducesExpense() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        let expense = Transaction(amount: Decimal(string: "100.00")!, type: .expense, merchant: "某餐厅",
                                  transactionDate: TestFixtures.captureDate.addingTimeInterval(-3600))
        let refund = Transaction(amount: Decimal(string: "30.00")!, type: .refund, merchant: "某餐厅",
                                 transactionDate: TestFixtures.captureDate,
                                 status: .refunded, relatedTransactionID: expense.id)
        let income = Transaction(amount: Decimal(string: "50.00")!, type: .income, merchant: "报销",
                                 transactionDate: TestFixtures.captureDate)
        context.insert(expense); context.insert(refund); context.insert(income)
        let range = TestFixtures.captureDate.addingTimeInterval(-7200)...TestFixtures.captureDate.addingTimeInterval(7200)
        let summary = StatisticsService.summarize(
            transactions: [expense, refund, income],
            categories: CategoryRepository.defaultSeeds.enumerated().map {
                Category(name: $0.element.name, icon: $0.element.icon, color: $0.element.color, type: $0.element.type)
            },
            in: range,
            calendar: TestFixtures.fixedCalendar
        )
        XCTAssertEqual(summary.totalExpense, Decimal(string: "70.00"))
        XCTAssertEqual(summary.totalIncome, Decimal(string: "50.00"))
        XCTAssertEqual(summary.refundTotal, Decimal(string: "30.00"))
    }
}
