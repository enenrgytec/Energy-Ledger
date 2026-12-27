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
    /// 空白日期详情的空状态标题；非日历入口为 nil（沿用默认文案）。
    @Published var drilldownEmptyTitle: String?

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

    /// 单击任意一根柱子：只查询该柱子自身 [startDate, endDate) 时间桶内的账单（统一由 ChartPoint 携带），
    /// 顶部总支出 / 总收入 / 净结余与下方列表使用同一个闭区间（末位为 endDate 前 1 毫秒），统一由 FinanceCalculationService 计算。
    /// 2.7.1 对应关系：
    /// - 日统计 24 小时柱 → 只显示该小时（如 12:00:00–12:59:59）的账单；
    /// - 周统计 7 天柱 → 只显示被点击当天的账单（不再打开整周）；
    /// - 月统计自然周柱 → 只显示该周在当月范围内的账单（首尾跨月周已裁切到当月）；
    /// - 年统计 12 个月柱 → 只显示该月账单；
    /// - 自定义 → 该柱子覆盖的区间。
    func select(point: ChartPoint) {
        let calendar = Calendar.current
        let start = point.startDate
        let end = max(start, point.endDate)
        let upper = max(start, end.addingTimeInterval(-0.001))
        let range = start...upper
        drilldownRange = range
        let valid = allTransactions.filter {
            $0.hasAmount && $0.status != .failed && $0.status != .pending
                && $0.transactionDate >= start && $0.transactionDate < end
        }
        drilldownTransactions = valid.sorted { $0.transactionDate > $1.transactionDate }
        drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: allTransactions,
            in: range,
            calendar: calendar
        )
        drilldownTitle = point.drilldownTitle
        drilldownEmptyTitle = nil
    }

    /// 2.8：轻点每日消费日历任意日期 → 打开该自然日完整消费明细。
    /// 使用[startOfDay, 次日startOfDay)本地时区自然日范围，空白日期同样可点并展示 ¥0.00 与空状态。
    func select(day date: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let upper = max(start, end.addingTimeInterval(-0.001))
        let range = start...upper
        drilldownRange = range
        let valid = allTransactions.filter {
            $0.hasAmount && $0.status != .failed && $0.status != .pending
                && $0.transactionDate >= start && $0.transactionDate < end
        }
        drilldownTransactions = valid.sorted { $0.transactionDate > $1.transactionDate }
        drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: allTransactions,
            in: range,
            calendar: calendar
        )
        drilldownTitle = StatisticsService.dayDetailTitle(for: start, calendar: calendar)
        drilldownEmptyTitle = "这一天还没有记账记录"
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
        drilldownEmptyTitle = nil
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
