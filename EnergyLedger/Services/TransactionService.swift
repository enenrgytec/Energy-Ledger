import Foundation
import SwiftData

enum ImportOutcome {
    case posted(Transaction)
    case duplicate(Transaction, DuplicateReason)
    case pending(PendingTransaction)

    var summary: String {
        switch self {
        case .posted(let tx):
            return "已入账 \(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
        case .duplicate(_, let reason):
            return "已跳过：\(reason.rawValue)"
        case .pending:
            return "识别存在歧义，已存入待处理队列"
        }
    }
}

enum PendingResolution {
    case confirm
    case discard
}

/// 自动记账主链路：截图 → Vision OCR → 解析评分 → 分类 → 去重 → 入账/待处理。
/// App 与 App Intent 共用此服务，数据库访问由调用方在单一 ModelContext 上串行执行。
enum TransactionService {
    @discardableResult
    static func process(imageData: Data, now: Date = Date(), context: ModelContext) async throws -> ImportOutcome {
        let lines = try await OCRService.recognize(imageData: imageData)
        let parsed = TransactionParser.parse(lines: lines, captureDate: now)
        let hash = ScreenshotProcessor.sha256Hex(of: imageData)
        let categories = CategoryRepository.fetchAll(in: context)
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []

        let classification = CategoryClassifier.classify(
            merchant: parsed.merchant ?? "",
            remark: parsed.remark,
            type: parsed.type,
            categories: categories,
            preferences: preferences
        )

        let autoEnabled = UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool ?? true
        if autoEnabled && parsed.autoPostable, let amount = parsed.amount, let merchant = parsed.merchant, let date = parsed.transactionDate {
            let candidate = DuplicateCandidate(
                amount: amount,
                merchant: merchant,
                platform: parsed.platform,
                type: parsed.type,
                transactionDate: date,
                transactionIdentifier: parsed.transactionIdentifier,
                screenshotHash: hash
            )
            let existing = TransactionRepository.fetchAll(in: context)
            if let dup = DuplicateDetector.isDuplicate(candidate: candidate, existing: existing, now: now) {
                if let hit = existing.first(where: { $0.id == dup.transactionID }) {
                    return .duplicate(hit, dup.reason)
                }
            }
            let tx = Transaction(
                amount: amount,
                type: parsed.type,
                merchant: merchant,
                categoryID: classification.categoryID,
                paymentMethod: parsed.paymentMethod,
                platform: parsed.platform,
                transactionDate: date,
                remark: parsed.remark,
                transactionIdentifier: parsed.transactionIdentifier,
                source: "OCR",
                status: .posted,
                isVerified: false,
                screenshotHash: hash,
                recognitionConfidence: parsed.overallConfidence
            )
            context.insert(tx)
            try context.save()
            NotificationService.postAutoBookSuccess(amount: amount, merchant: merchant, category: classification.categoryName)
            return .posted(tx)
        }

        let reasons = parsed.blockingReasons + parsed.warningReasons
        let failureReason = reasons.isEmpty ? "自动记账已关闭，等待手动确认" : reasons.joined(separator: "；")
        let png = ScreenshotProcessor.normalizedPNGData(from: imageData) ?? imageData
        let encrypted = try? SecurityService.encrypt(png)
        let pending = PendingTransaction(
            recognizedText: parsed.recognizedText,
            candidateAmount: parsed.amount,
            candidateMerchant: parsed.merchant,
            candidateDate: parsed.transactionDate,
            screenshotData: encrypted,
            isScreenshotEncrypted: encrypted != nil,
            confidence: parsed.overallConfidence,
            failureReason: failureReason,
            candidateType: parsed.type,
            candidatePlatform: parsed.platform,
            candidatePaymentMethod: parsed.paymentMethod,
            candidateTransactionIdentifier: parsed.transactionIdentifier,
            suggestedCategoryID: classification.categoryID
        )
        context.insert(pending)
        try context.save()
        return .pending(pending)
    }

    /// 人工核对待处理账单；确认时再次执行去重与退款关联。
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
            relatedTransactionID: relatedID,
            recognitionConfidence: pending.confidence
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
            $0.type == .expense && $0.status == .posted
                && CategoryClassifier.normalize($0.merchant) == CategoryClassifier.normalize(merchant)
                && $0.platform == platform
                && $0.transactionDate <= date.addingTimeInterval(60)
                && date.timeIntervalSince($0.transactionDate) <= 7 * 86400
        }
        return candidates.first { $0.amount == amount }
            ?? candidates.sorted { $0.transactionDate > $1.transactionDate }.first
    }

    static func saveCategoryPreference(merchant: String, categoryID: UUID, context: ModelContext) {
        let normalized = CategoryClassifier.normalize(merchant)
        let predicate = #Predicate<CategoryPreference> { $0.merchant == normalized }
        if let existing = try? context.fetch(FetchDescriptor<CategoryPreference>(predicate: predicate)).first {
            existing.categoryID = categoryID
            existing.hitCount += 1
            existing.updatedAt = Date()
        } else {
            context.insert(CategoryPreference(merchant: normalized, categoryID: categoryID))
        }
        try? context.save()
    }

    static func checkBudgetAlerts(context: ModelContext) {
        guard UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled) else { return }
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        let transactions = TransactionRepository.fetchAll(in: context)
        let calendar = Calendar.current
        let todayKey = ISO8601DateFormatter().string(from: calendar.startOfDay(for: Date()))

        for budget in budgets {
            let range = budget.startDate...budget.endDate
            var used: Decimal = 0
            for t in transactions where StatisticsService.isCounted(t) && range.contains(t.transactionDate) {
                if let bid = budget.categoryID {
                    if t.categoryID == bid && t.type == .expense { used += t.amount }
                    if t.type == .refund && t.relatedTransactionID != nil { used -= t.amount }
                } else {
                    if t.type == .expense { used += t.amount }
                    if t.type == .refund { used -= t.amount }
                }
            }
            if used > budget.amount && used > 0 {
                let key = "budget_alerted_\(budget.id.uuidString)_\(todayKey)"
                if !UserDefaults.standard.bool(forKey: key) {
                    UserDefaults.standard.set(true, forKey: key)
                    NotificationService.postBudgetAlert(name: budget.name, used: used, limit: budget.amount)
                }
            }
        }
    }
}
