import SwiftUI
import SwiftData

struct BudgetView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = BudgetViewModel()
    @State private var showTotalEditor = false
    @State private var showCategoryEditor = false
    @State private var editingCategoryID: UUID?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    monthSwitcher
                    if let snapshot = vm.snapshot {
                        totalCard(snapshot)
                        dailyGrid(snapshot)
                    }
                    categorySection
                    historySection
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 30)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("预算")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("修改本月总预算") { showTotalEditor = true }
                        Button("添加分类预算") { editingCategoryID = nil; showCategoryEditor = true }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
            }
            .onAppear { vm.bind(context) }
            .sheet(isPresented: $showTotalEditor, onDismiss: { vm.refresh() }) {
                TotalBudgetEditor(
                    monthTitle: monthTitle,
                    currentAmount: vm.snapshot?.totalBudget ?? 0,
                    hasExplicitBudget: vm.snapshot?.hasBudget == true && vm.snapshot?.isDefaultBudget == false,
                    isUsingDefault: vm.snapshot?.isDefaultBudget == true,
                    onSave: { amount in vm.setTotalBudget(amount) },
                    onClear: { vm.clearTotalBudget() }
                )
            }
            .sheet(isPresented: $showCategoryEditor, onDismiss: { vm.refresh() }) {
                CategoryBudgetEditor(
                    monthTitle: monthTitle,
                    categories: vm.categories.filter { $0.type == .expense },
                    existingAmount: { vm.categoryBudgetAmount(for: $0) },
                    initialCategoryID: editingCategoryID,
                    onSave: { categoryID, amount in vm.setCategoryBudget(categoryID: categoryID, amount: amount) },
                    onDelete: { categoryID in vm.removeCategoryBudget(categoryID: categoryID) }
                )
            }
        }
    }

    private var monthTitle: String {
        "\(vm.selectedYear)年\(vm.selectedMonthNumber)月"
    }

    private var monthSwitcher: some View {
        HStack {
            Button { vm.changeMonth(by: -1) } label: {
                Image(systemName: "chevron.left").frame(width: 34, height: 34)
            }
            .accessibilityLabel("上个月")
            Spacer()
            Button { vm.goToCurrentMonth() } label: {
                VStack(spacing: 1) {
                    Text(monthTitle).font(.headline).foregroundStyle(AppTheme.primaryText)
                    if !isCurrentMonth { Text("回到本月").font(.caption2).foregroundStyle(AppTheme.energyBlue) }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button { vm.changeMonth(by: 1) } label: {
                Image(systemName: "chevron.right").frame(width: 34, height: 34)
            }
            .accessibilityLabel("下个月")
        }
        .foregroundStyle(AppTheme.energyBlue)
        .padding(.horizontal, 4)
    }

    private var isCurrentMonth: Bool {
        let now = Date()
        let cal = Calendar.current
        return cal.component(.year, from: now) == vm.selectedYear && cal.component(.month, from: now) == vm.selectedMonthNumber
    }

    private func totalCard(_ snapshot: MonthlyBudgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本月总预算").font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Button(snapshot.hasBudget ? "修改预算" : "设置预算") { showTotalEditor = true }
                    .font(.caption.weight(.semibold))
            }
            if snapshot.hasBudget {
                Button { showTotalEditor = true } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(MoneyFormatter.string(snapshot.totalBudget))
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.primaryText)
                        if snapshot.isDefaultBudget {
                            Text("默认预算").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(AppTheme.separator.opacity(0.4), in: Capsule())
                        }
                        Spacer()
                        Text(String(format: "%.1f%%", snapshot.usageRatio * 100))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(AppTheme.budgetColor(snapshot.status))
                    }
                }
                .buttonStyle(.plain)
                BudgetProgressBar(ratio: snapshot.usageRatio, color: AppTheme.budgetColor(snapshot.status))
                HStack {
                    Text("已消费 \(MoneyFormatter.string(snapshot.spent))")
                    Spacer()
                    Text(snapshot.remaining >= 0 ? "剩余 \(MoneyFormatter.string(snapshot.remaining))" : "超支 \(MoneyFormatter.string(-snapshot.remaining))")
                        .foregroundStyle(snapshot.remaining < 0 ? AppTheme.expenseRed : AppTheme.primaryText)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.secondaryText)
                Text(snapshot.statusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.budgetColor(snapshot.status))
                if snapshot.hasBudget {
                    Text("预计月末支出 \(MoneyFormatter.string(snapshot.projectedMonthEnd))")
                        .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
            } else {
                Button { showTotalEditor = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.circle.fill").foregroundStyle(AppTheme.energyBlue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("设置 \(monthTitle) 预算").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primaryText)
                            Text("任意输入金额，系统自动平均到每天").font(.caption).foregroundStyle(AppTheme.secondaryText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .glassSurface()
    }

    private func dailyGrid(_ snapshot: MonthlyBudgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每日预算").font(.headline).foregroundStyle(AppTheme.primaryText)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                dailyCell("每日基础预算", snapshot.hasBudget ? MoneyFormatter.string(snapshot.dailyBaseBudget) : "—", "月预算 ÷ \(snapshot.daysInMonth) 天", AppTheme.primaryText)
                dailyCell("今日已消费", MoneyFormatter.string(snapshot.todaySpent), isCurrentMonth ? "今天" : "仅当月显示", AppTheme.primaryText)
                dailyCell("今日剩余预算", snapshot.hasBudget ? MoneyFormatter.string(snapshot.todayRemaining) : "—", "基础日预算 - 今日消费", snapshot.todayRemaining < 0 ? AppTheme.expenseRed : AppTheme.energyBlue)
                dailyCell("剩余每日建议", snapshot.hasBudget ? MoneyFormatter.string(snapshot.remainingDailySuggested) : "—", "剩余预算 ÷ \(snapshot.remainingDaysIncludingToday) 天", AppTheme.primaryText)
            }
            if snapshot.dayOfMonth == snapshot.daysInMonth {
                Text("今天是本月最后一天，剩余每日建议已按今天 1 天计算。")
                    .font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func dailyCell(_ title: String, _ value: String, _ caption: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(AppTheme.cardBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分类预算").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Button {
                    editingCategoryID = nil
                    showCategoryEditor = true
                } label: {
                    Label("添加", systemImage: "plus").font(.caption.weight(.semibold))
                }
            }
            if vm.categoryBudgets.isEmpty {
                EmptyStateView(icon: "chart.pie", title: "尚未设置分类预算", subtitle: "分类预算独立统计，不重复计入总预算，也不阻止正常记账")
            } else {
                ForEach(vm.categoryBudgets) { item in
                    Button {
                        editingCategoryID = item.categoryID
                        showCategoryEditor = true
                    } label: {
                        categoryRow(item)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func categoryRow(_ item: CategoryBudgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: item.icon).font(.caption).frame(width: 24, height: 24)
                    .background(AppTheme.energyBlueSoft, in: Circle()).foregroundStyle(AppTheme.energyBlue)
                Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("\(MoneyFormatter.string(item.spent)) / \(MoneyFormatter.string(item.budgetAmount))")
                    .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(AppTheme.primaryText)
            }
            BudgetProgressBar(ratio: item.usageRatio, color: AppTheme.budgetColor(item.status))
            HStack {
                Text(String(format: "已用 %.1f%%", item.usageRatio * 100)).font(.caption2).foregroundStyle(AppTheme.secondaryText)
                Spacer()
                if item.status == .over {
                    Text("超支 \(MoneyFormatter.string(item.overAmount))").font(.caption2.weight(.semibold)).foregroundStyle(AppTheme.expenseRed)
                } else if item.status == .warning {
                    Text("即将超支").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                } else if item.status == .usedUp {
                    Text("预算已用完").font(.caption2.weight(.semibold)).foregroundStyle(AppTheme.expenseRed)
                } else {
                    Text("剩余 \(MoneyFormatter.string(item.remaining))").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
            }
        }
        .padding(12)
        .background(AppTheme.cardBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("预算历史（近 6 个月）").font(.headline).foregroundStyle(AppTheme.primaryText)
            ForEach(vm.history) { item in
                Button {
                    let comps = DateComponents(year: item.year, month: item.month, day: 1)
                    if let date = Calendar.current.date(from: comps) {
                        vm.selectedMonth = date
                        vm.refresh()
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.year)年\(item.month)月").font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText)
                            Text(item.hasBudget ? "预算 \(MoneyFormatter.string(item.totalBudget)) · 支出 \(MoneyFormatter.string(item.spent))" : "未设置预算 · 支出 \(MoneyFormatter.string(item.spent))")
                                .font(.caption).foregroundStyle(AppTheme.secondaryText)
                        }
                        Spacer()
                        if item.hasBudget {
                            Text(item.status.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.budgetColor(item.status))
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    }
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                if item.id != vm.history.last?.id { Divider().overlay(AppTheme.separator) }
            }
        }
        .padding(16)
        .glassSurface()
    }
}

private struct TotalBudgetEditor: View {
    @Environment(\.dismiss) private var dismiss
    let monthTitle: String
    let currentAmount: Decimal
    let hasExplicitBudget: Bool
    let isUsingDefault: Bool
    let onSave: (Decimal) -> Void
    let onClear: () -> Void

    @State private var amountText = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(monthTitle).font(.headline)
                    TextField("月度预算金额", text: $amountText).keyboardType(.decimalPad)
                    if isUsingDefault {
                        Text("当前使用设置中的默认月预算；保存后仅对 \(monthTitle) 单独生效。").font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                } footer: {
                    Text("每日基础预算 = 月预算 ÷ 当月天数；系统会自动重新计算，无需手动填写每日预算。")
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
                if hasExplicitBudget {
                    Section {
                        Button("清除本月单独预算", role: .destructive) { onClear(); dismiss() }
                    }
                }
            }
            .navigationTitle("设置月预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
                            error = "请输入大于 0 的有效金额"
                            return
                        }
                        onSave(amount)
                        dismiss()
                    }.fontWeight(.semibold)
                }
            }
            .onAppear {
                amountText = currentAmount > 0 ? MoneyFormatter.string(currentAmount, showSymbol: false) : ""
            }
        }
    }
}

