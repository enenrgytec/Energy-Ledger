import Foundation

// MARK: - 备份格式常量

/// `.energybackup` 容器与旧版 JSON 的格式常量。
/// 容器结构：manifest.json / data.json / attachments/{images,audio,documents}/ / checksums.json
enum BackupFormat {
    static let archiveExtension = "energybackup"
    static let manifestFile = "manifest.json"
    static let dataFile = "data.json"
    static let checksumsFile = "checksums.json"
    static let attachmentsDirectory = "attachments"
    static let imagesDirectory = "attachments/images/"
    static let audioDirectory = "attachments/audio/"
    static let documentsDirectory = "attachments/documents/"
    /// 当前写出的备份容器版本
    static let backupFormatVersion = 1
    /// 当前 SwiftData 数据库结构版本（2.5 未改动模型结构）
    static let databaseSchemaVersion = 1
    static let checksumAlgorithm = "SHA-256"
    /// 旧版 JSON 导出格式版本（transactions/categories/budgets 子集）
    static let legacyJSONVersion = 1
    /// 新版完整 JSON 导出格式版本（全部数据，不含附件字节）
    static let currentJSONVersion = 2
}

enum BackupError: LocalizedError, Equatable {
    case invalidFormat
    case emptyFile
    case unreadableFile(String)
    case fileReadFailed(String)
    case fileTooLarge(Int)
    case corruptArchive(String)
    case checksumMismatch(String)
    case missingFile(String)
    case unexpectedFile(String)
    case unsupportedBackupVersion(Int)
    case unsupportedSchemaVersion(Int)
    case unsupportedJSONVersion(Int)
    case manifestMismatch(String)
    case invalidJSON(String)
    case invalidRecord(String)
    case duplicateIdentifier(String)
    case restoreFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "无法识别的备份格式：既不是 .energybackup 归档，也不是 Energy 记账 JSON 备份。"
        case .emptyFile:
            return "所选文件为空（0 字节），没有可导入的内容。"
        case .unreadableFile(let reason):
            return "无法读取所选文件：\(reason)"
        case .fileReadFailed(let reason):
            return "文件无法读取：\(reason)"
        case .fileTooLarge(let bytes):
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            return "文件过大（\(size)），超过 \(BackupError.maxImportFileSizeText) 的导入上限。"
        case .corruptArchive(let reason):
            return "备份文件已损坏：\(reason)"
        case .checksumMismatch(let file):
            return "备份文件完整性校验失败：\(file) 的 SHA-256 与 checksums.json 不一致，文件可能已损坏或被修改。"
        case .missingFile(let name):
            return "备份文件不完整：缺少 \(name)。"
        case .unexpectedFile(let name):
            return "备份文件包含未登记的多余内容：\(name)，已拒绝恢复。"
        case .unsupportedBackupVersion(let version):
            return "不兼容的备份格式版本：\(version)（当前支持 \(BackupFormat.backupFormatVersion)）。请升级 App 后再导入。"
        case .unsupportedSchemaVersion(let version):
            return "不兼容的数据库结构版本：\(version)（当前支持 \(BackupFormat.databaseSchemaVersion)）。请升级 App 后再导入。"
        case .unsupportedJSONVersion(let version):
            return "不兼容的 JSON 备份版本：\(version)（当前支持 1 与 2）。"
        case .manifestMismatch(let reason):
            return "备份清单与内容不一致：\(reason)"
        case .invalidJSON(let reason):
            return "JSON 备份内容无法解析：\(reason)"
        case .invalidRecord(let reason):
            return "备份记录无效：\(reason)"
        case .duplicateIdentifier(let reason):
            return "备份包含重复标识：\(reason)，已拒绝恢复。"
        case .restoreFailed(let reason):
            return "恢复失败，原始数据库已保留：\(reason)"
        case .writeFailed(let reason):
            return "写入备份文件失败：\(reason)"
        }
    }

    /// 导入失败的分类标题（界面用于区分：文件无法读取 / 文件格式错误 / JSON 解析失败 /
    /// 备份版本不兼容 / 数据模型转换失败 / 数据库写入失败）。
    var categoryTitle: String {
        switch self {
        case .unreadableFile, .fileReadFailed, .fileTooLarge, .emptyFile:
            return "文件无法读取"
        case .invalidFormat:
            return "文件格式错误"
        case .invalidJSON:
            return "JSON 解析失败"
        case .corruptArchive, .checksumMismatch, .missingFile, .unexpectedFile, .manifestMismatch:
            return "备份文件完整性校验失败"
        case .unsupportedBackupVersion, .unsupportedSchemaVersion, .unsupportedJSONVersion:
            return "备份版本不兼容"
        case .invalidRecord, .duplicateIdentifier:
            return "数据模型转换失败"
        case .restoreFailed:
            return "数据库写入失败"
        case .writeFailed:
            return "文件保存失败"
        }
    }

    static let maxImportFileSize = 128 * 1024 * 1024
    static let maxImportFileSizeText = "128 MB"
}

