import Foundation
import SwiftData

struct ClassificationResult: Sendable {
    let categoryID: UUID?
    let categoryName: String?
    let matchedKeyword: String?
    let score: Double
    let source: String
}

/// 纯本地规则分类引擎：用户偏好 > 自定义分类关键词 > 默认关键词 > 兜底分类。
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
        categories: [Category],
        preferences: [CategoryPreference] = []
    ) -> ClassificationResult {
        let normalizedMerchant = normalize(merchant)
        let haystack = (merchant + " " + (remark ?? "")).lowercased()
        let targetType: CategoryType = (type == .income) ? .income : .expense

        // 1. 用户手动修正过的商户偏好（最高优先级）
        if let pref = preferences.first(where: { normalize($0.merchant) == normalizedMerchant }),
           let matched = categories.first(where: { $0.id == pref.categoryID }) {
            return ClassificationResult(
                categoryID: matched.id,
                categoryName: matched.name,
                matchedKeyword: merchant,
                score: 1.0,
                source: "用户偏好"
            )
        }

        // 2. 关键词打分（长关键词优先，避免“银行”压过“招商银行”）
        var best: (category: Category, keyword: String, score: Double)?
        for category in categories where category.type == targetType {
            for keyword in category.keywords {
                let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if haystack.contains(trimmed.lowercased()) {
                    let score = min(1.0, 0.60 + Double(trimmed.count) * 0.05)
                    if best == nil || score > best!.score {
                        best = (category, trimmed, score)
                    }
                }
            }
        }
        if let best {
            return ClassificationResult(
                categoryID: best.category.id,
                categoryName: best.category.name,
                matchedKeyword: best.keyword,
                score: best.score,
                source: "关键词"
            )
        }

        // 3. 兜底分类
        let fallbackName = targetType == .income ? "其他收入" : "其他支出"
        let fallback = categories.first(where: { $0.name == fallbackName && $0.type == targetType })
        return ClassificationResult(
            categoryID: fallback?.id,
            categoryName: fallbackName,
            matchedKeyword: nil,
            score: 0.30,
            source: "默认"
        )
    }
}
