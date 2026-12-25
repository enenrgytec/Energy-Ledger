import Foundation

enum StatisticsPeriod: String, CaseIterable, Identifiable {
    case day, week, month, year, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        case .custom: return "自定义"
        }
    }
}

struct ChartPoint: Identifiable {
    let id: String
    let label: String
    let expense: Double
    let income: Double
    /// 精确 Decimal 金额（首页柱顶金额标签与测试断言使用，避免 Double 舍入误差）。
    let expenseDecimal: Decimal
    let incomeDecimal: Decimal
    /// 该数据点覆盖的真实时间区间（含首尾毫秒），用于单击图表后精确筛选账单。
    let start: Date
    let end: Date
    /// 点击该数据点后账单明细页的标题（日=当天、周=当天、月=当天、年=当月）。
    let drilldownTitle: String

    /// 柱子上方金额标签，始终显示两位小数（无消费日期为 ¥0.00）。
    var expenseLabel: String { MoneyFormatter.string(expenseDecimal) }
}

struct CategoryShare: Identifiable {
    let id: UUID
    let name: String
    let icon: String
    let color: String
    let amount: Decimal
    let ratio: Double
}

struct StatisticsSummary {
    let totalExpense: Decimal
    let totalIncome: Decimal
    let net: Decimal
    let refundTotal: Decimal
    let topCategory: CategoryShare?
    let maxSingleExpense: Transaction?
    let averageDailyExpense: Decimal
    let averageMonthlyExpense: Decimal
    let transactionCount: Int
    let topMerchants: [FinanceMerchantStat]
    let topExpenseCategoryCount: Int
}

/// 统计门面：金额与日期区间全部委托给 FinanceCalculationService，不再维护第二套计算逻辑。
/// 日 = 当天；周 = 自然周（周一至周日）；月 = 自然月；年 = 自然年。
enum StatisticsService {
    private static let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    static func isCounted(_ transaction: Transaction) -> Bool {
        FinanceCalculationService.isCounted(transaction)
    }

    static func summarize(transactions: [Transaction], categories: [Category], in range: ClosedRange<Date>, calendar: Calendar = .current) -> StatisticsSummary {
        let finance = FinanceCalculationService.summary(transactions: transactions, categories: categories, in: range, calendar: calendar)
        let shares = finance.categoryStats.map {
            CategoryShare(id: $0.id, name: $0.name, icon: $0.icon, color: $0.color, amount: $0.amount, ratio: $0.ratio)
        }
        return StatisticsSummary(
            totalExpense: finance.totalExpense,
            totalIncome: finance.totalIncome,
            net: finance.net,
            refundTotal: finance.refundTotal,
            topCategory: shares.first,
            maxSingleExpense: finance.maxSingleExpense,
            averageDailyExpense: finance.averageDailyExpense,
            averageMonthlyExpense: finance.averageMonthlyExpense,
            transactionCount: finance.transactionCount,
            topMerchants: finance.topMerchants,
            topExpenseCategoryCount: finance.topExpenseCategoryCount
        )
    }

    static func summarizeShares(transactions: [Transaction], categories: [Category], in range: ClosedRange<Date>, calendar: Calendar = .current) -> [CategoryShare] {
        let finance = FinanceCalculationService.summary(transactions: transactions, categories: categories, in: range, calendar: calendar)
        return finance.categoryStats.map {
            CategoryShare(id: $0.id, name: $0.name, icon: $0.icon, color: $0.color, amount: $0.amount, ratio: $0.ratio)
        }
    }

    // MARK: - 统计区间（自然日/自然周/自然月/自然年）

