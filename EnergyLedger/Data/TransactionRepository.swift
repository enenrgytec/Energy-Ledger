import Foundation
import SwiftData

enum TransactionRepository {
    static func fetchAll(in context: ModelContext) -> [Transaction] {
        var descriptor = FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.transactionDate, order: .reverse)])
        descriptor.fetchLimit = 20_000
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 仅统计总数（不加载对象），用于分页与调试断言。
    static func count(in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<Transaction>())) ?? 0
    }

    /// 按时间区间（半开区间 [start, end)）查询，可限制条数；走 SwiftData Predicate，不加载区间外账单。
    static func fetchRange(
        _ interval: DateInterval,
        limit: Int? = nil,
        sortedDescending: Bool = true,
        in context: ModelContext
    ) -> [Transaction] {
        let lower = interval.start
        let upper = interval.end
        let predicate = #Predicate<Transaction> { item in
            item.transactionDate >= lower && item.transactionDate < upper
        }
        var descriptor = FetchDescriptor<Transaction>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.transactionDate, order: sortedDescending ? .reverse : .forward)]
        )
        if let limit { descriptor.fetchLimit = max(1, limit) }
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 历史分页：严格早于 cursor 的账单，按时间倒序取 limit 条。
    static func fetchPage(before cursor: Date, limit: Int, in context: ModelContext) -> [Transaction] {
        let predicate = #Predicate<Transaction> { item in
            item.transactionDate < cursor
        }
        var descriptor = FetchDescriptor<Transaction>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.transactionDate, order: .reverse)]
        )
        descriptor.fetchLimit = max(1, limit)
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 某一天内的全部账单（用于把跨页截断的日期补齐，保证日期分组与当日汇总完整）。
    static func fetchDay(_ dayInterval: DateInterval, in context: ModelContext) -> [Transaction] {
        fetchRange(dayInterval, limit: nil, sortedDescending: true, in: context)
    }

    /// 是否存在早于 cursor 的账单：只取 1 条，用于判断是否还有更早历史可加载。
    static func hasAny(before cursor: Date, in context: ModelContext) -> Bool {
        let predicate = #Predicate<Transaction> { item in
            item.transactionDate < cursor
        }
        var descriptor = FetchDescriptor<Transaction>(predicate: predicate)
        descriptor.fetchLimit = 1
        return !((try? context.fetch(descriptor)) ?? []).isEmpty
    }

    static func fetchPending(in context: ModelContext) -> [PendingTransaction] {
        var descriptor = FetchDescriptor<PendingTransaction>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 200
        return (try? context.fetch(descriptor)) ?? []
    }

    static func fetch(in dateRange: ClosedRange<Date>, context: ModelContext) -> [Transaction] {
        let lower = dateRange.lowerBound
        let upper = dateRange.upperBound
        let predicate = #Predicate<Transaction> { item in
            item.transactionDate >= lower && item.transactionDate <= upper
        }
        return (try? context.fetch(FetchDescriptor<Transaction>(predicate: predicate))) ?? []
    }

    static func find(transactionID: String, in context: ModelContext) -> Transaction? {
        let predicate = #Predicate<Transaction> { $0.transactionIdentifier == transactionID }
        return (try? context.fetch(FetchDescriptor<Transaction>(predicate: predicate)))?.first
    }

    static func find(screenshotHash: String, in context: ModelContext) -> Transaction? {
        let predicate = #Predicate<Transaction> { $0.screenshotHash == screenshotHash }
        return (try? context.fetch(FetchDescriptor<Transaction>(predicate: predicate)))?.first
    }

    static func fetchImportRecords(in context: ModelContext) -> [ImportRecord] {
        let descriptor = FetchDescriptor<ImportRecord>(sortBy: [SortDescriptor(\.importDate, order: .reverse)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// 清空账单与预算数据；分类保留，避免用户自定义分类丢失。
    static func deleteAll(in context: ModelContext) throws {
        try context.delete(model: Transaction.self)
        try context.delete(model: PendingTransaction.self)
        try context.delete(model: Budget.self)
        try context.delete(model: MonthlyBudget.self)
        try context.delete(model: CategoryBudget.self)
        try context.delete(model: MerchantRule.self)
        try context.delete(model: UserClassificationRule.self)
        try context.delete(model: ImportRecord.self)
        try context.delete(model: CategoryPreference.self)
        try context.save()
    }
}
