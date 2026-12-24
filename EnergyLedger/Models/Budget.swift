import Foundation
import SwiftData

@Model
final class Budget {
    @Attribute(.unique) var id: UUID
    var name: String
    var amount: Decimal
    var categoryID: UUID?
    var startDate: Date
    var endDate: Date

    init(
        id: UUID = UUID(),
        name: String,
        amount: Decimal,
        categoryID: UUID? = nil,
        startDate: Date,
        endDate: Date
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.categoryID = categoryID
        self.startDate = startDate
        self.endDate = endDate
    }
}
