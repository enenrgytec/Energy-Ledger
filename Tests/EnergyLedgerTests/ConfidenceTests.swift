import XCTest
import SwiftData
@testable import EnergyLedger

final class ConfidenceTests: XCTestCase {
    func testAmbiguousAmountStillPicksLabeledAmountAndAutoPosts() {
        // 2.2：两个强候选金额时按标签强度选「实付 ¥45.00」，置信度仅作诊断，不再阻止自动入账。
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", confidence: 0.99, y: 0.82, height: 0.030),
            TestFixtures.line("金额：¥50.00", confidence: 0.99, y: 0.64, height: 0.045),
            TestFixtures.line("实付：¥45.00", confidence: 0.99, y: 0.54, height: 0.045),
            TestFixtures.line("商户：某超市", confidence: 0.99, y: 0.44),
            TestFixtures.line("2026-12-24 18:20", confidence: 0.99, y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "45.00"))
        XCTAssertTrue(parsed.autoPostable)
        XCTAssertTrue(parsed.warningReasons.contains { $0.contains("存在多个金额候选") })
        XCTAssertTrue(parsed.blockingReasons.isEmpty, "实际阻断: \(parsed.blockingReasons)")
    }

    func testMissingStatusStillAutoPostsAsExpense() {
        // 页面没有「支付成功」字样（例如列表流水、订单详情）时仍按金额自动入账，绝不默认成收入。
        let lines: [OCRLine] = [
            TestFixtures.line("¥18.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：某便利店", y: 0.50),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.status, .needsReview)
        XCTAssertEqual(parsed.statusScore, 0)
        XCTAssertTrue(parsed.autoPostable, "实际阻断: \(parsed.blockingReasons)")
        XCTAssertEqual(parsed.amount, Decimal(string: "18.50"))
        XCTAssertNotEqual(parsed.type, .income, "缺少状态词绝不能默认成收入")
        XCTAssertEqual(parsed.direction, .expense)
    }

    func testMissingDateStillAutoPostsUsingCaptureDate() {
        // 缺少交易时间时由上层使用截图时刻，不得阻止入账。
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", y: 0.82, height: 0.030),
            TestFixtures.line("¥18.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：某便利店", y: 0.50)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertNil(parsed.transactionDate)
        XCTAssertTrue(parsed.autoPostable, "实际阻断: \(parsed.blockingReasons)")
        XCTAssertTrue(parsed.warningReasons.contains("未识别到交易时间，将使用截图时间"))
    }

    func testFieldScoresAreReportedSeparately() {
        let parsed = TransactionParser.parse(lines: TestFixtures.wechatSuccess, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertGreaterThan(parsed.amountScore, AppConfiguration.minimumAmountScore)
        XCTAssertGreaterThan(parsed.statusScore, AppConfiguration.minimumStatusScore)
        XCTAssertGreaterThan(parsed.merchantScore, AppConfiguration.minimumMerchantScore)
        XCTAssertGreaterThan(parsed.dateScore, AppConfiguration.minimumDateScore)
        XCTAssertGreaterThan(parsed.overallConfidence, AppConfiguration.minimumOverallConfidence)
    }
}
