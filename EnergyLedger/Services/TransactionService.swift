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
                return "已保存待补充 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
            }
            return "金额未识别，已保存待补充 · \(tx.merchant)"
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
        let pageKind = ScreenshotRecognitionService.detectPageKind(lines: lines)
        let sourceLabel: String = {
            switch pageKind {
            case .taobaoFlashOrder: return "淘宝闪购截图"
            case .weChatRedPacketDetail: return "微信红包截图"
            case .weChatRedPacket: return "微信红包截图"
            case .weChatTransferReceipt: return "微信收款截图"
            case .weChatReceipt: return "微信收款截图"
            default: return "OCR"
            }
        }()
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

        let effectiveAmount = parsed.amount
        let effectiveDate = parsed.transactionDate ?? now
        let isPendingPayment = parsed.status == .pending || parsed.pageType == .pendingPayment

        // 2.2：金额识别有效即直接入账，不再以商户/分类/置信度/状态文字作为核实门槛。
        // 方向确实无法判断时采用合理默认方向（支出），绝不默认成收入；用户可随时编辑。
        let rawType: TransactionType = parsed.direction == .unknown ? .expense : parsed.type
        let resolvedType: TransactionType = rawType == .unknown && effectiveAmount != nil ? .expense : rawType
        let resolvedMerchant = parsed.merchant ?? "未知商户"
        let expectedCategoryType: CategoryType = resolvedType == .income || resolvedType == .refund ? .income : .expense
        let hintedCategory: Category? = parsed.categoryHint.flatMap { hint in
            categories.first { $0.name == hint && $0.type == expectedCategoryType }
        }
        let classification: ClassificationResult
        if let target = hintedCategory, let hint = parsed.categoryHint {
            // 专用解析器已明确分类语义（红包收入 / 转账收入等）时，与 TransactionIngestionService 保持同一分类
            classification = ClassificationResult(
                categoryID: target.id, categoryName: target.name, matchedKeyword: hint, score: 0.95, source: "语义分类"
            )
        } else {
            classification = CategoryClassifier.classify(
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
        }

        if effectiveAmount == nil && isPendingPayment {
            return .ignored("待付款页面且未识别到有效金额，未生成账单")
        }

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

        let hasValidAmount = effectiveAmount != nil
        let autoPosted = hasValidAmount && !isPendingPayment
        let finalStatus: TransactionStatus
        if autoPosted {
            finalStatus = resolvedType == .refund ? .refunded : .posted
        } else if isPendingPayment {
            finalStatus = .pending
        } else {
            finalStatus = .needsReview
        }

        // 仅「金额缺失」或「待付款」保留为待补充/待付款记录；有效金额一律正常入账。
        let needsFollowUp = !autoPosted
        let reasons = parsed.blockingReasons + parsed.warningReasons
        let reviewReason: String? = needsFollowUp
            ? (reasons.isEmpty ? "未识别到有效金额，可手动补充" : reasons.joined(separator: "；"))
            : nil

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
            source: sourceLabel,
            status: finalStatus,
            isVerified: autoPosted,
            hasAmount: hasValidAmount,
            screenshotHash: screenshotHash,
            relatedTransactionID: relatedID,
            recognitionConfidence: parsed.overallConfidence,
            verificationStatus: autoPosted ? .confirmed : .needsReview,
            ocrSummary: String(parsed.recognizedText.prefix(600)),
            reviewReason: reviewReason,
            productName: parsed.product,
            includeInIncomeExpense: true,
            includeInBudget: resolvedType == .income ? false : true
        )
        context.insert(tx)
        try context.save()

        if autoPosted, let amount = effectiveAmount {
            let autoEnabled = UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool ?? true
            if autoEnabled {
                NotificationService.postAutoBookSuccess(amount: amount, merchant: resolvedMerchant, category: classification.categoryName)
            }
            checkBudgetAlerts(context: context)
            NotificationCenter.postLedgerDidChange()
            return .posted(tx)
        }
        NotificationCenter.postLedgerDidChange()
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
            NotificationCenter.postLedgerDidChange()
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
        NotificationCenter.postLedgerDidChange()
        return tx
    }

    static func delete(_ transaction: Transaction, context: ModelContext) throws {
        context.delete(transaction)
        try context.save()
        NotificationCenter.postLedgerDidChange()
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
