import SwiftUI
import SwiftData

/// 手动记账 / 编辑账单统一表单。支持支出、收入、退款、转账与完整时间。
struct TransactionEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let transaction: Transaction?
    let categories: [Category]
    var defaultType: TransactionType = .expense

    @State private var amountText = ""
    @State private var merchant = ""
    @State private var type: TransactionType = .expense
    @State private var categoryID: UUID?
    @State private var date = Date()
    @State private var platform = ""
    @State private var paymentMethod = ""
    @State private var remark = ""
    @State private var applyRuleToFuture = true
    @State private var errorMessage: String?

    init(transaction: Transaction? = nil, categories: [Category], defaultType: TransactionType = .expense) {
        self.transaction = transaction
        self.categories = categories
        self.defaultType = defaultType
        _type = State(initialValue: transaction?.type == .unknown ? .expense : (transaction?.type ?? defaultType))
    }

    private var availableCategories: [Category] {
        switch type {
        case .income: return categories.filter { $0.type == .income }
        case .refund: return categories.filter { $0.name == "退款收入" } + categories.filter { $0.type == .expense }
        default: return categories.filter { $0.type == .expense }
        }
    }

    private var isEditing: Bool { transaction != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("金额与方向") {
                    TextField("金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                    Picker("交易方向", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
                        Text("转账").tag(TransactionType.transfer)
                    }
                    .pickerStyle(.segmented)
                }

                Section("账单信息") {
                    TextField("商户 / 交易对方", text: $merchant)
                    Picker("分类", selection: $categoryID) {
                        Text("未分类").tag(nil as UUID?)
                        ForEach(availableCategories) { category in
                            Label(category.name, systemImage: category.icon).tag(Optional(category.id))
                        }
                    }
                    DatePicker("交易时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    TextField("支付方式（如 微信零钱、银行卡）", text: $paymentMethod)
                    TextField("平台（如 美团外卖、淘宝）", text: $platform)
                    TextField("备注", text: $remark, axis: .vertical)
                        .lineLimit(2...4)
                }

                if type == .transfer {
                    Section {
                        Text("转账仅在账单中记录，不计入收入、支出、预算和分类统计。")
                            .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                }

                Section {
                    Toggle("以后相同商户自动使用此分类", isOn: $applyRuleToFuture)
                } footer: {
                    Text("规则仅保存在本机，用于后续截图识别或导入时优先分类。")
                }

                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red).font(.caption) }
                }

                if isEditing {
                    Section {
                        Button("保存修改", action: save)
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                }
            }
            .navigationTitle(isEditing ? "编辑账单" : "记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                if !isEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("保存", action: save).fontWeight(.semibold)
                    }
                }
            }
            .onChange(of: type) { _, newValue in
                if let current = categoryID, !availableCategories.contains(where: { $0.id == current }) {
                    categoryID = defaultCategoryID(for: newValue)
                } else if categoryID == nil {
                    categoryID = defaultCategoryID(for: newValue)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func defaultCategoryID(for type: TransactionType) -> UUID? {
        switch type {
        case .refund: return categories.first { $0.name == "退款收入" }?.id
        case .income: return nil
        default: return nil
        }
    }

    private func load() {
        if let transaction {
            amountText = transaction.hasAmount ? MoneyFormatter.string(transaction.amount, showSymbol: false) : ""
            merchant = transaction.merchant == "未知商户" ? "" : transaction.merchant
            type = transaction.type == .unknown ? .expense : transaction.type
            categoryID = transaction.categoryID
            date = transaction.transactionDate
            platform = transaction.platform ?? ""
            paymentMethod = transaction.paymentMethod ?? ""
            remark = transaction.remark ?? ""
        } else {
            type = defaultType
        }
    }

    private func save() {
        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
            errorMessage = "请输入有效金额（大于 0）"
            return
        }
        let trimmedMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMerchant.isEmpty else {
            errorMessage = "请输入商户名称"
            return
        }
        let input = ManualTransactionInput(
            amount: amount,
            type: type,
            merchant: trimmedMerchant,
            categoryID: categoryID,
            transactionDate: date,
            paymentMethod: paymentMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : paymentMethod,
            platform: platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : platform,
            remark: remark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : remark,
            applyRuleToFuture: applyRuleToFuture
        )
        do {
            try TransactionService.saveManual(input, editing: transaction, context: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
