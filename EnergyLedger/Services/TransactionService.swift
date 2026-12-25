import Foundation
import SwiftData

enum ImportOutcome {
    case posted(Transaction)
    case needsReview(Transaction)
    case duplicate(Transaction, DuplicateReason)
    case ignored(String)

    var summary: String {
        switch self {
        case .posted(let tx):
            return "已入账 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
        case .needsReview(let tx):
            if tx.hasAmount {
                return "已保存待核实 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
            }
            return "已保存待核实（金额未识别）· \(tx.merchant)"
        case .duplicate(_, let reason):
            return "已跳过：\(reason.rawValue)"
        case .ignored(let reason):
            return "未生成账单：\(reason)"
        }
    }

    var transaction: Transaction? {
        switch self {
        case .posted(let tx), .needsReview(let tx), .duplicate(let tx, _): return tx
        case .ignored: return nil
        }
    }
}

enum PendingResolution {
    case confirm
    case discard
}

struct ManualTransactionInput {
    var amount: Decimal
    var type: TransactionType
    var merchant: String
    var categoryID: UUID?
    var transactionDate: Date
    var paymentMethod: String?
    var platform: String?
    var remark: String?
    var applyRuleToFuture: Bool = true
}

/// 自动记账主链路：截图 → Vision OCR → 页面/状态/方向/金额/商户 → 分层分类 → 去重 → 自动入账或保存待核实。
/// App 与 App Intent 共用此服务，数据库访问由调用方在单一 ModelContext 上串行执行。
enum TransactionService {
    @discardableResult
    static func process(imageData: Data, now: Date = Date(), context: ModelContext) async throws -> ImportOutcome {
        let lines = try await OCRService.recognize(imageData: imageData)
        let hash = ScreenshotProcessor.sha256Hex(of: imageData)
        return try process(lines: lines, screenshotHash: hash, now: now, context: context)
    }

