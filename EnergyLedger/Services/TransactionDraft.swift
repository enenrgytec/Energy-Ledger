import Foundation
import SwiftData

/// 2.1 统一交易草稿：截图、照片/相册、语音、Excel 与手动入口最终都归一化为该结构再入账。
struct TransactionDraft: Sendable {
    var amount: Decimal?
    var type: TransactionType
    var merchant: String
    var categoryHint: String?
    var transactionDate: Date
    var paymentMethod: String?
    var platform: String?
    var remark: String?
    var originalDescription: String?
    var transactionIdentifier: String?
    var imageHash: String?
    var sourceKind: TransactionSourceKind
    var recognitionConfidence: Double = 1.0
    var ocrSummary: String?
    var includeInIncomeExpense: Bool = true
    var includeInBudget: Bool = true
    /// 专用解析器的精准来源标签（如「淘宝闪购截图」「微信收款截图」）；nil 时沿用 sourceKind 默认来源。
    var sourceLabel: String?
}

/// 统一入账服务：草稿 → 分类归一化 → 去重 → 写入同一 SwiftData 数据库 → 预算提醒。
/// 只要存在有效金额（> 0）就自动保存为正常账单；金额无法识别时不伪造金额；
/// 方向不明时按支出入账（绝不默认成收入），用户可随时编辑。
enum TransactionIngestionService {
    @discardableResult
    static func ingest(
        _ drafts: [TransactionDraft],
        now: Date = Date(),
        checkBudgetAlerts: Bool = true,
        context: ModelContext
    ) throws -> [ImportOutcome] {
        let categories = CategoryRepository.fetchAll(in: context)
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        let userRules = (try? context.fetch(FetchDescriptor<UserClassificationRule>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        var existing = TransactionRepository.fetchAll(in: context)
        var outcomes: [ImportOutcome] = []
        var insertedAny = false

        for draft in drafts {
            guard let amount = draft.amount, amount > 0 else {
                outcomes.append(.ignored("未识别到有效金额，未生成账单"))
                continue
            }
            // 2.2：方向无法判断时使用合理默认方向（支出），绝不默认成收入；不阻止保存，不进入核实流程。
            let type: TransactionType = draft.type == .unknown ? .expense : draft.type
            let merchant = draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "未知商户"
                : draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines)

            // 去重：
            // - 有唯一交易标识（如校园卡「日期+时间+金额+商户+方向」）时，只按标识判重，
            //   不再用短时窗口合并同商户同金额——同一天两次 2.50 只要时间不同就必须保留两笔；
            // - 照片/截图无标识时：图片哈希 + 交易信息同时一致才算重复，其余走单号 / 组合窗口。
            if let identifier = draft.transactionIdentifier, !identifier.isEmpty {
                if let dup = existing.first(where: { $0.transactionIdentifier == identifier }) {
                    outcomes.append(.duplicate(dup, .transactionID))
                    continue
                }
                if let hash = draft.imageHash, !hash.isEmpty {
                    let normalized = CategoryClassifier.normalize(merchant)
                    if let dup = existing.first(where: {
                        $0.screenshotHash == hash
                            && $0.amount == amount
                            && $0.type == type
                            && CategoryClassifier.normalize($0.merchant) == normalized
                            && abs($0.transactionDate.timeIntervalSince(draft.transactionDate)) < 1
                    }) {
                        outcomes.append(.duplicate(dup, .screenshotHash))
                        continue
                    }
                }
            } else {
                if let hash = draft.imageHash, !hash.isEmpty {
                    let normalized = CategoryClassifier.normalize(merchant)
                    if let dup = existing.first(where: {
                        $0.screenshotHash == hash
                            && $0.amount == amount
                            && $0.type == type
                            && CategoryClassifier.normalize($0.merchant) == normalized
                    }) {
                        outcomes.append(.duplicate(dup, .screenshotHash))
                        continue
                    }
                }
                let candidate = DuplicateCandidate(
                    amount: amount,
                    merchant: merchant,
                    platform: draft.platform,
                    type: type,
                    transactionDate: draft.transactionDate,
                    transactionIdentifier: draft.transactionIdentifier,
                    screenshotHash: nil
                )
                if let dup = DuplicateDetector.isDuplicate(candidate: candidate, existing: existing, now: now),
                   let hit = existing.first(where: { $0.id == dup.transactionID }) {
                    outcomes.append(.duplicate(hit, dup.reason))
                    continue
                }
            }

            // 分类归一化：明确提示的分类（语音/照片语义）优先，其次统一分类器
            let classification: ClassificationResult
            if let hint = draft.categoryHint,
               let target = categories.first(where: {
                   $0.name == hint && $0.type == (type == .income || type == .refund ? .income : .expense)
               }) ?? categories.first(where: { $0.name == hint }) {
                classification = ClassificationResult(
                    categoryID: target.id, categoryName: target.name, matchedKeyword: hint, score: 0.95, source: "语义分类"
                )
            } else {
                classification = CategoryClassifier.classify(
                    merchant: merchant,
                    remark: draft.remark,
                    type: type,
                    platform: draft.platform,
                    productText: draft.remark,
                    extraText: draft.ocrSummary ?? "",
                    categories: categories,
                    preferences: preferences,
                    userRules: userRules,
                    merchantRules: merchantRules
                )
            }

            // 2.2：只要金额有效，商户未知、分类兜底、置信度低都不再阻止保存，也不进入待核实。
            let status: TransactionStatus = type == .refund ? .refunded : .posted

            let tx = Transaction(
                amount: FinanceCalculationService.roundCurrency(amount),
                type: type,
                merchant: merchant,
                categoryID: classification.categoryID,
                paymentMethod: draft.paymentMethod,
                platform: draft.platform,
                transactionDate: draft.transactionDate,
                remark: draft.remark,
                transactionIdentifier: draft.transactionIdentifier,
                source: draft.sourceLabel ?? draft.sourceKind.transactionSource,
                status: status,
                isVerified: true,
                hasAmount: true,
                screenshotHash: draft.imageHash,
                recognitionConfidence: draft.recognitionConfidence,
                verificationStatus: .confirmed,
                ocrSummary: draft.ocrSummary,
                reviewReason: nil,
                originalDescription: draft.originalDescription ?? draft.remark,
                includeInIncomeExpense: draft.includeInIncomeExpense,
                includeInBudget: draft.includeInBudget
            )
            context.insert(tx)
            existing.append(tx)
            insertedAny = true
            outcomes.append(.posted(tx))
        }

        if insertedAny {
            try context.save()
            if checkBudgetAlerts {
                TransactionService.checkBudgetAlerts(context: context, now: now)
            }
            NotificationCenter.postLedgerDidChange()
        }
        return outcomes
    }
}
