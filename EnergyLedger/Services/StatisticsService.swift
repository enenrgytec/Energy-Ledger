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

/// 统一统计图表的桶类型（2.7.1）：小时 / 天 / 周 / 月 / 自定义区间。
enum StatisticsChartPeriodType: String, Sendable {
    case hour, day, week, month, custom
}

/// 所有柱状图统一使用的数据模型（首页近 7 日趋势 + 统计页 日/周/月/年/自定义）。
/// 柱顶金额标签、顶部汇总、点击后的详情账单列表全部读取同一个 startDate..<endDate 与同一份 Decimal 金额。
struct ChartPoint: Identifiable, Equatable {
    let id: String
    /// 桶类型：小时（日统计的 24 根柱）/ 天（周统计的 7 根柱、首页 7 日柱）/ 周（月统计的自然周柱）/ 月（年统计的 12 根柱）
    let periodType: StatisticsChartPeriodType
    /// 横轴显示标签（00时 / 周一 / 第1周 / 1月 / 12/24）
    let label: String
    /// 绘图用金额（由 Decimal 转换，仅用于 Swift Charts 的 Double 坐标；累计与展示金额一律用 expenseDecimal / incomeDecimal）
    let expense: Double
    let income: Double
    /// 精确 Decimal 金额（柱顶金额标签、顶部汇总、测试断言使用，避免 Double 舍入误差）
    let expenseDecimal: Decimal
    let incomeDecimal: Decimal
    /// 该数据点覆盖的时间范围：[startDate, endDate)
    let startDate: Date
    let endDate: Date
    /// 该时间桶内的有效交易笔数（isCounted 口径，与汇总一致）
    let transactionCount: Int
    /// 点击该数据点后账单明细页的标题（小时=该小时、天=当天、周=该周（裁切在当月内）、月=该月）
    let drilldownTitle: String

    var displayLabel: String { label }
    /// 该时间桶的净结余（收入 - 支出）
    var netBalance: Decimal { incomeDecimal - expenseDecimal }
    /// 兼容闭区间用法：末位为 endDate 前 1 毫秒
    var start: Date { startDate }
    var end: Date { max(startDate, endDate.addingTimeInterval(-0.001)) }
    /// 与 `FinanceCalculationService.calculateRangeSummary(in:)` 相同的闭区间
    var range: ClosedRange<Date> { start...end }

