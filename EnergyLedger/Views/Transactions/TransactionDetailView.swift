import SwiftUI
import SwiftData

struct TransactionDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var transaction: Transaction
    let categories: [Category]
    @State private var showEdit = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    AmountText(amount: transaction.amount, type: transaction.type, showSign: false)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                }
                Section("交易信息") {
                    detailRow("商户", transaction.merchant)
                    detailRow("分类", categoryName)
                    detailRow("类型", transaction.type.displayName)
                    detailRow("状态", transaction.status.displayName)
                    detailRow("时间", DateFormatter.localizedString(from: transaction.transactionDate, dateStyle: .medium, timeStyle: .short))
                    if let platform = transaction.platform { detailRow("平台", platform) }
                    if let method = transaction.paymentMethod { detailRow("支付方式", method) }
                    if let remark = transaction.remark { detailRow("备注", remark) }
                    if let id = transaction.transactionIdentifier { detailRow("交易单号", id) }
                    detailRow("来源", transaction.source)
                }
                Section("识别信息") {
                    detailRow("金额评分", String(format: "%.2f", transaction.recognitionConfidence))
                    detailRow("人工核对", transaction.isVerified ? "是" : "否")
                }
            }
            .navigationTitle("账单详情")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { showEdit = true }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showEdit) {
                TransactionEditView(transaction: transaction, categories: categories)
            }
        }
    }

    private var categoryName: String {
        guard let id = transaction.categoryID else { return "未分类" }
        return categories.first { $0.id == id }?.name ?? "未分类"
    }

    private func detailRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(AppTheme.secondaryText)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
