import XCTest
import SwiftData
@testable import EnergyLedger

final class ParserTests: XCTestCase {
    func testWeChatPaymentSuccess() {
        let parsed = TransactionParser.parse(lines: TestFixtures.wechatSuccess, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "18.50"))
        XCTAssertEqual(parsed.merchant, "某便利店")
        XCTAssertEqual(parsed.type, .expense)
        XCTAssertEqual(parsed.status, .posted)
        XCTAssertEqual(parsed.platform, "微信支付")
        XCTAssertEqual(parsed.paymentMethod, "零钱")
        XCTAssertEqual(parsed.transactionIdentifier, "42000012345678901234567890")
        XCTAssertTrue(parsed.autoPostable, "阻断原因: \(parsed.blockingReasons.joined(separator: "; "))")
    }

    func testAlipayPaymentSuccess() {
        let parsed = TransactionParser.parse(lines: TestFixtures.alipaySuccess, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "128.00"))
        XCTAssertEqual(parsed.merchant, "星巴克咖啡")
        XCTAssertEqual(parsed.platform, "支付宝")
        XCTAssertEqual(parsed.paymentMethod, "余额宝")
        XCTAssertTrue(parsed.autoPostable)
    }

    func testEnglishMerchantAndCurrency() {
        let parsed = TransactionParser.parse(lines: TestFixtures.englishMerchant, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "24.99"))
        XCTAssertEqual(parsed.merchant, "Blue Bottle Coffee")
        XCTAssertEqual(parsed.status, .posted)
        XCTAssertTrue(parsed.autoPostable, "阻断原因: \(parsed.blockingReasons.joined(separator: "; "))")
    }

    func testMultipleAmountsAreNotGuessed() {
        let parsed = TransactionParser.parse(lines: TestFixtures.multipleAmounts, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertTrue(parsed.blockingReasons.contains("存在多个候选金额，无法唯一确定"))
        XCTAssertFalse(parsed.autoPostable)
    }

    func testFailedPaymentNeverAutoPosts() {
        let parsed = TransactionParser.parse(lines: TestFixtures.failedPayment, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.status, .failed)
        XCTAssertFalse(parsed.autoPostable)
        XCTAssertTrue(parsed.blockingReasons.contains { $0.contains("支付失败") })
    }

    func testRefundRequiresReview() {
        let parsed = TransactionParser.parse(lines: TestFixtures.refundPage, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.status, .refunded)
        XCTAssertEqual(parsed.type, .refund)
        XCTAssertEqual(parsed.amount, Decimal(string: "36.50"))
        XCTAssertFalse(parsed.autoPostable)
    }

    func testUnrecognizedPageNeverGuessesAmount() {
        let parsed = TransactionParser.parse(lines: TestFixtures.unrecognized, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertNil(parsed.amount)
        XCTAssertNil(parsed.merchant)
        XCTAssertFalse(parsed.autoPostable)
        XCTAssertGreaterThan(parsed.blockingReasons.count, 2)
    }

    func testIncomeDetection() {
        let lines: [OCRLine] = [
            TestFixtures.line("收款成功", y: 0.8, height: 0.03),
            TestFixtures.line("¥200.00", y: 0.6, height: 0.045),
            TestFixtures.line("收款方：张三", y: 0.48),
            TestFixtures.line("2026-12-24 18:20", y: 0.34),
            TestFixtures.line("微信支付", y: 0.9)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.type, .income)
        XCTAssertTrue(parsed.autoPostable, "阻断原因: \(parsed.blockingReasons.joined(separator: "; "))")
    }
}
