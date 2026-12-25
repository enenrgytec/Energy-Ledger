import Foundation
import SwiftData
import SwiftUI

@MainActor
final class DashboardViewModel: ObservableObject {
    @Published var monthExpense: Decimal = 0
    @Published var monthIncome: Decimal = 0
    @Published var monthBalance: Decimal = 0
    @Published var todayExpense: Decimal = 0
    @Published var points: [ChartPoint] = []
    @Published var recent: [Transaction] = []
    @Published var pendingCount: Int = 0
    @Published var reviewCount: Int = 0
    @Published var categories: [Category] = []
    @Published var budget: MonthlyBudgetSnapshot?
    /// 单击近 7 日趋势某一天后的下钻结果（与统计页共用 TransactionDrilldownSheet）。
    @Published var drilldownTransactions: [Transaction] = []
    @Published var drilldownTitle: String = ""
    @Published var drilldownSummary: FinanceRangeSummary?

    private var context: ModelContext?
    private var allTransactions: [Transaction] = []

    func bind(_ context: ModelContext, now: Date = Date(), calendar: Calendar = .current) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh(now: now, calendar: calendar)
    }

    /// 重新读取数据库并计算首页数据；now / calendar 可注入用于测试跨日窗口（默认当前时间与本地日历）。
    func refresh(now: Date = Date(), calendar: Calendar = .current) {
        guard let context else { return }
        let all = TransactionRepository.fetchAll(in: context)
        allTransactions = all
        categories = CategoryRepository.fetchAll(in: context)
        let legacyPending = TransactionRepository.fetchPending(in: context).count
        let reviewTransactions = all.filter { $0.verificationStatus == .needsReview && $0.status != .failed }
        pendingCount = legacyPending + reviewTransactions.count
        reviewCount = reviewTransactions.count

        let month = FinanceCalculationService.calculateMonthlySummary(transactions: all, for: now, calendar: calendar)
        let today = FinanceCalculationService.calculateDailySummary(transactions: all, for: now, calendar: calendar)
        monthExpense = month.totalExpense
        monthIncome = month.totalIncome
        monthBalance = month.net
        todayExpense = today.totalExpense
        // 2.4：近 7 日趋势 = 今天 + 前 6 个自然日，始终生成 7 个完整数据点（无消费日期为 0），
        // 不再使用「只取当天 1 个点」的日统计，也不使用滚动 168 小时。
        points = StatisticsService.sevenDayPoints(transactions: all, endingOn: now, calendar: calendar)
        recent = Array(all.filter { $0.status != .failed && $0.status != .pending }.prefix(5))

        let budgets = (try? context.fetch(FetchDescriptor<MonthlyBudget>())) ?? []
        let categoryBudgets = (try? context.fetch(FetchDescriptor<CategoryBudget>())) ?? []
        let comps = calendar.dateComponents([.year, .month], from: now)
        budget = FinanceCalculationService.budgetSnapshot(
            year: comps.year ?? 2026, month: comps.month ?? 1,
            transactions: all, budgets: budgets, categoryBudgets: categoryBudgets,
            categories: categories, now: now, calendar: calendar
        )
    }

    /// 单击近 7 日趋势的数据点/日期区域：按该自然日的真实区间筛出当天账单，并计算同范围收支汇总。
    func select(point: ChartPoint) {
        let range = point.start...point.end
        drilldownTransactions = allTransactions
            .filter { $0.hasAmount && $0.status != .failed && $0.status != .pending && range.contains($0.transactionDate) }
            .sorted { $0.transactionDate > $1.transactionDate }
        drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: allTransactions, in: range, calendar: .current
        )
        drilldownTitle = point.drilldownTitle
    }

    func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first { $0.id == id }?.name
    }

    func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}
