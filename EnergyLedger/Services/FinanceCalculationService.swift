import Foundation

enum BudgetHealth: String, Sendable {
    case normal
    case warning
    case usedUp
    case over

    var displayName: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "即将超支"
        case .usedUp: return "预算用完"
        case .over: return "已超支"
        }
    }
}

struct FinanceCategoryStat: Identifiable, Sendable {
    let id: UUID
    let name: String
    let icon: String
    let color: String
    let amount: Decimal
    let ratio: Double
    let count: Int
}

struct FinanceMerchantStat: Identifiable, Sendable {
    let id: String
    let name: String
    let amount: Decimal
    let count: Int
}

struct FinanceSummary {
    let totalExpense: Decimal
    let totalIncome: Decimal
    let net: Decimal
    let refundTotal: Decimal
    let transactionCount: Int
    let averageDailyExpense: Decimal
    /// 年统计使用的月均消费（区间覆盖的月份数，年区间为 12）。
    let averageMonthlyExpense: Decimal
    let maxSingleExpense: Transaction?
    let topCategory: FinanceCategoryStat?
    let categoryStats: [FinanceCategoryStat]
    let topMerchants: [FinanceMerchantStat]
    let topExpenseCategoryCount: Int
}

struct MonthlyBudgetSnapshot: Identifiable, Sendable {
    let id: String
    let year: Int
    let month: Int
    let totalBudget: Decimal
    let hasBudget: Bool
    let isDefaultBudget: Bool
    let spent: Decimal
    let remaining: Decimal
    let usageRatio: Double
    let dailyBaseBudget: Decimal
    let todaySpent: Decimal
    let todayRemaining: Decimal
    let remainingDaysIncludingToday: Int
    let remainingDailySuggested: Decimal
    let projectedMonthEnd: Decimal
    let daysInMonth: Int
    let dayOfMonth: Int
    let status: BudgetHealth
    let overAmount: Decimal
    let warningThreshold: Double
    let transactionCount: Int

    /// 首页/预算页的统一状态文案
    var statusText: String {
        guard hasBudget else { return "尚未设置本月预算" }
        switch status {
        case .normal: return "本月预算使用正常"
        case .warning: return "注意，本月预算即将用完"
        case .usedUp: return "本月预算已用完"
        case .over: return "本月已超支 \(MoneyFormatter.string(overAmount))"
        }
    }
}

struct CategoryBudgetSnapshot: Identifiable, Sendable {
    let id: UUID
    let categoryID: UUID
    let name: String
    let icon: String
    let color: String
    let budgetAmount: Decimal
    let spent: Decimal
    let remaining: Decimal
    let usageRatio: Double
    let status: BudgetHealth
    let overAmount: Decimal
}

/// 某一天的有效收支合计（统一财务口径：退款冲减支出、转账/未知方向/不计收支/失败/待付款排除）。
struct DailyFinanceTotals: Equatable, Sendable {
    var expense: Decimal = 0
    var income: Decimal = 0
}

/// 任意时间范围（日/周/月/年/统计详情）的有效收支汇总，统一由 FinanceCalculationService 产出。
struct FinanceRangeSummary: Equatable, Sendable {
    let totalExpense: Decimal
    let totalIncome: Decimal
    let net: Decimal
    let refundTotal: Decimal
    let transactionCount: Int
    let start: Date
    let end: Date
}

/// 近 N 个自然日的每日支出/收入（金额保持 Decimal，供首页柱状图金额标签使用）。
struct FinanceDailyExpense: Identifiable, Equatable, Sendable {
    let id: String
    let date: Date
    let start: Date
    let end: Date
    let label: String
    let expense: Decimal
    let income: Decimal
}

/// 全应用唯一的财务计算出口：首页、预算、统计、账单筛选、超支提醒全部调用这里，避免口径不一致。
/// 口径：
/// - 仅统计 hasAmount == true、方向不为 unknown、状态不为 failed/pending 的账单。
/// - 支出 = 支出金额 - 退款金额（退款不计入收入，避免重复计算）。
/// - 收入只统计 income；转账不影响收支。
/// - 金额全程 Decimal，Double 仅用于进度条/图表比例。
enum FinanceCalculationService {
    // MARK: - 基础口径

