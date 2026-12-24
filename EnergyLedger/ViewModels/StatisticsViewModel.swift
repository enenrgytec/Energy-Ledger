import Foundation
import SwiftData
import SwiftUI

@MainActor
final class StatisticsViewModel: ObservableObject {
    @Published var period: StatisticsPeriod = .week
    @Published var points: [ChartPoint] = []
    @Published var summary: StatisticsSummary?
    @Published var shares: [CategoryShare] = []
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
        points = StatisticsService.chartPoints(transactions: all, period: period)
        let range = currentRange()
        let result = StatisticsService.summarize(transactions: all, categories: categories, in: range)
        summary = result
        shares = StatisticsService.summarizeShares(transactions: all, categories: categories, in: range)
    }

    private func currentRange() -> ClosedRange<Date> {
        let calendar = Calendar.current
        let end = Date()
        switch period {
        case .day:
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: end) ?? end)
            return start...end
        case .week:
            let start = calendar.date(byAdding: .weekOfYear, value: -7, to: end) ?? end
            return start...end
        case .month:
            let start = calendar.date(byAdding: .month, value: -5, to: end) ?? end
            return start...end
        case .year:
            let start = calendar.date(byAdding: .year, value: -4, to: end) ?? end
            return start...end
        }
    }
}
