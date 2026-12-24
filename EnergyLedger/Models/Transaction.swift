import Foundation
import SwiftData

enum TransactionType: String, Codable, CaseIterable, Identifiable {
    case expense
    case income
    case refund
    case transfer

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        case .transfer: return "转账"
        }
    }
}

enum TransactionStatus: String, Codable, CaseIterable, Identifiable {
    case posted
    case pending
    case failed
    case refunded
    case needsReview

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .posted: return "已入账"
        case .pending: return "待处理"
        case .failed: return "交易失败"
        case .refunded: return "已退款"
        case .needsReview: return "待确认"
        }
    }
}

/// 注意：本模型在 EnergyLedger 模块内定义，覆盖 SwiftUI / SwiftData 同名 Transaction 类型。
@Model
final class Transaction {
    @Attribute(.unique) var id: UUID
    var amount: Decimal
    var type: TransactionType
    var merchant: String
    var categoryID: UUID?
    var paymentMethod: String?
    var platform: String?
    var transactionDate: Date
    var createdAt: Date
    var remark: String?
    var transactionIdentifier: String?
    var source: String
    var status: TransactionStatus
    var isVerified: Bool

    /// 以下字段为识别链路所需的工程扩展（不保留原始截图）
    var screenshotHash: String?
    var relatedTransactionID: UUID?
    var recognitionConfidence: Double

    init(
        id: UUID = UUID(),
        amount: Decimal,
        type: TransactionType,
        merchant: String,
        categoryID: UUID? = nil,
        paymentMethod: String? = nil,
        platform: String? = nil,
        transactionDate: Date = Date(),
        createdAt: Date = Date(),
        remark: String? = nil,
        transactionIdentifier: String? = nil,
        source: String = "OCR",
        status: TransactionStatus = .posted,
        isVerified: Bool = false,
        screenshotHash: String? = nil,
        relatedTransactionID: UUID? = nil,
        recognitionConfidence: Double = 0
    ) {
        self.id = id
        self.amount = amount
        self.type = type
        self.merchant = merchant
        self.categoryID = categoryID
        self.paymentMethod = paymentMethod
        self.platform = platform
        self.transactionDate = transactionDate
        self.createdAt = createdAt
        self.remark = remark
        self.transactionIdentifier = transactionIdentifier
        self.source = source
        self.status = status
        self.isVerified = isVerified
        self.screenshotHash = screenshotHash
        self.relatedTransactionID = relatedTransactionID
        self.recognitionConfidence = recognitionConfidence
    }
}