    /// 纯文本行入口：供 OCR 真实截图测试和单元测试复用同一条决策链路。
    @discardableResult
    static func process(
        lines: [OCRLine],
        screenshotHash: String? = nil,
        now: Date = Date(),
        context: ModelContext
    ) throws -> ImportOutcome {
        let parsed = TransactionParser.parse(lines: lines, captureDate: now)
        let categories = CategoryRepository.fetchAll(in: context)
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        let userRules = (try? context.fetch(FetchDescriptor<UserClassificationRule>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let existing = TransactionRepository.fetchAll(in: context)

        // 交易失败页面 / 非交易页面：不生成任何正常账单
        if parsed.status == .failed || parsed.pageType == .failure {
            return .ignored("交易失败页面，未生成账单")
        }
        if parsed.pageType == .nonTransaction && parsed.amount == nil && parsed.merchant == nil {
            return .ignored("未识别为交易页面")
        }

        let resolvedType: TransactionType = parsed.direction == .unknown ? .unknown : parsed.type
        let resolvedMerchant = parsed.merchant ?? parsed.platform ?? "未知商户"
        let classification = CategoryClassifier.classify(
            merchant: resolvedMerchant,
            remark: parsed.remark,
            type: resolvedType,
            platform: parsed.platform,
            productText: parsed.product,
            extraText: parsed.recognizedText,
            categories: categories,
            preferences: preferences,
            userRules: userRules,
            merchantRules: merchantRules
        )

        // 金额无法识别时保持“金额为空”，绝不编造金额或用 0 元伪装正常账单
        let effectiveAmount: Decimal? = {
            guard let amount = parsed.amount, parsed.amountScore >= 0.5 else { return nil }
            return amount
        }()
        let effectiveDate = parsed.transactionDate ?? now

        let autoEnabled = UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool ?? true
        // 2.1：只要识别到有效金额且方向明确（支出/收入），即使商户或分类不确定也直接自动入账；
        // 多候选金额、方向不明、退款、失败/待付款页面才进入待核实，不弹确认弹窗。
        let amountAmbiguous = parsed.blockingReasons.contains { $0.contains("多个候选金额") }
        let canAutoPost = autoEnabled
            && effectiveAmount != nil
            && !amountAmbiguous
            && (resolvedType == .expense || resolvedType == .income)
            && parsed.status == .posted
            && parsed.pageType != .failure
        let confidenceNeedsReview = canAutoPost
            && (resolvedMerchant == "未知商户" || classification.source == "默认" || classification.score < 0.5)

        var finalStatus: TransactionStatus
        switch parsed.status {
        case .pending: finalStatus = .pending
        case .refunded: finalStatus = .refunded
        case .posted: finalStatus = .posted
        case .needsReview: finalStatus = .needsReview
        case .failed: finalStatus = .failed
        }
        if resolvedType == .refund { finalStatus = .refunded }
        if canAutoPost { finalStatus = .posted }

        // 去重：有单号用单号，有截图哈希用哈希，否则用金额+商户+方向+平台+时间窗口
        let candidate = DuplicateCandidate(
            amount: effectiveAmount ?? 0,
            merchant: resolvedMerchant,
            platform: parsed.platform,
            type: resolvedType,
            transactionDate: effectiveDate,
            transactionIdentifier: parsed.transactionIdentifier,
            screenshotHash: screenshotHash
        )
        if effectiveAmount != nil || screenshotHash != nil {
            if let dup = DuplicateDetector.isDuplicate(candidate: candidate, existing: existing, now: now),
               let hit = existing.first(where: { $0.id == dup.transactionID }) {
                return .duplicate(hit, dup.reason)
            }
        }

        let relatedID: UUID? = (resolvedType == .refund && effectiveAmount != nil)
            ? findRelatedOriginalExpense(amount: effectiveAmount!, merchant: resolvedMerchant, platform: parsed.platform, date: effectiveDate, existing: existing)?.id
            : nil

        let reasons = parsed.blockingReasons + parsed.warningReasons
        let reviewReason: String? = canAutoPost
            ? (confidenceNeedsReview ? "已自动入账，商户或分类待核实" : nil)
            : (reasons.isEmpty ? (autoEnabled ? "识别结果需人工确认" : "自动记账已关闭，已保存待核实") : reasons.joined(separator: "；"))
        let needsVerification = canAutoPost ? confidenceNeedsReview : true

        let tx = Transaction(
            amount: effectiveAmount ?? 0,
            type: resolvedType,
            merchant: resolvedMerchant,
            categoryID: classification.categoryID,
            paymentMethod: parsed.paymentMethod,
            platform: parsed.platform,
            transactionDate: effectiveDate,
            remark: parsed.remark,
            transactionIdentifier: parsed.transactionIdentifier,
            source: "OCR",
            status: finalStatus,
            isVerified: canAutoPost && !confidenceNeedsReview,
            hasAmount: effectiveAmount != nil,
            screenshotHash: screenshotHash,
            relatedTransactionID: relatedID,
            recognitionConfidence: parsed.overallConfidence,
            verificationStatus: needsVerification ? .needsReview : .confirmed,
            ocrSummary: String(parsed.recognizedText.prefix(600)),
            reviewReason: reviewReason,
            productName: parsed.product
        )
        context.insert(tx)
        try context.save()

        if canAutoPost, let amount = effectiveAmount {
            NotificationService.postAutoBookSuccess(amount: amount, merchant: resolvedMerchant, category: classification.categoryName)
            checkBudgetAlerts(context: context)
            return .posted(tx)
        }
        return .needsReview(tx)
    }

    // MARK: - 手动记账 / 编辑

    /// 新增或编辑账单的统一入口。保存后首页、统计、预算均从同一数据库实时读取。
    @discardableResult
    static func saveManual(
        _ input: ManualTransactionInput,
        editing existing: Transaction? = nil,
        context: ModelContext
    ) throws -> Transaction {
        let merchant = input.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.amount > 0 else { throw LedgerError.noAmount }
        guard !merchant.isEmpty else { throw LedgerError.storageFailed("请输入商户名称") }
        guard input.type != .unknown else { throw LedgerError.storageFailed("请选择交易方向") }

        let finalStatus: TransactionStatus = input.type == .refund ? .refunded : .posted
        let relatedID: UUID?
        if input.type == .refund {
            let all = TransactionRepository.fetchAll(in: context).filter { $0.id != existing?.id }
            relatedID = findRelatedOriginalExpense(
                amount: input.amount, merchant: merchant, platform: input.platform,
                date: input.transactionDate, existing: all
            )?.id
        } else {
            relatedID = nil
        }

        if let tx = existing {
            tx.amount = input.amount
            tx.hasAmount = true
            tx.type = input.type
            tx.merchant = merchant
            tx.categoryID = input.categoryID
            tx.paymentMethod = input.paymentMethod
            tx.platform = input.platform
            tx.transactionDate = input.transactionDate
            tx.remark = input.remark
            tx.status = finalStatus
            tx.relatedTransactionID = relatedID
            tx.isVerified = true
            tx.verificationStatus = .edited
            tx.reviewReason = nil
            try context.save()
            learnIfNeeded(merchant: merchant, categoryID: input.categoryID, apply: input.applyRuleToFuture, context: context)
            checkBudgetAlerts(context: context)
            return tx
        }

        let tx = Transaction(
            amount: input.amount,
            type: input.type,
            merchant: merchant,
            categoryID: input.categoryID,
            paymentMethod: input.paymentMethod,
            platform: input.platform,
            transactionDate: input.transactionDate,
            remark: input.remark,
            source: "手动记账",
            status: finalStatus,
            isVerified: true,
            hasAmount: true,
            relatedTransactionID: relatedID,
            recognitionConfidence: 1.0,
            verificationStatus: .confirmed
        )
        context.insert(tx)
        try context.save()
        learnIfNeeded(merchant: merchant, categoryID: input.categoryID, apply: input.applyRuleToFuture, context: context)
        checkBudgetAlerts(context: context)
        return tx
    }

    static func delete(_ transaction: Transaction, context: ModelContext) throws {
        context.delete(transaction)
        try context.save()
    }

    private static func learnIfNeeded(merchant: String, categoryID: UUID?, apply: Bool, context: ModelContext) {
        guard let categoryID else { return }
        if apply {
            saveCategoryPreference(merchant: merchant, categoryID: categoryID, context: context)
        }
    }

    // MARK: - 旧版待处理队列兼容

    @discardableResult
    static func resolvePending(
        _ pending: PendingTransaction,
        amount: Decimal,
        type: TransactionType,
        merchant: String,
        categoryID: UUID?,
        date: Date,
        platform: String?,
        paymentMethod: String?,
        action: PendingResolution,
        context: ModelContext
    ) throws -> Transaction? {
        guard action == .confirm else {
            context.delete(pending)
            try context.save()
            return nil
        }
        guard amount > 0, !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LedgerError.noAmount
        }
        let existing = TransactionRepository.fetchAll(in: context)
        let candidate = DuplicateCandidate(
            amount: amount,
            merchant: merchant,
            platform: platform,
            type: type,
            transactionDate: date,
            transactionIdentifier: pending.candidateTransactionIdentifier,
            screenshotHash: nil
        )
        if let dup = DuplicateDetector.isDuplicate(candidate: candidate, existing: existing),
           let hit = existing.first(where: { $0.id == dup.transactionID }) {
            context.delete(pending)
            try context.save()
            return hit
        }

        let relatedID = (type == .refund)
            ? findRelatedOriginalExpense(amount: amount, merchant: merchant, platform: platform, date: date, existing: existing)?.id
            : nil

        let tx = Transaction(
            amount: amount,
            type: type,
            merchant: merchant,
            categoryID: categoryID,
            paymentMethod: paymentMethod,
            platform: platform,
            transactionDate: date,
            transactionIdentifier: pending.candidateTransactionIdentifier,
            source: "人工核对",
            status: type == .refund ? .refunded : .posted,
            isVerified: true,
            hasAmount: true,
            relatedTransactionID: relatedID,
            recognitionConfidence: pending.confidence,
            verificationStatus: .edited
        )
        context.insert(tx)
        context.delete(pending)
        try context.save()
        return tx
    }

    /// 为退款寻找可关联的原支出：优先同商户同平台且金额一致，其次 7 日内同商户同平台。
    static func findRelatedOriginalExpense(
        amount: Decimal,
        merchant: String,
        platform: String?,
        date: Date,
        existing: [Transaction]
    ) -> Transaction? {
        let candidates = existing.filter {
            $0.type == .expense && $0.status == .posted && $0.hasAmount
                && CategoryClassifier.normalize($0.merchant) == CategoryClassifier.normalize(merchant)
                && $0.platform == platform
                && $0.transactionDate <= date.addingTimeInterval(60)
                && date.timeIntervalSince($0.transactionDate) <= 7 * 86400
        }
        return candidates.first { $0.amount == amount }
            ?? candidates.sorted { $0.transactionDate > $1.transactionDate }.first
    }

    /// 保存用户修正规则：同时写入新版 UserClassificationRule 与旧版 CategoryPreference 兼容数据。
    static func saveCategoryPreference(
        merchant: String,
        categoryID: UUID,
        applyToFuture: Bool = true,
        context: ModelContext
    ) {
        let normalized = CategoryClassifier.normalize(merchant)
        guard !normalized.isEmpty else { return }

        if applyToFuture {
            let predicate = #Predicate<CategoryPreference> { $0.merchant == normalized }
            if let existing = try? context.fetch(FetchDescriptor<CategoryPreference>(predicate: predicate)).first {
                existing.categoryID = categoryID
                existing.hitCount += 1
                existing.updatedAt = Date()
            } else {
                context.insert(CategoryPreference(merchant: normalized, categoryID: categoryID))
            }

            let rulePredicate = #Predicate<UserClassificationRule> { $0.originalMerchant == normalized }
            if let existingRule = try? context.fetch(FetchDescriptor<UserClassificationRule>(predicate: rulePredicate)).first {
                existingRule.correctedCategoryID = categoryID
                existingRule.applyToFutureTransactions = true
                existingRule.hitCount += 1
                existingRule.updatedAt = Date()
            } else {
                context.insert(UserClassificationRule(originalMerchant: normalized, correctedCategoryID: categoryID))
            }
        } else {
            // 用户选择“仅修改本笔”：移除该商户之前的学习规则，避免下次继续套用旧规则
            let prefPredicate = #Predicate<CategoryPreference> { $0.merchant == normalized }
            if let pref = try? context.fetch(FetchDescriptor<CategoryPreference>(predicate: prefPredicate)).first {
                context.delete(pref)
            }
            let rulePredicate = #Predicate<UserClassificationRule> { $0.originalMerchant == normalized }
            if let existingRule = try? context.fetch(FetchDescriptor<UserClassificationRule>(predicate: rulePredicate)).first {
                context.delete(existingRule)
            }
        }
        try? context.save()
    }

    // MARK: - 超支提醒

    static func checkBudgetAlerts(context: ModelContext, now: Date = Date()) {
        guard UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled) else { return }
        let transactions = TransactionRepository.fetchAll(in: context)
        let budgets = (try? context.fetch(FetchDescriptor<MonthlyBudget>())) ?? []
        let categoryBudgets = (try? context.fetch(FetchDescriptor<CategoryBudget>())) ?? []
        let categories = CategoryRepository.fetchAll(in: context)
        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: Calendar.current.component(.year, from: now),
            month: Calendar.current.component(.month, from: now),
            transactions: transactions,
            budgets: budgets,
            categoryBudgets: categoryBudgets,
            categories: categories,
            now: now
        )
        guard snapshot.hasBudget, snapshot.status != .normal else { return }
        let monthKey = "\(snapshot.year)-\(snapshot.month)"
        let key = "budget_alerted_\(monthKey)_\(snapshot.status.rawValue)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        NotificationService.postBudgetAlert(name: "\(snapshot.month)月预算", used: snapshot.spent, limit: snapshot.totalBudget)
    }
}
