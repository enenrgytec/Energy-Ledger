import Foundation

/// 独立的旧版 JSON 迁移服务。
///
/// 旧版 Energy 记账通过 `ExportImportService.exportJSON` 导出的结构（v1）为：
/// `{ app, version: 1, exportedAt, transactions[], categories[], budgets[] }`，
/// 每条记录只包含基础字段（例如账单没有 isVerified / recognitionConfidence / ocrSummary 等）。
/// 新版 v2 JSON 导出（`BackupService.createJSONExport`）包含全部实体与设置但没有附件字节。
///
/// 这里不直接用 SwiftData 模型或当前版本 DTO 的合成 `Decodable` 去强制解码旧数据，
/// 而是先把松散的 `[String: Any]` 逐字段解析、兼容旧字段名与旧格式（日期、金额、交易方向、
/// 分类字段），缺失的可选字段采用合理默认值并记录警告，再转换为当前版本的数据传输对象
/// （`BackupSnapshot`），最后交给 `BackupService.validate` 做统一校验。
enum LegacyJSONMigrationService {

    // MARK: - 入口

    static func migrate(data: Data, now: Date = Date()) throws -> BackupImportCandidate {
        let normalized = normalizeJSONText(data)
        guard !normalized.isEmpty else { throw BackupError.emptyFile }
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: normalized, options: [])
        } catch {
            throw BackupError.invalidJSON("不是合法的 JSON 文本")
        }

        // 兼容：① 标准对象；② 新版 data.json 被包裹在顶层 "data" 中；③ 更早期直接导出的交易数组
        var object: [String: Any]
        if let dict = raw as? [String: Any] {
            if let nested = dict["data"] as? [String: Any], dict["version"] == nil, dict["transactions"] == nil {
                object = nested
            } else {
                object = dict
            }
        } else if let array = raw as? [Any], !array.isEmpty, array.allSatisfy({ $0 is [String: Any] }) {
            object = ["transactions": array, "version": BackupFormat.legacyJSONVersion]
        } else {
            throw BackupError.invalidJSON("顶层必须是 JSON 对象（包含 transactions / categories / budgets 等数组）")
        }

        // 版本：旧版缺省视为 v1；大于当前支持版本必须明确拒绝（不猜测结构）
        let version = intValue(object["version"]) ?? BackupFormat.legacyJSONVersion
        guard version >= 1 else {
            throw BackupError.unsupportedJSONVersion(version)
        }
        guard version <= BackupFormat.currentJSONVersion else {
            throw BackupError.unsupportedJSONVersion(version)
        }
        let format: BackupFormatKind = version >= BackupFormat.currentJSONVersion ? .jsonV2 : .jsonV1
        let declaredSchema = intValue(object["dataSchemaVersion"])
            ?? intValue(object["databaseSchemaVersion"])
            ?? BackupFormat.databaseSchemaVersion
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
        // 先解析分类，供旧版账单按分类名称（而非 UUID）迁移关联
        let categories = parseCategories(firstValue(object, "categories", "categoryList"), warnings: &warnings)
        let categoryLookup = Dictionary(categories.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
        let transactions = try parseTransactions(object["transactions"], categoryLookup: categoryLookup, now: now, warnings: &warnings)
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
        // 重复标识/非法金额/悬空引用警告等统一在 validate 中处理，导入前即拒绝致命错误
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

    // MARK: - 编码规范化（BOM / UTF-16）

    /// 去掉 UTF-8 BOM；带 UTF-16 BOM 的旧文件转换为 UTF-8。其余原样返回。
    static func normalizeJSONText(_ data: Data) -> Data {
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            return data.subdata(in: 3..<data.count)
        }
        if data.count >= 2 {
            let little = data[0] == 0xFF && data[1] == 0xFE
            let big = data[0] == 0xFE && data[1] == 0xFF
            if little || big, let text = String(data: data, encoding: .utf16) {
                return text.data(using: .utf8) ?? data
            }
        }
        return data
    }

    // MARK: - 各实体解析

    private static func parseTransactions(
        _ value: Any?,
        categoryLookup: [String: UUID],
        now: Date,
        warnings: inout [String]
    ) throws -> [TransactionDTO] {
        let rows = value as? [Any] ?? []
        var result: [TransactionDTO] = []
        for (index, item) in rows.enumerated() {
            guard let d = item as? [String: Any] else {
                throw BackupError.invalidRecord("transactions[\(index)] 不是对象")
            }
            let id = try requiredID(firstValue(d, "id", "uuid", "transactionID", "transactionId"),
                                    path: "transactions[\(index)].id", warnings: &warnings)
            guard let amount = decimalString(firstValue(d, "amount", "money", "price")) else {
                throw BackupError.invalidRecord("transactions[\(index)].amount 不是有效金额")
            }
            let typeSource = firstValue(d, "type", "transactionType", "direction", "typeRaw")
            let typeRaw: String
            if let raw = stringValue(typeSource) {
                guard let normalized = normalizeTransactionType(raw) else {
                    throw BackupError.invalidRecord("transactions[\(index)].type 无效：\(raw)")
                }
                typeRaw = normalized
            } else if typeSource == nil {
                // 旧版本某些导出省略交易方向：按支出处理并提示
                typeRaw = TransactionType.expense.rawValue
                warnings.append("transactions[\(index)] 缺少 type，已按 expense 处理")
            } else {
                throw BackupError.invalidRecord("transactions[\(index)].type 无效")
            }

            var statusRaw = stringValue(firstValue(d, "status", "state")) ?? TransactionStatus.posted.rawValue
            if let normalizedStatus = normalizeTransactionStatus(statusRaw) {
                statusRaw = normalizedStatus
            } else {
                warnings.append("transactions[\(index)].status「\(statusRaw)」无效，已按 posted 处理")
                statusRaw = TransactionStatus.posted.rawValue
            }

            let rawDate = firstValue(d, "transactionDate", "date", "time", "tradeTime")
            let parsedDate = dateValue(rawDate)
            let createdAtRaw = dateValue(firstValue(d, "createdAt", "createTime"))
            let createdAt = createdAtRaw ?? parsedDate ?? now
            let transactionDate = parsedDate ?? createdAt
            if rawDate == nil {
                warnings.append("transactions[\(index)] 缺少 transactionDate，已使用 createdAt / 当前时间")
            } else if parsedDate == nil {
                warnings.append("transactions[\(index)].transactionDate「\(stringValue(rawDate) ?? "")」无法解析，已使用 \(createdAtRaw == nil ? "当前时间" : "createdAt")")
            }

            // 分类关联：优先 UUID 字段；旧文件若写的是分类名称则按已解析分类名迁移
            let rawCategoryRef = firstValue(d, "categoryID", "categoryId", "category_id")
            var categoryID = optionalUUID(rawCategoryRef, path: "transactions[\(index)].categoryID", warnings: &warnings)
            if categoryID == nil {
                let nameRef = stringValue(firstValue(d, "category", "categoryName"))
                if let nameRef, !nameRef.isEmpty {
                    if let uuid = UUID(uuidString: nameRef) {
                        categoryID = uuid
                    } else if let mapped = categoryLookup[nameRef] {
                        categoryID = mapped
                    } else {
                        warnings.append("transactions[\(index)].category「\(nameRef)」在备份分类中找不到，已置空")
                    }
                }
            }

            let dto = TransactionDTO(
                id: id,
                amount: amount,
                type: typeRaw,
                merchant: stringValue(firstValue(d, "merchant", "merchantName", "title", "shop", "counterparty")) ?? "未知商户",
                categoryID: categoryID,
                paymentMethod: stringValue(d["paymentMethod"]),
                platform: stringValue(d["platform"]),
                transactionDate: transactionDate,
                createdAt: createdAt,
                remark: stringValue(firstValue(d, "remark", "note", "memo")),
                transactionIdentifier: stringValue(firstValue(d, "transactionIdentifier", "transactionNo", "orderNo", "identifier")),
                source: stringValue(d["source"]) ?? "OCR",
                status: statusRaw,
                // v1 旧导出没有 isVerified；历史账单视为已确认
                isVerified: boolValue(d["isVerified"]) ?? true,
                screenshotHash: stringValue(d["screenshotHash"]),
                relatedTransactionID: optionalUUID(firstValue(d, "relatedTransactionID", "relatedTransactionId"),
                                                   path: "transactions[\(index)].relatedTransactionID", warnings: &warnings),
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            let typeSource = stringValue(firstValue(d, "type", "categoryType"))
            var typeRaw: String
            if let typeSource, let normalized = normalizeCategoryType(typeSource) {
                typeRaw = normalized
            } else {
                if let typeSource {
                    warnings.append("categories[\(index)].type「\(typeSource)」无效，已按 expense 处理")
                }
                typeRaw = CategoryType.expense.rawValue
            }
            let keywords: [String]
            if let list = d["keywords"] as? [Any] {
                keywords = list.compactMap { stringValue($0) }
            } else if let text = stringValue(d["keywords"]) {
                keywords = text.split(whereSeparator: { ",，、;；".contains($0) })
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            } else {
                keywords = []
            }
            result.append(CategoryDTO(
                id: id,
                name: stringValue(firstValue(d, "name", "title")) ?? "未命名分类",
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
            let id = try requiredID(firstValue(d, "id", "uuid"), path: "budgets[\(index)].id", warnings: &warnings)
            guard let amount = decimalString(firstValue(d, "amount", "money", "limit")) else {
                throw BackupError.invalidRecord("budgets[\(index)].amount 不是有效金额")
            }
            guard let start = dateValue(firstValue(d, "startDate", "start", "beginDate")),
                  let end = dateValue(firstValue(d, "endDate", "end", "finishDate")) else {
                throw BackupError.invalidRecord("budgets[\(index)] 缺少有效的 startDate / endDate")
            }
            result.append(BudgetDTO(
                id: id,
                name: stringValue(firstValue(d, "name", "title")) ?? "预算",
                amount: amount,
                categoryID: optionalUUID(firstValue(d, "categoryID", "categoryId"), path: "budgets[\(index)].categoryID", warnings: &warnings),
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
            let id = try requiredID(firstValue(d, "id", "uuid"), path: "monthlyBudgets[\(index)].id", warnings: &warnings)
            guard let year = intValue(d["year"]), let month = intValue(d["month"]), (1...12).contains(month) else {
                throw BackupError.invalidRecord("monthlyBudgets[\(index)] 的 year / month 无效")
            }
            guard let amount = decimalString(firstValue(d, "amount", "money", "limit")) else {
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
            let id = try requiredID(firstValue(d, "id", "uuid"), path: "categoryBudgets[\(index)].id", warnings: &warnings)
            guard let categoryID = optionalUUID(firstValue(d, "categoryID", "categoryId"), path: "categoryBudgets[\(index)].categoryID", warnings: &warnings) else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)] 缺少 categoryID")
            }
            guard let year = intValue(d["year"]), let month = intValue(d["month"]), (1...12).contains(month) else {
                throw BackupError.invalidRecord("categoryBudgets[\(index)] 的 year / month 无效")
            }
            guard let amount = decimalString(firstValue(d, "amount", "money", "limit")) else {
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            let merchantName = stringValue(firstValue(d, "merchantName", "merchant", "name")) ?? ""
            guard !merchantName.isEmpty else { continue }
            let keywords = (d["keywords"] as? [Any] ?? []).compactMap { stringValue($0) }
            var direction = stringValue(firstValue(d, "directionRaw", "direction"))
            if let raw = direction {
                if let normalized = normalizeTransactionType(raw) {
                    direction = normalized
                } else {
                    warnings.append("merchantRules[\(index)].direction「\(raw)」无效，已忽略方向")
                    direction = nil
                }
            }
            result.append(MerchantRuleDTO(
                id: id,
                merchantName: merchantName,
                categoryID: optionalUUID(firstValue(d, "categoryID", "categoryId"), path: "merchantRules[\(index)].categoryID", warnings: &warnings),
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            let merchant = stringValue(firstValue(d, "originalMerchant", "merchant")) ?? ""
            guard !merchant.isEmpty else { continue }
            guard let categoryID = optionalUUID(firstValue(d, "correctedCategoryID", "categoryID", "categoryId"),
                                                path: "userClassificationRules[\(index)].correctedCategoryID",
                                                warnings: &warnings) else {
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            let date = dateValue(firstValue(d, "importDate", "date")) ?? now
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            var typeRaw = stringValue(d["type"]) ?? AccountType.cash.rawValue
            if AccountType(rawValue: typeRaw) == nil {
                warnings.append("accounts[\(index)].type「\(typeRaw)」无效，已按 cash 处理")
                typeRaw = AccountType.cash.rawValue
            }
            result.append(AccountDTO(
                id: id,
                name: stringValue(firstValue(d, "name", "title")) ?? "账户",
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
            let id = (stringValue(firstValue(d, "id", "uuid")).flatMap(UUID.init(uuidString:))) ?? UUID()
            var candidateType = stringValue(d["candidateType"])
            if let raw = candidateType {
                if let normalized = normalizeTransactionType(raw) {
                    candidateType = normalized
                } else {
                    warnings.append("pendingTransactions[\(index)].candidateType「\(raw)」无效，已忽略")
                    candidateType = nil
                }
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
            let merchant = stringValue(firstValue(d, "merchant", "merchantName")) ?? ""
            guard !merchant.isEmpty else { continue }
            guard let categoryID = optionalUUID(firstValue(d, "categoryID", "categoryId"), path: "categoryPreferences[\(index)].categoryID", warnings: &warnings) else {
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

    // MARK: - 枚举归一化（旧版字段值兼容）

    static func normalizeTransactionType(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "expense", "expenses", "支出", "消费", "out", "debit", "pay", "payment", "spend":
            return TransactionType.expense.rawValue
        case "income", "收入", "入账", "收款", "in", "credit":
            return TransactionType.income.rawValue
        case "transfer", "转账", "transferin", "transferout", "transfer_in", "transfer_out":
            return TransactionType.transfer.rawValue
        case "refund", "退款":
            return TransactionType.refund.rawValue
        case "unknown", "未知":
            return TransactionType.unknown.rawValue
        default:
            // 只接受当前枚举的精确 rawValue，其余（如 "loan"）视为非法
            return TransactionType(rawValue: key)?.rawValue
        }
    }

    static func normalizeCategoryType(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "expense", "expenses", "支出", "消费":
            return CategoryType.expense.rawValue
        case "income", "收入", "入账":
            return CategoryType.income.rawValue
        default:
            return CategoryType(rawValue: key)?.rawValue
        }
    }

    static func normalizeTransactionStatus(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "posted", "success", "completed", "已入账", "成功":
            return TransactionStatus.posted.rawValue
        case "pending", "待付款", "处理中":
            return TransactionStatus.pending.rawValue
        case "failed", "失败":
            return TransactionStatus.failed.rawValue
        case "refunded", "已退款":
            return TransactionStatus.refunded.rawValue
        case "needsreview", "needs_review", "待核实":
            return TransactionStatus.needsReview.rawValue
        default:
            return nil
        }
    }

    // MARK: - 值转换助手

    private static func firstValue(_ dict: [String: Any], _ keys: String...) -> Any? {
        for key in keys {
            if let value = dict[key], !(value is NSNull) { return value }
        }
        return nil
    }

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
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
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

    // MARK: - 日期解析（ISO8601 / 旧版空格日期 / 时间戳）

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

    private static let legacyFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
        "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy/MM/dd",
        "yyyy年M月d日 HH:mm:ss", "yyyy年M月d日 HH:mm", "yyyy年M月d日"
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = format
        return f
    }

    private static func timestampDate(_ raw: Double) -> Date {
        // 13 位毫秒时间戳 → 秒；10 位秒时间戳保持原值
        let seconds = abs(raw) > 100_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: seconds)
    }

    static func dateValue(_ value: Any?) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber { return timestampDate(number.doubleValue) }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let date = isoFraction.date(from: trimmed) ?? isoPlain.date(from: trimmed) { return date }
            if let seconds = Double(trimmed) { return timestampDate(seconds) }
            for formatter in legacyFormatters {
                if let date = formatter.date(from: trimmed) { return date }
            }
            return nil
        }
        return nil
    }
}