private struct CategoryBudgetEditor: View {
    @Environment(\.dismiss) private var dismiss
    let monthTitle: String
    let categories: [Category]
    let existingAmount: (UUID) -> Decimal
    let initialCategoryID: UUID?
    let onSave: (UUID, Decimal) -> Void
    let onDelete: (UUID) -> Void

    @State private var categoryID: UUID?
    @State private var amountText = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(monthTitle).font(.headline)
                    Picker("分类", selection: $categoryID) {
                        Text("请选择分类").tag(nil as UUID?)
                        ForEach(categories) { category in
                            Label(category.name, systemImage: category.icon).tag(Optional(category.id))
                        }
                    }
                    TextField("分类预算金额", text: $amountText).keyboardType(.decimalPad)
                } footer: {
                    Text("分类预算只统计该分类下的有效支出（扣除关联退款），不会重复计入总预算。")
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
                if let categoryID, existingAmount(categoryID) > 0 {
                    Section {
                        Button("删除该分类预算", role: .destructive) {
                            onDelete(categoryID)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("分类预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        guard let categoryID else { error = "请选择分类"; return }
                        guard let amount = MoneyFormatter.decimal(from: amountText), amount > 0 else {
                            error = "请输入大于 0 的有效金额"
                            return
                        }
                        onSave(categoryID, amount)
                        dismiss()
                    }.fontWeight(.semibold)
                }
            }
            .onAppear {
                categoryID = initialCategoryID ?? categories.first?.id
                if let id = categoryID {
                    let existing = existingAmount(id)
                    amountText = existing > 0 ? MoneyFormatter.string(existing, showSymbol: false) : ""
                }
            }
            .onChange(of: categoryID) { _, newValue in
                guard let newValue else { return }
                let existing = existingAmount(newValue)
                amountText = existing > 0 ? MoneyFormatter.string(existing, showSymbol: false) : ""
            }
        }
    }
}
