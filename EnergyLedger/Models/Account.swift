import Foundation
import SwiftData

enum AccountType: String, Codable, CaseIterable, Identifiable {
    case cash
    case bankCard
    case creditCard
    case eWallet
    case other

    var id: String { rawValue }
}

@Model
final class Account {
    @Attribute(.unique) var id: UUID
    var name: String
    var type: AccountType
    var balance: Decimal
    var lastFourDigits: String?
    var isDefault: Bool

    init(
        id: UUID = UUID(),
        name: String,
        type: AccountType,
        balance: Decimal = 0,
        lastFourDigits: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.balance = balance
        self.lastFourDigits = lastFourDigits
        self.isDefault = isDefault
    }
}