// MARK: - 金额编解码（Decimal 精确保留）

enum BackupDecimalCodec {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func string(_ value: Decimal) -> String {
        NSDecimalNumber(decimal: value).stringValue
    }

    static func decimal(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 仅接受标准十进制写法（可选正负号与科学计数法）；不做前缀截断。
        // "12abc" / "1,234.56" 这类字符串必须判为非法，不能静默变成 12 / 1。
        guard trimmed.range(of: #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"#,
                            options: .regularExpression) != nil else {
            return nil
        }
        return Decimal(string: trimmed, locale: posix) ?? Decimal(string: trimmed)
    }
}

// MARK: - manifest.json

struct BackupManifest: Codable {
    var backupFormatVersion: Int
    var appName: String
    var appVersion: String
    var databaseSchemaVersion: Int
    var backupCreatedAt: Date
    var currency: String
    /// 各业务实体的记录数量（与 data.json 中数组数量一一对应）
    var dataRecordCounts: [String: Int]
    /// 附件数量（images / audio / documents）
    var attachmentCounts: [String: Int]
}

// MARK: - checksums.json

struct BackupChecksums: Codable {
    var algorithm: String
    var files: [String: String]
}

// MARK: - 用户设置（仅可移植偏好；不含钥匙串凭据/系统权限）

/// 备份携带的非敏感用户偏好。全部为可选：旧备份缺少某字段时保留当前值或使用默认值。
struct BackupSettings: Codable, Equatable {
    var autoBookEnabled: Bool?
    var successNotificationEnabled: Bool?
    var budgetAlertEnabled: Bool?
    var dailySummaryEnabled: Bool?
    var monthlyReportEnabled: Bool?
    var currency: String?
    var defaultMonthlyBudget: String?
    var budgetWarningThreshold: Double?
    var appearance: String?
    var setupCompleted: Bool?
    var setupGuideShown: Bool?

    init() {}

    static func capture(from defaults: UserDefaults) -> BackupSettings {
        var settings = BackupSettings()
        settings.autoBookEnabled = optionalBool(AppConfiguration.DefaultsKey.autoBookEnabled, defaults)
        settings.successNotificationEnabled = optionalBool(AppConfiguration.DefaultsKey.successNotificationEnabled, defaults)
        settings.budgetAlertEnabled = optionalBool(AppConfiguration.DefaultsKey.budgetAlertEnabled, defaults)
        settings.dailySummaryEnabled = optionalBool(AppConfiguration.DefaultsKey.dailySummaryEnabled, defaults)
        settings.monthlyReportEnabled = optionalBool(AppConfiguration.DefaultsKey.monthlyReportEnabled, defaults)
        settings.currency = defaults.object(forKey: AppConfiguration.DefaultsKey.currency) as? String
        settings.defaultMonthlyBudget = defaults.object(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget) as? String
        if defaults.object(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold) != nil {
            settings.budgetWarningThreshold = defaults.double(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
        }
        settings.appearance = defaults.object(forKey: AppConfiguration.DefaultsKey.appearance) as? String
        settings.setupCompleted = optionalBool(AppConfiguration.DefaultsKey.setupCompleted, defaults)
        settings.setupGuideShown = optionalBool(AppConfiguration.DefaultsKey.setupGuideShown, defaults)
        return settings
    }

    private static func optionalBool(_ key: String, _ defaults: UserDefaults) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    /// 将备份中的设置写回本机；返回实际写入的键名。未包含（nil）的字段保持当前值不动。
    @discardableResult
    func apply(to defaults: UserDefaults) -> [String] {
        var applied: [String] = []
        if let v = autoBookEnabled {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.autoBookEnabled)
            applied.append("入账成功后发送通知")
        }
        if let v = successNotificationEnabled {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.successNotificationEnabled)
            applied.append("成功通知")
        }
        if let v = budgetAlertEnabled {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled)
            applied.append("预算提醒")
        }
        if let v = dailySummaryEnabled {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.dailySummaryEnabled)
            applied.append("每日汇总")
        }
        if let v = monthlyReportEnabled {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled)
            applied.append("月度报告")
        }
        if let v = currency, !v.isEmpty {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.currency)
            applied.append("默认货币")
        }
        if let v = defaultMonthlyBudget {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
            applied.append("默认月预算")
        }
        if let v = budgetWarningThreshold {
            let clamped = min(0.95, max(0.5, v))
            defaults.set(clamped, forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
            applied.append("预算提醒阈值")
        }
        if let v = appearance, ["system", "light", "dark"].contains(v) {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.appearance)
            applied.append("外观")
        }
        if let v = setupCompleted {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.setupCompleted)
            applied.append("初始化状态")
        }
        if let v = setupGuideShown {
            defaults.set(v, forKey: AppConfiguration.DefaultsKey.setupGuideShown)
            applied.append("引导已完成")
        }
        return applied
    }
}

