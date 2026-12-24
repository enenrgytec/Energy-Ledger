import XCTest
import SwiftData
@testable import EnergyLedger

final class ConfidenceTests: XCTestCase {
    func testHighOCRConfidenceAloneCannotMakeAmbiguousAmountPostable() {
        // 所有行 OCR 置信度都是 0.99，但金额存在两个强候选
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", confidence: 0.99, y: 0.82, height: 0.030),
            TestFixtures.line("金额：¥50.00", confidence: 0.99, y: 0.64, height: 0.045),
            TestFixtures.line("实付：¥45.00", confidence: 0.99, y: 0.54, height: 0.045),
            TestFixtures.line("商户：某超市", confidence: 0.99, y: 0.44),
            TestFixtures.line("2026-12-24 18:20", confidence: 0.99, y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertFalse(parsed.autoPostable)
        XCTAssertTrue(parsed.blockingReasons.contains("存在多个候选金额，无法唯一确定"))
    }

    func testMissingStatusBlocksAutoPost() {
        let lines: [OCRLine] = [
            TestFixtures.line("¥18.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：某便利店", y: 0.50),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.status, .needsReview)
        XCTAssertEqual(parsed.statusScore, 0)
        XCTAssertFalse(parsed.autoPostable)
    }

    func testMissingDateBlocksAutoPost() {
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", y: 0.82, height: 0.030),
            TestFixtures.line("¥18.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：某便利店", y: 0.50)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: TestFixtures.fixedCalendar)
        XCTAssertNil(parsed.transactionDate)
        XCTAssertFalse(parsed.autoPostable)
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
