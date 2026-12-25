import SwiftUI
import UIKit

/// 统一颜色系统：所有页面只从此处取色。
/// 使用动态 UIColor Provider 按系统浅色/深色特征解析，与 Asset Catalog 中
/// Colors/ 下的同名色板保持一致，且即使资源目录编译异常也不会退化为透明色。
enum AppTheme {
    static let energyBlue = dynamic(light: 0x0A84FF, dark: 0x409CFF)
    static let energyBlueSoft = dynamic(light: 0xE8F2FF, dark: 0x1C2C44)
    static let expenseRed = dynamic(light: 0xE34850, dark: 0xFF6961)
    static let incomeGreen = dynamic(light: 0x248A3D, dark: 0x30D158)
    static let appBackground = dynamic(light: 0xF5F7FA, dark: 0x0B0F17)
    static let cardBackground = dynamic(light: 0xFFFFFF, dark: 0x1C2230)
    static let primaryText = dynamic(light: 0x1C1C1E, dark: 0xF5F5F7)
    static let secondaryText = dynamic(light: 0x6E6E73, dark: 0xA1A1A6)
    static let separator = dynamic(light: 0xE5E7EB, dark: 0x2C3342)

    static let cardRadius: CGFloat = 20
    static let compactRadius: CGFloat = 14
    static let pagePadding: CGFloat = 16

    static func amountColor(for type: TransactionType) -> Color {
        switch type {
        case .income: return incomeGreen
        case .refund: return incomeGreen
        case .expense: return primaryText
        case .transfer: return secondaryText
        case .unknown: return secondaryText
        }
    }

    static func budgetColor(_ status: BudgetHealth) -> Color {
        switch status {
        case .normal: return energyBlue
        case .warning: return .orange
        case .usedUp, .over: return expenseRed
        }
    }

    static func color(hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(cleaned, radix: 16) ?? 0x0A84FF
        return Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            uiColor(traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    private static func uiColor(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
            green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(rgb & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}