// MARK: - 模型 DTO（完整字段 + UUID + 关联关系）

struct TransactionDTO: Codable {
    var id: UUID
    var amount: String
    var type: String
    var merchant: String
    var categoryID: UUID?
    var paymentMethod: String?
    var platform: String?
    var transactionDate: Date
    var createdAt: Date
    var remark: String?
    var transactionIdentifier: String?
    var source: String
    var status: String
    var isVerified: Bool
    var screenshotHash: String?
    var relatedTransactionID: UUID?
    var recognitionConfidence: Double
    var verificationRaw: String?
    var amountMissing: Bool?
    var ocrSummary: String?
    var reviewReason: String?
    var productName: String?
    var originalDescription: String?
    var originalCategory: String?
    var includeInIncomeExpense: Bool?
    var includeInBudget: Bool?
    var transferInAccount: String?
    var transferOutAccount: String?
}

extension TransactionDTO {
    init(transaction tx: Transaction) {
        id = tx.id
        amount = BackupDecimalCodec.string(tx.amount)
        type = tx.type.rawValue
        merchant = tx.merchant
        categoryID = tx.categoryID
        paymentMethod = tx.paymentMethod
        platform = tx.platform
        transactionDate = tx.transactionDate
        createdAt = tx.createdAt
        remark = tx.remark
        transactionIdentifier = tx.transactionIdentifier
        source = tx.source
        status = tx.status.rawValue
        isVerified = tx.isVerified
        screenshotHash = tx.screenshotHash
        relatedTransactionID = tx.relatedTransactionID
        recognitionConfidence = tx.recognitionConfidence
        verificationRaw = tx.verificationRaw
        amountMissing = tx.amountMissing
        ocrSummary = tx.ocrSummary
        reviewReason = tx.reviewReason
        productName = tx.productName
        originalDescription = tx.originalDescription
        originalCategory = tx.originalCategory
        includeInIncomeExpense = tx.includeInIncomeExpense
        includeInBudget = tx.includeInBudget
        transferInAccount = tx.transferInAccount
        transferOutAccount = tx.transferOutAccount
    }
}

struct CategoryDTO: Codable {
    var id: UUID
    var name: String
    var icon: String
    var color: String
    var type: String
    var keywords: [String]
    var sortOrder: Int
}

extension CategoryDTO {
    init(category: Category) {
        id = category.id
        name = category.name
        icon = category.icon
        color = category.color
        type = category.type.rawValue
        keywords = category.keywords
        sortOrder = category.sortOrder
    }
}

struct BudgetDTO: Codable {
    var id: UUID
    var name: String
    var amount: String
    var categoryID: UUID?
    var startDate: Date
    var endDate: Date
}

extension BudgetDTO {
    init(budget: Budget) {
        id = budget.id
        name = budget.name
        amount = BackupDecimalCodec.string(budget.amount)
        categoryID = budget.categoryID
        startDate = budget.startDate
        endDate = budget.endDate
    }
}

