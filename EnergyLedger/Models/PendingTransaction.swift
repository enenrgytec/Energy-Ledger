import Foundation
import SwiftData

/// 异常识别队列。screenshotData 存放 AES-256-GCM 密文，不存放明文截图。
@Model
final class PendingTransaction {
    @Attribute(.unique) var id: UUID
    var recognizedText: String
    var candidateAmount: Decimal?
    var candidateMerchant: String?
    var candidateDate: Date?
    var screenshotData: Data?
    var isScreenshotEncrypted: Bool
    var confidence: Double
    var createdAt: Date
    var failureReason: String?
    var candidateType: TransactionType?
    var candidatePlatform: String?
    var candidatePaymentMethod: String?
    var candidateTransactionIdentifier: String?
    var suggestedCategoryID: UUID?

    init(
        id: UUID = UUID(),
        recognizedText: String,
        candidateAmount: Decimal? = nil,
        candidateMerchant: String? = nil,
        candidateDate: Date? = nil,
        screenshotData: Data? = nil,
        isScreenshotEncrypted: Bool = true,
        confidence: Double = 0,
        createdAt: Date = Date(),
        failureReason: String? = nil,
        candidateType: TransactionType? = nil,
        candidatePlatform: String? = nil,
        candidatePaymentMethod: String? = nil,
        candidateTransactionIdentifier: String? = nil,
        suggestedCategoryID: UUID? = nil
    ) {
        self.id = id
        self.recognizedText = recognizedText
        self.candidateAmount = candidateAmount
        self.candidateMerchant = candidateMerchant
        self.candidateDate = candidateDate
        self.screenshotData = screenshotData
        self.isScreenshotEncrypted = isScreenshotEncrypted
        self.confidence = confidence
        self.createdAt = createdAt
        self.failureReason = failureReason
        self.candidateType = candidateType
        self.candidatePlatform = candidatePlatform
        self.candidatePaymentMethod = candidatePaymentMethod
        self.candidateTransactionIdentifier = candidateTransactionIdentifier
        self.suggestedCategoryID = suggestedCategoryID
    }
}
