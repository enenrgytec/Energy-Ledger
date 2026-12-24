import Foundation
import SwiftData

enum TransactionRepository {
    static func fetchAll(in context: ModelContext) -> [Transaction] {
        var descriptor = FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.transactionDate, order: .reverse)])
        descriptor.fetchLimit = 20_000
        return (try? context.fetch(descriptor)) ?? []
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