    /// 返回所选周期与参考日期对应的自然统计区间（闭区间，末位为结束时刻前 1 毫秒）。
    static func range(
        for period: StatisticsPeriod,
        anchor: Date = Date(),
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> ClosedRange<Date> {
        switch period {
        case .day:
            return FinanceCalculationService.closedRange(FinanceCalculationService.dayInterval(for: anchor, calendar: calendar))
        case .week:
            return FinanceCalculationService.closedRange(FinanceCalculationService.weekInterval(for: anchor, calendar: calendar))
        case .month:
            return FinanceCalculationService.closedRange(FinanceCalculationService.monthInterval(for: anchor, calendar: calendar))
        case .year:
            return FinanceCalculationService.closedRange(FinanceCalculationService.yearInterval(for: anchor, calendar: calendar))
        case .custom:
            if let customRange, customRange.lowerBound <= customRange.upperBound {
                return customRange
            }
            return FinanceCalculationService.closedRange(FinanceCalculationService.dayInterval(for: anchor, calendar: calendar))
        }
    }

    /// 兼容旧调用：end 作为参考日期。
    static func range(for period: StatisticsPeriod, end: Date = Date(), customRange: ClosedRange<Date>? = nil, calendar: Calendar = .current) -> ClosedRange<Date> {
        range(for: period, anchor: end, customRange: customRange, calendar: calendar)
    }

    static func rangeTitle(for period: StatisticsPeriod, anchor: Date = Date(), customRange: ClosedRange<Date>? = nil, calendar: Calendar = .current) -> String {
        switch period {
        case .day:
            return "\(yearMonthDay(anchor, calendar: calendar))"
        case .week:
            let interval = FinanceCalculationService.weekInterval(for: anchor, calendar: calendar)
            let start = interval.start
            let end = interval.end.addingTimeInterval(-0.001)
            return "\(monthDay(start, calendar: calendar)) - \(monthDay(end, calendar: calendar))"
        case .month:
            let comps = calendar.dateComponents([.year, .month], from: anchor)
            return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
        case .year:
            return "\(calendar.component(.year, from: anchor))年"
        case .custom:
            if let customRange {
                return "\(monthDay(customRange.lowerBound, calendar: calendar)) - \(monthDay(customRange.upperBound, calendar: calendar))"
            }
            return yearMonthDay(anchor, calendar: calendar)
        }
    }

    // MARK: - 首页近 7 日趋势

    /// 近 7 日消费趋势：始终先生成「今天 + 前 6 个自然日」的 7 个完整日期点，再把真实账单匹配到对应日期。
    /// - 无论数据库有无账单都返回恰好 7 个点（顺序固定从最早一天到今天），无消费日期 expense = 0，不省略；
    /// - 金额口径与统计页/账单一致：FinanceCalculationService.isCounted（排除收入、转账、不计收支、失败/待付款；
    ///   退款冲减当日支出且不减为负）；
    /// - 区间用 Calendar 逐日推算，跨月/跨年/闰年正确，不使用滚动 168 小时或字符串比较。
    static func sevenDayPoints(
        transactions: [Transaction],
        endingOn end: Date = Date(),
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        let counted = transactions.filter(isCounted)
        let interval = FinanceCalculationService.sevenDayInterval(endingOn: end, calendar: calendar)
        return (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let title = "\(yearMonthDay(day, calendar: calendar)) 账单"
            return point(
                for: day..<max(day, next),
                label: "\(calendar.component(.month, from: day))/\(calendar.component(.day, from: day))",
                id: "t-\(isoDay(day, calendar: calendar))",
                drilldownTitle: title,
                counted: counted
            )
        }
    }

    // MARK: - 图表数据点

    static func chartPoints(
        transactions: [Transaction],
        period: StatisticsPeriod,
        end: Date = Date(),
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        chartPoints(transactions: transactions, period: period, anchor: end, customRange: customRange, calendar: calendar)
    }

    static func chartPoints(
        transactions: [Transaction],
        period: StatisticsPeriod,
        anchor: Date,
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        let counted = transactions.filter(isCounted)

        switch period {
        case .day:
            let interval = FinanceCalculationService.dayInterval(for: anchor, calendar: calendar)
            let title = "\(yearMonthDay(interval.start, calendar: calendar)) 账单"
            return [point(for: interval.start..<interval.end, label: monthDay(interval.start, calendar: calendar), id: "d-\(isoDay(interval.start, calendar: calendar))", drilldownTitle: title, counted: counted)]

        case .week:
            let interval = FinanceCalculationService.weekInterval(for: anchor, calendar: calendar)
            return (0..<7).map { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                let title = "\(monthDay(day, calendar: calendar)) 账单"
                return point(
                    for: day..<next,
                    label: weekdayNames[offset],
                    id: "w-\(isoDay(day, calendar: calendar))",
                    drilldownTitle: title,
                    counted: counted
                )
            }

        case .month:
            let interval = FinanceCalculationService.monthInterval(for: anchor, calendar: calendar)
            let dayCount = calendar.range(of: .day, in: .month, for: interval.start)?.count ?? 30
            return (0..<dayCount).map { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                let dayNumber = calendar.component(.day, from: day)
                let title = "\(monthDay(day, calendar: calendar)) 账单"
                return point(for: day..<next, label: "\(dayNumber)", id: "m-\(isoDay(day, calendar: calendar))", drilldownTitle: title, counted: counted)
            }

        case .year:
            let interval = FinanceCalculationService.yearInterval(for: anchor, calendar: calendar)
            let year = calendar.component(.year, from: interval.start)
            return (0..<12).map { offset in
                let monthStart = calendar.date(byAdding: .month, value: offset, to: interval.start) ?? interval.start
                let next = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
                let month = calendar.component(.month, from: monthStart)
                let title = "\(year)年\(month)月 账单"
                return point(for: monthStart..<next, label: "\(month)月", id: "y-\(year)-\(month)", drilldownTitle: title, counted: counted)
            }

        case .custom:
            let range = self.range(for: .custom, anchor: anchor, customRange: customRange, calendar: calendar)
            let days = FinanceCalculationService.inclusiveDayCount(in: range, calendar: calendar)
            let bucketDays = max(1, Int(ceil(Double(days) / 12.0)))
            var result: [ChartPoint] = []
            var cursor = calendar.startOfDay(for: range.lowerBound)
            var index = 0
            while cursor <= range.upperBound, index < 24 {
                guard let next = calendar.date(byAdding: .day, value: bucketDays, to: cursor) else { break }
                let bucketUpper = min(next.addingTimeInterval(-0.001), range.upperBound)
                let title = "\(monthDay(cursor, calendar: calendar)) - \(monthDay(bucketUpper, calendar: calendar)) 账单"
                result.append(point(for: cursor..<next, label: monthDay(cursor, calendar: calendar), id: "c-\(index)", drilldownTitle: title, counted: counted))
                cursor = next
                index += 1
            }
            return result
        }
    }

    private static func point(for range: Range<Date>, label: String, id: String, drilldownTitle: String, counted: [Transaction]) -> ChartPoint {
        // 统一走 FinanceCalculationService：支出减退款（单点不小于 0）+ 仅收入，与日汇总/统计详情完全一致
        let upper = max(range.lowerBound, range.upperBound.addingTimeInterval(-0.001))
        let summary = FinanceCalculationService.calculateRangeSummary(
            transactions: counted,
            in: range.lowerBound...upper
        )
        let expense = summary.totalExpense
        let income = summary.totalIncome
        return ChartPoint(
            id: id,
            label: label,
            expense: NSDecimalNumber(decimal: expense).doubleValue,
            income: NSDecimalNumber(decimal: income).doubleValue,
            expenseDecimal: expense,
            incomeDecimal: income,
            start: range.lowerBound,
            end: range.upperBound.addingTimeInterval(-0.001),
            drilldownTitle: drilldownTitle
        )
    }

    // MARK: - 文本辅助

    private static func isoDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func monthDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    private static func yearMonthDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    /// 某个自然日的有效支出（用于消费日历）。
    static func dailyExpense(transactions: [Transaction], day: Date, calendar: Calendar = .current) -> Decimal {
        FinanceCalculationService.expenseNet(in: FinanceCalculationService.dayRange(for: day, calendar: calendar), transactions: transactions)
    }

    static func monthRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        FinanceCalculationService.monthRange(for: date, calendar: calendar)
    }

    static func dayRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        FinanceCalculationService.dayRange(for: date, calendar: calendar)
    }
}
