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
    /// 当前选择的参考日期：日/周/月/年统计都围绕该日期按自然周期计算。
    @Published var anchorDate = Calendar.current.startOfDay(for: Date())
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
    private(set) var currentRange: ClosedRange<Date> = Date.distantPast...Date.distantFuture

    var rangeTitle: String {
        StatisticsService.rangeTitle(
            for: period,
            anchor: anchorDate,
            customRange: customRange,
            calendar: .current
        )
    }

    var averageLabel: String {
        switch period {
        case .year: return "月均消费"
        case .day: return "当日支出"
        default: return "平均每日支出"
        }
    }

    private var customRange: ClosedRange<Date>? {
        guard period == .custom else { return nil }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: customStart)
        let end = calendar.startOfDay(for: customEnd)
        guard start <= end else { return nil }
        let upper = calendar.date(byAdding: .day, value: 1, to: end)?.addingTimeInterval(-0.001) ?? end
        return start...max(start, upper)
    }

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let calendar = Calendar.current
        allTransactions = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)

        let range = StatisticsService.range(for: period, anchor: anchorDate, customRange: customRange, calendar: calendar)
        currentRange = range
        points = StatisticsService.chartPoints(
            transactions: allTransactions,
            period: period,
            anchor: anchorDate,
            customRange: customRange,
            calendar: calendar
        )
        summary = StatisticsService.summarize(transactions: allTransactions, categories: categories, in: range, calendar: calendar)
        shares = StatisticsService.summarizeShares(transactions: allTransactions, categories: categories, in: range, calendar: calendar)
        calendarCells = buildCalendarCells(anchor: anchorDate, calendar: calendar)
    }

    /// 上/下一个自然周期（日、周、月、年）。
    func step(by delta: Int) {
        let calendar = Calendar.current
        switch period {
        case .day:
            anchorDate = calendar.date(byAdding: .day, value: delta, to: anchorDate) ?? anchorDate
        case .week:
            anchorDate = calendar.date(byAdding: .day, value: delta * 7, to: anchorDate) ?? anchorDate
        case .month:
            anchorDate = calendar.date(byAdding: .month, value: delta, to: anchorDate) ?? anchorDate
        case .year:
            anchorDate = calendar.date(byAdding: .year, value: delta, to: anchorDate) ?? anchorDate
        case .custom:
            break
        }
        refresh()
    }

    func goToToday() {
        let today = Calendar.current.startOfDay(for: Date())
        anchorDate = today
        if period == .custom {
            customEnd = Date()
        }
        refresh()
    }

    /// 单击图表某一点：按该点真实时间区间筛出账单（日=当天、周=当天、月=当天、年=当月）。
    func select(point: ChartPoint) {
        let valid = allTransactions.filter {
            $0.hasAmount && $0.status != .failed && $0.status != .pending
        }
        let range = point.start...point.end
        drilldownTransactions = valid
            .filter { range.contains($0.transactionDate) }
            .sorted { $0.transactionDate > $1.transactionDate }
        drilldownTitle = point.drilldownTitle
    }

    /// 单击分类饼图/分类行：显示当前周期内该分类账单（含关联退款）。
    func selectCategory(_ share: CategoryShare) {
        let valid = allTransactions.filter {
            $0.hasAmount && $0.status != .failed && $0.status != .pending && currentRange.contains($0.transactionDate)
        }
        let direct = valid.filter { $0.categoryID == share.id }
        let relatedExpenseIDs = Set(direct.filter { $0.type == .expense }.map(\.id))
        let linkedRefunds = valid.filter { tx in
            guard tx.type == .refund, let related = tx.relatedTransactionID else { return false }
            return relatedExpenseIDs.contains(related)
        }
        var merged: [UUID: Transaction] = [:]
        for tx in direct + linkedRefunds { merged[tx.id] = tx }
        drilldownTransactions = merged.values.sorted { $0.transactionDate > $1.transactionDate }
        drilldownTitle = "\(share.name) · \(rangeTitle)"
    }

    private func buildCalendarCells(anchor: Date, calendar: Calendar) -> [DailySpendCell] {
        let interval = FinanceCalculationService.monthInterval(for: anchor, calendar: calendar)
        let first = interval.start
        guard let dayRange = calendar.range(of: .day, in: .month, for: first) else { return [] }
        let weekday = calendar.component(.weekday, from: first)
        // 日历卡片固定以周一为一周起点，与自然周统计保持一致。
        let mondayBasedWeekday = (weekday + 5) % 7
        var cells: [DailySpendCell] = []
        for index in 0..<mondayBasedWeekday {
            cells.append(DailySpendCell(id: "pad-\(index)", date: nil, day: 0, expense: 0, isInMonth: false))
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy-MM-dd"
        for day in dayRange {
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: first) else { continue }
            let expense = StatisticsService.dailyExpense(transactions: allTransactions, day: date, calendar: calendar)
            cells.append(DailySpendCell(id: df.string(from: date), date: date, day: day, expense: expense, isInMonth: true))
        }
        return cells
    }
}
