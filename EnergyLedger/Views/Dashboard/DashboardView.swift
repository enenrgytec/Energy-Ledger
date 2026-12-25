import SwiftUI
import Charts

struct DashboardView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var settings: SettingsViewModel
    var onOpenBudget: () -> Void = {}
    @StateObject private var vm = DashboardViewModel()
    @State private var showSettings = false
    @State private var showTrendDrilldown = false

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    heroCard
                    budgetCard
                    reviewBanner
                    trendCard
                    recentCard
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle(AppConfiguration.appName)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(AppTheme.energyBlue)
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView(settings: settings) }
            .sheet(isPresented: $showTrendDrilldown) {
                TransactionDrilldownSheet(
                    title: vm.drilldownTitle,
                    transactions: vm.drilldownTransactions,
                    categories: vm.categories,
                    summary: vm.drilldownSummary
                )
            }
            .refreshable {
                vm.refresh()
                settings.refresh()
            }
            .onAppear {
                vm.bind(context)
                settings.refresh()
            }
            // 任意来源入账/编辑/删除/导入后，首页 7 日趋势与汇总立即从数据库重新读取
            .onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange)) { _ in
                vm.refresh()
                settings.refresh()
            }
            // 跨过午夜（应用持续运行）时重新计算最近 7 个自然日，不沿用昨天的区间
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                vm.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { vm.refresh() }
            }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本月支出")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Label("本月结余 \(MoneyFormatter.string(vm.monthBalance))", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(vm.monthBalance >= 0 ? AppTheme.incomeGreen : AppTheme.expenseRed)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Text(MoneyFormatter.string(vm.monthExpense))
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .foregroundStyle(AppTheme.primaryText)
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            HStack(spacing: 10) {
                miniMetric(title: "本月收入", value: MoneyFormatter.string(vm.monthIncome), color: AppTheme.incomeGreen)
                miniMetric(title: "本月结余", value: MoneyFormatter.string(vm.monthBalance), color: vm.monthBalance >= 0 ? AppTheme.primaryText : AppTheme.expenseRed)
                miniMetric(title: "今日支出", value: MoneyFormatter.string(vm.todayExpense), color: AppTheme.primaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassSurface()
    }

    private func miniMetric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.footnote, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var budgetCard: some View {
        Button(action: onOpenBudget) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("本月预算", systemImage: "gauge.with.dots.needle.50percent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if let budget = vm.budget, budget.hasBudget {
                    budgetContent(budget)
                } else {
                    budgetEmptyContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassSurface()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func budgetContent(_ budget: MonthlyBudgetSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(MoneyFormatter.string(budget.spent))
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(budget.status == .over || budget.status == .usedUp ? AppTheme.expenseRed : AppTheme.primaryText)
            Text("/ \(MoneyFormatter.string(budget.totalBudget))")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
            Spacer()
            Text(String(format: "%.1f%%", budget.usageRatio * 100))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.budgetColor(budget.status))
                .monospacedDigit()
        }
        BudgetProgressBar(ratio: budget.usageRatio, color: AppTheme.budgetColor(budget.status))
        HStack(spacing: 8) {
            budgetFact("剩余预算", MoneyFormatter.string(budget.remaining), color: budget.remaining < 0 ? AppTheme.expenseRed : AppTheme.primaryText)
            budgetFact("每日基础", MoneyFormatter.string(budget.dailyBaseBudget), color: AppTheme.primaryText)
            budgetFact("今日剩余", MoneyFormatter.string(budget.todayRemaining), color: budget.todayRemaining < 0 ? AppTheme.expenseRed : AppTheme.primaryText)
        }
        Text(budget.statusText)
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.budgetColor(budget.status))
    }

    private var budgetEmptyContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus.circle.fill")
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("设置本月预算")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                Text("自动计算每日预算、剩余可用金额与超支提醒")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
        }
    }

    private func budgetFact(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var reviewBanner: some View {
        if vm.pendingCount > 0 {
            NavigationLink {
                ReviewCenterView(settings: settings)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(vm.pendingCount) 笔账单待核实")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                        Text("已保存并计入可确认统计，点击核对或修改")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(12)
                .glassSurface(cornerRadius: AppTheme.compactRadius)
            }
            .buttonStyle(.plain)
        }
    }

    /// 近 7 日消费趋势：始终渲染完整的 7 个自然日（今天 + 前 6 天），无消费日期显示 0，不省略。
    /// 单击柱形或对应日期区域即打开该日账单列表（SpatialTapGesture，无需长按）。
    private var trendCard: some View {
        let maxExpense = vm.points.map(\.expense).max() ?? 0
        let hasAnyExpense = maxExpense > 0
        // 为柱顶金额标签预留纵向空间（最高柱上方留出约 32% 余量），避免标签被图表边界裁切
        let yMax = max(1.0, maxExpense * 1.32)
        let labels = vm.points.map(\.label)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 7 日消费趋势").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("每日支出（柱顶金额）").font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
            Chart(vm.points) { point in
                BarMark(x: .value("日期", point.label), y: .value("支出", point.expense))
                    .foregroundStyle(AppTheme.energyBlue)
                    .cornerRadius(5)
                    // 柱子的无障碍标签与柱顶金额标签完全一致（Swift Charts 默认只暴露日期与数值，
                    // 不会把 annotation 文本放入辅助功能树），VoiceOver 与 UI 测试都会读到「12/24 支出 ¥11.55」
                    .accessibilityLabel("\(point.label) 支出 \(point.expenseLabel)")
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        // 每根柱子正上方直接显示当天总消费金额（含零消费 ¥0.00），始终可见、无需点击
                        Text(point.expenseLabel)
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(point.expenseDecimal > 0 ? AppTheme.primaryText : AppTheme.secondaryText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.45)
                            .frame(maxWidth: 46)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("\(point.label) 支出 \(point.expenseLabel)")
                    }
            }
            .chartXScale(domain: labels)
            .chartYScale(domain: 0...yMax)
            .chartPlotStyle { plotArea in
                plotArea.padding(.top, 2)
            }
            .chartXAxis {
                AxisMarks(values: labels) { value in
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 158)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let plotAnchor = proxy.plotFrame {
                        let frame = geo[plotAnchor]
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture()
                                    .onEnded { value in
                                        handleTrendTap(at: value.location, in: frame)
                                    }
                            )
                    }
                }
            }
            if !hasAnyExpense {
                Text("近 7 日暂无消费记录，自动记账或手动记一笔后会显示真实趋势")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(16)
        .glassSurface()
    }

    /// 单击柱形/日期区域：按横向位置定位到对应自然日并打开当日账单。
    private func handleTrendTap(at location: CGPoint, in frame: CGRect) {
        guard !vm.points.isEmpty, frame.width > 0 else { return }
        let relativeX = min(max(location.x - frame.minX, 0), frame.width - 0.001)
        let slot = frame.width / CGFloat(vm.points.count)
        let index = min(vm.points.count - 1, max(0, Int(relativeX / slot)))
        vm.select(point: vm.points[index])
        showTrendDrilldown = true
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最近账单").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("最近 \(vm.recent.count) 笔")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
            if vm.recent.isEmpty {
                EmptyStateView(icon: "sparkles", title: "还没有账单", subtitle: "双击背板自动记账，或在账单页点击「记一笔」")
            } else {
                ForEach(Array(vm.recent.enumerated()), id: \.element.id) { index, tx in
                    if index > 0 { Divider().overlay(AppTheme.separator) }
                    recentRow(tx)
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func recentRow(_ tx: Transaction) -> some View {
        let category = vm.category(for: tx.categoryID)
        return HStack(spacing: 10) {
            Image(systemName: category?.icon ?? "creditcard")
                .font(.subheadline)
                .frame(width: 34, height: 34)
                .background(AppTheme.energyBlueSoft, in: Circle())
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(tx.merchant).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                    if tx.verificationStatus == .needsReview {
                        Text("待核实").font(.caption2).foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(category?.name ?? "未分类") · \(timeFormatter.string(from: tx.transactionDate))")
                    .font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if tx.hasAmount {
                AmountText(amount: tx.amount, type: tx.type)
            } else {
                Text("金额待补充").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 5)
    }
}

struct BudgetProgressBar: View {
    let ratio: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.separator.opacity(0.55))
                Capsule()
                    .fill(color)
                    .frame(width: max(ratio > 0 ? 5 : 0, min(1, max(0, ratio)) * geo.size.width))
            }
        }
        .frame(height: 7)
        .accessibilityElement()
        .accessibilityLabel("预算使用进度")
        .accessibilityValue(String(format: "%.0f%%", ratio * 100))
    }
}
