import XCTest
import SwiftData
@testable import EnergyLedger

final class DuplicateTests: XCTestCase {
    private func existing(
        amount: Decimal = Decimal(string: "18.50")!,
        merchant: String = "某便利店",
        platform: String? = "微信支付",
        type: TransactionType = .expense,
        date: Date = TestFixtures.captureDate,
        transactionIdentifier: String? = nil,
        screenshotHash: String? = nil
    ) -> Transaction {
        Transaction(amount: amount, type: type, merchant: merchant, platform: platform,
                    transactionDate: date, transactionIdentifier: transactionIdentifier,
                    screenshotHash: screenshotHash)
    }

    private func candidate(
        amount: Decimal = Decimal(string: "18.50")!,
        merchant: String = "某便利店",
        platform: String? = "微信支付",
        type: TransactionType = .expense,
        date: Date = TestFixtures.captureDate.addingTimeInterval(8),
        transactionIdentifier: String? = nil,
        screenshotHash: String? = nil
    ) -> DuplicateCandidate {
        DuplicateCandidate(amount: amount, merchant: merchant, platform: platform, type: type,
                           transactionDate: date, transactionIdentifier: transactionIdentifier,
                           screenshotHash: screenshotHash)
    }

    func testTransactionIdentifierPriority() {
        let tx = existing(transactionIdentifier: "TX202612240001")
        let hit = DuplicateDetector.isDuplicate(candidate: candidate(transactionIdentifier: "TX202612240001"), existing: [tx])
        XCTAssertEqual(hit?.reason, .transactionID)
    }

    func testSameScreenshotHash() {
        let tx = existing(screenshotHash: "abc123")
        let hit = DuplicateDetector.isDuplicate(candidate: candidate(screenshotHash: "abc123"), existing: [tx])
        XCTAssertEqual(hit?.reason, .screenshotHash)
    }

    func testCompositeWithinWindow() {
        let hit = DuplicateDetector.isDuplicate(candidate: candidate(), existing: [existing()])
        XCTAssertEqual(hit?.reason, .composite)
    }

    func testSameAmountDifferentMerchantIsNotDuplicate() {
        let hit = DuplicateDetector.isDuplicate(candidate: candidate(merchant: "另一家店"), existing: [existing()])
        XCTAssertNil(hit)
    }

    func testSameMerchantAfterWindowIsNotDuplicate() {
        let later = candidate(date: TestFixtures.captureDate.addingTimeInterval(180))
        XCTAssertNil(DuplicateDetector.isDuplicate(candidate: later, existing: [existing()]))
    }

    func testDifferentPlatformIsNotDuplicate() {
        XCTAssertNil(DuplicateDetector.isDuplicate(candidate: candidate(platform: "支付宝"), existing: [existing(platform: "微信支付")]))
    }

    func testRefundNotTreatedAsExpenseDuplicate() {
        XCTAssertNil(DuplicateDetector.isDuplicate(candidate: candidate(type: .refund), existing: [existing(type: .expense)]))
    }
}