struct MonthlyBudgetDTO: Codable {
    var id: UUID
    var year: Int
    var month: Int
    var amount: String
    var createdAt: Date
    var updatedAt: Date
}

extension MonthlyBudgetDTO {
    init(budget: MonthlyBudget) {
        id = budget.id
        year = budget.year
        month = budget.month
        amount = BackupDecimalCodec.string(budget.amount)
        createdAt = budget.createdAt
        updatedAt = budget.updatedAt
    }
}

struct CategoryBudgetDTO: Codable {
    var id: UUID
    var categoryID: UUID
    var amount: String
    var year: Int
    var month: Int
    var createdAt: Date
    var updatedAt: Date
}

extension CategoryBudgetDTO {
    init(budget: CategoryBudget) {
        id = budget.id
        categoryID = budget.categoryID
        amount = BackupDecimalCodec.string(budget.amount)
        year = budget.year
        month = budget.month
        createdAt = budget.createdAt
        updatedAt = budget.updatedAt
    }
}

struct MerchantRuleDTO: Codable {
    var id: UUID
    var merchantName: String
    var categoryID: UUID?
    var directionRaw: String?
    var keywords: [String]
    var isUserDefined: Bool
    var updatedAt: Date
}

extension MerchantRuleDTO {
    init(rule: MerchantRule) {
        id = rule.id
        merchantName = rule.merchantName
        categoryID = rule.categoryID
        directionRaw = rule.directionRaw
        keywords = rule.keywords
        isUserDefined = rule.isUserDefined
        updatedAt = rule.updatedAt
    }
}

struct UserClassificationRuleDTO: Codable {
    var id: UUID
    var originalMerchant: String
    var correctedCategoryID: UUID
    var applyToFutureTransactions: Bool
    var hitCount: Int
    var updatedAt: Date
}

extension UserClassificationRuleDTO {
    init(rule: UserClassificationRule) {
        id = rule.id
        originalMerchant = rule.originalMerchant
        correctedCategoryID = rule.correctedCategoryID
        applyToFutureTransactions = rule.applyToFutureTransactions
        hitCount = rule.hitCount
        updatedAt = rule.updatedAt
    }
}

struct ImportRecordDTO: Codable {
    var id: UUID
    var fileName: String
    var importDate: Date
    var totalRows: Int
    var successRows: Int
    var duplicateRows: Int
    var failedRows: Int
    var sheetName: String?
    var sourceKind: String
}

extension ImportRecordDTO {
    init(record: ImportRecord) {
        id = record.id
        fileName = record.fileName
        importDate = record.importDate
        totalRows = record.totalRows
        successRows = record.successRows
        duplicateRows = record.duplicateRows
        failedRows = record.failedRows
        sheetName = record.sheetName
        sourceKind = record.sourceKind
    }
}

struct AccountDTO: Codable {
    var id: UUID
    var name: String
    var type: String
    var balance: String
    var lastFourDigits: String?
    var isDefault: Bool
}

extension AccountDTO {
    init(account: Account) {
        id = account.id
        name = account.name
        type = account.type.rawValue
        balance = BackupDecimalCodec.string(account.balance)
        lastFourDigits = account.lastFourDigits
        isDefault = account.isDefault
    }
}

struct PendingTransactionDTO: Codable {
    var id: UUID
    var recognizedText: String
    var candidateAmount: String?
    var candidateMerchant: String?
    var candidateDate: Date?
    var isScreenshotEncrypted: Bool
    var confidence: Double
    var createdAt: Date
    var failureReason: String?
    var candidateType: String?
    var candidatePlatform: String?
    var candidatePaymentMethod: String?
    var candidateTransactionIdentifier: String?
    var suggestedCategoryID: UUID?
    /// `.energybackup` 包内附件路径（仅加密待处理截图，位于 attachments/images/）；
    /// JSON 导出不包含附件字节，此字段为 nil。
    var screenshotAttachment: String?
}

