import Foundation
import SwiftData
import SwiftUI

enum TransactionFilter: String, CaseIterable, Identifiable {
    case all, expense, income
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .expense: return "支出"
        case .income: return "收入"
        }
    }
}

struct TransactionSection: Identifiable {
    let id: String
    let date: Date
    let items: [Transaction]
}

@MainActor
final class TransactionViewModel: ObservableObject {
    @Published var filter: TransactionFilter = .all
    @Published var searchText = ""
    @Published var useDateRange = false
    @Published var startDate = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published var endDate = Date()
    @Published var sections: [TransactionSection] = []
    @Published var totalExpense: Decimal = 0
    @Published var categories: [Category] = []
    @Published var preferences: [CategoryPreference] = []

    private var context: ModelContext?

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let all = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)
        preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []

        var items = all
        switch filter {
        case .all:
            items = items.filter { $0.type != .transfer }
        case .expense:
            items = items.filter { $0.type == .expense || $0.type == .refund }
        case .income:
            items = items.filter { $0.type == .income }
        }

        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let query = searchText.lowercased()
            let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
            items = items.filter { tx in
                tx.merchant.lowercased().contains(query)
                    || (tx.remark ?? "").lowercased().contains(query)
                    || (tx.platform ?? "").lowercased().contains(query)
                    || (tx.categoryID.flatMap { names[$0] } ?? "").lowercased().contains(query)
            }
        }

        if useDateRange {
            let start = Calendar.current.startOfDay(for: startDate)
            let end = Calendar.current.startOfDay(for: endDate).addingTimeInterval(86400 - 0.001)
            if start <= end {
                items = items.filter { $0.transactionDate >= start && $0.transactionDate <= end }
            }
        }

        totalExpense = items.reduce(Decimal(0)) { sum, tx in
            if tx.type == .expense { return sum + tx.amount }
            if tx.type == .refund { return sum - tx.amount }
            return sum
        }

        let calendar = Calendar.current
        var grouped: [Date: [Transaction]] = [:]
        for tx in items {
            let day = calendar.startOfDay(for: tx.transactionDate)
            grouped[day, default: []].append(tx)
        }
        sections = grouped.keys.sorted(by: >).map { day in
            TransactionSection(id: ISO8601DateFormatter().string(from: day), date: day, items: grouped[day] ?? [])
        }
    }

    func delete(_ transaction: Transaction) {
        guard let context else { return }
        context.delete(transaction)
        try? context.save()
        refresh()
    }

    func updateCategory(of transaction: Transaction, to categoryID: UUID) {
        guard let context else { return }
        transaction.categoryID = categoryID
        transaction.isVerified = true
        TransactionService.saveCategoryPreference(merchant: transaction.merchant, categoryID: categoryID, context: context)
        refresh()
    }

    func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first { $0.id == id }?.name
    }

    func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}
