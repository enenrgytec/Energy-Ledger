import Foundation
import SwiftData

/// 用户手动修正商户分类后记录偏好，后续同商户优先采用。
@Model
final class CategoryPreference {
    @Attribute(.unique) var merchant: String
    var categoryID: UUID
    var hitCount: Int
    var updatedAt: Date

    init(merchant: String, categoryID: UUID, hitCount: Int = 1, updatedAt: Date = Date()) {
        self.merchant = merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        self.categoryID = categoryID
        self.hitCount = hitCount
        self.updatedAt = updatedAt
    }
}
