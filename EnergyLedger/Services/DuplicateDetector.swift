import Foundation

struct DuplicateCandidate: Sendable {
    let amount: Decimal
    let merchant: String
    let platform: String?
    let type: TransactionType
    let transactionDate: Date
    let transactionIdentifier: String?
    let screenshotHash: String?
}

enum DuplicateReason: String, Sendable {
    case transactionID = "交易单号重复"
    case screenshotHash = "相同截图重复导入"
    case composite = "同商户同金额短时重复"
}

struct DuplicateMatch: Sendable {
    let transactionID: UUID
    let reason: DuplicateReason
}

/// 组合去重：唯一单号优先，其次同截图哈希，最后短时间窗口内的同商户同金额同平台组合。
/// 不会把“相同金额但不同商户”或“同一商户隔一段时间再次消费”误判为重复。
enum DuplicateDetector {
    static func isDuplicate(
        candidate: DuplicateCandidate,
        existing: [Transaction],
        window: TimeInterval = AppConfiguration.duplicateTimeWindow,
        maxAge: TimeInterval = max(AppConfiguration.duplicateTimeWindow * 24, 3600),
        now: Date = Date()
    ) -> DuplicateMatch? {
        let normalizedMerchant = CategoryClassifier.normalize(candidate.merchant)

        if let id = candidate.transactionIdentifier, !id.isEmpty {
            if let hit = existing.first(where: { $0.transactionIdentifier == id }) {
                return DuplicateMatch(transactionID: hit.id, reason: .transactionID)
            }
        }

        if let hash = candidate.screenshotHash, !hash.isEmpty {
            if let hit = existing.first(where: { $0.screenshotHash == hash }) {
                return DuplicateMatch(transactionID: hit.id, reason: .screenshotHash)
            }
        }

        for item in existing {
            guard item.amount == candidate.amount,
                  item.type == candidate.type,
                  CategoryClassifier.normalize(item.merchant) == normalizedMerchant,
                  item.platform == candidate.platform else { continue }
            let delta = abs(item.transactionDate.timeIntervalSince(candidate.transactionDate))
            let age = abs(now.timeIntervalSince(item.createdAt))
            if delta <= window && age <= maxAge {
                return DuplicateMatch(transactionID: item.id, reason: .composite)
            }
        }
        return nil
    }
}
