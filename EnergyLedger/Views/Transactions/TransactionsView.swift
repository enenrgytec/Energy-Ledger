import SwiftUI

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = TransactionViewModel()
    @State private var selected: Transaction?

    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("筛选", selection: $vm.filter) {
                    ForEach(TransactionFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, AppTheme.pagePadding)

                if vm.useDateRange {
                    HStack {
                        DatePicker("起", selection: $vm.startDate, displayedComponents: .date)
                        DatePicker("止", selection: $vm.endDate, displayedComponents: .date)
                    }
                    .font(.caption)
                    .padding(.horizontal, AppTheme.pagePadding)
                }

                HStack {
                    Text("筛选期间支出 \(MoneyFormatter.string(max(0, vm.totalExpense)))")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Button(vm.useDateRange ? "关闭日期" : "日期筛选") {
                        vm.useDateRange.toggle()
                        vm.refresh()
                    }
                    .font(.caption)
                }
                .padding(.horizontal, AppTheme.pagePadding)

                List {
                    ForEach(vm.sections) { section in
                        Section(dayFormatter.string(from: section.date)) {
                            ForEach(section.items) { tx in
                                row(tx)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selected = tx }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            vm.delete(tx)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("账单")
            .searchable(text: $vm.searchText, prompt: "搜索商户、分类、备注")
            .onChange(of: vm.filter) { _, _ in vm.refresh() }
            .onChange(of: vm.searchText) { _, _ in vm.refresh() }
            .onChange(of: vm.startDate) { _, _ in vm.refresh() }
            .onChange(of: vm.endDate) { _, _ in vm.refresh() }
            .onAppear { vm.bind(context) }
            .sheet(item: $selected) { tx in
                TransactionDetailView(transaction: tx, categories: vm.categories)
            }
        }
    }

    private func row(_ tx: Transaction) -> some View {
        HStack(spacing: 12) {
            Image(systemName: vm.category(for: tx.categoryID)?.icon ?? "creditcard")
                .font(.subheadline)
                .frame(width: 36, height: 36)
                .background(AppTheme.energyBlueSoft, in: Circle())
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 3) {
                Text(tx.merchant).font(.subheadline.weight(.medium))
                HStack(spacing: 6) {
                    Text(timeFormatter.string(from: tx.transactionDate))
                    Text("·")
                    Text(vm.categoryName(for: tx.categoryID) ?? "未分类")
                    if let method = tx.paymentMethod {
                        Text("·")
                        Text(method)
                    }
                }
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                AmountText(amount: tx.amount, type: tx.type)
                if !tx.isVerified {
                    Text("自动入账")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
