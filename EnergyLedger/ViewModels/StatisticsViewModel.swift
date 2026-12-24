import Foundation
import SwiftData
import SwiftUI

struct DailySpendCell: Identifiable {
    let id: String
    let date: Date?
    let day: Int
    let expense: Decimal
    let isInMonth: Bool
}

@MainActor
final class StatisticsViewModel: ObservableObject {
    @Published var period: StatisticsPeriod = .month
    @Published var customStart = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published var customEnd = Date()
    @Published var points: [ChartPoint] = []
    @Published var summary: StatisticsSummary?
    @Published var shares: [CategoryShare] = []
    @Published var categories: [Category] = []
    @Published var calendarCells: [DailySpendCell] = []
    @Published var drilldownTransactions: [Transaction] = []
    @Published var drilldownTitle: String = ""

    private var context: ModelContext?
    private var allTransactions: [Transaction] = []

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        allTransactions = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)
        let customRange: ClosedRange<Date>? = period == .custom
            ? (Calendar.current.startOfDay(for: customStart)...Calendar.current.startOfDay(for: customEnd).addingTimeInterval(86400 - 0.001))
            : nil
        let range = StatisticsService.range(for: period, end: Date(), customRange: customRange)
        points = StatisticsService.chartPoints(transactions: allTransactions, period: period, end: Date(), customRange: customRange)
        summary = StatisticsService.summarize(transactions: allTransactions, categories: categories, in: range)
        shares = StatisticsService.summarizeShares(transactions: allTransactions, categories: categories, in: range)
        calendarCells = buildCalendarCells(now: Date(), calendar: .current)
    }

    /// 点击图表某一点后，筛出该点对应的真实账单。
    func select(point: ChartPoint) {
        let calendar = Calendar.current
        let counted = allTransactions.filter { FinanceCalculationService.isCounted($0) }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        switch period {
        case .day:
            df.dateFormat = "M/d"
            drilldownTransactions = counted.filter { df.string(from: $0.transactionDate) == point.label }
                .sorted { $0.transactionDate > $1.transactionDate }
            drilldownTitle = "\(point.label) 账单"
        case .week, .custom:
            let range = StatisticsService.range(for: period, end: Date(), customRange: customRange ?? nil)
            drilldownTransactions = counted.filter { range.contains($0.transactionDate) }
                .sorted { $0.transactionDate > $1.transactionDate }
            drilldownTitle = "\(points.first?.label ?? "") 起账单"
        case .month:
            df.dateFormat = "M月"
            drilldownTransactions = counted.filter { df.string(from: $0.transactionDate) == point.label }
                .sorted { $0.transactionDate > $1.transactionDate }
            drilldownTitle = "\(point.label)账单"
        case .year:
            df.dateFormat = "yyyy"
            drilldownTransactions = counted.filter { df.string(from: $0.transactionDate) == point.label }
                .sorted { $0.transactionDate > $1.transactionDate }
            drilldownTitle = "\(point.label) 年账单"
        }
    }

    private func buildCalendarCells(now: Date, calendar: Calendar) -> [DailySpendCell] {
        let comps = calendar.dateComponents([.year, .month], from: now)
        guard let first = calendar.date(from: comps),
              let range = calendar.range(of: .day, in: .month, for: first) else { return [] }
        let weekday = calendar.component(.weekday, from: first)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var cells: [DailySpendCell] = []
        for index in 0..<leading {
            cells.append(DailySpendCell(id: "pad-\(index)", date: nil, day: 0, expense: 0, isInMonth: false))
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy-MM-dd"
        for day in range {
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: first) else { continue }
            let expense = StatisticsService.dailyExpense(transactions: allTransactions, day: date, calendar: calendar)
            cells.append(DailySpendCell(id: df.string(from: date), date: date, day: day, expense: expense, isInMonth: true))
        }
        return cells
    }
}
