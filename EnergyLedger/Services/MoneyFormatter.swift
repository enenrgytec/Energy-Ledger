import Foundation

/// 所有货币显示与解析统一走 Decimal，禁止使用 Double 参与金额运算。
enum MoneyFormatter {
    static var currencyCode: String {
        UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.currency) ?? AppConfiguration.defaultCurrency
    }

    static var symbol: String {
        switch currencyCode {
        case "CNY": return "¥"
        case "USD": return "$"
        case "EUR": return "€"
        case "JPY": return "¥"
        case "HKD": return "HK$"
        default: return currencyCode + " "
        }
    }

    /// 共享格式化器：MoneyFormatter.string 在列表行 / 柱状图标签中高频调用，避免每次新建 NumberFormatter。
    private static let amountFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    static func string(_ amount: Decimal, showSymbol: Bool = true) -> String {
        let number = NSDecimalNumber(decimal: amount)
        let formatted = amountFormatter.string(from: number) ?? "0.00"
        return showSymbol ? symbol + formatted : formatted
    }

    static func decimal(from string: String) -> Decimal? {
        let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
        return Decimal(string: cleaned)
    }
}
