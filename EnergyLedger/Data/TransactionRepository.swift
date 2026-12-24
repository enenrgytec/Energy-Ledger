import Foundation
import SwiftData

enum TransactionRepository {
    static func fetchAll(in context: ModelContext) -> [Transaction] {
        var descriptor = FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.transactionDate, order: .reverse)])
        descriptor.fetchLimit = 5000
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

    static func deleteAll(in context: ModelContext) throws {
        try context.delete(model: Transaction.self)
        try context.delete(model: PendingTransaction.self)
        try context.delete(model: Budget.self)
        try context.delete(model: CategoryPreference.self)
        try context.save()
    }
}
