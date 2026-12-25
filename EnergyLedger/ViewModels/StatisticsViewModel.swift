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
    /// 详情页顶部汇总：与 drilldownTransactions 使用完全相同的日期范围，统一由 FinanceCalculationService 计算
    @Published var drilldownSummary: FinanceRangeSummary?
    @Published var drilldownRange: ClosedRange<Date>?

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

    /// 单击图表某一点：进入对应时间范围的完整账单详情，顶部显示该范围总支出 / 总收入 / 净结余。
    /// 口径：
    /// - 日统计：当天全部账单（00:00 至次日 00:00 前）；
    /// - 周统计：整个自然周（周一至周日）；
    /// - 月统计：整个自然月；
    /// - 年统计：点击某个月的柱子 → 该月全部账单；
    /// - 自定义：该柱子覆盖的区间。
    /// 顶部汇总与下方列表使用同一个 range，统一走 FinanceCalculationService。
    func select(point: ChartPoint) {
        let calendar = Calendar.current
        let range: ClosedRange<Date>
        let title: String
        switch period {
        case .day:
            range = FinanceCalculationService.dayRange(for: anchorDate, calendar: calendar)
            title = LedgerFormatters.yearMonthDay.string(from: anchorDate)
        case .week:
            range = FinanceCalculationService.weekRange(for: anchorDate, calendar: calendar)
            let interval = FinanceCalculationService.weekInterval(for: anchorDate, calendar: calendar)
            let weekEnd = interval.end.addingTimeInterval(-0.001)
            title = "\(LedgerFormatters.yearMonthDay.string(from: interval.start)) - \(LedgerFormatters.monthDay.string(from: weekEnd))"
        case .month:
            range = FinanceCalculationService.monthRange(for: anchorDate, calendar: calendar)
            title = LedgerFormatters.yearMonth.string(from: anchorDate)
        case .year:
            range = FinanceCalculationService.closedRange(
                FinanceCalculationService.monthInterval(for: point.start, calendar: calendar)
            )
            title = LedgerFormatters.yearMonth.string(from: point.start)
        case .custom:
            range = point.start...point.end
            title = point.drilldownTitle
        }
        drilldownRange = range
        let valid = allTransactions.filter {
            $0.hasAmount && $0.status != .failed && $0.status != .pending && range.contains($0.transactionDate)
        }
        drilldownTransactions = valid.sorted { $0.transactionDate > $1.transactionDate }
        drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: allTransactions,
            in: range,
            calendar: calendar
        )
        drilldownTitle = title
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
        let list = merged.values.sorted { $0.transactionDate > $1.transactionDate }
        drilldownTransactions = list
        drilldownRange = currentRange
        drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: list,
            in: Date.distantPast...Date.distantFuture,
            calendar: .current
        )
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
        // 单次遍历生成整月每日支出（替代 31 次「每天扫全部账单」）
        let dailyTotals = FinanceCalculationService.dailyTotals(transactions: allTransactions, calendar: calendar)
        for day in dayRange {
            guard let date = calendar.date(byAdding: .day, value: day - 1, to: first) else { continue }
            let expense = dailyTotals[calendar.startOfDay(for: date)]?.expense ?? 0
            cells.append(DailySpendCell(id: LedgerFormatters.isoDay.string(from: date), date: date, day: day, expense: expense, isInMonth: true))
        }
        return cells
    }
}