    static func isCounted(_ transaction: Transaction) -> Bool {
        transaction.isCountedForFinance
    }

    static func counted(_ transactions: [Transaction]) -> [Transaction] {
        transactions.filter(isCounted)
    }

    /// 计入预算的账单：独立于「计入收支」的 includeInBudget 开关（表格中「计入预算=否」的消费不计入预算进度）。
    static func isBudgetCounted(_ transaction: Transaction) -> Bool {
        transaction.isCountedForBudget
    }

    /// 有效支出净额：支出 - 退款（不小于 0）。
    static func expenseNet(in range: ClosedRange<Date>, transactions: [Transaction]) -> Decimal {
        var total: Decimal = 0
        for tx in transactions where isCounted(tx) && range.contains(tx.transactionDate) {
            switch tx.type {
            case .expense: total += tx.amount
            case .refund: total -= tx.amount
            default: break
            }
        }
        return max(0, total)
    }

    /// 预算口径支出净额：仅统计 includeInBudget != false 的账单。
    static func budgetExpenseNet(in range: ClosedRange<Date>, transactions: [Transaction]) -> Decimal {
        var total: Decimal = 0
        for tx in transactions where isBudgetCounted(tx) && range.contains(tx.transactionDate) {
            switch tx.type {
            case .expense: total += tx.amount
            case .refund: total -= tx.amount
            default: break
            }
        }
        return max(0, total)
    }

    static func incomeTotal(in range: ClosedRange<Date>, transactions: [Transaction]) -> Decimal {
        var total: Decimal = 0
        for tx in transactions where isCounted(tx) && range.contains(tx.transactionDate) && tx.type == .income {
            total += tx.amount
        }
        return total
    }

    static func refundTotal(in range: ClosedRange<Date>, transactions: [Transaction]) -> Decimal {
        var total: Decimal = 0
        for tx in transactions where isCounted(tx) && range.contains(tx.transactionDate) && tx.type == .refund {
            total += tx.amount
        }
        return total
    }

    static func ratio(_ value: Decimal, over total: Decimal) -> Double {
        guard total > 0 else { return 0 }
        return max(0, NSDecimalNumber(decimal: value / total).doubleValue)
    }

