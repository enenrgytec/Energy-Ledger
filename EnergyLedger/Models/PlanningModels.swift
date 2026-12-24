import Foundation
import SwiftData

/// 某年某月的总预算。分类预算单独存于 CategoryBudget，不重复计入总预算。
@Model
final class MonthlyBudget {
    @Attribute(.unique) var id: UUID
    var year: Int
    var month: Int
    var amount: Decimal
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), year: Int, month: Int, amount: Decimal, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.year = year
        self.month = month
        self.amount = amount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 分类预算：按月绑定一个支出分类，独立计算，不累加进总预算。
@Model
final class CategoryBudget {
    @Attribute(.unique) var id: UUID
    var categoryID: UUID
    var amount: Decimal
    var year: Int
    var month: Int
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), categoryID: UUID, amount: Decimal, year: Int, month: Int, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.categoryID = categoryID
        self.amount = amount
        self.year = year
        self.month = month
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 商户规则（内置规则在代码中维护，此表保存用户自定义或覆盖的商户规则）。
@Model
final class MerchantRule {
    @Attribute(.unique) var id: UUID
    var merchantName: String
    var categoryID: UUID?
    var directionRaw: String?
    var keywords: [String]
    var isUserDefined: Bool
    var updatedAt: Date

    var direction: TransactionType? {
        get { directionRaw.flatMap(TransactionType.init(rawValue:)) }
        set { directionRaw = newValue?.rawValue }
    }

    init(
        id: UUID = UUID(),
        merchantName: String,
        categoryID: UUID? = nil,
        direction: TransactionType? = nil,
        keywords: [String] = [],
        isUserDefined: Bool = true,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.merchantName = merchantName
        self.categoryID = categoryID
        self.directionRaw = direction?.rawValue
        self.keywords = keywords
        self.isUserDefined = isUserDefined
        self.updatedAt = updatedAt
    }
}

/// 用户修改某商户分类后沉淀的本地学习规则。
@Model
final class UserClassificationRule {
    @Attribute(.unique) var id: UUID
    var originalMerchant: String
    var correctedCategoryID: UUID
    var applyToFutureTransactions: Bool
    var hitCount: Int
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        originalMerchant: String,
        correctedCategoryID: UUID,
        applyToFutureTransactions: Bool = true,
        hitCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.originalMerchant = CategoryClassifier.normalize(originalMerchant)
        self.correctedCategoryID = correctedCategoryID
        self.applyToFutureTransactions = applyToFutureTransactions
        self.hitCount = hitCount
        self.updatedAt = updatedAt
    }
}

/// Excel/CSV 导入记录，用于追溯与防重复导入统计。
@Model
final class ImportRecord {
    @Attribute(.unique) var id: UUID
    var fileName: String
    var importDate: Date
    var totalRows: Int
    var successRows: Int
    var duplicateRows: Int
    var failedRows: Int
    var sheetName: String?
    var sourceKind: String

    init(
        id: UUID = UUID(),
        fileName: String,
        importDate: Date = Date(),
        totalRows: Int,
        successRows: Int,
        duplicateRows: Int,
        failedRows: Int,
        sheetName: String? = nil,
        sourceKind: String = "XLSX"
    ) {
        self.id = id
        self.fileName = fileName
        self.importDate = importDate
        self.totalRows = totalRows
        self.successRows = successRows
        self.duplicateRows = duplicateRows
        self.failedRows = failedRows
        self.sheetName = sheetName
        self.sourceKind = sourceKind
    }
}
