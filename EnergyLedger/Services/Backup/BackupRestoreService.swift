import Foundation
import SwiftData

// MARK: - 恢复前安全备份的本地存储（应用内部恢复点，仅作失败兜底）

enum BackupLocalStore {
    static func safetyBackupDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("EnergyLedgerBackups", isDirectory: true)
    }

    @discardableResult
    static func saveSafetyBackup(data: Data, fileName: String, directory: URL? = nil, now: Date = Date()) throws -> URL {
        let dir = directory ?? safetyBackupDirectory()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 同一秒内多次恢复时不覆盖先前的恢复前安全备份：自动追加序号后缀
            var url = dir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                let base = (fileName as NSString).deletingPathExtension
                let ext = (fileName as NSString).pathExtension
                var index = 2
                repeat {
                    let suffix = ext.isEmpty ? "-\(index)" : "-\(index).\(ext)"
                    url = dir.appendingPathComponent(base + suffix)
                    index += 1
                } while FileManager.default.fileExists(atPath: url.path)
            }
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            throw BackupError.writeFailed("无法保存恢复前安全备份：\(error.localizedDescription)")
        }
    }

    static func safetyFileName(from backupFileName: String, now: Date) -> String {
        backupFileName.replacingOccurrences(of: "EnergyLedger-Backup-", with: "EnergyLedger-Safety-")
    }
}

// MARK: - 恢复引擎

