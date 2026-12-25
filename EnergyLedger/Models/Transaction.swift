import Foundation
import SwiftData

enum TransactionType: String, Codable, CaseIterable, Identifiable {
    case expense
    case income
    case refund
    case transfer
    case unknown

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        case .transfer: return "转账"
        case .unknown: return "待核实"
        }
    }

    /// 参与分类时使用的分类类型。退款/转账/待核实都从支出分类中匹配，绝不因未知而落到收入。
    var categoryType: CategoryType {
        switch self {
        case .income: return .income
        case .refund: return .income
        default: return .expense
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
        case .pending: return "待付款"
        case .failed: return "交易失败"
        case .refunded: return "已退款"
        case .needsReview: return "待确认"
        }
    }
}

enum VerificationStatus: String, Codable, CaseIterable, Identifiable {
    case confirmed
    case needsReview
    case edited

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .confirmed: return "已确认"
        case .needsReview: return "待核实"
        case .edited: return "已修改"
        }
    }
}

enum TransactionSourceKind: String, Codable, CaseIterable {
    case screenshot
    case photo
    case campusCard
    case voice
    case excel
    case manual
    case other

    var displayName: String {
        switch self {
        case .screenshot: return "截图识别"
        case .photo: return "照片识别"
        case .campusCard: return "校园卡识别"
        case .voice: return "语音记账"
        case .excel: return "Excel 导入"
        case .manual: return "手动记账"
        case .other: return "其他"
        }
    }

    var transactionSource: String {
        switch self {
        case .screenshot: return "OCR"
        case .photo: return "照片记账"
        case .campusCard: return "校园卡识别"
        case .voice: return "语音记账"
        case .excel: return "Excel 导入"
        case .manual: return "手动记账"
        case .other: return "其他"
        }
    }

    static func from(_ raw: String) -> TransactionSourceKind {
        let lower = raw.lowercased()
        if lower.contains("校园卡") || lower.contains("campus") { return .campusCard }
        if lower.contains("voice") || lower.contains("语音") { return .voice }
        if lower.contains("photo") || lower.contains("照片") || lower.contains("拍照") || lower.contains("相册") || lower.contains("图片") { return .photo }
        if lower.contains("ocr") || lower.contains("截图") || lower.contains("快捷") { return .screenshot }
        if lower.contains("excel") || lower.contains("xlsx") || lower.contains("导入") || lower.contains("表格") { return .excel }
        if lower.contains("manual") || lower.contains("手动") || lower.contains("人工") { return .manual }
        return .other
    }
}

/// 交易方向与消费分类完全独立：type 只表达钱的方向，categoryID 才表达消费类别。
/// 新增字段全部为可选或布尔标志，保证旧版本 SwiftData store 可轻量迁移且不丢旧账单。
@Model
final class Transaction {
    @Attribute(.unique) var id: UUID
    /// 金额统一 Decimal。金额缺失时此值为 0 且 hasAmount == false，财务计算会排除该记录，绝不伪装成 0 元正常账单。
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

    /// 识别链路扩展
    var screenshotHash: String?
    var relatedTransactionID: UUID?
    var recognitionConfidence: Double

    /// 2.0 扩展字段（可选存储，兼容旧库）
    var verificationRaw: String?
    var amountMissing: Bool?
    var ocrSummary: String?
    var reviewReason: String?
    var productName: String?

    /// 2.1 扩展字段（全部可选，旧库轻量迁移默认视为计入收支/预算）
    /// 原始备注全文（Excel 导入时保留，不因商户提取而丢失）
    var originalDescription: String?
    /// 原始分类文本（如咔皮「餐饮 / 奶茶」），映射后仍保留
    var originalCategory: String?
    /// 是否计入收支汇总；nil 视为 true
    var includeInIncomeExpense: Bool?
    /// 是否计入预算消费；nil 视为 true
    var includeInBudget: Bool?
    /// 内部转账的转入 / 转出账户
    var transferInAccount: String?
    var transferOutAccount: String?

    /// 0 = 已确认；1 = 待核实（需要用户关注）；2 = 已确认且已被用户修改
    var verificationStatus: VerificationStatus {
        get {
            if let raw = verificationRaw, let value = VerificationStatus(rawValue: raw) { return value }
            return status == .needsReview ? .needsReview : .confirmed
        }
        set { verificationRaw = newValue.rawValue }
    }

    /// 金额是否有效。旧版本账单 amountMissing 为 nil，视为有效金额。
    var hasAmount: Bool {
        get { !(amountMissing ?? false) }
        set { amountMissing = !newValue }
    }

    var sourceKind: TransactionSourceKind { TransactionSourceKind.from(source) }

    var countsInIncomeExpense: Bool { includeInIncomeExpense ?? true }
    var countsInBudget: Bool { includeInBudget ?? true }

    var isCountedForFinance: Bool {
        guard hasAmount, type != .unknown, type != .transfer, countsInIncomeExpense else { return false }
        switch status {
        case .failed, .pending: return false
        default: return true
        }
    }

    /// 是否参与预算消费统计（独立于「计入收支」的 includeInBudget 开关）。
    var isCountedForBudget: Bool {
        guard hasAmount, type != .unknown, type != .transfer, countsInBudget else { return false }
        switch status {
        case .failed, .pending: return false
        default: return true
        }
    }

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
        hasAmount: Bool = true,
        screenshotHash: String? = nil,
        relatedTransactionID: UUID? = nil,
        recognitionConfidence: Double = 0,
        verificationStatus: VerificationStatus? = nil,
        ocrSummary: String? = nil,
        reviewReason: String? = nil,
        productName: String? = nil,
        originalDescription: String? = nil,
        originalCategory: String? = nil,
        includeInIncomeExpense: Bool? = nil,
        includeInBudget: Bool? = nil,
        transferInAccount: String? = nil,
        transferOutAccount: String? = nil
    ) {
        self.id = id
        self.amount = amount
        self.amountMissing = !hasAmount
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
        self.verificationRaw = (verificationStatus ?? (status == .needsReview ? .needsReview : .confirmed)).rawValue
        self.ocrSummary = ocrSummary
        self.reviewReason = reviewReason
        self.productName = productName
        self.originalDescription = originalDescription
        self.originalCategory = originalCategory
        self.includeInIncomeExpense = includeInIncomeExpense
        self.includeInBudget = includeInBudget
        self.transferInAccount = transferInAccount
        self.transferOutAccount = transferOutAccount
    }
}
