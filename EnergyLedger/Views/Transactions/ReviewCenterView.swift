import SwiftUI
import SwiftData

/// 待核实中心：2.0 起不确定账单直接写入主账单并标记待核实，在此集中核对修改。
struct ReviewCenterView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject var settings: SettingsViewModel
    @Query(sort: \Transaction.transactionDate, order: .reverse) private var transactions: [Transaction]
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @Query(sort: \PendingTransaction.createdAt, order: .reverse) private var legacyPending: [PendingTransaction]

    private var reviewItems: [Transaction] {
        transactions.filter { $0.verificationStatus == .needsReview && $0.status != .failed }
    }

    var body: some View {
        List {
            if reviewItems.isEmpty && legacyPending.isEmpty {
                EmptyStateView(icon: "checkmark.seal", title: "没有待核实账单", subtitle: "识别明确的账单已自动入账")
                    .listRowBackground(Color.clear)
            }

            if !legacyPending.isEmpty {
                Section("旧版待处理队列") {
                    ForEach(legacyPending) { item in
                        NavigationLink {
                            PendingResolveView(pending: item)
                        } label: {
                            HStack(spacing: 10) {
                                PendingThumbnail(data: item.screenshotData, encrypted: item.isScreenshotEncrypted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.candidateMerchant ?? "商户未识别").font(.subheadline.weight(.medium))
                                    Text("\(item.failureReason ?? "识别存在歧义") · \(DateFormatter.localizedString(from: item.createdAt, dateStyle: .short, timeStyle: .short))")
                                        .font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(2)
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { context.delete(legacyPending[index]) }
                        try? context.save()
                        settings.refresh()
                    }
                }
            }

            if !reviewItems.isEmpty {
                Section("待核实（\(reviewItems.count)）") {
                    ForEach(reviewItems) { tx in
                        NavigationLink {
                            TransactionDetailView(transaction: tx, categories: categories)
                        } label: {
                            reviewRow(tx)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { context.delete(reviewItems[index]) }
                        try? context.save()
                        settings.refresh()
                    }
                }
            }
        }
        .navigationTitle("待核实账单")
        .onAppear { settings.refresh() }
    }

    private func reviewRow(_ tx: Transaction) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(tx.merchant).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(reasonText(tx)).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(2)
                Text("\(tx.type.displayName) · \(DateFormatter.localizedString(from: tx.transactionDate, dateStyle: .short, timeStyle: .short))")
                    .font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
            Spacer(minLength: 4)
            if tx.hasAmount {
                AmountText(amount: tx.amount, type: tx.type)
            } else {
                Text("金额待补充").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 3)
    }

    private func reasonText(_ tx: Transaction) -> String {
        if let reason = tx.reviewReason, !reason.isEmpty { return reason }
        return "识别结果需人工确认"
    }
}
