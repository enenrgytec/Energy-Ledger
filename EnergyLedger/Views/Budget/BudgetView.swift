import SwiftUI

struct BudgetView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = BudgetViewModel()
    @State private var editing: Budget?
    @State private var showEditor = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    totalCard
                    Text("分类预算")
                        .font(.headline)
                    if vm.usages.filter({ $0.budget.categoryID != nil }).isEmpty {
                        EmptyStateView(icon: "gauge", title: "尚未设置分类预算", subtitle: "预算仅提醒，不限制自动记账")
                    } else {
                        ForEach(vm.usages.filter { $0.budget.categoryID != nil }) { usage in
                            budgetRow(usage)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 32)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("预算")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = nil
                        showEditor = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear { vm.bind(context) }
            .sheet(isPresented: $showEditor) {
                BudgetEditorView(
                    categories: vm.categories,
                    existing: editing,
                    onSave: { name, amount, categoryID, start, end in
                        vm.saveBudget(name: name, amount: amount, categoryID: categoryID, startDate: start, endDate: end, existing: editing)
                    },
                    onDelete: { budget in
                        if let budget { vm.delete(budget) }
                    }
                )
            }
        }
    }

    private var totalCard: some View {
        let monthUsage = vm.usages.first { $0.budget.categoryID == nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本月总预算")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Button(monthUsage == nil ? "设置" : "编辑") {
                    editing = monthUsage?.budget
                    showEditor = true
                }
                .font(.caption)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(MoneyFormatter.string(vm.monthExpense))
                    .font(.system(.title, design: .rounded).weight(.bold))
                Text("/ \(MoneyFormatter.string(vm.monthBudget))")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            progressBar(ratio: monthUsage?.ratio ?? 0, isOver: monthUsage?.isOver ?? false)
            if monthUsage?.isOver == true {
                Label("已超出本月预算，仍可继续自动记账", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(AppTheme.expenseRed)
            }
        }
        .padding(20)
        .glassSurface()
    }

    private func budgetRow(_ usage: BudgetUsage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    editing = usage.budget
                    showEditor = true
                } label: {
                    Text(vm.categoryName(for: usage.budget.categoryID))
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("\(MoneyFormatter.string(usage.used)) / \(MoneyFormatter.string(usage.budget.amount))")
                    .font(.caption)
                    .monospacedDigit()
            }
            progressBar(ratio: usage.ratio, isOver: usage.isOver)
            if usage.isOver {
                Text("超预算 \(MoneyFormatter.string(-usage.remaining))")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.expenseRed)
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private func progressBar(ratio: Double, isOver: Bool) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.separator.opacity(0.6))
                Capsule()
                    .fill(isOver ? AppTheme.expenseRed : AppTheme.energyBlue)
                    .frame(width: max(0, min(1, ratio)) * geo.size.width)
            }
        }
        .frame(height: 7)
    }
}

private struct BudgetEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let categories: [Category]
    let existing: Budget?
    let onSave: (String, Decimal, UUID?, Date, Date) -> Void
    let onDelete: (Budget?) -> Void

    @State private var name = "月度总预算"
    @State private var amountText = ""
    @State private var categoryID: UUID?
    @State private var startDate = Calendar.current.startOfDay(for: Date())
    @State private var endDate = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("预算名称", text: $name)
                    TextField("预算金额", text: $amountText).keyboardType(.decimalPad)
                    Picker("适用范围", selection: $categoryID) {
                        Text("月度总预算").tag(nil as UUID?)
                        ForEach(categories.filter { $0.type == .expense }) {
                            Text($0.name).tag(Optional($0.id))
                        }
                    }
                    DatePicker("开始", selection: $startDate, displayedComponents: .date)
                    DatePicker("结束", selection: $endDate, displayedComponents: .date)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                if existing != nil {
                    Button("删除预算", role: .destructive) {
                        onDelete(existing)
                        dismiss()
                    }
                }
            }
            .navigationTitle(existing == nil ? "新建预算" : "编辑预算")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
                            error = "请输入有效金额"
                            return
                        }
                        onSave(name, amount, categoryID, startDate, endDate)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    amountText = MoneyFormatter.string(existing.amount, showSymbol: false)
                    categoryID = existing.categoryID
                    startDate = existing.startDate
                    endDate = existing.endDate
                }
            }
        }
    }
}
