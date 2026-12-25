import Foundation
import SwiftData

struct MerchantProfile: Sendable {
    let canonicalName: String
    let keywords: [String]
    let defaultCategoryName: String?
    let defaultDirection: TransactionType
    /// 综合电商：不能只凭平台决定分类，需要优先看具体商品。
    let isMarketplace: Bool
    let priority: Int
}

struct MerchantMatch: Sendable {
    let canonicalName: String
    let matchedKeyword: String?
    let profile: MerchantProfile?
    let score: Double
    let productText: String?
}

/// 本地商户规则库与商户识别服务。平台名称只作为场景线索，不直接覆盖具体商品信息。
enum MerchantRecognitionService {
    /// 内置规则：更长的关键词排在前面，避免「淘宝」抢先匹配「淘宝闪购」。
    static let builtInProfiles: [MerchantProfile] = [
        MerchantProfile(canonicalName: "美团外卖", keywords: ["美团外卖", "美团配送", "美团跑腿"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 100),
        MerchantProfile(canonicalName: "淘宝闪购", keywords: ["淘宝闪购", "小时达", "饿了么闪购"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 98),
        MerchantProfile(canonicalName: "饿了么", keywords: ["饿了么", "蜂鸟配送"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 96),
        MerchantProfile(canonicalName: "大众点评", keywords: ["大众点评"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 95),
        MerchantProfile(canonicalName: "肯德基", keywords: ["肯德基", "KFC"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 94),
        MerchantProfile(canonicalName: "麦当劳", keywords: ["麦当劳", "McDonald"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 94),
        MerchantProfile(canonicalName: "瑞幸咖啡", keywords: ["瑞幸咖啡", "瑞幸", "luckin"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 94),
        MerchantProfile(canonicalName: "星巴克", keywords: ["星巴克", "Starbucks"], defaultCategoryName: "餐饮美食", defaultDirection: .expense, isMarketplace: false, priority: 94),
        MerchantProfile(canonicalName: "滴滴出行", keywords: ["滴滴出行", "滴滴快车", "滴滴专车", "滴滴打车", "滴滴"], defaultCategoryName: "交通出行", defaultDirection: .expense, isMarketplace: false, priority: 90),
        MerchantProfile(canonicalName: "高德打车", keywords: ["高德打车", "高德地图打车"], defaultCategoryName: "交通出行", defaultDirection: .expense, isMarketplace: false, priority: 90),
        MerchantProfile(canonicalName: "铁路12306", keywords: ["铁路12306", "12306"], defaultCategoryName: "交通出行", defaultDirection: .expense, isMarketplace: false, priority: 90),
        MerchantProfile(canonicalName: "哈啰出行", keywords: ["哈啰出行", "哈啰单车", "哈啰", "HelloBike"], defaultCategoryName: "交通出行", defaultDirection: .expense, isMarketplace: false, priority: 90),
        MerchantProfile(canonicalName: "腾讯视频", keywords: ["腾讯视频"], defaultCategoryName: "娱乐休闲", defaultDirection: .expense, isMarketplace: false, priority: 88),
        MerchantProfile(canonicalName: "爱奇艺", keywords: ["爱奇艺", "iQIYI"], defaultCategoryName: "娱乐休闲", defaultDirection: .expense, isMarketplace: false, priority: 88),
        MerchantProfile(canonicalName: "网易云音乐", keywords: ["网易云音乐"], defaultCategoryName: "娱乐休闲", defaultDirection: .expense, isMarketplace: false, priority: 88),
        MerchantProfile(canonicalName: "Steam", keywords: ["Steam", "蒸汽平台"], defaultCategoryName: "娱乐休闲", defaultDirection: .expense, isMarketplace: false, priority: 88),
        MerchantProfile(canonicalName: "支付宝生活缴费", keywords: ["支付宝生活缴费", "生活缴费"], defaultCategoryName: "住房生活", defaultDirection: .expense, isMarketplace: false, priority: 86),
        MerchantProfile(canonicalName: "京东", keywords: ["京东", "JD.com", "京东商城"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 80),
        MerchantProfile(canonicalName: "淘宝", keywords: ["淘宝", "Taobao"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 79),
        MerchantProfile(canonicalName: "天猫", keywords: ["天猫", "Tmall"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 79),
        MerchantProfile(canonicalName: "拼多多", keywords: ["拼多多", "Pinduoduo"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 78),
        MerchantProfile(canonicalName: "唯品会", keywords: ["唯品会"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 78),
        MerchantProfile(canonicalName: "得物", keywords: ["得物", "毒"], defaultCategoryName: "购物消费", defaultDirection: .expense, isMarketplace: true, priority: 78),
        MerchantProfile(canonicalName: "美团", keywords: ["美团"], defaultCategoryName: "生活服务", defaultDirection: .expense, isMarketplace: false, priority: 60)
    ]

    static let productLabels = ["商品名称", "商品", "商品说明", "订单商品", "宝贝", "服务项目", "套餐", "菜品", "项目"]

    /// 从 OCR 行中提取商品/服务描述。
    static func extractProduct(from lines: [OCRLine]) -> String? {
        let pattern = "(?:" + productLabels.joined(separator: "|") + ")\\s*[:：]?\\s*(.+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, options: [], range: range),
               let valueRange = Range(match.range(at: 1), in: text) {
                let value = String(text[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.count >= 1 && !isNoiseValue(value) {
                    return String(value.prefix(80))
                }
            }
        }
        return nil
    }

    private static func isNoiseValue(_ value: String) -> Bool {
        let noise: Set<String> = ["详情", "查看", "更多", "订单", "支付", "完成", "成功",
                                  "费用", "明细", "信息", "清单", "说明", "名称", "金额", "合计", "优惠", "备注"]
        return noise.contains(value)
    }

    /// 匹配内置 + 用户自定义商户规则。
    static func match(
        lines: [OCRLine],
        extractedMerchant: String?,
        platform: String?,
        customRules: [MerchantRule] = []
    ) -> MerchantMatch {
        let extracted = extractedMerchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fullText = (lines.map(\.text) + [extracted]).joined(separator: " ")
        let lowerText = fullText.lowercased()
        let product = extractProduct(from: lines)

        // 1. 用户自定义商户规则优先
        var bestCustom: (rule: MerchantRule, keyword: String)?
        for rule in customRules {
            let candidates = [rule.merchantName] + rule.keywords
            for keyword in candidates {
                let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if lowerText.contains(trimmed.lowercased()) {
                    if bestCustom == nil || trimmed.count > bestCustom!.keyword.count {
                        bestCustom = (rule, trimmed)
                    }
                }
            }
        }
        let canonicalMerchant = canonicalize(extractedMerchant, fullText: fullText, platform: platform)
        if let custom = bestCustom {
            return MerchantMatch(
                canonicalName: extractedMerchant ?? custom.rule.merchantName,
                matchedKeyword: custom.keyword,
                profile: nil,
                score: 0.95,
                productText: product
            )
        }

        // 2. 内置规则：按优先级 + 关键词长度匹配
        var matched: (profile: MerchantProfile, keyword: String)?
        for profile in builtInProfiles.sorted(by: { $0.priority > $1.priority }) {
            for keyword in profile.keywords {
                if lowerText.contains(keyword.lowercased()) {
                    if matched == nil || keyword.count > matched!.keyword.count {
                        matched = (profile, keyword)
                    }
                    break
                }
            }
        }

        if let matched {
            // 如果 OCR 明确给出了具体商户名（如「商户：xx咖啡店」），保留具体商户名，同时携带平台规则。
            let specific = isSpecificMerchant(extractedMerchant) ? extractedMerchant : nil
            let name = specific ?? matched.profile.canonicalName
            return MerchantMatch(
                canonicalName: name,
                matchedKeyword: matched.keyword,
                profile: matched.profile,
                score: specific != nil ? 0.88 : 0.84,
                productText: product
            )
        }

        if let canonicalMerchant {
            return MerchantMatch(canonicalName: canonicalMerchant, matchedKeyword: nil, profile: nil, score: 0.74, productText: product)
        }
        return MerchantMatch(canonicalName: extractedMerchant ?? "", matchedKeyword: nil, profile: nil, score: extractedMerchant == nil ? 0 : 0.5, productText: product)
    }

    static func canonicalize(_ merchant: String?, fullText: String, platform: String?) -> String? {
        guard let merchant else { return nil }
        let trimmed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func isSpecificMerchant(_ merchant: String?) -> Bool {
        guard let merchant else { return false }
        let trimmed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        // 纯平台名不算具体商户，优先使用规则库规范名
        for profile in builtInProfiles where profile.keywords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return false
        }
        let generic: Set<String> = ["美团", "淘宝", "京东", "支付宝", "微信支付", "收银台", "商户", "商家"]
        return !generic.contains(trimmed)
    }

    static func profile(forPlatform platform: String?) -> MerchantProfile? {
        guard let platform else { return nil }
        return builtInProfiles.first { profile in
            profile.canonicalName == platform || profile.keywords.contains(platform)
        }
    }
}
