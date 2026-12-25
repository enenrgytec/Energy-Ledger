import Foundation
import SwiftData

// MARK: - 从 SwiftData 读取完整一致性快照

enum BackupDataReader {
    /// 读取全部业务实体与可移植设置，形成内存快照（SwiftData 读取在同一 ModelContext 上一致）。
    static func makeSnapshot(
        context: ModelContext,
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) throws -> BackupSnapshot {
        let transactions = try context.fetch(FetchDescriptor<Transaction>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let categories = try context.fetch(FetchDescriptor<Category>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let budgets = try context.fetch(FetchDescriptor<Budget>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let monthlyBudgets = try context.fetch(FetchDescriptor<MonthlyBudget>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let categoryBudgets = try context.fetch(FetchDescriptor<CategoryBudget>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let merchantRules = try context.fetch(FetchDescriptor<MerchantRule>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let userRules = try context.fetch(FetchDescriptor<UserClassificationRule>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let importRecords = try context.fetch(FetchDescriptor<ImportRecord>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let accounts = try context.fetch(FetchDescriptor<Account>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let pending = try context.fetch(FetchDescriptor<PendingTransaction>())
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let preferences = try context.fetch(FetchDescriptor<CategoryPreference>())
            .sorted { $0.merchant < $1.merchant }

        // 当前应用仅存在一种附件形态：待处理队列中的 AES-256-GCM 加密截图（存于 SwiftData 的 Data 字段）。
        // 识别成功的原始截图不保留、语音录音不落盘、OCR 无外部凭证文件，因此 audio/documents 始终为空。
        var attachments: [String: Data] = [:]
        var pendingDTOs: [PendingTransactionDTO] = []
        for item in pending {
            var attachmentPath: String?
            if let data = item.screenshotData {
                let path = "\(BackupFormat.imagesDirectory)pending-\(item.id.uuidString.lowercased()).bin"
                attachments[path] = data
                attachmentPath = path
            }
            pendingDTOs.append(PendingTransactionDTO(pending: item, screenshotAttachment: attachmentPath))
        }

        let currency = defaults.string(forKey: AppConfiguration.DefaultsKey.currency) ?? AppConfiguration.defaultCurrency
        return BackupSnapshot(
            currency: currency,
            transactions: transactions.map(TransactionDTO.init(transaction:)),
            categories: categories.map(CategoryDTO.init(category:)),
            budgets: budgets.map(BudgetDTO.init(budget:)),
            monthlyBudgets: monthlyBudgets.map(MonthlyBudgetDTO.init(budget:)),
            categoryBudgets: categoryBudgets.map(CategoryBudgetDTO.init(budget:)),
            merchantRules: merchantRules.map(MerchantRuleDTO.init(rule:)),
            userClassificationRules: userRules.map(UserClassificationRuleDTO.init(rule:)),
            importRecords: importRecords.map(ImportRecordDTO.init(record:)),
            accounts: accounts.map(AccountDTO.init(account:)),
            pendingTransactions: pendingDTOs,
            categoryPreferences: preferences.map(CategoryPreferenceDTO.init(preference:)),
            settings: BackupSettings.capture(from: defaults),
            attachments: attachments
        )
    }
}

// MARK: - 备份导出 / 解析

enum BackupService {
    static var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    static var currentAppName: String { AppConfiguration.appName }

    // MARK: 完整备份 .energybackup

    static func createBackup(
        context: ModelContext,
        now: Date = Date(),
        appVersion: String = BackupService.currentAppVersion,
        defaults: UserDefaults = .standard
    ) throws -> BackupExportResult {
        let snapshot = try BackupDataReader.makeSnapshot(context: context, defaults: defaults, now: now)
        let document = makeDocument(from: snapshot)
        let manifest = BackupManifest(
            backupFormatVersion: BackupFormat.backupFormatVersion,
            appName: currentAppName,
            appVersion: appVersion,
            databaseSchemaVersion: BackupFormat.databaseSchemaVersion,
            backupCreatedAt: now,
            currency: snapshot.currency,
            dataRecordCounts: snapshot.recordCounts,
            attachmentCounts: snapshot.attachmentCounts
        )
        let data = try BackupArchive.pack(manifest: manifest, document: document, attachments: snapshot.attachments, date: now)
        let fileName = "EnergyLedger-Backup-\(stamp(now)).energybackup"
        return BackupExportResult(
            data: data,
            fileName: fileName,
            manifest: manifest,
            snapshot: snapshot,
            totalRecords: snapshot.totalRecords
        )
    }

    static func makeDocument(from snapshot: BackupSnapshot) -> BackupDataDocument {
        BackupDataDocument(
            formatVersion: BackupFormat.backupFormatVersion,
            databaseSchemaVersion: BackupFormat.databaseSchemaVersion,
            currency: snapshot.currency,
            transactions: snapshot.transactions,
            categories: snapshot.categories,
            budgets: snapshot.budgets,
            monthlyBudgets: snapshot.monthlyBudgets,
            categoryBudgets: snapshot.categoryBudgets,
            merchantRules: snapshot.merchantRules,
            userClassificationRules: snapshot.userClassificationRules,
            importRecords: snapshot.importRecords,
            accounts: snapshot.accounts,
            pendingTransactions: snapshot.pendingTransactions,
            categoryPreferences: snapshot.categoryPreferences,
            settings: snapshot.settings
        )
    }

    // MARK: 独立 JSON 导出（v2：数据与设置，不含附件字节）

    static func createJSONExport(
        context: ModelContext,
        now: Date = Date(),
        appVersion: String = BackupService.currentAppVersion,
        defaults: UserDefaults = .standard
    ) throws -> (data: Data, fileName: String, snapshot: BackupSnapshot) {
        let snapshot = try BackupDataReader.makeSnapshot(context: context, defaults: defaults, now: now)
        let document = makeDocument(from: snapshot)
        let documentData = try BackupCoding.humanJSONEncoder().encode(document)
        guard var object = try JSONSerialization.jsonObject(with: documentData) as? [String: Any] else {
            throw BackupError.invalidJSON("无法生成 JSON 导出对象")
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        object["app"] = AppConfiguration.englishName
        object["appVersion"] = appVersion
        object["version"] = BackupFormat.currentJSONVersion
        object["exportedAt"] = iso.string(from: now)
        object["note"] = "普通 JSON 备份只包含账本数据与可移植设置，不包含待处理截图等附件与其他 App 文件；完整备份请使用 .energybackup。"
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let fileName = "EnergyLedger-JSON-\(stamp(now)).json"
        return (data, fileName, snapshot)
    }

    // MARK: 解析（自动识别 .energybackup / JSON）

    static func parse(data: Data, fileName: String? = nil, now: Date = Date()) throws -> BackupImportCandidate {
        guard !data.isEmpty else { throw BackupError.emptyFile }
        if isZIP(data) {
            let unpacked = try BackupArchive.unpack(data)
            let snapshot = BackupSnapshot(
                currency: unpacked.document.currency,
                transactions: unpacked.document.transactions,
                categories: unpacked.document.categories,
                budgets: unpacked.document.budgets,
                monthlyBudgets: unpacked.document.monthlyBudgets,
                categoryBudgets: unpacked.document.categoryBudgets,
                merchantRules: unpacked.document.merchantRules,
                userClassificationRules: unpacked.document.userClassificationRules,
                importRecords: unpacked.document.importRecords,
                accounts: unpacked.document.accounts,
                pendingTransactions: unpacked.document.pendingTransactions,
                categoryPreferences: unpacked.document.categoryPreferences,
                settings: unpacked.document.settings,
                attachments: unpacked.attachments
            )
            let warnings = try validate(snapshot, format: .energyBackup)
            return makeCandidate(format: .energyBackup, manifest: unpacked.manifest, snapshot: snapshot, warnings: warnings)
        }
        // JSON 路线：兼容 UTF-8 BOM、UTF-16 BOM 以及以 "[" 开头的非法结构（交给迁移层给出明确原因）
        let normalized = LegacyJSONMigrationService.normalizeJSONText(data)
        guard !normalized.isEmpty else { throw BackupError.emptyFile }
        guard let first = normalized.first(where: { !isWhitespace($0) }) else {
            throw BackupError.invalidJSON("文件内容为空或只包含空白字符")
        }
        if first == UInt8(ascii: "{") || first == UInt8(ascii: "[") {
            return try JSONImportService.parse(data: normalized, now: now)
        }
        throw BackupError.invalidFormat
    }

    // MARK: 校验（重复标识 / 字段完整性 / 关联关系警告）

    /// 返回非致命警告（如悬空关联引用）；致命错误直接抛出，恢复不会执行。
    @discardableResult
    static func validate(_ snapshot: BackupSnapshot, format: BackupFormatKind) throws -> [String] {
        try assertUnique(snapshot.transactions.map(\.id), name: "transactions（账单）")
        try assertUnique(snapshot.categories.map(\.id), name: "categories（分类）")
        try assertUnique(snapshot.budgets.map(\.id), name: "budgets（预算）")
        try assertUnique(snapshot.monthlyBudgets.map(\.id), name: "monthlyBudgets（月度预算）")
        try assertUnique(snapshot.categoryBudgets.map(\.id), name: "categoryBudgets（分类预算）")
        try assertUnique(snapshot.merchantRules.map(\.id), name: "merchantRules（商户规则）")
        try assertUnique(snapshot.userClassificationRules.map(\.id), name: "userClassificationRules（分类学习规则）")
        try assertUnique(snapshot.importRecords.map(\.id), name: "importRecords（导入记录）")
        try assertUnique(snapshot.accounts.map(\.id), name: "accounts（账户）")
        try assertUnique(snapshot.pendingTransactions.map(\.id), name: "pendingTransactions（待处理队列）")
        try assertUnique(snapshot.categoryPreferences.map(\.merchant), name: "categoryPreferences（商户偏好）")

        var monthKeys = Set<String>()
        for item in snapshot.monthlyBudgets {
            guard monthKeys.insert("\(item.year)-\(item.month)").inserted else {
                throw BackupError.duplicateIdentifier("monthlyBudgets 中存在同一月份的重复预算（\(item.year)-\(item.month)）")
            }
            guard BackupDecimalCodec.decimal(item.amount) != nil else {
                throw BackupError.invalidRecord("monthlyBudgets[\(item.id.uuidString)].amount 不是有效金额")
            }
        }
        var categoryBudgetKeys = Set<String>()
        for item in snapshot.categoryBudgets {
            let key = "\(item.year)-\(item.month)-\(item.categoryID.uuidString)"
            guard categoryBudgetKeys.insert(key).inserted else {
                throw BackupError.duplicateIdentifier("categoryBudgets 中存在同一月份同一分类的重复预算")
            }
            guard BackupDecimalCodec.decimal(item.amount) != nil else {
                throw BackupError.invalidRecord("categoryBudgets[\(item.id.uuidString)].amount 不是有效金额")
            }
        }
        for item in snapshot.budgets {
            guard BackupDecimalCodec.decimal(item.amount) != nil else {
                throw BackupError.invalidRecord("budgets[\(item.id.uuidString)].amount 不是有效金额")
            }
        }
        for item in snapshot.accounts {
            guard BackupDecimalCodec.decimal(item.balance) != nil, AccountType(rawValue: item.type) != nil else {
                throw BackupError.invalidRecord("accounts[\(item.id.uuidString)] 字段无效")
            }
        }
        for item in snapshot.categories {
            guard CategoryType(rawValue: item.type) != nil else {
                throw BackupError.invalidRecord("categories[\(item.id.uuidString)].type 无效：\(item.type)")
            }
        }
        for item in snapshot.transactions {
            guard let decimal = BackupDecimalCodec.decimal(item.amount) else {
                throw BackupError.invalidRecord("transactions[\(item.id.uuidString)].amount 不是有效金额：\(item.amount)")
            }
            _ = decimal
            guard TransactionType(rawValue: item.type) != nil else {
                throw BackupError.invalidRecord("transactions[\(item.id.uuidString)].type 无效：\(item.type)")
            }
            guard TransactionStatus(rawValue: item.status) != nil else {
                throw BackupError.invalidRecord("transactions[\(item.id.uuidString)].status 无效：\(item.status)")
            }
        }
        for item in snapshot.pendingTransactions {
            if let amount = item.candidateAmount, BackupDecimalCodec.decimal(amount) == nil {
                throw BackupError.invalidRecord("pendingTransactions[\(item.id.uuidString)].candidateAmount 不是有效金额")
            }
            if let raw = item.candidateType, TransactionType(rawValue: raw) == nil {
                throw BackupError.invalidRecord("pendingTransactions[\(item.id.uuidString)].candidateType 无效")
            }
            if let path = item.screenshotAttachment, snapshot.attachments[path] == nil {
                throw BackupError.missingFile(path)
            }
        }

        // 关联关系检查 → 不阻断的警告（合并导入时可能由当前账本补齐引用）
        let categoryIDs = Set(snapshot.categories.map(\.id))
        let transactionIDs = Set(snapshot.transactions.map(\.id))
        var danglingTransactions = 0
        for item in snapshot.transactions {
            if let cid = item.categoryID, !categoryIDs.contains(cid) { danglingTransactions += 1 }
        }
        var danglingOther = 0
        for item in snapshot.budgets where item.categoryID != nil && !categoryIDs.contains(item.categoryID!) { danglingOther += 1 }
        for item in snapshot.categoryBudgets where !categoryIDs.contains(item.categoryID) { danglingOther += 1 }
        for item in snapshot.merchantRules where item.categoryID != nil && !categoryIDs.contains(item.categoryID!) { danglingOther += 1 }
        for item in snapshot.userClassificationRules where !categoryIDs.contains(item.correctedCategoryID) { danglingOther += 1 }
        for item in snapshot.pendingTransactions where item.suggestedCategoryID != nil && !categoryIDs.contains(item.suggestedCategoryID!) { danglingOther += 1 }
        for item in snapshot.categoryPreferences where !categoryIDs.contains(item.categoryID) { danglingOther += 1 }
        var danglingRelated = 0
        for item in snapshot.transactions where item.relatedTransactionID != nil && !transactionIDs.contains(item.relatedTransactionID!) {
            danglingRelated += 1
        }
        var warnings: [String] = []
        if danglingTransactions + danglingOther > 0 {
            warnings.append("备份中有 \(danglingTransactions + danglingOther) 处记录引用了备份内不存在的分类 ID；完整覆盖后这些引用会保留原 ID（可能显示为已删除分类），合并导入时会尽量匹配当前账本中的同名分类。")
        }
        if danglingRelated > 0 {
            warnings.append("备份中有 \(danglingRelated) 笔账单的关联交易 ID 在备份内找不到对应记录。")
        }
        if format != .energyBackup && !snapshot.pendingTransactions.isEmpty {
            warnings.append("JSON 导出不包含待处理截图附件：待处理队列的文字信息会恢复，但加密截图不会包含在 JSON 中。")
        }
        return warnings
    }

    static func makeCandidate(
        format: BackupFormatKind,
        manifest: BackupManifest,
        snapshot: BackupSnapshot,
        warnings: [String]
    ) -> BackupImportCandidate {
        var notes: [String] = []
        switch format {
        case .energyBackup:
            notes.append("完整备份包含全部 SwiftData 实体与待处理队列的加密截图附件。")
        case .jsonV2:
            notes.append("普通 JSON 备份只保证其中实际包含的数据与可移植设置，不包含附件文件。")
        case .jsonV1:
            notes.append("旧版 JSON 备份仅包含账单、分类、预算的基础字段；缺失字段已按默认值迁移。")
        }
        let preview = BackupPreview(
            format: format,
            createdAt: manifest.backupCreatedAt,
            appVersion: manifest.appVersion,
            databaseSchemaVersion: manifest.databaseSchemaVersion,
            currency: snapshot.currency,
            transactionCount: snapshot.transactions.count,
            incomeCount: snapshot.incomeCount,
            expenseCount: snapshot.expenseCount,
            transferCount: snapshot.transferCount,
            refundCount: snapshot.refundCount,
            categoryCount: snapshot.categories.count,
            budgetCount: snapshot.budgetTotal,
            merchantRuleCount: snapshot.ruleTotal,
            attachmentCount: snapshot.attachmentTotal,
            pendingCount: snapshot.pendingTransactions.count,
            accountCount: snapshot.accounts.count,
            importRecordCount: snapshot.importRecords.count,
            preferenceCount: snapshot.categoryPreferences.count,
            totalRecords: snapshot.totalRecords,
            hasAttachments: snapshot.attachmentTotal > 0,
            notes: notes
        )
        return BackupImportCandidate(format: format, manifest: manifest, snapshot: snapshot, preview: preview, warnings: warnings)
    }

    // MARK: 工具

    private static func assertUnique<T: Hashable>(_ values: [T], name: String) throws {
        var seen = Set<T>()
        for value in values {
            guard seen.insert(value).inserted else {
                throw BackupError.duplicateIdentifier("\(name) 存在重复标识 \(value)")
            }
        }
    }

    private static func isZIP(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(2))
        return bytes == [0x50, 0x4B]
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
