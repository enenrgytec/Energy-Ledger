import SwiftUI
import SwiftData

struct TransactionDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let transaction: Transaction
    let categories: [Category]
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 6) {
                        if transaction.hasAmount {
                            Text(signedAmount)
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                                .foregroundStyle(AppTheme.amountColor(for: transaction.type))
                                .monospacedDigit()
                        } else {
                            Text("金额待补充")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("该记录识别时未找到可信金额，请编辑补充")
                                .font(.caption).foregroundStyle(AppTheme.secondaryText)
                        }
                        HStack(spacing: 6) {
                            badge(transaction.type.displayName, color: typeColor)
                            badge(transaction.verificationStatus.displayName, color: verificationColor)
                            badge(transaction.sourceKind.displayName, color: AppTheme.energyBlue)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }

                if let reason = transaction.reviewReason, !reason.isEmpty {
                    Section("待核实原因") {
                        Text(reason).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("交易信息") {
                    detailRow("商户", transaction.merchant)
                    detailRow("分类", categoryName)
                    detailRow("方向", transaction.type.displayName)
                    detailRow("状态", transaction.status.displayName)
                    detailRow("时间", DateFormatter.localizedString(from: transaction.transactionDate, dateStyle: .medium, timeStyle: .short))
                    if let platform = transaction.platform, !platform.isEmpty { detailRow("平台", platform) }
                    if let method = transaction.paymentMethod, !method.isEmpty { detailRow("支付方式", method) }
                    if let product = transaction.productName, !product.isEmpty { detailRow("商品", product) }
                    if let remark = transaction.remark, !remark.isEmpty { detailRow("备注", remark) }
                    if let id = transaction.transactionIdentifier, !id.isEmpty { detailRow("交易单号", id) }
                    detailRow("来源", transaction.source)
                    if let related = transaction.relatedTransactionID { detailRow("关联原账单", String(related.uuidString.prefix(8)) + "…") }
                }

                Section("识别信息") {
                    detailRow("综合置信度", String(format: "%.0f%%", transaction.recognitionConfidence * 100))
                    if let ocr = transaction.ocrSummary, !ocr.isEmpty {
                        DisclosureGroup("OCR 原始文本摘要") {
                            Text(ocr)
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section {
                    Button("编辑账单") { showEdit = true }
                    Button("删除账单", role: .destructive) { showDeleteConfirm = true }
                }
                if let errorMessage {
                    Section { Text(errorMessage).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle("账单详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("编辑") { showEdit = true } }
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
            }
            .sheet(isPresented: $showEdit) {
                TransactionEditorView(transaction: transaction, categories: CategoryRepository.fetchAll(in: context))
            }
            .confirmationDialog("确定删除这笔账单吗？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除账单", role: .destructive) { deleteTransaction() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后首页、统计与预算将立即重新计算，此操作不可撤销。")
            }
        }
    }

    private var signedAmount: String {
        let value = MoneyFormatter.string(transaction.amount)
        switch transaction.type {
        case .income: return "+" + value
        case .expense: return "-" + value
        case .refund: return "+" + value
        default: return value
        }
    }

    private var typeColor: Color {
        switch transaction.type {
        case .income, .refund: return AppTheme.incomeGreen
        case .expense: return AppTheme.expenseRed
        default: return AppTheme.secondaryText
        }
    }

    private var verificationColor: Color {
        switch transaction.verificationStatus {
        case .needsReview: return .orange
        case .edited: return AppTheme.energyBlue
        case .confirmed: return AppTheme.incomeGreen
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    private var categoryName: String {
        guard let id = transaction.categoryID else { return "未分类" }
        return categories.first { $0.id == id }?.name ?? "未分类"
    }

    private func deleteTransaction() {
        do {
            try TransactionService.delete(transaction, context: context)
            dismiss()
        } catch {
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
    }

    private func detailRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key).foregroundStyle(AppTheme.secondaryText)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
                .foregroundStyle(AppTheme.primaryText)
        }
        .font(.subheadline)
    }
}
