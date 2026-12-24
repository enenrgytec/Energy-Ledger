import SwiftUI

struct AmountText: View {
    let amount: Decimal
    var type: TransactionType = .expense
    var style: Font = .system(.body, design: .rounded).weight(.semibold)
    var showSign: Bool = true

    var body: some View {
        HStack(spacing: 2) {
            if showSign && type == .income {
                Text("+")
            } else if showSign && type == .expense {
                Text("-")
            }
            Text(MoneyFormatter.string(amount))
                .monospacedDigit()
        }
        .font(style)
        .foregroundStyle(AppTheme.amountColor(for: type))
    }
}
