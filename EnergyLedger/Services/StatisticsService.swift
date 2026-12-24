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
    /// 该数据点覆盖的真实时间区间，用于点击图表后精确筛选账单。
    let start: Date
    let end: Date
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
    let transactionCount: Int
    let topMerchants: [FinanceMerchantStat]
    let topExpenseCategoryCount: Int
}

/// 统计门面：所有金额口径委托给 FinanceCalculationService，不再维护第二套计算逻辑。
enum StatisticsService {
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

    /// 统计周期对应的查询区间（含自定义范围）。
    static func range(for period: StatisticsPeriod, end: Date = Date(), customRange: ClosedRange<Date>? = nil, calendar: Calendar = .current) -> ClosedRange<Date> {
        switch period {
        case .day:
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: end) ?? end)
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))?.addingTimeInterval(-0.001) ?? end
            return start...endOfDay
        case .week:
            let start = calendar.date(byAdding: .weekOfYear, value: -7, to: calendar.startOfDay(for: end)) ?? end
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))?.addingTimeInterval(-0.001) ?? end
            return start...endOfDay
        case .month:
            let start = calendar.date(byAdding: .month, value: -5, to: calendar.startOfDay(for: end)) ?? end
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))?.addingTimeInterval(-0.001) ?? end
            return start...endOfDay
        case .year:
            let year = calendar.component(.year, from: end)
            var comps = DateComponents()
            comps.calendar = calendar
            comps.timeZone = calendar.timeZone
            comps.year = year - 4
            comps.month = 1
            comps.day = 1
            let start = calendar.date(from: comps) ?? end
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))?.addingTimeInterval(-0.001) ?? end
            return start...endOfDay
        case .custom:
            if let customRange, customRange.lowerBound <= customRange.upperBound {
                return customRange
            }
            let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: end)) ?? end
            let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))?.addingTimeInterval(-0.001) ?? end
            return start...endOfDay
        }
    }

    static func chartPoints(
        transactions: [Transaction],
        period: StatisticsPeriod,
        end: Date = Date(),
        customRange: ClosedRange<Date>? = nil,
        calendar: Calendar = .current
    ) -> [ChartPoint] {
        let counted = transactions.filter(isCounted)
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M/d"

        switch period {
        case .day:
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: end) ?? end)
            return (0..<7).map { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: start) ?? start
                let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                return point(for: day..<next, label: df.string(from: day), id: df.string(from: day), counted: counted)
            }
        case .week:
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: end)?.start ?? calendar.startOfDay(for: end)
            return (0..<8).map { offset in
                let week = calendar.date(byAdding: .weekOfYear, value: offset - 7, to: thisWeek) ?? thisWeek
                let next = calendar.date(byAdding: .weekOfYear, value: 1, to: week) ?? week
                return point(for: week..<next, label: df.string(from: week), id: "w\(offset)", counted: counted)
            }
        case .month:
            let comps = calendar.dateComponents([.year, .month], from: end)
            let thisMonth = calendar.date(from: comps) ?? end
            return (0..<6).map { offset in
                let month = calendar.date(byAdding: .month, value: offset - 5, to: thisMonth) ?? thisMonth
                let next = calendar.date(byAdding: .month, value: 1, to: month) ?? month
                return point(for: month..<next, label: "\(calendar.component(.month, from: month))月", id: "m\(offset)", counted: counted)
            }
        case .year:
            let year = calendar.component(.year, from: end)
            return (0..<5).map { offset in
                let target = year - 4 + offset
                var comps = DateComponents()
                comps.calendar = calendar
                comps.timeZone = calendar.timeZone
                comps.year = target
                comps.month = 1
                comps.day = 1
                guard let start = calendar.date(from: comps),
                      let next = calendar.date(byAdding: .year, value: 1, to: start) else {
                    return ChartPoint(id: "y\(offset)", label: "\(target)", expense: 0, income: 0,
                                      start: .distantPast, end: .distantPast)
                }
                return point(for: start..<next, label: "\(target)", id: "y\(offset)", counted: counted)
            }
        case .custom:
            let range = self.range(for: .custom, end: end, customRange: customRange, calendar: calendar)
            let days = FinanceCalculationService.inclusiveDayCount(in: range, calendar: calendar)
            let bucketDays = max(1, Int(ceil(Double(days) / 12.0)))
            var result: [ChartPoint] = []
            var cursor = calendar.startOfDay(for: range.lowerBound)
            var index = 0
            while cursor <= range.upperBound, index < 24 {
                guard let next = calendar.date(byAdding: .day, value: bucketDays, to: cursor) else { break }
                result.append(point(for: cursor..<next, label: df.string(from: cursor), id: "c\(index)", counted: counted))
                cursor = next
                index += 1
            }
            return result
        }
    }

    private static func point(for range: Range<Date>, label: String, id: String, counted: [Transaction]) -> ChartPoint {
        var expense: Decimal = 0
        var income: Decimal = 0
        for t in counted where range.contains(t.transactionDate) {
            switch t.type {
            case .expense: expense += t.amount
            case .refund: expense -= t.amount
            case .income: income += t.amount
            default: break
            }
        }
        return ChartPoint(
            id: id,
            label: label,
            expense: max(0, NSDecimalNumber(decimal: expense).doubleValue),
            income: NSDecimalNumber(decimal: income).doubleValue,
            start: range.lowerBound,
            end: range.upperBound.addingTimeInterval(-0.001)
        )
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
