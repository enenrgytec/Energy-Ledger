import SwiftUI
import Charts

struct DashboardView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject var settings: SettingsViewModel
    @StateObject private var vm = DashboardViewModel()
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroCard
                    quickStats
                    pendingBanner
                    trendCard
                    recentCard
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle(AppConfiguration.appName)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(AppTheme.energyBlue)
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(settings: settings)
            }
            .refreshable {
                vm.refresh()
                settings.refresh()
            }
            .onAppear { vm.bind(context) }
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本月支出")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Image(systemName: "flame.fill")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.energyBlue)
            }
            AmountText(amount: vm.monthExpense, type: .expense, showSign: false)
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
            Text("让每一笔消费，都自动留下记录。")
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .glassSurface()
    }

    private var quickStats: some View {
        HStack(spacing: 10) {
            statCell(title: "本月收入", amount: vm.monthIncome, type: .income)
            statCell(title: "本月结余", amount: vm.monthBalance, type: vm.monthBalance >= 0 ? .income : .expense)
            statCell(title: "今日支出", amount: vm.todayExpense, type: .expense, showSign: false)
        }
    }

    private func statCell(title: String, amount: Decimal, type: TransactionType, showSign: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
            AmountText(
                amount: amount,
                type: type,
                style: .system(.subheadline, design: .rounded).weight(.semibold),
                showSign: showSign
            )
            .minimumScaleFactor(0.7)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    @ViewBuilder
    private var pendingBanner: some View {
        if vm.pendingCount > 0 {
            NavigationLink {
                PendingQueueView(settings: settings)
            } label: {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("\(vm.pendingCount) 笔账单需要核对")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(14)
                .glassSurface(cornerRadius: AppTheme.compactRadius)
            }
            .buttonStyle(.plain)
        }
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("近 7 日消费趋势")
                .font(.headline)
            if vm.points.isEmpty || vm.points.allSatisfy({ $0.expense == 0 }) {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(AppTheme.secondaryText)
                    Text("暂无消费记录")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                    Text("自动记账后，这里会显示真实消费趋势")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Chart(vm.points) { point in
                    BarMark(
                        x: .value("日期", point.label),
                        y: .value("支出", point.expense)
                    )
                    .foregroundStyle(AppTheme.energyBlue)
                    .cornerRadius(6)
                }
                .frame(height: 140)
                .chartYAxis { AxisMarks(position: .leading) }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近账单")
                    .font(.headline)
                Spacer()
                Text("共 \(vm.recent.count) 笔")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            if vm.recent.isEmpty {
                EmptyStateView(
                    icon: "sparkles",
                    title: "还没有自动记账",
                    subtitle: "完成快捷指令配置后，双击背板即可无感入账"
                )
            } else {
                ForEach(Array(vm.recent.enumerated()), id: \.element.id) { index, tx in
                    if index > 0 {
                        Divider().overlay(AppTheme.separator)
                    }
                    HStack(spacing: 12) {
                        Image(systemName: vm.categoryName(for: tx.categoryID).map { categoryIcon($0) } ?? "creditcard")
                            .font(.subheadline)
                            .frame(width: 34, height: 34)
                            .background(AppTheme.energyBlueSoft, in: Circle())
                            .foregroundStyle(AppTheme.energyBlue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tx.merchant).font(.subheadline.weight(.medium))
                            Text("\(vm.categoryName(for: tx.categoryID) ?? "未分类") · \(tx.platform ?? "未知平台")")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        Spacer()
                        AmountText(amount: tx.amount, type: tx.type)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(16)
        .glassSurface()
    }

    private func categoryIcon(_ name: String) -> String {
        CategoryRepository.defaultSeeds.first { $0.name == name }?.icon ?? "tag"
    }
}