    /// 柱子上方支出金额标签，始终显示两位小数（无消费为 ¥0.00）
    var expenseLabel: String { MoneyFormatter.string(expenseDecimal) }
    /// 柱子上方收入金额标签，始终显示两位小数（无收入为 ¥0.00）
    var incomeLabel: String { MoneyFormatter.string(incomeDecimal) }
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

/// 统计门面：金额、时间桶与日期区间全部委托给 FinanceCalculationService，不再维护第二套计算逻辑。
/// 2.7.1 统一粒度：
/// - 日统计 = 当天 24 个小时桶（00时…23时）；点击某小时只看该小时账单；
/// - 周统计 = 自然周 7 天（周一…周日）；点击某天只看当天账单（不再打开整周）；
/// - 月统计 = 当月自然周（第1周…第5周，首尾跨月周裁切到当月）；点击某周只看该周在当月内的账单；
/// - 年统计 = 12 个月（1月…12月）；点击某月只看该月账单。
enum StatisticsService {
    private static let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    /// Calendar.component(.weekday)：1 = 星期日 … 7 = 星期六
    private static let fullWeekdayNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]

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
                periodType: .day,
                label: "\(calendar.component(.month, from: day))/\(calendar.component(.day, from: day))",
                id: "t-\(isoDay(day, calendar: calendar))",
                drilldownTitle: title,
                counted: counted
            )
        }
    }

    // MARK: - 图表数据点（2.7.1 统一粒度）

    static func chartPoints(
        transactions: [Transaction],
        period: StatisticsPeriod,
        end: Date = Date(),
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        chartPoints(transactions: transactions, period: period, anchor: end, customRange: customRange, calendar: calendar)
    }

    /// 日 = 24 个小时点；周 = 7 天（周一…周日）；月 = 当月自然周（裁切到当月）；年 = 12 个月；自定义 = 按日分桶。
    static func chartPoints(
        transactions: [Transaction],
        period: StatisticsPeriod,
        anchor: Date,
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        switch period {
        case .day:
            let interval = FinanceCalculationService.dayInterval(for: anchor, calendar: calendar)
            let buckets = FinanceCalculationService.hourlySummaries(transactions: transactions, for: interval.start, calendar: calendar)
            let dayText = yearMonthDay(interval.start, calendar: calendar)
            return buckets.enumerated().map { index, bucket in
                let hour = String(format: "%02d", index)
                return point(
                    bucket,
                    periodType: .hour,
                    label: "\(hour)时",
                    id: "h-\(isoDay(interval.start, calendar: calendar))-\(hour)",
                    drilldownTitle: "\(dayText) \(hour):00–\(hour):59"
                )
            }

        case .week:
            let interval = FinanceCalculationService.weekInterval(for: anchor, calendar: calendar)
            let buckets = FinanceCalculationService.dailySummaries(transactions: transactions, in: interval, calendar: calendar)
            return buckets.enumerated().map { index, bucket in
                let weekday = fullWeekdayName(bucket.startDate, calendar: calendar)
                return point(
                    bucket,
                    periodType: .day,
                    label: weekdayNames[index % weekdayNames.count],
                    id: "w-\(isoDay(bucket.startDate, calendar: calendar))",
                    drilldownTitle: "\(yearMonthDay(bucket.startDate, calendar: calendar))（\(weekday)）"
                )
            }

        case .month:
            let interval = FinanceCalculationService.monthInterval(for: anchor, calendar: calendar)
            let buckets = FinanceCalculationService.weeklySummariesInMonth(transactions: transactions, for: interval.start, calendar: calendar)
            let monthText = yearMonth(interval.start, calendar: calendar)
            return buckets.enumerated().map { index, bucket in
                let label = "第\(index + 1)周"
                let lastDay = bucket.endDate.addingTimeInterval(-0.001)
                return point(
                    bucket,
                    periodType: .week,
                    label: label,
                    id: "m-\(isoDay(interval.start, calendar: calendar))-w\(index + 1)",
                    drilldownTitle: "\(monthText) \(label)（\(monthDay(bucket.startDate, calendar: calendar)) - \(monthDay(lastDay, calendar: calendar))）"
                )
            }

        case .year:
            let interval = FinanceCalculationService.yearInterval(for: anchor, calendar: calendar)
            let year = calendar.component(.year, from: interval.start)
            let buckets = FinanceCalculationService.monthlySummaries(transactions: transactions, for: interval.start, calendar: calendar)
            return buckets.enumerated().map { index, bucket in
                let month = index + 1
                return point(
                    bucket,
                    periodType: .month,
                    label: "\(month)月",
                    id: "y-\(year)-\(month)",
                    drilldownTitle: "\(year)年\(month)月"
                )
            }

        case .custom:
            let range = self.range(for: .custom, anchor: anchor, customRange: customRange, calendar: calendar)
            let counted = transactions.filter(isCounted)
            let days = FinanceCalculationService.inclusiveDayCount(in: range, calendar: calendar)
            let bucketDays = max(1, Int(ceil(Double(days) / 12.0)))
            var result: [ChartPoint] = []
            var cursor = calendar.startOfDay(for: range.lowerBound)
            var index = 0
            while cursor <= range.upperBound, index < 24 {
                guard let next = calendar.date(byAdding: .day, value: bucketDays, to: cursor) else { break }
                let bucketUpper = min(next.addingTimeInterval(-0.001), range.upperBound)
                let title = "\(monthDay(cursor, calendar: calendar)) - \(monthDay(bucketUpper, calendar: calendar)) 账单"
                result.append(point(
                    for: cursor..<next,
                    periodType: .custom,
                    label: monthDay(cursor, calendar: calendar),
                    id: "c-\(index)",
                    drilldownTitle: title,
                    counted: counted
                ))
                cursor = next
                index += 1
            }
            return result
        }
    }

    /// 由 FinanceCalculationService 的时间桶直接生成图表点（金额、笔数与统一财务口径完全一致）。
    private static func point(
        _ bucket: FinanceCalculationService.BucketSummary,
        periodType: StatisticsChartPeriodType,
        label: String,
        id: String,
        drilldownTitle: String
    ) -> ChartPoint {
        ChartPoint(
            id: id,
            periodType: periodType,
            label: label,
            expense: NSDecimalNumber(decimal: bucket.totalExpense).doubleValue,
            income: NSDecimalNumber(decimal: bucket.totalIncome).doubleValue,
            expenseDecimal: bucket.totalExpense,
            incomeDecimal: bucket.totalIncome,
            startDate: bucket.startDate,
            endDate: bucket.endDate,
            transactionCount: bucket.transactionCount,
            drilldownTitle: drilldownTitle
        )
    }

    private static func point(
        for range: Range<Date>,
        periodType: StatisticsChartPeriodType,
        label: String,
        id: String,
        drilldownTitle: String,
        counted: [Transaction]
    ) -> ChartPoint {
        // 统一走 FinanceCalculationService：支出减退款（单点不小于 0）+ 仅收入，与日汇总/统计详情完全一致
        let upper = max(range.lowerBound, range.upperBound.addingTimeInterval(-0.001))
        let summary = FinanceCalculationService.calculateRangeSummary(
            transactions: counted,
            in: range.lowerBound...upper
        )
        return ChartPoint(
            id: id,
            periodType: periodType,
            label: label,
            expense: NSDecimalNumber(decimal: summary.totalExpense).doubleValue,
            income: NSDecimalNumber(decimal: summary.totalIncome).doubleValue,
            expenseDecimal: summary.totalExpense,
            incomeDecimal: summary.totalIncome,
            startDate: range.lowerBound,
            endDate: range.upperBound,
            transactionCount: summary.transactionCount,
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

    private static func yearMonth(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return "\(c.year ?? 0)年\(c.month ?? 0)月"
    }

    private static func fullWeekdayName(_ date: Date, calendar: Calendar) -> String {
        let weekday = calendar.component(.weekday, from: date)
        let index = min(max(weekday - 1, 0), fullWeekdayNames.count - 1)
        return fullWeekdayNames[index]
    }

    /// 每日消费日历详情标题：「2026年12月25日 星期五」。
    static func dayDetailTitle(for date: Date, calendar: Calendar = .current) -> String {
        "\(yearMonthDay(date, calendar: calendar)) \(fullWeekdayName(date, calendar: calendar))"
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
