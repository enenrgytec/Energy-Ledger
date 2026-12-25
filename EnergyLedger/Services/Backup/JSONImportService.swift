import Foundation

/// 旧版 / 新版独立 JSON 备份导入：兼容 v1（transactions/categories/budgets 子集）
/// 与 v2（完整数据 + 设置，不含附件字节）。缺失的可选字段使用合理默认值，
/// 非法关键字段（金额、类型、必填 ID）拒绝导入并给出明确原因。
enum JSONImportService {
    private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(data: Data, now: Date = Date()) throws -> BackupImportCandidate {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BackupError.invalidJSON("不是合法的 JSON 文本")
        }
        // 允许未包裹的 data.json 直接导入
        var object: [String: Any]
        if let dict = raw as? [String: Any] {
            if let nested = dict["data"] as? [String: Any], dict["version"] == nil, dict["transactions"] == nil {
                object = nested
            } else {
                object = dict
            }
        } else {
            throw BackupError.invalidJSON("顶层必须是 JSON 对象")
        }

        let version = intValue(object["version"]) ?? BackupFormat.legacyJSONVersion
        guard version >= 1 else {
            throw BackupError.unsupportedJSONVersion(version)
        }
        guard version <= BackupFormat.currentJSONVersion else {
            throw BackupError.unsupportedJSONVersion(version)
        }
        let format: BackupFormatKind = version >= BackupFormat.currentJSONVersion ? .jsonV2 : .jsonV1
        let declaredSchema = intValue(object["dataSchemaVersion"]) ?? intValue(object["databaseSchemaVersion"]) ?? BackupFormat.databaseSchemaVersion
        guard declaredSchema <= BackupFormat.databaseSchemaVersion, declaredSchema >= 1 else {
            throw BackupError.unsupportedSchemaVersion(declaredSchema)
        }

        let arrayKeys = ["transactions", "categories", "budgets", "monthlyBudgets", "categoryBudgets",
                         "merchantRules", "userClassificationRules", "importRecords", "accounts",
                         "pendingTransactions", "categoryPreferences"]
        let hasAnyData = arrayKeys.contains { object[$0] is [Any] }
        guard hasAnyData else {
            throw BackupError.invalidJSON("未找到任何可导入的账本数据（transactions / categories / budgets 等）")
        }

        var warnings: [String] = []
        let transactions = try parseTransactions(object["transactions"], now: now, warnings: &warnings)
        let categories = parseCategories(object["categories"], warnings: &warnings)
        let budgets = try parseBudgets(object["budgets"], warnings: &warnings)
        let monthlyBudgets = try parseMonthlyBudgets(object["monthlyBudgets"], now: now, warnings: &warnings)
        let categoryBudgets = try parseCategoryBudgets(object["categoryBudgets"], now: now, warnings: &warnings)
        let merchantRules = parseMerchantRules(object["merchantRules"], now: now, warnings: &warnings)
        let userRules = try parseUserRules(object["userClassificationRules"], now: now, warnings: &warnings)
        let importRecords = parseImportRecords(object["importRecords"], now: now)
        let accounts = try parseAccounts(object["accounts"], warnings: &warnings)
        let pending = parsePending(object["pendingTransactions"], now: now, warnings: &warnings)
        let preferences = try parsePreferences(object["categoryPreferences"], now: now, warnings: &warnings)
        let settings = parseSettings(object["settings"], warnings: &warnings)
        let currency = stringValue(object["currency"]) ?? AppConfiguration.defaultCurrency

        let snapshot = BackupSnapshot(
            currency: currency,
            transactions: transactions,
            categories: categories,
            budgets: budgets,
            monthlyBudgets: monthlyBudgets,
            categoryBudgets: categoryBudgets,
            merchantRules: merchantRules,
            userClassificationRules: userRules,
            importRecords: importRecords,
            accounts: accounts,
            pendingTransactions: pending,
            categoryPreferences: preferences,
            settings: settings,
            attachments: [:]
        )
        // 重复标识/非法金额等致命错误在此抛出，导入前即拒绝
        warnings.append(contentsOf: try BackupService.validate(snapshot, format: format))