enum BackupRestoreService {
    /// 撤销最近一次恢复前安全备份的路径（供 UI 提示，不参与恢复逻辑）。
    static func latestSafetyBackup(directory: URL? = nil) -> URL? {
        let dir = directory ?? BackupLocalStore.safetyBackupDirectory()
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.pathExtension == BackupFormat.archiveExtension }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
            .first
    }

    static func restore(
        candidate: BackupImportCandidate,
        context: ModelContext,
        options: BackupRestoreOptions,
        now: Date = Date(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current
    ) throws -> BackupRestoreReport {
        let snapshot = candidate.snapshot
        var warnings = candidate.warnings

        // 1) 再次校验（防止候选对象被外部修改）
        let revalidated = try BackupService.validate(snapshot, format: candidate.format)
        for warning in revalidated where !warnings.contains(warning) {
            warnings.append(warning)
        }

        // 2) 完整覆盖恢复前自动创建当前数据安全备份
        var safetyName: String?
        var safetySize = 0
        if options.mode == .replaceAll {
            do {
                let safety = try BackupService.createBackup(context: context, now: now, defaults: defaults)
                let name = BackupLocalStore.safetyFileName(from: safety.fileName, now: now)
                let url = try BackupLocalStore.saveSafetyBackup(
                    data: safety.data, fileName: name,
                    directory: options.safetyBackupDirectory, now: now
                )
                safetyName = url.lastPathComponent
                safetySize = safety.data.count
            } catch let error as BackupError {
                throw error
            } catch {
                throw BackupError.restoreFailed("无法创建恢复前的安全备份：\(error.localizedDescription)")
            }
        }

        // 3) 在内存中构造变更，最后一次提交；任何失败即 rollback，原有数据库保持不变
        let plan: RestorePlan
        switch options.mode {
        case .replaceAll:
            plan = try buildReplacePlan(snapshot: snapshot, context: context)
        case .merge:
            plan = try buildMergePlan(snapshot: snapshot, context: context, policy: options.mergePolicy)
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw BackupError.restoreFailed("保存数据库失败：\(error.localizedDescription)")
        }

        // 4) 设置：仅在完整覆盖时写回可移植设置；合并导入不覆盖当前设置
        var settingsRestored: [String] = []
        if options.mode == .replaceAll {
            settingsRestored = snapshot.settings.apply(to: defaults)
        } else {
            warnings.append("合并导入不会覆盖当前设置与外观；如需恢复设置与外观，请使用「完整覆盖恢复」。")
            // 失败保护：数据库已成功提交，但设置未改动，报告中如实说明
        }
        if options.mode == .replaceAll, snapshot.settings.currency == nil {
            // JSON v1 无 settings：保持当前货币设置不变
        }

        // 5) 恢复后验证 + 重建统计/预算
        let report = try verify(
            context: context,
            snapshot: snapshot,
            mode: options.mode,
            policy: options.mergePolicy,
            plan: plan,
            settingsRestored: settingsRestored,
            safetyBackupFileName: safetyName,
            safetyBackupSize: safetySize,
            warnings: warnings,
            now: now,
            calendar: calendar
        )
        NotificationCenter.postLedgerDidChange()
        return report
    }

    // MARK: - 计划结构

    private struct RestorePlan {
        var inserted: [String: Int]
        var updated: [String: Int]
        var skipped: [String: Int]
        var remappedCategoryCount: Int
        var attachmentsRestored: Int
        var expected: [String: Int]
        var expectedAttachments: Int
    }

    private static let allCountKeys = [
        "transactions", "categories", "budgets", "monthlyBudgets", "categoryBudgets",
        "merchantRules", "userClassificationRules", "importRecords", "accounts",
        "pendingTransactions", "categoryPreferences"
    ]

    // MARK: - 模式 A：完整覆盖

    private static func buildReplacePlan(snapshot: BackupSnapshot, context: ModelContext) throws -> RestorePlan {
        try deleteAllExisting(in: context)
        for dto in snapshot.transactions { context.insert(makeTransaction(dto)) }
        for dto in snapshot.categories { context.insert(makeCategory(dto)) }
        for dto in snapshot.budgets { context.insert(makeBudget(dto)) }
        for dto in snapshot.monthlyBudgets { context.insert(makeMonthlyBudget(dto)) }
        for dto in snapshot.categoryBudgets { context.insert(makeCategoryBudget(dto)) }
        for dto in snapshot.merchantRules { context.insert(makeMerchantRule(dto)) }
        for dto in snapshot.userClassificationRules { context.insert(makeUserClassificationRule(dto)) }
        for dto in snapshot.importRecords { context.insert(makeImportRecord(dto)) }
        for dto in snapshot.accounts { context.insert(makeAccount(dto)) }
        for dto in snapshot.pendingTransactions {
            context.insert(makePending(dto, attachments: snapshot.attachments))
        }
        for dto in snapshot.categoryPreferences { context.insert(makeCategoryPreference(dto)) }

        let attachmentCount = snapshot.pendingTransactions.filter { $0.screenshotAttachment != nil }.count
        return RestorePlan(
            inserted: snapshot.recordCounts,
            updated: [:],
            skipped: [:],
            remappedCategoryCount: 0,
            attachmentsRestored: attachmentCount,
            expected: snapshot.recordCounts,
            expectedAttachments: attachmentCount
        )
    }

    private static func deleteAllExisting(in context: ModelContext) throws {
        for tx in try context.fetch(FetchDescriptor<Transaction>()) { context.delete(tx) }
        for item in try context.fetch(FetchDescriptor<Category>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<Budget>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<MonthlyBudget>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<CategoryBudget>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<MerchantRule>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<UserClassificationRule>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<ImportRecord>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<Account>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<PendingTransaction>()) { context.delete(item) }
        for item in try context.fetch(FetchDescriptor<CategoryPreference>()) { context.delete(item) }
    }

    // MARK: - 模式 B：合并导入

    private static func buildMergePlan(
        snapshot: BackupSnapshot,
        context: ModelContext,
        policy: BackupMergePolicy
    ) throws -> RestorePlan {
        var inserted: [String: Int] = [:]
        var updated: [String: Int] = [:]
        var skipped: [String: Int] = [:]
        var remappedCategories = 0
        var attachmentsRestored = 0

        // 现有数据
        let existingTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let existingCategories = try context.fetch(FetchDescriptor<Category>())
        let existingBudgets = try context.fetch(FetchDescriptor<Budget>())
        let existingMonthly = try context.fetch(FetchDescriptor<MonthlyBudget>())
        let existingCategoryBudgets = try context.fetch(FetchDescriptor<CategoryBudget>())
        let existingMerchantRules = try context.fetch(FetchDescriptor<MerchantRule>())
        let existingUserRules = try context.fetch(FetchDescriptor<UserClassificationRule>())
        let existingImportRecords = try context.fetch(FetchDescriptor<ImportRecord>())
        let existingAccounts = try context.fetch(FetchDescriptor<Account>())
        let existingPending = try context.fetch(FetchDescriptor<PendingTransaction>())
        let existingPreferences = try context.fetch(FetchDescriptor<CategoryPreference>())

        var expected: [String: Int] = [
            "transactions": existingTransactions.count,
            "categories": existingCategories.count,
            "budgets": existingBudgets.count,
            "monthlyBudgets": existingMonthly.count,
            "categoryBudgets": existingCategoryBudgets.count,
            "merchantRules": existingMerchantRules.count,
            "userClassificationRules": existingUserRules.count,
            "importRecords": existingImportRecords.count,
            "accounts": existingAccounts.count,
            "pendingTransactions": existingPending.count,
            "categoryPreferences": existingPreferences.count
        ]

        func bumpInsert(_ key: String) {
            inserted[key, default: 0] += 1
            expected[key, default: 0] += 1
        }
        func bumpUpdate(_ key: String) { updated[key, default: 0] += 1 }
        func bumpSkip(_ key: String) { skipped[key, default: 0] += 1 }

        // ---- 分类（UUID 去重；同名同类型不同 UUID 建立映射，避免重复分类）----
        var categoryByID: [UUID: Category] = [:]
        var categoryByNameType: [String: Category] = [:]
        for category in existingCategories {
            categoryByID[category.id] = category
            let key = "\(category.type.rawValue)|\(category.name)"
            if categoryByNameType[key] == nil { categoryByNameType[key] = category }
        }
        var categoryAlias: [UUID: UUID] = [:]
        for dto in snapshot.categories {
            let key = "\(dto.type)|\(dto.name)"
            if let existing = categoryByID[dto.id] {
                if policy == .preferBackup {
                    applyCategory(dto, to: existing)
                    categoryByNameType[key] = existing
                    bumpUpdate("categories")
                } else {
                    bumpSkip("categories")
                }
            } else if let same = categoryByNameType[key] {
                categoryAlias[dto.id] = same.id
                remappedCategories += 1
                bumpSkip("categories")
            } else {
                let model = makeCategory(dto)
                context.insert(model)
                categoryByID[dto.id] = model
                categoryByNameType[key] = model
                bumpInsert("categories")
            }
        }
        func remap(_ id: UUID?) -> UUID? {
            guard let id else { return nil }
            return categoryAlias[id] ?? id
        }

        // ---- 账单（UUID 去重 + 交易唯一编号辅助去重）----
        var txByID: [UUID: Transaction] = [:]
        var txByIdentifier: [String: Transaction] = [:]
        for tx in existingTransactions {
            txByID[tx.id] = tx
            if let ident = normalizedIdentifier(tx.transactionIdentifier) { txByIdentifier[ident] = tx }
        }
        // 备份中的账单若与现有账单「唯一编号相同但 UUID 不同」，合并时指向现有账单（保留现有 UUID）
        var transactionAlias: [UUID: UUID] = [:]
        for dto in snapshot.transactions where txByID[dto.id] == nil {
            if let ident = normalizedIdentifier(dto.transactionIdentifier),
               let existing = txByIdentifier[ident] {
                transactionAlias[dto.id] = existing.id
            }
        }
        func remapTransaction(_ id: UUID?) -> UUID? {
            guard let id else { return nil }
            return transactionAlias[id] ?? id
        }
        for original in snapshot.transactions {
            var dto = original
            dto.categoryID = remap(original.categoryID)
            dto.relatedTransactionID = remapTransaction(original.relatedTransactionID)
            if let existing = txByID[dto.id] {
                if policy == .preferBackup {
                    applyTransaction(dto, to: existing)
                    if let ident = normalizedIdentifier(dto.transactionIdentifier) { txByIdentifier[ident] = existing }
                    bumpUpdate("transactions")
                } else {
                    bumpSkip("transactions")
                }
                continue
            }
            if let existingID = transactionAlias[original.id], let existing = txByID[existingID] {
                if policy == .preferBackup {
                    applyTransaction(dto, to: existing)
                    bumpUpdate("transactions")
                } else {
                    bumpSkip("transactions")
                }
                continue
            }
            let model = makeTransaction(dto)
            context.insert(model)
            txByID[dto.id] = model
            if let ident = normalizedIdentifier(dto.transactionIdentifier) { txByIdentifier[ident] = model }
            bumpInsert("transactions")
        }

        // ---- 旧版 Budget ----
        var budgetByID: [UUID: Budget] = [:]
        for item in existingBudgets { budgetByID[item.id] = item }
        for original in snapshot.budgets {
            var dto = original
            dto.categoryID = remap(original.categoryID)
            if let existing = budgetByID[dto.id] {
                if policy == .preferBackup { applyBudget(dto, to: existing); bumpUpdate("budgets") }
                else { bumpSkip("budgets") }
            } else {
                let model = makeBudget(dto)
                context.insert(model)
                budgetByID[dto.id] = model
                bumpInsert("budgets")
            }
        }

        // ---- MonthlyBudget（UUID / 同月 去重）----
        var monthlyByID: [UUID: MonthlyBudget] = [:]
        var monthlyByMonth: [String: MonthlyBudget] = [:]
        for item in existingMonthly {
            monthlyByID[item.id] = item
            monthlyByMonth["\(item.year)-\(item.month)"] = item
        }
        for dto in snapshot.monthlyBudgets {
            let monthKey = "\(dto.year)-\(dto.month)"
            if let existing = monthlyByID[dto.id] {
                if policy == .preferBackup { applyMonthlyBudget(dto, to: existing); bumpUpdate("monthlyBudgets") }
                else { bumpSkip("monthlyBudgets") }
            } else if let sameMonth = monthlyByMonth[monthKey] {
                if policy == .preferBackup {
                    applyMonthlyBudget(dto, to: sameMonth)
                    bumpUpdate("monthlyBudgets")
                } else {
                    bumpSkip("monthlyBudgets")
                }
            } else {
                let model = makeMonthlyBudget(dto)
                context.insert(model)
                monthlyByID[dto.id] = model
                monthlyByMonth[monthKey] = model
                bumpInsert("monthlyBudgets")
            }
        }

        // ---- CategoryBudget（UUID / 同年月同分类 去重）----
        var categoryBudgetByID: [UUID: CategoryBudget] = [:]
        var categoryBudgetByKey: [String: CategoryBudget] = [:]
        for item in existingCategoryBudgets {
            categoryBudgetByID[item.id] = item
            categoryBudgetByKey["\(item.year)-\(item.month)-\(item.categoryID.uuidString)"] = item
        }
        for original in snapshot.categoryBudgets {
            var dto = original
            dto.categoryID = remap(original.categoryID) ?? original.categoryID
            let key = "\(dto.year)-\(dto.month)-\(dto.categoryID.uuidString)"
            if let existing = categoryBudgetByID[dto.id] {
                if policy == .preferBackup { applyCategoryBudget(dto, to: existing); bumpUpdate("categoryBudgets") }
                else { bumpSkip("categoryBudgets") }
            } else if let same = categoryBudgetByKey[key] {
                if policy == .preferBackup {
                    applyCategoryBudget(dto, to: same)
                    bumpUpdate("categoryBudgets")
                } else {
                    bumpSkip("categoryBudgets")
                }
            } else {
                let model = makeCategoryBudget(dto)
                context.insert(model)
                categoryBudgetByID[dto.id] = model
                categoryBudgetByKey[key] = model
                bumpInsert("categoryBudgets")
            }
        }

        // ---- MerchantRule ----
        var merchantRuleByID: [UUID: MerchantRule] = [:]
        for item in existingMerchantRules { merchantRuleByID[item.id] = item }
        for original in snapshot.merchantRules {
            var dto = original
            dto.categoryID = remap(original.categoryID)
            if let existing = merchantRuleByID[dto.id] {
                if policy == .preferBackup { applyMerchantRule(dto, to: existing); bumpUpdate("merchantRules") }
                else { bumpSkip("merchantRules") }
            } else {
                let model = makeMerchantRule(dto)
                context.insert(model)
                merchantRuleByID[dto.id] = model
                bumpInsert("merchantRules")
            }
        }

        // ---- UserClassificationRule（UUID / 同商户 去重）----
        var userRuleByID: [UUID: UserClassificationRule] = [:]
        var userRuleByMerchant: [String: UserClassificationRule] = [:]
        for item in existingUserRules {
            userRuleByID[item.id] = item
            userRuleByMerchant[CategoryClassifier.normalize(item.originalMerchant)] = item
        }
        for original in snapshot.userClassificationRules {
            var dto = original
            dto.correctedCategoryID = remap(original.correctedCategoryID) ?? original.correctedCategoryID
            let merchantKey = CategoryClassifier.normalize(dto.originalMerchant)
            if let existing = userRuleByID[dto.id] {
                if policy == .preferBackup { applyUserRule(dto, to: existing); bumpUpdate("userClassificationRules") }
                else { bumpSkip("userClassificationRules") }
            } else if let same = userRuleByMerchant[merchantKey] {
                if policy == .preferBackup {
                    applyUserRule(dto, to: same)
                    bumpUpdate("userClassificationRules")
                } else {
                    bumpSkip("userClassificationRules")
                }
            } else {
                let model = makeUserClassificationRule(dto)
                context.insert(model)
                userRuleByID[dto.id] = model
                userRuleByMerchant[merchantKey] = model
                bumpInsert("userClassificationRules")
            }
        }

        // ---- ImportRecord ----
        var importByID: [UUID: ImportRecord] = [:]
        for item in existingImportRecords { importByID[item.id] = item }
        for dto in snapshot.importRecords {
            if let existing = importByID[dto.id] {
                if policy == .preferBackup { applyImportRecord(dto, to: existing); bumpUpdate("importRecords") }
                else { bumpSkip("importRecords") }
            } else {
                let model = makeImportRecord(dto)
                context.insert(model)
                importByID[dto.id] = model
                bumpInsert("importRecords")
            }
        }

        // ---- Account ----
        var accountByID: [UUID: Account] = [:]
        for item in existingAccounts { accountByID[item.id] = item }
        for dto in snapshot.accounts {
            if let existing = accountByID[dto.id] {
                if policy == .preferBackup { applyAccount(dto, to: existing); bumpUpdate("accounts") }
                else { bumpSkip("accounts") }
            } else {
                let model = makeAccount(dto)
                context.insert(model)
                accountByID[dto.id] = model
                bumpInsert("accounts")
            }
        }

        // ---- PendingTransaction（附件引用）----
        var pendingByID: [UUID: PendingTransaction] = [:]
        var expectedAttachmentIDs = Set<UUID>()
        for item in existingPending {
            pendingByID[item.id] = item
            if item.screenshotData != nil { expectedAttachmentIDs.insert(item.id) }
        }
        for original in snapshot.pendingTransactions {
            var dto = original
            dto.suggestedCategoryID = remap(original.suggestedCategoryID)
            let attachment = dto.screenshotAttachment.flatMap { snapshot.attachments[$0] }
            if let existing = pendingByID[dto.id] {
                if policy == .preferBackup {
                    applyPending(dto, screenshotData: attachment, to: existing)
                    if attachment != nil {
                        expectedAttachmentIDs.insert(dto.id)
                        attachmentsRestored += 1
                    } else if dto.screenshotAttachment == nil {
                        // 备份中该记录没有附件：以备份为准时清空旧截图引用
                        expectedAttachmentIDs.remove(dto.id)
                    }
                    bumpUpdate("pendingTransactions")
                } else {
                    bumpSkip("pendingTransactions")
                }
            } else {
                let model = makePending(dto, attachments: snapshot.attachments)
                context.insert(model)
                pendingByID[dto.id] = model
                if attachment != nil {
                    expectedAttachmentIDs.insert(dto.id)
                    attachmentsRestored += 1
                }
                bumpInsert("pendingTransactions")
            }
        }

        // ---- CategoryPreference（merchant 唯一键）----
        var preferenceByMerchant: [String: CategoryPreference] = [:]
        for item in existingPreferences {
            preferenceByMerchant[preferenceKey(item.merchant)] = item
        }
        for original in snapshot.categoryPreferences {
            var dto = original
            dto.categoryID = remap(original.categoryID) ?? original.categoryID
            let key = preferenceKey(dto.merchant)
            if let existing = preferenceByMerchant[key] {
                if policy == .preferBackup {
                    existing.categoryID = dto.categoryID
                    existing.hitCount = dto.hitCount
                    existing.updatedAt = dto.updatedAt
                    bumpUpdate("categoryPreferences")
                } else {
                    bumpSkip("categoryPreferences")
                }
            } else {
                let model = makeCategoryPreference(dto)
                context.insert(model)
                preferenceByMerchant[key] = model
                bumpInsert("categoryPreferences")
            }
        }

        return RestorePlan(
            inserted: inserted,
            updated: updated,
            skipped: skipped,
            remappedCategoryCount: remappedCategories,
            attachmentsRestored: attachmentsRestored,
            expected: expected,
            expectedAttachments: expectedAttachmentIDs.count
        )
    }

    // MARK: - 恢复后验证

    private static func verify(
        context: ModelContext,
        snapshot: BackupSnapshot,
        mode: BackupRestoreMode,
        policy: BackupMergePolicy,
        plan: RestorePlan,
        settingsRestored: [String],
        safetyBackupFileName: String?,
        safetyBackupSize: Int,
        warnings: [String],
        now: Date,
        calendar: Calendar
    ) throws -> BackupRestoreReport {
        let actualTransactions = try context.fetch(FetchDescriptor<Transaction>())
        let actualCategories = try context.fetch(FetchDescriptor<Category>())
        let actualBudgets = try context.fetch(FetchDescriptor<Budget>())
        let actualMonthly = try context.fetch(FetchDescriptor<MonthlyBudget>())
        let actualCategoryBudgets = try context.fetch(FetchDescriptor<CategoryBudget>())
        let actualMerchantRules = try context.fetch(FetchDescriptor<MerchantRule>())
        let actualUserRules = try context.fetch(FetchDescriptor<UserClassificationRule>())
        let actualImportRecords = try context.fetch(FetchDescriptor<ImportRecord>())
        let actualAccounts = try context.fetch(FetchDescriptor<Account>())
        let actualPending = try context.fetch(FetchDescriptor<PendingTransaction>())
        let actualPreferences = try context.fetch(FetchDescriptor<CategoryPreference>())

        let actual: [String: Int] = [
            "transactions": actualTransactions.count,
            "categories": actualCategories.count,
            "budgets": actualBudgets.count,
            "monthlyBudgets": actualMonthly.count,
            "categoryBudgets": actualCategoryBudgets.count,
            "merchantRules": actualMerchantRules.count,
            "userClassificationRules": actualUserRules.count,
            "importRecords": actualImportRecords.count,
            "accounts": actualAccounts.count,
            "pendingTransactions": actualPending.count,
            "categoryPreferences": actualPreferences.count
        ]

        func expected(_ key: String) -> Int { plan.expected[key] ?? 0 }
        func actualValue(_ key: String) -> Int { actual[key] ?? 0 }

        var items: [BackupVerificationItem] = []
        items.append(BackupVerificationItem(
            name: "账单数量",
            passed: actualValue("transactions") == expected("transactions"),
            detail: "期望 \(expected("transactions")) 笔 · 实际 \(actualValue("transactions")) 笔"
        ))
        items.append(BackupVerificationItem(
            name: "分类数量",
            passed: actualValue("categories") == expected("categories"),
            detail: "期望 \(expected("categories")) 个 · 实际 \(actualValue("categories")) 个"
        ))
        let expectedBudget = expected("budgets") + expected("monthlyBudgets") + expected("categoryBudgets")
        let actualBudget = actualValue("budgets") + actualValue("monthlyBudgets") + actualValue("categoryBudgets")
        items.append(BackupVerificationItem(
            name: "预算数量",
            passed: actualBudget == expectedBudget,
            detail: "期望 \(expectedBudget) 条（月度 \(expected("monthlyBudgets")) / 分类 \(expected("categoryBudgets")) / 旧版 \(expected("budgets"))）· 实际 \(actualBudget) 条"
        ))
        let expectedRules = expected("merchantRules") + expected("userClassificationRules")
        let actualRules = actualValue("merchantRules") + actualValue("userClassificationRules")
        items.append(BackupVerificationItem(
            name: "商户与分类规则数量",
            passed: actualRules == expectedRules,
            detail: "期望 \(expectedRules) 条（商户规则 \(expected("merchantRules")) / 学习规则 \(expected("userClassificationRules"))）· 实际 \(actualRules) 条"
        ))
        let othersPassed = actualValue("accounts") == expected("accounts")
            && actualValue("importRecords") == expected("importRecords")
            && actualValue("categoryPreferences") == expected("categoryPreferences")
            && actualValue("pendingTransactions") == expected("pendingTransactions")
        items.append(BackupVerificationItem(
            name: "账户 / 导入记录 / 偏好数量",
            passed: othersPassed,
            detail: "账户 \(actualValue("accounts"))/\(expected("accounts")) · 导入记录 \(actualValue("importRecords"))/\(expected("importRecords")) · 偏好 \(actualValue("categoryPreferences"))/\(expected("categoryPreferences"))"
        ))

        // 收入/支出/转账结构
        let income = actualTransactions.filter { $0.type == .income }.count
        let expense = actualTransactions.filter { $0.type == .expense }.count
        let transfer = actualTransactions.filter { $0.type == .transfer }.count
        let refund = actualTransactions.filter { $0.type == .refund }.count
        let unknown = actualTransactions.filter { $0.type == .unknown }.count
        items.append(BackupVerificationItem(
            name: "收支结构",
            passed: income + expense + transfer + refund + unknown == actualTransactions.count,
            detail: "收入 \(income) 笔 · 支出 \(expense) 笔 · 转账 \(transfer) 笔 · 退款 \(refund) 笔 · 待核实 \(unknown) 笔"
        ))

        // 附件
        let actualAttachments = actualPending.filter { $0.screenshotData != nil }.count
        items.append(BackupVerificationItem(
            name: "附件数量",
            passed: actualAttachments == plan.expectedAttachments,
            detail: "应恢复 \(plan.expectedAttachments) 个 · 恢复后待处理加密截图 \(actualAttachments) 个（备份内附件 \(snapshot.attachmentTotal) 个）"
        ))

        // 关联完整性
        let categoryIDs = Set(actualCategories.map(\.id))
        let transactionIDs = Set(actualTransactions.map(\.id))
        var dangling = 0
        for tx in actualTransactions {
            if let cid = tx.categoryID, !categoryIDs.contains(cid) { dangling += 1 }
            if let rid = tx.relatedTransactionID, !transactionIDs.contains(rid) { dangling += 1 }
        }
        for item in actualBudgets where item.categoryID != nil && !categoryIDs.contains(item.categoryID!) { dangling += 1 }
        for item in actualCategoryBudgets where !categoryIDs.contains(item.categoryID) { dangling += 1 }
        for item in actualMerchantRules where item.categoryID != nil && !categoryIDs.contains(item.categoryID!) { dangling += 1 }
        for item in actualUserRules where !categoryIDs.contains(item.correctedCategoryID) { dangling += 1 }
        for item in actualPending where item.suggestedCategoryID != nil && !categoryIDs.contains(item.suggestedCategoryID!) { dangling += 1 }
        for item in actualPreferences where !categoryIDs.contains(item.categoryID) { dangling += 1 }
        items.append(BackupVerificationItem(
            name: "数据关联关系",
            passed: dangling == 0,
            detail: dangling == 0 ? "分类、预算、规则与关联交易引用完整" : "发现 \(dangling) 处悬空引用"
        ))

        // 统计重建（首页 / 统计口径）
        let monthRange = FinanceCalculationService.monthRange(for: now, calendar: calendar)
        let summary = FinanceCalculationService.summary(
            transactions: actualTransactions, categories: actualCategories,
            in: monthRange, calendar: calendar
        )
        let recomputedExpense = FinanceCalculationService.expenseNet(in: monthRange, transactions: actualTransactions)
        let recomputedIncome = FinanceCalculationService.incomeTotal(in: monthRange, transactions: actualTransactions)
        let statsPassed = summary.totalExpense == recomputedExpense && summary.totalIncome == recomputedIncome
        items.append(BackupVerificationItem(
            name: "统计重建（本月）",
            passed: statsPassed,
            detail: "本月支出 \(BackupDecimalCodec.string(summary.totalExpense)) · 收入 \(BackupDecimalCodec.string(summary.totalIncome)) · 净结余 \(BackupDecimalCodec.string(summary.net))"
        ))

        // 预算重建
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let budgetSnapshot = FinanceCalculationService.budgetSnapshot(
            year: year, month: month,
            transactions: actualTransactions, budgets: actualMonthly,
            categoryBudgets: actualCategoryBudgets, categories: actualCategories,
            now: now, calendar: calendar
        )
        let expectedSpent = FinanceCalculationService.budgetExpenseNet(in: monthRange, transactions: actualTransactions)
        let budgetPassed = budgetSnapshot.spent == expectedSpent
            && budgetSnapshot.totalBudget >= 0
            && actualCategoryBudgetCategoryValid(actualCategoryBudgets, categoryIDs: categoryIDs)
        items.append(BackupVerificationItem(
            name: "预算重建（本月）",
            passed: budgetPassed,
            detail: "预算 \(BackupDecimalCodec.string(budgetSnapshot.totalBudget)) · 已用 \(BackupDecimalCodec.string(budgetSnapshot.spent)) · 状态 \(budgetSnapshot.statusText)"
        ))

        return BackupRestoreReport(
            mode: mode,
            mergePolicy: policy,
            restoredAt: now,
            insertedCounts: plan.inserted,
            updatedCounts: plan.updated,
            skippedCounts: plan.skipped,
            remappedCategoryCount: plan.remappedCategoryCount,
            attachmentsRestored: plan.attachmentsRestored,
            settingsRestored: settingsRestored,
            warnings: warnings,
            verification: items,
            safetyBackupFileName: safetyBackupFileName,
            safetyBackupSize: safetyBackupSize,
            monthExpenseAfter: BackupDecimalCodec.string(summary.totalExpense),
            monthIncomeAfter: BackupDecimalCodec.string(summary.totalIncome),
            budgetSpentAfter: BackupDecimalCodec.string(budgetSnapshot.spent)
        )
    }

    private static func actualCategoryBudgetCategoryValid(_ items: [CategoryBudget], categoryIDs: Set<UUID>) -> Bool {
        items.allSatisfy { categoryIDs.contains($0.categoryID) }
    }

    // MARK: - DTO ↔ SwiftData 模型

    private static func normalizedIdentifier(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func preferenceKey(_ merchant: String) -> String {
        merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeTransaction(_ d: TransactionDTO) -> Transaction {
        let tx = Transaction(
            id: d.id,
            amount: BackupDecimalCodec.decimal(d.amount) ?? 0,
            type: TransactionType(rawValue: d.type) ?? .expense,
            merchant: d.merchant,
            categoryID: d.categoryID,
            paymentMethod: d.paymentMethod,
            platform: d.platform,
            transactionDate: d.transactionDate,
            createdAt: d.createdAt,
            remark: d.remark,
            transactionIdentifier: d.transactionIdentifier,
            source: d.source,
            status: TransactionStatus(rawValue: d.status) ?? .posted,
            isVerified: d.isVerified,
            hasAmount: !(d.amountMissing ?? false),
            screenshotHash: d.screenshotHash,
            relatedTransactionID: d.relatedTransactionID,
            recognitionConfidence: d.recognitionConfidence,
            verificationStatus: nil,
            ocrSummary: d.ocrSummary,
            reviewReason: d.reviewReason,
            productName: d.productName,
            originalDescription: d.originalDescription,
            originalCategory: d.originalCategory,
            includeInIncomeExpense: d.includeInIncomeExpense,
            includeInBudget: d.includeInBudget,
            transferInAccount: d.transferInAccount,
            transferOutAccount: d.transferOutAccount
        )
        tx.verificationRaw = d.verificationRaw
        tx.amountMissing = d.amountMissing
        return tx
    }

    private static func applyTransaction(_ d: TransactionDTO, to tx: Transaction) {
        tx.amount = BackupDecimalCodec.decimal(d.amount) ?? 0
        tx.type = TransactionType(rawValue: d.type) ?? .expense
        tx.merchant = d.merchant
        tx.categoryID = d.categoryID
        tx.paymentMethod = d.paymentMethod
        tx.platform = d.platform
        tx.transactionDate = d.transactionDate
        tx.createdAt = d.createdAt
        tx.remark = d.remark
        tx.transactionIdentifier = d.transactionIdentifier
        tx.source = d.source
        tx.status = TransactionStatus(rawValue: d.status) ?? .posted
        tx.isVerified = d.isVerified
        tx.screenshotHash = d.screenshotHash
        tx.relatedTransactionID = d.relatedTransactionID
        tx.recognitionConfidence = d.recognitionConfidence
        tx.verificationRaw = d.verificationRaw
        tx.amountMissing = d.amountMissing
        tx.ocrSummary = d.ocrSummary
        tx.reviewReason = d.reviewReason
        tx.productName = d.productName
        tx.originalDescription = d.originalDescription
        tx.originalCategory = d.originalCategory
        tx.includeInIncomeExpense = d.includeInIncomeExpense
        tx.includeInBudget = d.includeInBudget
        tx.transferInAccount = d.transferInAccount
        tx.transferOutAccount = d.transferOutAccount
    }

    private static func makeCategory(_ d: CategoryDTO) -> Category {
        Category(id: d.id, name: d.name, icon: d.icon, color: d.color,
                 type: CategoryType(rawValue: d.type) ?? .expense, keywords: d.keywords, sortOrder: d.sortOrder)
    }

    private static func applyCategory(_ d: CategoryDTO, to category: Category) {
        category.name = d.name
        category.icon = d.icon
        category.color = d.color
        category.type = CategoryType(rawValue: d.type) ?? .expense
        category.keywords = d.keywords
        category.sortOrder = d.sortOrder
    }

    private static func makeBudget(_ d: BudgetDTO) -> Budget {
        Budget(id: d.id, name: d.name, amount: BackupDecimalCodec.decimal(d.amount) ?? 0,
               categoryID: d.categoryID, startDate: d.startDate, endDate: d.endDate)
    }

    private static func applyBudget(_ d: BudgetDTO, to budget: Budget) {
        budget.name = d.name
        budget.amount = BackupDecimalCodec.decimal(d.amount) ?? 0
        budget.categoryID = d.categoryID
        budget.startDate = d.startDate
        budget.endDate = d.endDate
    }

    private static func makeMonthlyBudget(_ d: MonthlyBudgetDTO) -> MonthlyBudget {
        MonthlyBudget(id: d.id, year: d.year, month: d.month,
                      amount: BackupDecimalCodec.decimal(d.amount) ?? 0,
                      createdAt: d.createdAt, updatedAt: d.updatedAt)
    }

    private static func applyMonthlyBudget(_ d: MonthlyBudgetDTO, to budget: MonthlyBudget) {
        budget.year = d.year
        budget.month = d.month
        budget.amount = BackupDecimalCodec.decimal(d.amount) ?? 0
        budget.createdAt = d.createdAt
        budget.updatedAt = d.updatedAt
    }

    private static func makeCategoryBudget(_ d: CategoryBudgetDTO) -> CategoryBudget {
        CategoryBudget(id: d.id, categoryID: d.categoryID, amount: BackupDecimalCodec.decimal(d.amount) ?? 0,
                       year: d.year, month: d.month, createdAt: d.createdAt, updatedAt: d.updatedAt)
    }

    private static func applyCategoryBudget(_ d: CategoryBudgetDTO, to budget: CategoryBudget) {
        budget.categoryID = d.categoryID
        budget.amount = BackupDecimalCodec.decimal(d.amount) ?? 0
        budget.year = d.year
        budget.month = d.month
        budget.createdAt = d.createdAt
        budget.updatedAt = d.updatedAt
    }

    private static func makeMerchantRule(_ d: MerchantRuleDTO) -> MerchantRule {
        MerchantRule(id: d.id, merchantName: d.merchantName, categoryID: d.categoryID,
                     direction: d.directionRaw.flatMap(TransactionType.init(rawValue:)),
                     keywords: d.keywords, isUserDefined: d.isUserDefined, updatedAt: d.updatedAt)
    }

    private static func applyMerchantRule(_ d: MerchantRuleDTO, to rule: MerchantRule) {
        rule.merchantName = d.merchantName
        rule.categoryID = d.categoryID
        rule.directionRaw = d.directionRaw
        rule.keywords = d.keywords
        rule.isUserDefined = d.isUserDefined
        rule.updatedAt = d.updatedAt
    }

    private static func makeUserClassificationRule(_ d: UserClassificationRuleDTO) -> UserClassificationRule {
        UserClassificationRule(id: d.id, originalMerchant: d.originalMerchant,
                               correctedCategoryID: d.correctedCategoryID,
                               applyToFutureTransactions: d.applyToFutureTransactions,
                               hitCount: d.hitCount, updatedAt: d.updatedAt)
    }

    private static func applyUserRule(_ d: UserClassificationRuleDTO, to rule: UserClassificationRule) {
        rule.originalMerchant = CategoryClassifier.normalize(d.originalMerchant)
        rule.correctedCategoryID = d.correctedCategoryID
        rule.applyToFutureTransactions = d.applyToFutureTransactions
        rule.hitCount = d.hitCount
        rule.updatedAt = d.updatedAt
    }

    private static func makeImportRecord(_ d: ImportRecordDTO) -> ImportRecord {
        ImportRecord(id: d.id, fileName: d.fileName, importDate: d.importDate,
                     totalRows: d.totalRows, successRows: d.successRows,
                     duplicateRows: d.duplicateRows, failedRows: d.failedRows,
                     sheetName: d.sheetName, sourceKind: d.sourceKind)
    }

    private static func applyImportRecord(_ d: ImportRecordDTO, to record: ImportRecord) {
        record.fileName = d.fileName
        record.importDate = d.importDate
        record.totalRows = d.totalRows
        record.successRows = d.successRows
        record.duplicateRows = d.duplicateRows
        record.failedRows = d.failedRows
        record.sheetName = d.sheetName
        record.sourceKind = d.sourceKind
    }

    private static func makeAccount(_ d: AccountDTO) -> Account {
        Account(id: d.id, name: d.name, type: AccountType(rawValue: d.type) ?? .cash,
                balance: BackupDecimalCodec.decimal(d.balance) ?? 0,
                lastFourDigits: d.lastFourDigits, isDefault: d.isDefault)
    }

    private static func applyAccount(_ d: AccountDTO, to account: Account) {
        account.name = d.name
        account.type = AccountType(rawValue: d.type) ?? .cash
        account.balance = BackupDecimalCodec.decimal(d.balance) ?? 0
        account.lastFourDigits = d.lastFourDigits
        account.isDefault = d.isDefault
    }

    private static func makePending(_ d: PendingTransactionDTO, attachments: [String: Data]) -> PendingTransaction {
        PendingTransaction(
            id: d.id,
            recognizedText: d.recognizedText,
            candidateAmount: d.candidateAmount.flatMap(BackupDecimalCodec.decimal),
            candidateMerchant: d.candidateMerchant,
            candidateDate: d.candidateDate,
            screenshotData: d.screenshotAttachment.flatMap { attachments[$0] },
            isScreenshotEncrypted: d.isScreenshotEncrypted,
            confidence: d.confidence,
            createdAt: d.createdAt,
            failureReason: d.failureReason,
            candidateType: d.candidateType.flatMap(TransactionType.init(rawValue:)),
            candidatePlatform: d.candidatePlatform,
            candidatePaymentMethod: d.candidatePaymentMethod,
            candidateTransactionIdentifier: d.candidateTransactionIdentifier,
            suggestedCategoryID: d.suggestedCategoryID
        )
    }

    private static func applyPending(_ d: PendingTransactionDTO, screenshotData: Data?, to pending: PendingTransaction) {
        pending.recognizedText = d.recognizedText
        pending.candidateAmount = d.candidateAmount.flatMap(BackupDecimalCodec.decimal)
        pending.candidateMerchant = d.candidateMerchant
        pending.candidateDate = d.candidateDate
        pending.screenshotData = screenshotData
        pending.isScreenshotEncrypted = d.isScreenshotEncrypted
        pending.confidence = d.confidence
        pending.createdAt = d.createdAt
        pending.failureReason = d.failureReason
        pending.candidateType = d.candidateType.flatMap(TransactionType.init(rawValue:))
        pending.candidatePlatform = d.candidatePlatform
        pending.candidatePaymentMethod = d.candidatePaymentMethod
        pending.candidateTransactionIdentifier = d.candidateTransactionIdentifier
        pending.suggestedCategoryID = d.suggestedCategoryID
    }

    private static func makeCategoryPreference(_ d: CategoryPreferenceDTO) -> CategoryPreference {
        CategoryPreference(merchant: d.merchant, categoryID: d.categoryID, hitCount: d.hitCount, updatedAt: d.updatedAt)
    }
}