    static func roundCurrency(_ value: Decimal) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, 2, .plain)
        return result
    }

    // MARK: - 区间与日历（统一 Calendar + 本地时区，半开区间 [start, end)）

    /// 自然日：[当天 00:00:00, 次日 00:00:00)
    static func dayInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    /// 近 N 个自然日（含 date 当天）：[最早一天 00:00, 次日 00:00)，按 Calendar 本地时区逐日推算，
    /// 不使用「最近 N×24 小时」，跨月/跨年/闰年均由 Calendar 处理。
    static func trailingDayInterval(endingOn date: Date = Date(), days: Int = 7, calendar: Calendar = .current) -> DateInterval {
        let count = max(1, days)
        let todayStart = calendar.startOfDay(for: date)
        let start = calendar.date(byAdding: .day, value: -(count - 1), to: todayStart) ?? todayStart
        let end = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        return DateInterval(start: start, end: end)
    }

    /// 首页「近 7 日消费趋势」统一区间：含今天在内的 7 个自然日 [今天-6 天 00:00, 明天 00:00)。
    static func sevenDayInterval(endingOn date: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        trailingDayInterval(endingOn: date, days: 7, calendar: calendar)
    }

    /// 自然周：周一 00:00:00 至下周一 00:00:00，不依赖系统区域设置的 firstWeekday。
    static func weekInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay) // 1=周日, 2=周一, ... 7=周六
        let daysFromMonday = (weekday + 5) % 7
        let start = calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// 自然月：[当月 1 日 00:00:00, 下月 1 日 00:00:00)
    static func monthInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: comps) ?? calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// 自然年：[当年 1 月 1 日 00:00:00, 次年 1 月 1 日 00:00:00)
    static func yearInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        let year = calendar.component(.year, from: date)
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = 1
        comps.day = 1
        let start = calendar.date(from: comps) ?? calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .year, value: 1, to: start) ?? start.addingTimeInterval(365 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// 将半开区间转为财务汇总使用的闭区间：upperBound = 结束时刻前 1 毫秒，严格排除次日/下月/次年 00:00:00。
    static func closedRange(_ interval: DateInterval) -> ClosedRange<Date> {
        let upper = max(interval.start, interval.end.addingTimeInterval(-0.001))
        return interval.start...upper
    }

    static func monthRange(year: Int, month: Int, calendar: Calendar = .current) -> ClosedRange<Date> {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = 1
        let start = calendar.date(from: comps) ?? calendar.startOfDay(for: Date())
        return closedRange(monthInterval(for: start, calendar: calendar))
    }

    static func monthRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        closedRange(monthInterval(for: date, calendar: calendar))
    }

    static func dayRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        closedRange(dayInterval(for: date, calendar: calendar))
    }

    static func weekRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        closedRange(weekInterval(for: date, calendar: calendar))
    }

    static func yearRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        closedRange(yearInterval(for: date, calendar: calendar))
    }

    static func daysInMonth(year: Int, month: Int, calendar: Calendar = .current) -> Int {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let date = calendar.date(from: comps),
              let range = calendar.range(of: .day, in: .month, for: date) else { return 30 }
        return range.count
    }

    // MARK: - 统一汇总 API（2.7：首页 / 账单 / 统计 / 预算共用）

    /// 单次遍历计算任意闭区间的有效收入/支出/净结余/退款/有效笔数。
    static func calculateRangeSummary(
        transactions: [Transaction],
        in range: ClosedRange<Date>
    ) -> FinanceRangeSummary {
        var expense: Decimal = 0
        var income: Decimal = 0
        var refund: Decimal = 0
        var count = 0
        for tx in transactions where isCounted(tx) && range.contains(tx.transactionDate) {
            count += 1
            switch tx.type {
            case .expense:
                expense += tx.amount
            case .refund:
                expense -= tx.amount
                refund += tx.amount
            case .income:
                income += tx.amount
            default:
                break
            }
        }
        let netExpense = max(0, expense)
        return FinanceRangeSummary(
            totalExpense: netExpense,
            totalIncome: income,
            net: income - netExpense,
            refundTotal: refund,
            transactionCount: count,
            start: range.lowerBound,
            end: range.upperBound
        )
    }

    static func calculateDailySummary(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> FinanceRangeSummary {
        calculateRangeSummary(transactions: transactions, in: dayRange(for: date, calendar: calendar))
    }

    static func calculateWeeklySummary(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> FinanceRangeSummary {
        calculateRangeSummary(transactions: transactions, in: weekRange(for: date, calendar: calendar))
    }

    static func calculateMonthlySummary(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> FinanceRangeSummary {
        calculateRangeSummary(transactions: transactions, in: monthRange(for: date, calendar: calendar))
    }

    static func calculateYearlySummary(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> FinanceRangeSummary {
        calculateRangeSummary(transactions: transactions, in: yearRange(for: date, calendar: calendar))
    }

    /// 统计页面点击图表后的详情：顶部汇总必须与下方账单列表使用完全相同的日期范围。
    static func calculateStatisticsRangeSummary(
        transactions: [Transaction],
        in range: ClosedRange<Date>,
        calendar: Calendar = .current
    ) -> FinanceRangeSummary {
        _ = calendar
        return calculateRangeSummary(transactions: transactions, in: range)
    }

    /// 近 N 个自然日（默认 7 天，含 end 当天）的每日支出/收入，始终返回完整 N 个数据点，无消费日期为 0。
    /// 口径：isCounted + 支出减退款（单日不小于 0）+ 仅收入；按 Calendar 本地时区逐日生成自然日。
    static func calculateRollingSevenDayExpenses(
        transactions: [Transaction],
        endingOn date: Date = Date(),
        calendar: Calendar = .current
    ) -> [FinanceDailyExpense] {
        let interval = sevenDayInterval(endingOn: date, calendar: calendar)
        var expenses: [Date: Decimal] = [:]
        var incomes: [Date: Decimal] = [:]
        for tx in transactions where isCounted(tx) {
            let txDate = tx.transactionDate
            guard txDate >= interval.start, txDate < interval.end else { continue }
            let day = calendar.startOfDay(for: txDate)
            switch tx.type {
            case .expense:
                expenses[day, default: 0] += tx.amount
            case .refund:
                expenses[day, default: 0] -= tx.amount
            case .income:
                incomes[day, default: 0] += tx.amount
            default:
                break
            }
        }
        return (0..<7).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let month = calendar.component(.month, from: day)
            let dayNumber = calendar.component(.day, from: day)
            let key = String(format: "t-%04d-%02d-%02d",
                             calendar.component(.year, from: day), month, dayNumber)
            return FinanceDailyExpense(
                id: key,
                date: day,
                start: day,
                end: next.addingTimeInterval(-0.001),
                label: "\(month)/\(dayNumber)",
                expense: max(0, expenses[day] ?? 0),
                income: incomes[day] ?? 0
            )
        }
    }

    /// 单次遍历生成任意账单集合的按自然日汇总（缓存与账单日期分组标题使用，O(N) 而非 O(天数 × N)）。
    static func dailyTotals(
        transactions: [Transaction],
        calendar: Calendar = .current
    ) -> [Date: DailyFinanceTotals] {
        var totals: [Date: DailyFinanceTotals] = [:]
        for tx in transactions where isCounted(tx) {
            let day = calendar.startOfDay(for: tx.transactionDate)
            switch tx.type {
            case .expense:
                totals[day, default: DailyFinanceTotals()].expense += tx.amount
            case .refund:
                totals[day, default: DailyFinanceTotals()].expense -= tx.amount
            case .income:
                totals[day, default: DailyFinanceTotals()].income += tx.amount
            default:
                break
            }
        }
        for day in totals.keys {
            if let value = totals[day], value.expense < 0 {
                totals[day] = DailyFinanceTotals(expense: 0, income: value.income)
            }
        }
        return totals
    }

    // MARK: - 统计时间桶（2.7.1：小时 / 天 / 当月自然周 / 月）

    /// 统计图表单个时间桶的收支汇总（金额全程 Decimal）。
    /// 口径与 `calculateRangeSummary` 完全一致：仅 isCounted 账单；支出减退款且单桶不小于 0；收入只计 income；
    /// 退款、转账、方向未知、失败/待付款、不计收支一律按统一规则处理。
    struct BucketSummary: Equatable, Sendable {
        let startDate: Date
        let endDate: Date            // 不含
        let totalExpense: Decimal
        let totalIncome: Decimal
        let transactionCount: Int

        var net: Decimal { totalIncome - totalExpense }

        /// 与 `calculateRangeSummary(in:)` 相同的闭区间（末位为结束前 1 毫秒）。
        var range: ClosedRange<Date> {
            startDate...max(startDate, endDate.addingTimeInterval(-0.001))
        }
    }

    private struct BucketAccumulator {
        var expense: Decimal = 0
        var income: Decimal = 0
        var count: Int = 0
    }

    /// 单次遍历把每笔有效账单落进首个命中的时间桶（桶按时间升序且互不重叠）。
    private static func accumulateBuckets(
        transactions: [Transaction],
        ranges: [(start: Date, end: Date)]
    ) -> [BucketSummary] {
        var accumulators = Array(repeating: BucketAccumulator(), count: ranges.count)
        guard !ranges.isEmpty else { return [] }
        for tx in transactions where isCounted(tx) {
            let date = tx.transactionDate
            guard let index = ranges.firstIndex(where: { date >= $0.start && date < $0.end }) else { continue }
            accumulators[index].count += 1
            switch tx.type {
            case .expense:
                accumulators[index].expense += tx.amount
            case .refund:
                accumulators[index].expense -= tx.amount
            case .income:
                accumulators[index].income += tx.amount
            default:
                break
            }
        }
        return zip(ranges, accumulators).map { range, acc in
            BucketSummary(
                startDate: range.start,
                endDate: range.end,
                totalExpense: max(0, acc.expense),
                totalIncome: acc.income,
                transactionCount: acc.count
            )
        }
    }

    /// 日统计：把某个自然日划分为 24 个小时桶 [00:00,01:00) … [23:00,次日 00:00)，无交易的小时也保留且金额为 0。
    static func hourlySummaries(
        transactions: [Transaction],
        for day: Date = Date(),
        calendar: Calendar = .current
    ) -> [BucketSummary] {
        let interval = dayInterval(for: day, calendar: calendar)
        let ranges: [(start: Date, end: Date)] = (0..<24).map { hour in
            let start = calendar.date(byAdding: .hour, value: hour, to: interval.start)
                ?? interval.start.addingTimeInterval(Double(hour) * 3_600)
            let end = calendar.date(byAdding: .hour, value: hour + 1, to: interval.start)
                ?? start.addingTimeInterval(3_600)
            return (start, end)
        }
        return accumulateBuckets(transactions: transactions, ranges: ranges)
    }

    /// 任意区间内的每个自然日桶（周统计使用：周一到周日 7 天），无交易的日期保留为 0。
    static func dailySummaries(
        transactions: [Transaction],
        in interval: DateInterval,
        calendar: Calendar = .current
    ) -> [BucketSummary] {
        var ranges: [(start: Date, end: Date)] = []
        var cursor = calendar.startOfDay(for: interval.start)
        var guardCount = 0
        while cursor < interval.end, guardCount < 400 {
            let next = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor.addingTimeInterval(86_400)
            ranges.append((cursor, next))
            cursor = next
            guardCount += 1
        }
        return accumulateBuckets(transactions: transactions, ranges: ranges)
    }

    /// 月统计：把自然月按自然周（周一开头）分组，并把首尾跨月周裁切到当月范围 [当月 1 日, 下月 1 日)，
    /// 上月/下月账单一律不计入，也不会重复计入。返回 4~6 个桶（按日历实际日期计算，不假定 4 或 5 周）。
    static func weeklySummariesInMonth(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> [BucketSummary] {
        let month = monthInterval(for: date, calendar: calendar)
        var ranges: [(start: Date, end: Date)] = []
        var weekStart = weekInterval(for: month.start, calendar: calendar).start
        var guardCount = 0
        while weekStart < month.end, guardCount < 7 {
            let weekEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart.addingTimeInterval(7 * 86_400)
            let start = max(weekStart, month.start)
            let end = min(weekEnd, month.end)
            if start < end { ranges.append((start, end)) }
            weekStart = weekEnd
            guardCount += 1
        }
        return accumulateBuckets(transactions: transactions, ranges: ranges)
    }

    /// 年统计：把自然年划分为 12 个月桶 [1 月 1 日, 次年 1 月 1 日)，无交易月份保留为 0。
    static func monthlySummaries(
        transactions: [Transaction],
        for date: Date = Date(),
        calendar: Calendar = .current
    ) -> [BucketSummary] {
        let year = yearInterval(for: date, calendar: calendar)
        let ranges: [(start: Date, end: Date)] = (0..<12).map { offset in
            let start = calendar.date(byAdding: .month, value: offset, to: year.start)
                ?? year.start.addingTimeInterval(Double(offset) * 28 * 86_400)
            let end = calendar.date(byAdding: .month, value: offset + 1, to: year.start)
                ?? start.addingTimeInterval(30 * 86_400)
            return (start, end)
        }
        return accumulateBuckets(transactions: transactions, ranges: ranges)
    }

    // MARK: - 汇总

    static func summary(
        transactions: [Transaction],
        categories: [Category],
        in range: ClosedRange<Date>,
        calendar: Calendar = .current
    ) -> FinanceSummary {
        let filtered = transactions.filter { isCounted($0) && range.contains($0.transactionDate) }
        let rangeSummary = calculateRangeSummary(transactions: filtered, in: range)
        let totalExpense = rangeSummary.totalExpense
        let totalIncome = rangeSummary.totalIncome
        let refund = rangeSummary.refundTotal

        var maxSingle: Transaction?
        var categoryTxIDs: [UUID: UUID] = [:]
        for tx in transactions where tx.categoryID != nil { categoryTxIDs[tx.id] = tx.categoryID }
        let categoryMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        var categoryAmounts: [UUID: Decimal] = [:]
        var categoryCounts: [UUID: Int] = [:]
        var merchantBuckets: [String: (name: String, amount: Decimal, count: Int)] = [:]

        for tx in filtered {
            switch tx.type {
            case .expense:
                if let cid = tx.categoryID {
                    categoryAmounts[cid, default: 0] += tx.amount
                    categoryCounts[cid, default: 0] += 1
                }
                let key = CategoryClassifier.normalize(tx.merchant)
                let bucket = merchantBuckets[key] ?? (tx.merchant, 0, 0)
                merchantBuckets[key] = (bucket.name, bucket.amount + tx.amount, bucket.count + 1)
                if maxSingle == nil || tx.amount > maxSingle!.amount { maxSingle = tx }
            case .refund:
                if let originalID = tx.relatedTransactionID, let cid = categoryTxIDs[originalID] {
                    categoryAmounts[cid, default: 0] -= tx.amount
                } else if let cid = tx.categoryID, categoryMap[cid]?.type == .expense {
                    categoryAmounts[cid, default: 0] -= tx.amount
                }
                let key = CategoryClassifier.normalize(tx.merchant)
                if var bucket = merchantBuckets[key] {
                    bucket.amount -= tx.amount
                    merchantBuckets[key] = bucket
                }
            default:
                break
            }
        }

        let stats: [FinanceCategoryStat] = categoryAmounts.compactMap { cid, amount -> FinanceCategoryStat? in
            guard amount > 0, let category = categoryMap[cid] else { return nil }
            return FinanceCategoryStat(
                id: cid,
                name: category.name,
                icon: category.icon,
                color: category.color,
                amount: amount,
                ratio: ratio(amount, over: totalExpense),
                count: categoryCounts[cid] ?? 0
            )
        }.sorted { $0.amount > $1.amount }

        let merchants: [FinanceMerchantStat] = merchantBuckets.compactMap { key, bucket -> FinanceMerchantStat? in
            guard bucket.amount > 0 else { return nil }
            return FinanceMerchantStat(id: key, name: bucket.name, amount: bucket.amount, count: bucket.count)
        }.sorted { $0.amount > $1.amount }

        let days = inclusiveDayCount(in: range, calendar: calendar)
        let months = inclusiveMonthCount(in: range, calendar: calendar)
        let topCategoryCount = categoryCounts.values.max() ?? 0

        return FinanceSummary(
            totalExpense: totalExpense,
            totalIncome: totalIncome,
            net: totalIncome - totalExpense,
            refundTotal: refund,
            transactionCount: filtered.count,
            averageDailyExpense: roundCurrency(totalExpense / Decimal(days)),
            averageMonthlyExpense: roundCurrency(totalExpense / Decimal(months)),
            maxSingleExpense: maxSingle,
            topCategory: stats.first,
            categoryStats: stats,
            topMerchants: Array(merchants.prefix(5)),
            topExpenseCategoryCount: topCategoryCount
        )
    }

    static func inclusiveDayCount(in range: ClosedRange<Date>, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: range.lowerBound)
        let end = calendar.startOfDay(for: range.upperBound)
        let diff = calendar.dateComponents([.day], from: start, to: end).day ?? 0
        return max(1, diff + 1)
    }

    static func inclusiveMonthCount(in range: ClosedRange<Date>, calendar: Calendar = .current) -> Int {
        let start = monthInterval(for: range.lowerBound, calendar: calendar).start
        let end = monthInterval(for: range.upperBound, calendar: calendar).start
        let diff = calendar.dateComponents([.month], from: start, to: end).month ?? 0
        return max(1, diff + 1)
    }

    // MARK: - 预算

    static func defaultMonthlyBudget() -> Decimal {
        guard let raw = UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget) else { return 0 }
        return MoneyFormatter.decimal(from: raw) ?? 0
    }

    static func setDefaultMonthlyBudget(_ amount: Decimal) {
        UserDefaults.standard.set(MoneyFormatter.string(amount, showSymbol: false), forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
    }

    /// 默认 0.8（80% 提醒）；用户可在设置中调整到 0.5~0.99。
    static func warningThreshold() -> Double {
        let stored = UserDefaults.standard.double(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
        if stored > 0 { return min(0.99, max(0.5, stored)) }
        return 0.8
    }

    static func budgetSnapshot(
        year: Int,
        month: Int,
        transactions: [Transaction],
        budgets: [MonthlyBudget],
        categoryBudgets: [CategoryBudget],
        categories: [Category],
        now: Date = Date(),
        calendar: Calendar = .current,
        warningThreshold: Double? = nil
    ) -> MonthlyBudgetSnapshot {
        let threshold = warningThreshold ?? Self.warningThreshold()
        let range = monthRange(year: year, month: month, calendar: calendar)
        let explicit = budgets.first { $0.year == year && $0.month == month }
        let fallback = defaultMonthlyBudget()
        let totalBudget = explicit?.amount ?? (fallback > 0 ? fallback : 0)
        let hasBudget = totalBudget > 0
        let isDefault = explicit == nil && fallback > 0

        let spent = budgetExpenseNet(in: range, transactions: transactions)
        let totalDays = daysInMonth(year: year, month: month, calendar: calendar)
        let nowYear = calendar.component(.year, from: now)
        let nowMonth = calendar.component(.month, from: now)
        let isCurrentMonth = (nowYear == year && nowMonth == month)
        let dayOfMonth: Int
        if isCurrentMonth {
            dayOfMonth = min(totalDays, max(1, calendar.component(.day, from: now)))
        } else if now > range.upperBound {
            dayOfMonth = totalDays
        } else {
            dayOfMonth = 1
        }

        let usage = ratio(spent, over: totalBudget)
        let status: BudgetHealth
        if !hasBudget {
            status = .normal
        } else if spent > totalBudget {
            status = .over
        } else if spent >= totalBudget {
            status = .usedUp
        } else if usage >= threshold {
            status = .warning
        } else {
            status = .normal
        }

        let remaining = totalBudget - spent
        let dailyBase = hasBudget ? roundCurrency(totalBudget / Decimal(totalDays)) : 0
        // 包含今天在内的剩余天数；最后一天为 1，避免除以 0。历史月份按整天计。
        let remainingDays = max(1, totalDays - dayOfMonth + 1)
        let remainingPositive = max(0, remaining)
        let suggested = hasBudget ? roundCurrency(remainingPositive / Decimal(remainingDays)) : 0
        let todaySpent: Decimal
        if isCurrentMonth {
            todaySpent = budgetExpenseNet(in: dayRange(for: now, calendar: calendar), transactions: transactions)
        } else {
            todaySpent = 0
        }
        let todayRemaining = hasBudget ? dailyBase - todaySpent : 0
        let projected = dayOfMonth > 0 ? roundCurrency(spent / Decimal(dayOfMonth) * Decimal(totalDays)) : spent
        let countedInMonth = transactions.filter { isBudgetCounted($0) && range.contains($0.transactionDate) }.count

        return MonthlyBudgetSnapshot(
            id: "\(year)-\(month)",
            year: year,
            month: month,
            totalBudget: totalBudget,
            hasBudget: hasBudget,
            isDefaultBudget: isDefault,
            spent: spent,
            remaining: remaining,
            usageRatio: usage,
            dailyBaseBudget: dailyBase,
            todaySpent: todaySpent,
            todayRemaining: todayRemaining,
            remainingDaysIncludingToday: remainingDays,
            remainingDailySuggested: suggested,
            projectedMonthEnd: projected,
            daysInMonth: totalDays,
            dayOfMonth: dayOfMonth,
            status: status,
            overAmount: max(0, spent - totalBudget),
            warningThreshold: threshold,
            transactionCount: countedInMonth
        )
    }

    /// 分类预算独立计算，不重复累加进总预算。
    static func categoryBudgetSnapshots(
        year: Int,
        month: Int,
        transactions: [Transaction],
        categoryBudgets: [CategoryBudget],
        categories: [Category],
        calendar: Calendar = .current,
        warningThreshold: Double? = nil
    ) -> [CategoryBudgetSnapshot] {
        let threshold = warningThreshold ?? Self.warningThreshold()
        let range = monthRange(year: year, month: month, calendar: calendar)
        let categoryMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        return categoryBudgets
            .filter { $0.year == year && $0.month == month }
            .compactMap { budget -> CategoryBudgetSnapshot? in
                guard let category = categoryMap[budget.categoryID] else { return nil }
                let spent = categorySpent(categoryID: budget.categoryID, in: range, transactions: transactions, budgetOnly: true)
                let usage = ratio(spent, over: budget.amount)
                let health: BudgetHealth
                if spent > budget.amount { health = .over }
                else if spent >= budget.amount { health = .usedUp }
                else if usage >= threshold { health = .warning }
                else { health = .normal }
                return CategoryBudgetSnapshot(
                    id: budget.id,
                    categoryID: budget.categoryID,
                    name: category.name,
                    icon: category.icon,
                    color: category.color,
                    budgetAmount: budget.amount,
                    spent: spent,
                    remaining: budget.amount - spent,
                    usageRatio: usage,
                    status: health,
                    overAmount: max(0, spent - budget.amount)
                )
            }
            .sorted { $0.usageRatio > $1.usageRatio }
    }

    static func categorySpent(
        categoryID: UUID,
        in range: ClosedRange<Date>,
        transactions: [Transaction],
        budgetOnly: Bool = false
    ) -> Decimal {
        var categoryByTx: [UUID: UUID] = [:]
        for tx in transactions where tx.categoryID != nil { categoryByTx[tx.id] = tx.categoryID }
        var total: Decimal = 0
        for tx in transactions where (budgetOnly ? isBudgetCounted(tx) : isCounted(tx)) && range.contains(tx.transactionDate) {
            if tx.type == .expense && tx.categoryID == categoryID {
                total += tx.amount
            } else if tx.type == .refund {
                let target = tx.relatedTransactionID.flatMap { categoryByTx[$0] } ?? tx.categoryID
                if target == categoryID { total -= tx.amount }
            }
        }
        return max(0, total)
    }

    /// 历史月份预算 + 实际支出对比数据。
    static func budgetHistory(
        monthsBack: Int = 6,
        now: Date = Date(),
        transactions: [Transaction],
        budgets: [MonthlyBudget],
        categoryBudgets: [CategoryBudget],
        categories: [Category],
        calendar: Calendar = .current
    ) -> [MonthlyBudgetSnapshot] {
        let comps = calendar.dateComponents([.year, .month], from: now)
        let base = calendar.date(from: comps) ?? now
        return (0..<max(1, monthsBack)).compactMap { offset in
            guard let date = calendar.date(byAdding: .month, value: -offset, to: base) else { return nil }
            let c = calendar.dateComponents([.year, .month], from: date)
            return budgetSnapshot(
                year: c.year ?? 2026, month: c.month ?? 1,
                transactions: transactions, budgets: budgets,
                categoryBudgets: categoryBudgets, categories: categories,
                now: now, calendar: calendar
            )
        }
    }
}