        let exportedAt = dateValue(object["exportedAt"]) ?? now
        let manifest = BackupManifest(
            backupFormatVersion: BackupFormat.backupFormatVersion,
            appName: stringValue(object["app"]) ?? AppConfiguration.englishName,
            appVersion: stringValue(object["appVersion"]) ?? (format == .jsonV1 ? "旧版 JSON" : "未知版本"),
            databaseSchemaVersion: declaredSchema,
            backupCreatedAt: exportedAt,
            currency: currency,
            dataRecordCounts: snapshot.recordCounts,
            attachmentCounts: ["images": 0, "audio": 0, "documents": 0]
        )
        return BackupService.makeCandidate(format: format, manifest: manifest, snapshot: snapshot, warnings: warnings)
    }

    // MARK: - 各实体解析

    private static func parseTransactions(_ value: Any?, now: Date, warnings: inout [String]) throws -> [TransactionDTO] {
        let rows = value as? [Any] ?? []
        var result: [TransactionDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else {
                throw BackupError.invalidRecord("transactions[\(index)] 不是对象")
            }
            let id = try requiredID(d["id"], path: "transactions[\(index)].id", warnings: &warnings)
            guard let amount = decimalString(d["amount"]) else {
                throw BackupError.invalidRecord("transactions[\(index)].amount 不是有效金额")
            }
            let typeRaw = stringValue(d["type"]) ?? "expense"
            guard TransactionType(rawValue: typeRaw) != nil else {
                throw BackupError.invalidRecord("transactions[\(index)].type 无效：\(typeRaw)")
            }
            var statusRaw = stringValue(d["status"]) ?? TransactionStatus.posted.rawValue
            if TransactionStatus(rawValue: statusRaw) == nil {
                warnings.append("transactions[\(index)].status「\(statusRaw)」无效，已按 posted 处理")
                statusRaw = TransactionStatus.posted.rawValue
            }
            let createdAt = dateValue(d["createdAt"]) ?? dateValue(d["transactionDate"]) ?? now
            let transactionDate = dateValue(d["transactionDate"]) ?? createdAt
            if d["transactionDate"] == nil {
                warnings.append("transactions[\(index)] 缺少 transactionDate，已使用 createdAt / 当前时间")
            }
            let dto = TransactionDTO(
                id: id,
                amount: amount,
                type: typeRaw,
                merchant: stringValue(d["merchant"]) ?? "未知商户",
                categoryID: optionalUUID(d["categoryID"], path: "transactions[\(index)].categoryID", warnings: &warnings),
                paymentMethod: stringValue(d["paymentMethod"]),
                platform: stringValue(d["platform"]),
                transactionDate: transactionDate,
                createdAt: createdAt,
                remark: stringValue(d["remark"]),
                transactionIdentifier: stringValue(d["transactionIdentifier"]),
                source: stringValue(d["source"]) ?? "OCR",
                status: statusRaw,
                // v1 旧导出没有 isVerified；历史账单视为已确认
                isVerified: boolValue(d["isVerified"]) ?? true,
                screenshotHash: stringValue(d["screenshotHash"]),
                relatedTransactionID: optionalUUID(d["relatedTransactionID"], path: "transactions[\(index)].relatedTransactionID", warnings: &warnings),
                recognitionConfidence: doubleValue(d["recognitionConfidence"]) ?? 0,
                verificationRaw: stringValue(d["verificationRaw"]),
                amountMissing: boolValue(d["amountMissing"]),
                ocrSummary: stringValue(d["ocrSummary"]),
                reviewReason: stringValue(d["reviewReason"]),
                productName: stringValue(d["productName"]),
                originalDescription: stringValue(d["originalDescription"]),
                originalCategory: stringValue(d["originalCategory"]),
                includeInIncomeExpense: boolValue(d["includeInIncomeExpense"]),
                includeInBudget: boolValue(d["includeInBudget"]),
                transferInAccount: stringValue(d["transferInAccount"]),
                transferOutAccount: stringValue(d["transferOutAccount"])
            )
            result.append(dto)
        }
        return result
    }

    private static func parseCategories(_ value: Any?, warnings: inout [String]) -> [CategoryDTO] {
        let rows = value as? [Any] ?? []
        var result: [CategoryDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            var typeRaw = stringValue(d["type"]) ?? CategoryType.expense.rawValue
            if CategoryType(rawValue: typeRaw) == nil {
                warnings.append("categories[\(index)].type「\(typeRaw)」无效，已按 expense 处理")
                typeRaw = CategoryType.expense.rawValue
            }
            let keywords = (d["keywords"] as? [Any] ?? []).compactMap { stringValue($0) }
            result.append(CategoryDTO(
                id: id,
                name: stringValue(d["name"]) ?? "未命名分类",
                icon: stringValue(d["icon"]) ?? "tag.fill",
                color: stringValue(d["color"]) ?? "#8E8E93",
                type: typeRaw,
                keywords: keywords,
                sortOrder: intValue(d["sortOrder"]) ?? index
            ))
        }
        return result
    }

    private static func parseBudgets(_ value: Any?, warnings: inout [String]) throws -> [BudgetDTO] {
        let rows = value as? [Any] ?? []
        var result: [BudgetDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else {
                throw BackupError.invalidRecord("budgets[\(index)] 不是对象")
            }
            let id = try requiredID(d["id"], path: "budgets[\(index)].id", warnings: &warnings)
            guard let amount = decimalString(d["amount"]) else {
                throw BackupError.invalidRecord("budgets[\(index)].amount 不是有效金额")
            }
            guard let start = dateValue(d["startDate"]), let end = dateValue(d["endDate"]) else {
                throw BackupError.invalidRecord("budgets[\(index)] 缺少有效的 startDate / endDate")
            }
            result.append(BudgetDTO(
                id: id,
                name: stringValue(d["name"]) ?? "预算",
                amount: amount,
                categoryID: optionalUUID(d["categoryID"], path: "budgets[\(index)].categoryID", warnings: &warnings),
                startDate: start,
                endDate: end
            ))
        }
        return result
    }

    private static func parseMonthlyBudgets(_ value: Any?, now: Date, warnings: inout [String]) throws -> [MonthlyBudgetDTO] {
        let rows = value as? [Any] ?? []
        var result: [MonthlyBudgetDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else {
                throw BackupError.invalidRecord("monthlyBudgets[\(index)] 不是对象")
            }
            let id = try requiredID(d["id"], path: "monthlyBudgets[\(index)].id", warnings: &warnings)
            guard let year = intValue(d["year"]), let month = intValue(d["month"]), (1...12).contains(month) else {
                throw BackupError.invalidRecord("monthlyBudgets[\(index)] 的 year / month 无效")
            }
            guard let amount = decimalString(d["amount"]) else {
                throw BackupError.invalidRecord("monthlyBudgets[\(index)].amount 不是有效金额")
            }
            let created = dateValue(d["createdAt"]) ?? now
            result.append(MonthlyBudgetDTO(
                id: id, year: year, month: month, amount: amount,
                createdAt: created, updatedAt: dateValue(d["updatedAt"]) ?? created
            ))
        }
        return result
    }

    private static func parseCategoryBudgets(_ value: Any?, now: Date, warnings: inout [String]) throws -> [CategoryBudgetDTO] {
        let rows = value as? [Any] ?? []
        var result: [CategoryBudgetDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)] 不是对象")
            }
            let id = try requiredID(d["id"], path: "categoryBudgets[\(index)].id", warnings: &warnings)
            guard let categoryID = optionalUUID(d["categoryID"], path: "categoryBudgets[\(index)].categoryID", warnings: &warnings) else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)] 缺少 categoryID")
            }
            guard let year = intValue(d["year"]), let month = intValue(d["month"]), (1...12).contains(month) else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)] 的 year / month 无效")
            }
            guard let amount = decimalString(d["amount"]) else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)].amount 不是有效金额")
            }
            let created = dateValue(d["createdAt"]) ?? now
            result.append(CategoryBudgetDTO(
                id: id, categoryID: categoryID, amount: amount, year: year, month: month,
                createdAt: created, updatedAt: dateValue(d["updatedAt"]) ?? created
            ))
        }
        return result
    }

    private static func parseMerchantRules(_ value: Any?, now: Date, warnings: inout [String]) -> [MerchantRuleDTO] {
        let rows = value as? [Any] ?? []
        var result: [MerchantRuleDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            let merchantName = stringValue(d["merchantName"]) ?? stringValue(d["merchant"]) ?? ""
            guard !merchantName.isEmpty else { continue }
            let keywords = (d["keywords"] as? [Any] ?? []).compactMap { stringValue($0) }
            var direction = stringValue(d["directionRaw"]) ?? stringValue(d["direction"])
            if let raw = direction, TransactionType(rawValue: raw) == nil {
                warnings.append("merchantRules[\(index)].direction「\(raw)」无效，已忽略方向")
                direction = nil
            }
            result.append(MerchantRuleDTO(
                id: id,
                merchantName: merchantName,
                categoryID: optionalUUID(d["categoryID"], path: "merchantRules[\(index)].categoryID", warnings: &warnings),
                directionRaw: direction,
                keywords: keywords,
                isUserDefined: boolValue(d["isUserDefined"]) ?? true,
                updatedAt: dateValue(d["updatedAt"]) ?? now
            ))
        }
        return result
    }

    private static func parseUserRules(_ value: Any?, now: Date, warnings: inout [String]) throws -> [UserClassificationRuleDTO] {
        let rows = value as? [Any] ?? []
        var result: [UserClassificationRuleDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            let merchant = stringValue(d["originalMerchant"]) ?? stringValue(d["merchant"]) ?? ""
            guard !merchant.isEmpty else { continue }
            guard let categoryID = optionalUUID(d["correctedCategoryID"] ?? d["categoryID"], path: "userClassificationRules[\(index)].correctedCategoryID", warnings: &warnings) else {
                throw BackupError.invalidRecord("userClassificationRules[\(index)] 缺少 correctedCategoryID")
            }
            result.append(UserClassificationRuleDTO(
                id: id,
                originalMerchant: CategoryClassifier.normalize(merchant),
                correctedCategoryID: categoryID,
                applyToFutureTransactions: boolValue(d["applyToFutureTransactions"]) ?? true,
                hitCount: intValue(d["hitCount"]) ?? 1,
                updatedAt: dateValue(d["updatedAt"]) ?? now
            ))
        }
        return result
    }

    private static func parseImportRecords(_ value: Any?, now: Date) -> [ImportRecordDTO] {
        let rows = value as? [Any] ?? []
        var result: [ImportRecordDTO] = []
        for item in rows {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            let date = dateValue(d["importDate"]) ?? now
            result.append(ImportRecordDTO(
                id: id,
                fileName: stringValue(d["fileName"]) ?? "导入记录",
                importDate: date,
                totalRows: intValue(d["totalRows"]) ?? 0,
                successRows: intValue(d["successRows"]) ?? 0,
                duplicateRows: intValue(d["duplicateRows"]) ?? 0,
                failedRows: intValue(d["failedRows"]) ?? 0,
                sheetName: stringValue(d["sheetName"]),
                sourceKind: stringValue(d["sourceKind"]) ?? "XLSX"
            ))
        }
        return result
    }

    private static func parseAccounts(_ value: Any?, warnings: inout [String]) throws -> [AccountDTO] {
        let rows = value as? [Any] ?? []
        var result: [AccountDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            var typeRaw = stringValue(d["type"]) ?? AccountType.cash.rawValue
            if AccountType(rawValue: typeRaw) == nil {
                warnings.append("accounts[\(index)].type「\(typeRaw)」无效，已按 cash 处理")
                typeRaw = AccountType.cash.rawValue
            }
            result.append(AccountDTO(
                id: id,
                name: stringValue(d["name"]) ?? "账户",
                type: typeRaw,
                balance: decimalString(d["balance"]) ?? "0",
                lastFourDigits: stringValue(d["lastFourDigits"]),
                isDefault: boolValue(d["isDefault"]) ?? false
            ))
        }
        return result
    }

    private static func parsePending(_ value: Any?, now: Date, warnings: inout [String]) -> [PendingTransactionDTO] {
        let rows = value as? [Any] ?? []
        var result: [PendingTransactionDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let id = (stringValue(d["id"]).flatMap(UUID.init(uuidString:))) ?? UUID()
            var candidateType = stringValue(d["candidateType"])
            if let raw = candidateType, TransactionType(rawValue: raw) == nil {
                warnings.append("pendingTransactions[\(index)].candidateType「\(raw)」无效，已忽略")
                candidateType = nil
            }
            let created = dateValue(d["createdAt"]) ?? now
            result.append(PendingTransactionDTO(
                id: id,
                recognizedText: stringValue(d["recognizedText"]) ?? "",
                candidateAmount: decimalString(d["candidateAmount"]),
                candidateMerchant: stringValue(d["candidateMerchant"]),
                candidateDate: dateValue(d["candidateDate"]),
                isScreenshotEncrypted: boolValue(d["isScreenshotEncrypted"]) ?? true,
                confidence: doubleValue(d["confidence"]) ?? 0,
                createdAt: created,
                failureReason: stringValue(d["failureReason"]),
                candidateType: candidateType,
                candidatePlatform: stringValue(d["candidatePlatform"]),
                candidatePaymentMethod: stringValue(d["candidatePaymentMethod"]),
                candidateTransactionIdentifier: stringValue(d["candidateTransactionIdentifier"]),
                suggestedCategoryID: optionalUUID(d["suggestedCategoryID"], path: "pendingTransactions[\(index)].suggestedCategoryID", warnings: &warnings),
                screenshotAttachment: nil
            ))
        }
        return result
    }

    private static func parsePreferences(_ value: Any?, now: Date, warnings: inout [String]) throws -> [CategoryPreferenceDTO] {
        let rows = value as? [Any] ?? []
        var result: [CategoryPreferenceDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else { continue }
            let merchant = stringValue(d["merchant"]) ?? ""
            guard !merchant.isEmpty else { continue }
            guard let categoryID = optionalUUID(d["categoryID"], path: "categoryPreferences[\(index)].categoryID", warnings: &warnings) else {
                throw BackupError.invalidRecord("categoryPreferences[\(index)] 缺少 categoryID")
            }
            result.append(CategoryPreferenceDTO(
                merchant: merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
                categoryID: categoryID,
                hitCount: intValue(d["hitCount"]) ?? 1,
                updatedAt: dateValue(d["updatedAt"]) ?? now
            ))
        }
        return result
    }

    private static func parseSettings(_ value: Any?, warnings: inout [String]) -> BackupSettings {
        guard let dict = value as? [String: Any], !dict.isEmpty else { return BackupSettings() }
        do {
            let data = try JSONSerialization.data(withJSONObject: dict, options: [])
            return try JSONDecoder().decode(BackupSettings.self, from: data)
        } catch {
            warnings.append("settings 字段无法解析，已使用默认设置")
            return BackupSettings()
        }
    }

    // MARK: - 值转换助手

    private static func requiredID(_ value: Any?, path: String, warnings: inout [String]) throws -> UUID {
        if let text = stringValue(value) {
            if let uuid = UUID(uuidString: text) { return uuid }
            throw BackupError.invalidRecord("\(path) 不是有效的 UUID：\(text)")
        }
        warnings.append("\(path) 缺失，已生成新的 UUID")
        return UUID()
    }

    private static func optionalUUID(_ value: Any?, path: String, warnings: inout [String]) -> UUID? {
        guard let text = stringValue(value) else { return nil }
        if let uuid = UUID(uuidString: text) { return uuid }
        warnings.append("\(path) 不是有效的 UUID「\(text)」，已置空")
        return nil
    }

    static func stringValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func decimalString(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            guard let decimal = decimalFromBackupText(string) else { return nil }
            return BackupDecimalCodec.string(decimal)
        }
        if let number = value as? NSNumber {
            guard let decimal = BackupDecimalCodec.decimal(number.stringValue) else { return nil }
            return BackupDecimalCodec.string(decimal)
        }
        return nil
    }

    /// 旧版 v1 导出的金额由 `MoneyFormatter.string(amount, showSymbol: false)` 生成，
    /// ≥ 1000 时带千分位逗号（例如 `"1,234.56"`）并可能带货币符号。
    /// 这里只去掉严格成组的千分位逗号，再交给严格的 Decimal 解析；非法写法返回 nil。
    static func decimalFromBackupText(_ raw: String) -> Decimal? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for symbol in ["HK$", "¥", "￥", "$", "€", " "] {
            text = text.replacingOccurrences(of: symbol, with: "")
        }
        if text.contains(","),
           text.range(of: #"^[+-]?\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: ",", with: "")
        }
        return BackupDecimalCodec.decimal(text)
    }

    static func intValue(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    static func boolValue(_ value: Any?) -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    static func dateValue(_ value: Any?) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let date = isoFraction.date(from: trimmed) ?? isoPlain.date(from: trimmed) { return date }
            if let seconds = Double(trimmed) { return Date(timeIntervalSince1970: seconds) }
            return nil
        }
        if let number = value as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        return nil
    }
}