extension PendingTransactionDTO {
    init(pending: PendingTransaction, screenshotAttachment: String?) {
        id = pending.id
        recognizedText = pending.recognizedText
        candidateAmount = pending.candidateAmount.map(BackupDecimalCodec.string)
        candidateMerchant = pending.candidateMerchant
        candidateDate = pending.candidateDate
        isScreenshotEncrypted = pending.isScreenshotEncrypted
        confidence = pending.confidence
        createdAt = pending.createdAt
        failureReason = pending.failureReason
        candidateType = pending.candidateType?.rawValue
        candidatePlatform = pending.candidatePlatform
        candidatePaymentMethod = pending.candidatePaymentMethod
        candidateTransactionIdentifier = pending.candidateTransactionIdentifier
        suggestedCategoryID = pending.suggestedCategoryID
        self.screenshotAttachment = screenshotAttachment
    }
}

struct CategoryPreferenceDTO: Codable {
    var merchant: String
    var categoryID: UUID
    var hitCount: Int
    var updatedAt: Date
}

extension CategoryPreferenceDTO {
    init(preference: CategoryPreference) {
        merchant = preference.merchant
        categoryID = preference.categoryID
        hitCount = preference.hitCount
        updatedAt = preference.updatedAt
    }
}

// MARK: - data.json

struct BackupDataDocument: Codable {
    var formatVersion: Int
    var databaseSchemaVersion: Int
    var currency: String
    var transactions: [TransactionDTO]
    var categories: [CategoryDTO]
    var budgets: [BudgetDTO]
    var monthlyBudgets: [MonthlyBudgetDTO]
    var categoryBudgets: [CategoryBudgetDTO]
    var merchantRules: [MerchantRuleDTO]
    var userClassificationRules: [UserClassificationRuleDTO]
    var importRecords: [ImportRecordDTO]
    var accounts: [AccountDTO]
    var pendingTransactions: [PendingTransactionDTO]
    var categoryPreferences: [CategoryPreferenceDTO]
    var settings: BackupSettings

    enum CodingKeys: String, CodingKey {
        case formatVersion, databaseSchemaVersion, currency, transactions, categories, budgets
        case monthlyBudgets, categoryBudgets, merchantRules, userClassificationRules
        case importRecords, accounts, pendingTransactions, categoryPreferences, settings
    }

    init(formatVersion: Int = BackupFormat.backupFormatVersion,
         databaseSchemaVersion: Int = BackupFormat.databaseSchemaVersion,
         currency: String,
         transactions: [TransactionDTO],
         categories: [CategoryDTO],
         budgets: [BudgetDTO],
         monthlyBudgets: [MonthlyBudgetDTO],
         categoryBudgets: [CategoryBudgetDTO],
         merchantRules: [MerchantRuleDTO],
         userClassificationRules: [UserClassificationRuleDTO],
         importRecords: [ImportRecordDTO],
         accounts: [AccountDTO],
         pendingTransactions: [PendingTransactionDTO],
         categoryPreferences: [CategoryPreferenceDTO],
         settings: BackupSettings) {
        self.formatVersion = formatVersion
        self.databaseSchemaVersion = databaseSchemaVersion
        self.currency = currency
        self.transactions = transactions
        self.categories = categories
        self.budgets = budgets
        self.monthlyBudgets = monthlyBudgets
        self.categoryBudgets = categoryBudgets
        self.merchantRules = merchantRules
        self.userClassificationRules = userClassificationRules
        self.importRecords = importRecords
        self.accounts = accounts
        self.pendingTransactions = pendingTransactions
        self.categoryPreferences = categoryPreferences
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try c.decodeIfPresent(Int.self, forKey: .formatVersion) ?? BackupFormat.backupFormatVersion
        databaseSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .databaseSchemaVersion) ?? BackupFormat.databaseSchemaVersion
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? AppConfiguration.defaultCurrency
        transactions = try c.decodeIfPresent([TransactionDTO].self, forKey: .transactions) ?? []
        categories = try c.decodeIfPresent([CategoryDTO].self, forKey: .categories) ?? []
        budgets = try c.decodeIfPresent([BudgetDTO].self, forKey: .budgets) ?? []
        monthlyBudgets = try c.decodeIfPresent([MonthlyBudgetDTO].self, forKey: .monthlyBudgets) ?? []
        categoryBudgets = try c.decodeIfPresent([CategoryBudgetDTO].self, forKey: .categoryBudgets) ?? []
        merchantRules = try c.decodeIfPresent([MerchantRuleDTO].self, forKey: .merchantRules) ?? []
        userClassificationRules = try c.decodeIfPresent([UserClassificationRuleDTO].self, forKey: .userClassificationRules) ?? []
        importRecords = try c.decodeIfPresent([ImportRecordDTO].self, forKey: .importRecords) ?? []
        accounts = try c.decodeIfPresent([AccountDTO].self, forKey: .accounts) ?? []
        pendingTransactions = try c.decodeIfPresent([PendingTransactionDTO].self, forKey: .pendingTransactions) ?? []
        categoryPreferences = try c.decodeIfPresent([CategoryPreferenceDTO].self, forKey: .categoryPreferences) ?? []
        settings = try c.decodeIfPresent(BackupSettings.self, forKey: .settings) ?? BackupSettings()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(databaseSchemaVersion, forKey: .databaseSchemaVersion)
        try c.encode(currency, forKey: .currency)
        try c.encode(transactions, forKey: .transactions)
        try c.encode(categories, forKey: .categories)
        try c.encode(budgets, forKey: .budgets)
        try c.encode(monthlyBudgets, forKey: .monthlyBudgets)
        try c.encode(categoryBudgets, forKey: .categoryBudgets)
        try c.encode(merchantRules, forKey: .merchantRules)
        try c.encode(userClassificationRules, forKey: .userClassificationRules)
        try c.encode(importRecords, forKey: .importRecords)
        try c.encode(accounts, forKey: .accounts)
        try c.encode(pendingTransactions, forKey: .pendingTransactions)
        try c.encode(categoryPreferences, forKey: .categoryPreferences)
        try c.encode(settings, forKey: .settings)
    }
}

