import SwiftUI
import SwiftData

struct TransactionEditView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var transaction: Transaction
    let categories: [Category]

    @State private var amountText = ""
    @State private var merchant = ""
    @State private var type: TransactionType = .expense
    @State private var categoryID: UUID?
    @State private var date = Date()
    @State private var platform = ""
    @State private var paymentMethod = ""
    @State private var remark = ""
    @State private var errorMessage: String?

    private var availableCategories: [Category] {
        categories.filter { $0.type == (type == .income ? .income : .expense) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("金额与类型") {
                    TextField("金额", text: $amountText)
                        .keyboardType(.decimalPad)
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
                    }
                    .pickerStyle(.segmented)
                }
                Section("交易信息") {
                    TextField("商户", text: $merchant)
                    Picker("分类", selection: $categoryID) {
                        Text("未分类").tag(nil as UUID?)
                        ForEach(availableCategories) { Text($0.name).tag(Optional($0.id)) }
                    }
                    DatePicker("时间", selection: $date)
                    TextField("平台", text: $platform)
                    TextField("支付方式", text: $paymentMethod)
                    TextField("备注", text: $remark)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("编辑账单")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                }
            }
            .onAppear {
                amountText = MoneyFormatter.string(transaction.amount, showSymbol: false)
                merchant = transaction.merchant
                type = transaction.type
                categoryID = transaction.categoryID
                date = transaction.transactionDate
                platform = transaction.platform ?? ""
                paymentMethod = transaction.paymentMethod ?? ""
                remark = transaction.remark ?? ""
            }
        }
    }

    private func save() {
        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
            errorMessage = "请输入有效金额"
            return
        }
        guard !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "请输入商户名称"
            return
        }
        transaction.amount = amount
        transaction.merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        transaction.type = type
        transaction.categoryID = categoryID
        transaction.transactionDate = date
        transaction.platform = platform.isEmpty ? nil : platform
        transaction.paymentMethod = paymentMethod.isEmpty ? nil : paymentMethod
        transaction.remark = remark.isEmpty ? nil : remark
        transaction.isVerified = true
        if let categoryID {
            TransactionService.saveCategoryPreference(merchant: transaction.merchant, categoryID: categoryID, context: context)
        }
        try? context.save()
        dismiss()
    }
}
