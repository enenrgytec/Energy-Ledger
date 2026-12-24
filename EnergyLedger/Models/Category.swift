import Foundation
import SwiftData

enum CategoryType: String, Codable, CaseIterable, Identifiable {
    case expense
    case income

    var id: String { rawValue }
}

@Model
final class Category {
    @Attribute(.unique) var id: UUID
    var name: String
    var icon: String
    var color: String
    var type: CategoryType
    var keywords: [String]
    var sortOrder: Int

    init(
        id: UUID = UUID(),
        name: String,
        icon: String,
        color: String,
        type: CategoryType,
        keywords: [String] = [],
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.type = type
        self.keywords = keywords
        self.sortOrder = sortOrder
    }
}