// MARK: - 内存快照 / 导入候选 / 预览 / 恢复选项与报告

struct BackupSnapshot {
    var currency: String
    var transactions: [TransactionDTO]
    var categories: [CategoryDTO]
    var budgets: [BudgetDTO]
    var monthlyBudgets: [MonthlyBudgetDTO]
    var categoryBudgets: [CategoryBudgetDTO]
    var merchantRules: [MerchantRuleDTO]
    var userClassificationRules: [UserClassificationRuleDTO]
    var importRecords: [ImportRecordDTO]
    var accounts: [AccountDTO]
    var pendingTransactions: [PendingTransactionDTO]
    var categoryPreferences: [CategoryPreferenceDTO]
    var settings: BackupSettings
    /// 附件在归档内的路径 → 二进制内容；当前仅含待处理队列的 AES-256-GCM 加密截图。
    var attachments: [String: Data]
}

extension BackupSnapshot {
    var recordCounts: [String: Int] {
        [
            "transactions": transactions.count,
            "categories": categories.count,
            "budgets": budgets.count,
            "monthlyBudgets": monthlyBudgets.count,
            "categoryBudgets": categoryBudgets.count,
            "merchantRules": merchantRules.count,
            "userClassificationRules": userClassificationRules.count,
            "importRecords": importRecords.count,
            "accounts": accounts.count,
            "pendingTransactions": pendingTransactions.count,
            "categoryPreferences": categoryPreferences.count
        ]
    }

    var attachmentCounts: [String: Int] {
        var counts = ["images": 0, "audio": 0, "documents": 0]
        for path in attachments.keys {
            if path.hasPrefix(BackupFormat.imagesDirectory) { counts["images", default: 0] += 1 }
            else if path.hasPrefix(BackupFormat.audioDirectory) { counts["audio", default: 0] += 1 }
            else if path.hasPrefix(BackupFormat.documentsDirectory) { counts["documents", default: 0] += 1 }
        }
        return counts
    }

    var totalRecords: Int { recordCounts.values.reduce(0, +) }

    var expenseCount: Int { transactions.filter { $0.type == TransactionType.expense.rawValue }.count }
    var incomeCount: Int { transactions.filter { $0.type == TransactionType.income.rawValue }.count }
    var transferCount: Int { transactions.filter { $0.type == TransactionType.transfer.rawValue }.count }
    var refundCount: Int { transactions.filter { $0.type == TransactionType.refund.rawValue }.count }
    var unknownCount: Int { transactions.filter { $0.type == TransactionType.unknown.rawValue }.count }
    var budgetTotal: Int { budgets.count + monthlyBudgets.count + categoryBudgets.count }
    var ruleTotal: Int { merchantRules.count + userClassificationRules.count }
    var attachmentTotal: Int { attachments.count }
}

