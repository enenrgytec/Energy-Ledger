import SwiftUI
import Charts

struct StatisticsView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = StatisticsViewModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Picker("周期", selection: $vm.period) {
                        ForEach(StatisticsPeriod.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    summaryGrid
                    trendCard
                    categoryCard
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.bottom, 32)
            }
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle("统计")
            .onAppear { vm.bind(context) }
            .onChange(of: vm.period) { _, _ in vm.refresh() }
        }
    }

    private var summaryGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            metricCard("支出总额", vm.summary.map { MoneyFormatter.string($0.totalExpense) } ?? "¥0.00")
            metricCard("收入总额", vm.summary.map { MoneyFormatter.string($0.totalIncome) } ?? "¥0.00")
            metricCard("最高类别", vm.summary?.topCategory?.name ?? "—")
            metricCard("最大单笔", vm.summary?.maxSingleExpense.map { MoneyFormatter.string($0.amount) } ?? "¥0.00")
            metricCard("日均消费", vm.summary.map { MoneyFormatter.string($0.averageDailyExpense) } ?? "¥0.00")
            metricCard("退款抵扣", vm.summary.map { MoneyFormatter.string($0.refundTotal) } ?? "¥0.00")
        }
    }

    private func metricCard(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("收支趋势")
                .font(.headline)
            Chart(vm.points) { point in
                BarMark(x: .value("时间", point.label), y: .value("支出", point.expense))
                    .foregroundStyle(AppTheme.energyBlue)
                    .cornerRadius(5)
                LineMark(x: .value("时间", point.label), y: .value("收入", point.income))
                    .foregroundStyle(AppTheme.incomeGreen)
                    .interpolationMethod(.catmullRom)
            }
            .frame(height: 190)
            .chartLegend(.visible)
        }
        .padding(18)
        .glassSurface()
    }

    private var categoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("消费类别占比")
                .font(.headline)
            if vm.shares.isEmpty {
                EmptyStateView(icon: "chart.pie", title: "暂无分类数据", subtitle: "自动入账后会按分类汇总")
            } else {
                ForEach(vm.shares.prefix(8)) { share in
                    VStack(spacing: 6) {
                        HStack {
                            Image(systemName: share.icon).font(.caption)
                            Text(share.name).font(.subheadline)
                            Spacer()
                            Text(MoneyFormatter.string(share.amount))
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                            Text(String(format: "%.0f%%", share.ratio * 100))
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(AppTheme.separator.opacity(0.5))
                                Capsule()
                                    .fill(AppTheme.energyBlue)
                                    .frame(width: max(4, geo.size.width * min(1, share.ratio)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .padding(18)
        .glassSurface()
    }
}
