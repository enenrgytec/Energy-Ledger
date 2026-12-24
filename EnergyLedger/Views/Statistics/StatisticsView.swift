import SwiftUI
import Charts

struct StatisticsView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = StatisticsViewModel()
    @State private var selectedLabel: String?
    @State private var showDrilldown = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    periodPicker
                    if vm.period == .custom { customRangePicker }
                    summaryGrid
                    trendCard
                    categoryCard
                    merchantCard
                    calendarCard
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 30)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("统计")
            .onAppear { vm.bind(context) }
            .onChange(of: vm.period) { _, _ in vm.refresh() }
            .onChange(of: vm.customStart) { _, _ in if vm.period == .custom { vm.refresh() } }
            .onChange(of: vm.customEnd) { _, _ in if vm.period == .custom { vm.refresh() } }
            .onChange(of: selectedLabel) { _, label in
                guard let label, let point = vm.points.first(where: { $0.label == label }) else { return }
                vm.select(point: point)
                showDrilldown = true
            }
            .sheet(isPresented: $showDrilldown, onDismiss: { selectedLabel = nil }) {
                TransactionDrilldownSheet(title: vm.drilldownTitle, transactions: vm.drilldownTransactions, categories: vm.categories)
            }
        }
    }

    private var periodPicker: some View {
        Picker("统计周期", selection: $vm.period) {
            ForEach(StatisticsPeriod.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var customRangePicker: some View {
        HStack {
            DatePicker("开始", selection: $vm.customStart, displayedComponents: .date)
            DatePicker("结束", selection: $vm.customEnd, in: vm.customStart..., displayedComponents: .date)
        }
        .font(.caption)
        .padding(12)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var summaryGrid: some View {
        let s = vm.summary
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            metricCard("总支出", s.map { MoneyFormatter.string($0.totalExpense) } ?? "¥0.00", AppTheme.expenseRed)
            metricCard("总收入", s.map { MoneyFormatter.string($0.totalIncome) } ?? "¥0.00", AppTheme.incomeGreen)
            metricCard("净结余", s.map { MoneyFormatter.string($0.net) } ?? "¥0.00", (s?.net ?? 0) >= 0 ? AppTheme.incomeGreen : AppTheme.expenseRed)
            metricCard("平均每日支出", s.map { MoneyFormatter.string($0.averageDailyExpense) } ?? "¥0.00", AppTheme.primaryText)
            metricCard("最大单笔消费", s?.maxSingleExpense.map { MoneyFormatter.string($0.amount) } ?? "—", AppTheme.primaryText, caption: s?.maxSingleExpense?.merchant)
            metricCard("高频消费类别", s?.topCategory?.name ?? "—", AppTheme.primaryText, caption: s.map { "\($0.topExpenseCategoryCount) 笔" })
            metricCard("高频消费商户", s?.topMerchants.first?.name ?? "—", AppTheme.primaryText, caption: s?.topMerchants.first.map { "\($0.count) 笔 · \(MoneyFormatter.string($0.amount))" })
            metricCard("退款抵扣", s.map { MoneyFormatter.string($0.refundTotal) } ?? "¥0.00", AppTheme.secondaryText, caption: s.map { "\($0.transactionCount) 笔有效记录" })
        }
    }

    private func metricCard(_ title: String, _ value: String, _ color: Color, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let caption, !caption.isEmpty {
                Text(caption).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(13)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var trendCard: some View {
        let hasData = vm.points.contains { $0.expense > 0 || $0.income > 0 }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("收支趋势").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("点击图表查看账单").font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
            if !hasData {
                EmptyStateView(icon: "chart.bar.xaxis", title: "当前周期暂无收支", subtitle: "记账后会自动生成真实趋势")
            } else {
                Chart(vm.points) { point in
                    BarMark(x: .value("时间", point.label), y: .value("支出", point.expense))
                        .foregroundStyle(AppTheme.energyBlue)
                        .cornerRadius(4)
                    LineMark(x: .value("时间", point.label), y: .value("收入", point.income))
                        .foregroundStyle(AppTheme.incomeGreen)
                        .interpolationMethod(.catmullRom)
                    PointMark(x: .value("时间", point.label), y: .value("收入", point.income))
                        .foregroundStyle(AppTheme.incomeGreen)
                }
                .frame(height: 200)
                .chartXSelection(value: $selectedLabel)
                .chartLegend(position: .bottom)
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var categoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("消费类别占比").font(.headline).foregroundStyle(AppTheme.primaryText)
            if vm.shares.isEmpty {
                EmptyStateView(icon: "chart.pie", title: "暂无分类数据", subtitle: "产生支出后会按分类汇总")
            } else {
                ForEach(vm.shares.prefix(10)) { share in
                    VStack(spacing: 5) {
                        HStack {
                            Image(systemName: share.icon).font(.caption).foregroundStyle(AppTheme.energyBlue)
                            Text(share.name).font(.subheadline).foregroundStyle(AppTheme.primaryText)
                            Spacer()
                            Text(MoneyFormatter.string(share.amount))
                                .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).monospacedDigit()
                            Text(String(format: "%.1f%%", share.ratio * 100))
                                .font(.caption2).foregroundStyle(AppTheme.secondaryText).monospacedDigit()
                                .frame(width: 44, alignment: .trailing)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(AppTheme.separator.opacity(0.5))
                                Capsule().fill(AppTheme.energyBlue)
                                    .frame(width: max(4, geo.size.width * min(1, share.ratio)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var merchantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("高频消费商户").font(.headline).foregroundStyle(AppTheme.primaryText)
            let merchants = vm.summary?.topMerchants ?? []
            if merchants.isEmpty {
                Text("暂无商户数据").font(.caption).foregroundStyle(AppTheme.secondaryText)
            } else {
                ForEach(Array(merchants.enumerated()), id: \.element.id) { index, merchant in
                    HStack {
                        Text("\(index + 1)").font(.caption.weight(.bold)).foregroundStyle(AppTheme.energyBlue)
                            .frame(width: 20)
                        Text(merchant.name).font(.subheadline).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                        Spacer()
                        Text("\(merchant.count) 笔").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        Text(MoneyFormatter.string(merchant.amount))
                            .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).monospacedDigit()
                    }
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var calendarCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("每日消费日历").font(.headline).foregroundStyle(AppTheme.primaryText)
            Text("本月每天的有效支出，颜色越深代表当日消费越高").font(.caption2).foregroundStyle(AppTheme.secondaryText)
            let maxExpense = vm.calendarCells.map(\.expense).max() ?? 0
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { w in
                    Text(w).font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(vm.calendarCells) { cell in
                    if let date = cell.date {
                        VStack(spacing: 1) {
                            Text("\(cell.day)").font(.caption2.weight(.medium)).foregroundStyle(cell.expense > 0 ? .white : AppTheme.primaryText)
                            if cell.expense > 0 {
                                Text(shortMoney(cell.expense)).font(.system(size: 8, weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(calendarColor(cell.expense, maxValue: maxExpense), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityLabel("\(cell.day)日消费\(MoneyFormatter.string(cell.expense))")
                        .id(date)
                    } else {
                        Color.clear.frame(minHeight: 34)
                    }
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func shortMoney(_ amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        if value >= 1000 { return String(format: "%.1fk", value / 1000) }
        return String(format: "%.0f", value)
    }

    private func calendarColor(_ expense: Decimal, maxValue: Decimal) -> Color {
        guard expense > 0, maxValue > 0 else { return AppTheme.separator.opacity(0.35) }
        let ratio = NSDecimalNumber(decimal: expense / maxValue).doubleValue
        return AppTheme.energyBlue.opacity(0.28 + 0.72 * min(1, Swift.max(0, ratio)))
    }
}

struct TransactionDrilldownSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let transactions: [Transaction]
    let categories: [Category]

    var body: some View {
        NavigationStack {
            List {
                if transactions.isEmpty {
                    EmptyStateView(icon: "doc.text.magnifyingglass", title: "该时间段没有账单", subtitle: "换一个周期或数据点试试")
                        .listRowBackground(Color.clear)
                }
                ForEach(transactions) { tx in
                    NavigationLink {
                        TransactionDetailView(transaction: tx, categories: categories)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tx.merchant).font(.subheadline.weight(.medium))
                                Text("\(categoryName(tx.categoryID)) · \(formatDate(tx.transactionDate))")
                                    .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                            }
                            Spacer()
                            AmountText(amount: tx.amount, type: tx.type)
                        }
                    }
                }
            }
            .navigationTitle(title.isEmpty ? "账单明细" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
        }
    }

    private func categoryName(_ id: UUID?) -> String {
        guard let id else { return "未分类" }
        return categories.first { $0.id == id }?.name ?? "未分类"
    }

    private func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }
}
