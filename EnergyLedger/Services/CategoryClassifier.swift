import Foundation
import SwiftData

struct ClassificationResult: Sendable {
    let categoryID: UUID?
    let categoryName: String?
    let matchedKeyword: String?
    let score: Double
    let source: String
}

/// 分层分类引擎：
/// 用户自定义规则 > 用户历史修正 > 自定义商户规则 > 明确商品名称 > 商户/关键词 > 平台与场景 > 其他支出 > 待确认。
/// 支出永远不会因为“没识别出类别”而落入其他收入。
enum CategoryClassifier {
    static func normalize(_ merchant: String) -> String {
        merchant.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
    }

    static func classify(
        merchant: String,
        remark: String? = nil,
        type: TransactionType = .expense,
        platform: String? = nil,
        productText: String? = nil,
        extraText: String = "",
        categories: [Category],
        preferences: [CategoryPreference] = [],
        userRules: [UserClassificationRule] = [],
        merchantRules: [MerchantRule] = []
    ) -> ClassificationResult {
        let normalizedMerchant = normalize(merchant)
        let product = (productText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let haystack = [merchant, platform ?? "", product, remark ?? "", extraText]
            .joined(separator: " ")
            .lowercased()

        // 退款固定进入退款分类，不参与普通收入/支出分类
        if type == .refund {
            if let refund = categories.first(where: { $0.type == .income && $0.name == "退款收入" }) {
                return ClassificationResult(categoryID: refund.id, categoryName: refund.name, matchedKeyword: "退款", score: 0.96, source: "退款")
            }
        }

        let targetType: CategoryType = type.categoryType

        // 1. 用户针对该商户的学习规则（最高优先级）
        for rule in userRules.sorted(by: { $0.updatedAt > $1.updatedAt }) where rule.applyToFutureTransactions {
            let ruleMerchant = normalize(rule.originalMerchant)
            guard !ruleMerchant.isEmpty else { continue }
            if ruleMerchant == normalizedMerchant
                || (ruleMerchant.count >= 2 && normalizedMerchant.contains(ruleMerchant))
                || (normalizedMerchant.count >= 2 && ruleMerchant.contains(normalizedMerchant)) {
                if let matched = categories.first(where: { $0.id == rule.correctedCategoryID && $0.type == targetType }) {
                    return ClassificationResult(categoryID: matched.id, categoryName: matched.name, matchedKeyword: merchant, score: 1.0, source: "用户规则")
                }
            }
        }

        // 2. 旧版商户偏好（兼容 v1 数据）
        if let pref = preferences.first(where: { normalize($0.merchant) == normalizedMerchant }),
           let matched = categories.first(where: { $0.id == pref.categoryID && $0.type == targetType }) {
            return ClassificationResult(categoryID: matched.id, categoryName: matched.name, matchedKeyword: merchant, score: 1.0, source: "用户偏好")
        }

        // 3. 用户自定义商户规则
        for rule in merchantRules {
            guard let cid = rule.categoryID,
                  let matched = categories.first(where: { $0.id == cid && $0.type == targetType }) else { continue }
            let keys = ([rule.merchantName] + rule.keywords).map { $0.lowercased() }.filter { !$0.isEmpty }
            if let hit = keys.first(where: { haystack.contains($0) }) {
                return ClassificationResult(categoryID: matched.id, categoryName: matched.name, matchedKeyword: hit, score: 0.95, source: "商户规则")
            }
        }

        // 4. 明确商品/服务名称（优先于平台默认类别，例如淘宝闪购买衣服）
        if !product.isEmpty, let best = bestKeywordMatch(in: product.lowercased(), categories: categories, targetType: targetType, excludeFallback: true) {
            return ClassificationResult(categoryID: best.category.id, categoryName: best.category.name, matchedKeyword: best.keyword, score: best.score, source: "商品")
        }

        // 5. 商户 + 商品 + 文本关键词（长关键词优先，避免“银行”压过“招商银行”）
        if let best = bestKeywordMatch(in: haystack, categories: categories, targetType: targetType, excludeFallback: true) {
            return ClassificationResult(categoryID: best.category.id, categoryName: best.category.name, matchedKeyword: best.keyword, score: best.score, source: "关键词")
        }

        // 6. 内置平台/场景规则：美团外卖默认餐饮、淘宝闪购默认餐饮、滴滴默认交通等
        let profile = MerchantRecognitionService.profile(forPlatform: platform)
            ?? MerchantRecognitionService.match(lines: [], extractedMerchant: merchant, platform: platform).profile
        if let profile, let defaultName = profile.defaultCategoryName,
           let matched = categories.first(where: { $0.name == defaultName && $0.type == targetType }) {
            let score = profile.isMarketplace ? 0.72 : 0.84
            return ClassificationResult(categoryID: matched.id, categoryName: matched.name, matchedKeyword: profile.canonicalName, score: score, source: "平台场景")
        }

        // 7. 兜底：支出 -> 其他支出；收入 -> 其他收入。绝不把支出兜底到收入。
        let fallbackName: String
        switch type {
        case .income: fallbackName = "其他收入"
        case .refund: fallbackName = categories.contains(where: { $0.name == "退款收入" && $0.type == .income }) ? "退款收入" : "其他收入"
        default: fallbackName = "其他支出"
        }
        let fallback = categories.first(where: { $0.name == fallbackName && $0.type == targetType })
            ?? categories.first(where: { $0.name == fallbackName })
        return ClassificationResult(
            categoryID: fallback?.id,
            categoryName: fallback?.name ?? fallbackName,
            matchedKeyword: nil,
            score: type == .unknown ? 0.2 : 0.30,
            source: "默认"
        )
    }

    private static func bestKeywordMatch(
        in text: String,
        categories: [Category],
        targetType: CategoryType,
        excludeFallback: Bool
    ) -> (category: Category, keyword: String, score: Double)? {
        var best: (category: Category, keyword: String, score: Double)?
        for category in categories where category.type == targetType {
            if excludeFallback && (category.name == "其他支出" || category.name == "其他收入") { continue }
            for keyword in category.keywords {
                let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if text.contains(trimmed.lowercased()) {
                    let score = min(0.97, 0.60 + Double(trimmed.count) * 0.05)
                    if best == nil || score > best!.score
                        || (score == best!.score && trimmed.count > best!.keyword.count) {
                        best = (category, trimmed, score)
                    }
                }
            }
        }
        return best
    }
}
