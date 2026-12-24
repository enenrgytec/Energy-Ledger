import SwiftUI
import SwiftData

struct PendingQueueView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \PendingTransaction.createdAt, order: .reverse) private var items: [PendingTransaction]
    @ObservedObject var settings: SettingsViewModel

    var body: some View {
        List {
            if items.isEmpty {
                EmptyStateView(icon: "checkmark.seal", title: "没有待处理账单", subtitle: "正常识别的截图已直接自动入账")
            } else {
                ForEach(items) { item in
                    NavigationLink {
                        PendingResolveView(pending: item)
                    } label: {
                        HStack(spacing: 12) {
                            PendingThumbnail(data: item.screenshotData, encrypted: item.isScreenshotEncrypted)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.candidateMerchant ?? "商户未识别")
                                    .font(.subheadline.weight(.medium))
                                Text(item.failureReason ?? "识别存在歧义")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                                Text(DateFormatter.localizedString(from: item.createdAt, dateStyle: .short, timeStyle: .short))
                                    .font(.caption2)
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            Spacer()
                            if let amount = item.candidateAmount {
                                Text(MoneyFormatter.string(amount))
                                    .font(.subheadline.weight(.medium))
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(items[index]) }
                    try? context.save()
                    settings.refresh()
                }
            }
        }
        .navigationTitle("待处理账单")
        .onAppear { settings.refresh() }
    }
}

struct PendingThumbnail: View {
    let data: Data?
    let encrypted: Bool
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "doc.text.magnifyingglass")
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .frame(width: 44, height: 56)
        .clipped()
        .cornerRadius(6)
        .task(id: data) {
            guard let data else { return }
            let plain = encrypted ? (try? SecurityService.decrypt(data)) : data
            image = plain.flatMap(ScreenshotProcessor.previewImage(from:))
        }
    }
}

struct PendingResolveView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var pending: PendingTransaction
    @State private var amountText = ""
    @State private var merchant = ""
    @State private var type: TransactionType = .expense
    @State private var categoryID: UUID?
    @State private var date = Date()
    @State private var platform = ""
    @State private var paymentMethod = ""
    @State private var error: String?

    private var categories: [Category] {
        CategoryRepository.fetchAll(in: context)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PendingThumbnail(data: pending.screenshotData, encrypted: pending.isScreenshotEncrypted)
                    .frame(width: 120, height: 160)

                if let reason = pending.failureReason {
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("OCR 原文").font(.caption).foregroundStyle(AppTheme.secondaryText)
                    Text(pending.recognizedText.isEmpty ? "（无识别文本）" : pending.recognizedText)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                        .textSelection(.enabled)
                }

                VStack(spacing: 12) {
                    TextField("金额", text: $amountText).keyboardType(.decimalPad)
                    TextField("商户", text: $merchant)
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TransactionType.expense)
                        Text("收入").tag(TransactionType.income)
                        Text("退款").tag(TransactionType.refund)
                    }
                    .pickerStyle(.segmented)
                    Picker("分类", selection: $categoryID) {
                        Text("未分类").tag(nil as UUID?)
                        ForEach(categories.filter { $0.type == (type == .income ? .income : .expense) }) {
                            Text($0.name).tag(Optional($0.id))
                        }
                    }
                    DatePicker("交易时间", selection: $date)
                    TextField("平台", text: $platform)
                    TextField("支付方式", text: $paymentMethod)
                }
                .padding(16)
                .glassSurface(cornerRadius: AppTheme.compactRadius)

                if let error { Text(error).font(.caption).foregroundStyle(.red) }

                HStack(spacing: 12) {
                    Button("忽略并删除") {
                        try? TransactionService.resolvePending(
                            pending, amount: 0, type: .expense, merchant: "", categoryID: nil,
                            date: date, platform: nil, paymentMethod: nil, action: .discard, context: context
                        )
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Button("确认入账") { confirm() }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.energyBlue)
                }
            }
            .padding(AppTheme.pagePadding)
        }
        .navigationTitle("核对待处理账单")
        .onAppear {
            amountText = pending.candidateAmount.map { MoneyFormatter.string($0, showSymbol: false) } ?? ""
            merchant = pending.candidateMerchant ?? ""
            type = pending.candidateType ?? .expense
            categoryID = pending.suggestedCategoryID
            date = pending.candidateDate ?? Date()
            platform = pending.candidatePlatform ?? ""
            paymentMethod = pending.candidatePaymentMethod ?? ""
        }
    }

    private func confirm() {
        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
            error = "金额无效，未创建账单"
            return
        }
        do {
            let result = try TransactionService.resolvePending(
                pending,
                amount: amount,
                type: type,
                merchant: merchant,
                categoryID: categoryID,
                date: date,
                platform: platform.isEmpty ? nil : platform,
                paymentMethod: paymentMethod.isEmpty ? nil : paymentMethod,
                action: .confirm,
                context: context
            )
            if let cat = categoryID {
                TransactionService.saveCategoryPreference(merchant: merchant, categoryID: cat, context: context)
            }
            if result == nil { error = "保存失败" } else { dismiss() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