enum BackupFormatKind: String {
    case energyBackup
    case jsonV2
    case jsonV1

    var displayName: String {
        switch self {
        case .energyBackup: return "完整备份 (.energybackup)"
        case .jsonV2: return "完整 JSON（不含附件）"
        case .jsonV1: return "旧版 JSON 备份"
        }
    }
}

struct BackupPreview {
    var format: BackupFormatKind
    var createdAt: Date
    var appVersion: String
    var databaseSchemaVersion: Int
    var currency: String
    var transactionCount: Int
    var incomeCount: Int
    var expenseCount: Int
    var transferCount: Int
    var refundCount: Int
    var categoryCount: Int
    var budgetCount: Int
    var merchantRuleCount: Int
    var attachmentCount: Int
    var pendingCount: Int
    var accountCount: Int
    var importRecordCount: Int
    var preferenceCount: Int
    var totalRecords: Int
    var hasAttachments: Bool
    var notes: [String]
}

struct BackupImportCandidate {
    var format: BackupFormatKind
    var manifest: BackupManifest
    var snapshot: BackupSnapshot
    var preview: BackupPreview
    var warnings: [String]
}

struct BackupExportResult {
    var data: Data
    var fileName: String
    var manifest: BackupManifest
    var snapshot: BackupSnapshot
    var totalRecords: Int
    var fileSize: Int { data.count }
}

struct BackupExportPayload: Identifiable {
    let id = UUID()
    var data: Data
    var fileName: String
    var manifest: BackupManifest
    var totalRecords: Int
    var createdAt: Date
    var saveStatus: String
}

enum BackupRestoreMode: String, CaseIterable, Identifiable {
    case replaceAll
    case merge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .replaceAll: return "完整覆盖恢复"
        case .merge: return "合并导入"
        }
    }

    var detail: String {
        switch self {
        case .replaceAll:
            return "用备份中的完整数据替换当前账本（卸载重装后恢复请选此项）。恢复前会自动生成一次当前数据的安全备份；保留 UUID 与关联关系，恢复后重建统计与预算。"
        case .merge:
            return "把备份记录合并到当前账本：按 UUID 去重，并按交易唯一编号辅助去重；不覆盖无关的新账单，不修改当前设置；自定义分类、预算、商户规则与附件引用会一并合并。"
        }
    }
}

enum BackupMergePolicy: String, CaseIterable, Identifiable {
    case keepExisting
    case preferBackup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepExisting: return "保留现有数据（推荐）"
        case .preferBackup: return "以备份为准"
        }
    }

    var detail: String {
        switch self {
        case .keepExisting: return "遇到相同 UUID / 唯一编号 / 同月预算 / 同商户规则时跳过备份中的冲突记录，不覆盖当前数据。"
        case .preferBackup: return "遇到相同 UUID / 唯一编号 / 同月预算 / 同商户规则时，用备份中的内容更新现有记录（保留现有唯一键不变）。"
        }
    }
}

struct BackupRestoreOptions {
    var mode: BackupRestoreMode = .merge
    var mergePolicy: BackupMergePolicy = .keepExisting
    var safetyBackupDirectory: URL? = nil
}

struct BackupVerificationItem: Identifiable {
    let id = UUID()
    var name: String
    var passed: Bool
    var detail: String
}

struct BackupRestoreReport: Identifiable {
    let id = UUID()
    var mode: BackupRestoreMode
    var mergePolicy: BackupMergePolicy
    var restoredAt: Date
    var insertedCounts: [String: Int]
    var updatedCounts: [String: Int]
    var skippedCounts: [String: Int]
    var remappedCategoryCount: Int
    var attachmentsRestored: Int
    var settingsRestored: [String]
    var warnings: [String]
    var verification: [BackupVerificationItem]
    var safetyBackupFileName: String?
    var safetyBackupSize: Int
    var monthExpenseAfter: String
    var monthIncomeAfter: String
    var budgetSpentAfter: String

    var verificationPassed: Bool { verification.allSatisfy { $0.passed } }
    var insertedTotal: Int { insertedCounts.values.reduce(0, +) }
    var updatedTotal: Int { updatedCounts.values.reduce(0, +) }
    var skippedTotal: Int { skippedCounts.values.reduce(0, +) }
}
