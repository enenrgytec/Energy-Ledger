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

    private var context: ModelContext?

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let all = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)
        let legacyPending = TransactionRepository.fetchPending(in: context).count
        let reviewTransactions = all.filter { $0.verificationStatus == .needsReview && $0.status != .failed }
        pendingCount = legacyPending + reviewTransactions.count
        reviewCount = reviewTransactions.count

        let calendar = Calendar.current
        let now = Date()
        let completed = all.filter { $0.status != .failed && $0.status != .pending }
        let month = FinanceCalculationService.summary(
            transactions: completed, categories: categories,
            in: FinanceCalculationService.monthRange(for: now, calendar: calendar), calendar: calendar
        )
        let today = FinanceCalculationService.summary(
            transactions: completed, categories: categories,
            in: FinanceCalculationService.dayRange(for: now, calendar: calendar), calendar: calendar
        )
        monthExpense = month.totalExpense
        monthIncome = month.totalIncome
        monthBalance = month.net
        todayExpense = today.totalExpense
        points = StatisticsService.chartPoints(transactions: all, period: .day, end: now, calendar: calendar)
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

    func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first { $0.id == id }?.name
    }

    func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}
