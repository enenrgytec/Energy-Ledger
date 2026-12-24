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
    @Published var categories: [Category] = []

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
        pendingCount = TransactionRepository.fetchPending(in: context).count

        let calendar = Calendar.current
        let month = StatisticsService.summarize(
            transactions: all,
            categories: categories,
            in: StatisticsService.monthRange(calendar: calendar),
            calendar: calendar
        )
        let today = StatisticsService.summarize(
            transactions: all,
            categories: categories,
            in: StatisticsService.dayRange(calendar: calendar),
            calendar: calendar
        )
        monthExpense = month.totalExpense
        monthIncome = month.totalIncome
        monthBalance = month.net
        todayExpense = today.totalExpense
        points = StatisticsService.chartPoints(transactions: all, period: .day, calendar: calendar)
        recent = Array(all.filter(StatisticsService.isCounted).prefix(5))
    }

    func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first { $0.id == id }?.name
    }
}
