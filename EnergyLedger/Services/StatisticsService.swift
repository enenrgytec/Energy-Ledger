import Foundation
import SwiftData

enum StatisticsPeriod: String, CaseIterable, Identifiable {
    case day, week, month, year
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return "日"
        case .week: return "周"
        case .month: return "月"
        case .year: return "年"
        }
    }
}

struct ChartPoint: Identifiable {
    let id: String
    let label: String
    let expense: Double
    let income: Double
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
}

/// 统计口径：
/// - 仅计入已入账 / 已退款状态，排除失败、待处理、待确认。
/// - 退款从支出中扣减，且不计入收入，避免重复计算。
/// - Decimal 用于全部金额汇总；Double 仅在生成图表坐标时转换。
enum StatisticsService {
    static func isCounted(_ transaction: Transaction) -> Bool {
        transaction.status != .failed && transaction.status != .pending && transaction.status != .needsReview
    }

    static func summarize(transactions: [Transaction], categories: [Category], in range: ClosedRange<Date>, calendar: Calendar = .current) -> StatisticsSummary {
        let filtered = transactions.filter { isCounted($0) && range.contains($0.transactionDate) }

        var expense: Decimal = 0
        var income: Decimal = 0
        var refund: Decimal = 0
        var perExpenseCategory: [UUID: Decimal] = [:]
        var maxSingle: Transaction?
        var categoryForTransaction: [UUID: UUID] = [:]
        for item in transactions where item.categoryID != nil {
            categoryForTransaction[item.id] = item.categoryID!
        }

        for t in filtered {
            switch t.type {
            case .expense:
                expense += t.amount
                if let cid = t.categoryID { perExpenseCategory[cid, default: 0] += t.amount }
                if maxSingle == nil || t.amount > maxSingle!.amount { maxSingle = t }
            case .income:
                income += t.amount
            case .refund:
                refund += t.amount
                expense -= t.amount
                if let originalID = t.relatedTransactionID,
                   let originalCategory = categoryForTransaction[originalID] {
                    perExpenseCategory[originalCategory, default: 0] -= t.amount
                }
            case .transfer:
                break
            }
        }

        let shares = sharesFromExpenseCategories(perExpenseCategory, totalExpense: max(0, expense), categories: categories)

        let days = max(1, calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day ?? 1)
        return StatisticsSummary(
            totalExpense: max(0, expense),
            totalIncome: income,
            net: income - max(0, expense),
            refundTotal: refund,
            topCategory: shares.first,
            maxSingleExpense: maxSingle,
            averageDailyExpense: max(0, expense) / Decimal(days),
            transactionCount: filtered.count
        )
    }

    static func summarizeShares(transactions: [Transaction], categories: [Category], in range: ClosedRange<Date>) -> [CategoryShare] {
        let result = summarize(transactions: transactions, categories: categories, in: range)
        return sharesFromExpenseCategories(expenseByCategory(transactions: transactions, in: range),
                                           totalExpense: result.totalExpense,
                                           categories: categories)
    }

    private static func expenseByCategory(transactions: [Transaction], in range: ClosedRange<Date>) -> [UUID: Decimal] {
        let filtered = transactions.filter { isCounted($0) && range.contains($0.transactionDate) }
        var categoryForTransaction: [UUID: UUID] = [:]
        for item in transactions where item.categoryID != nil {
            categoryForTransaction[item.id] = item.categoryID!
        }
        var result: [UUID: Decimal] = [:]
        for t in filtered {
            switch t.type {
            case .expense:
                if let cid = t.categoryID { result[cid, default: 0] += t.amount }
            case .refund:
                if let original = t.relatedTransactionID,
                   let cid = categoryForTransaction[original] {
                    result[cid, default: 0] -= t.amount
                }
            default:
                break
            }
        }
        return result
    }

    private static func sharesFromExpenseCategories(
        _ perCategory: [UUID: Decimal],
        totalExpense: Decimal,
        categories: [Category]
    ) -> [CategoryShare] {
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        return perCategory.filter { $0.value > 0 }.compactMap { id, amount -> CategoryShare? in
            guard let cat = names[id] else { return nil }
            return CategoryShare(
                id: cat.id,
                name: cat.name,
                icon: cat.icon,
                color: cat.color,
                amount: amount,
                ratio: totalExpense > 0 ? NSDecimalNumber(decimal: amount / totalExpense).doubleValue : 0
            )
        }.sorted { $0.amount > $1.amount }
    }

    static func chartPoints(transactions: [Transaction], period: StatisticsPeriod, end: Date = Date(), calendar: Calendar = .current) -> [ChartPoint] {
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
                return point(for: day..<next, label: df.string(from: day), id: df.string(from: day), counted: counted, calendar: calendar)
            }
        case .week:
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: end)?.start ?? calendar.startOfDay(for: end)
            return (0..<8).map { offset in
                let week = calendar.date(byAdding: .weekOfYear, value: offset - 7, to: thisWeek) ?? thisWeek
                let next = calendar.date(byAdding: .weekOfYear, value: 1, to: week) ?? week
                return point(for: week..<next, label: df.string(from: week), id: "w\(offset)", counted: counted, calendar: calendar)
            }
        case .month:
            let comps = calendar.dateComponents([.year, .month], from: end)
            let thisMonth = calendar.date(from: comps) ?? end
            return (0..<6).map { offset in
                let month = calendar.date(byAdding: .month, value: offset - 5, to: thisMonth) ?? thisMonth
                let next = calendar.date(byAdding: .month, value: 1, to: month) ?? month
                return point(for: month..<next, label: "\(calendar.component(.month, from: month))月", id: "m\(offset)", counted: counted, calendar: calendar)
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
                    return ChartPoint(id: "y\(offset)", label: "\(target)", expense: 0, income: 0)
                }
                return point(for: start..<next, label: "\(target)", id: "y\(offset)", counted: counted, calendar: calendar)
            }
        }
    }

    private static func point(
        for range: Range<Date>,
        label: String,
        id: String,
        counted: [Transaction],
        calendar: Calendar
    ) -> ChartPoint {
        var expense: Decimal = 0
        var income: Decimal = 0
        for t in counted where range.contains(t.transactionDate) {
            switch t.type {
            case .expense: expense += t.amount
            case .refund: expense -= t.amount
            case .income: income += t.amount
            case .transfer: break
            }
        }
        return ChartPoint(
            id: id,
            label: label,
            expense: max(0, NSDecimalNumber(decimal: expense).doubleValue),
            income: NSDecimalNumber(decimal: income).doubleValue
        )
    }

    static func monthRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        let interval = calendar.dateInterval(of: .month, for: date)
            ?? DateInterval(start: calendar.startOfDay(for: date), duration: 30 * 86400)
        return interval.start...interval.end.addingTimeInterval(-0.001)
    }

    static func dayRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date> {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-0.001) ?? date
        return start...end
    }
}
