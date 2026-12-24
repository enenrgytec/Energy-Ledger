import SwiftUI

/// 统一视觉令牌。所有页面只从此处取色，禁止在页面内随意硬编码颜色。
enum AppTheme {
    static let energyBlue = Color("EnergyBlue")
    static let energyBlueSoft = Color("EnergyBlueSoft")
    static let expenseRed = Color("ExpenseRed")
    static let incomeGreen = Color("IncomeGreen")
    static let appBackground = Color("AppBackground")
    static let cardBackground = Color("CardBackground")
    static let primaryText = Color("PrimaryText")
    static let secondaryText = Color("SecondaryText")
    static let separator = Color("Separator")

    static let cardRadius: CGFloat = 22
    static let compactRadius: CGFloat = 14
    static let pagePadding: CGFloat = 20

    static func amountColor(for type: TransactionType) -> Color {
        switch type {
        case .income: return incomeGreen
        case .refund: return incomeGreen
        case .expense: return primaryText
        case .transfer: return secondaryText
        }
    }
}
