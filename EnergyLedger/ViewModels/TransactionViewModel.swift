import Foundation
import SwiftData
import SwiftUI

enum TransactionFilter: String, CaseIterable, Identifiable {
    case all, expense, income, refund, transfer, review
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        case .transfer: return "转账"
        case .review: return "待核实"
        }
    }
}

enum TransactionSort: String, CaseIterable, Identifiable {
    case dateDesc, dateAsc, amountDesc, amountAsc
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dateDesc: return "时间最新"
        case .dateAsc: return "时间最早"
        case .amountDesc: return "金额从高到低"
        case .amountAsc: return "金额从低到高"
        }
    }
    var isAmountBased: Bool { self == .amountDesc || self == .amountAsc }
}

struct TransactionSection: Identifiable {
    let id: String
    let title: String
    let date: Date
    let items: [Transaction]
}

@MainActor
final class TransactionViewModel: ObservableObject {
    @Published var filter: TransactionFilter = .all
    @Published var searchText = ""
    @Published var sort: TransactionSort = .dateDesc
    @Published var useMonthFilter = false
    @Published var selectedMonth = Date()
    @Published var selectedCategoryID: UUID?
    @Published var sourceFilter: TransactionSourceKind?
    @Published var useDateRange = false
    @Published var startDate = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @Published var endDate = Date()
    @Published var sections: [TransactionSection] = []
    @Published var totalExpense: Decimal = 0
    @Published var totalIncome: Decimal = 0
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

        var items = all.filter { $0.status != .failed }

        switch filter {
        case .all: break
        case .expense: items = items.filter { $0.type == .expense }
        case .income: items = items.filter { $0.type == .income }
        case .refund: items = items.filter { $0.type == .refund }
        case .transfer: items = items.filter { $0.type == .transfer }
        case .review: items = items.filter { $0.verificationStatus == .needsReview }
        }

        if let sourceFilter {
            items = items.filter { $0.sourceKind == sourceFilter }
        }
        if let selectedCategoryID {
            items = items.filter { $0.categoryID == selectedCategoryID }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
            items = items.filter { tx in
                tx.merchant.lowercased().contains(query)
                    || (tx.remark ?? "").lowercased().contains(query)
                    || (tx.productName ?? "").lowercased().contains(query)
                    || (tx.platform ?? "").lowercased().contains(query)
                    || (tx.paymentMethod ?? "").lowercased().contains(query)
                    || (tx.transactionIdentifier ?? "").lowercased().contains(query)
                    || (tx.categoryID.flatMap { names[$0] } ?? "").lowercased().contains(query)
            }
        }

        let calendar = Calendar.current
        if useMonthFilter {
            let range = FinanceCalculationService.monthRange(for: selectedMonth, calendar: calendar)
            items = items.filter { range.contains($0.transactionDate) }
        }
        if useDateRange {
            let start = calendar.startOfDay(for: startDate)
            let end = calendar.startOfDay(for: endDate).addingTimeInterval(86400 - 0.001)
            if start <= end {
                items = items.filter { $0.transactionDate >= start && $0.transactionDate <= end }
            }
        }

        totalExpense = FinanceCalculationService.expenseNet(in: .distantPast...Date.distantFuture, transactions: items)
        totalIncome = FinanceCalculationService.incomeTotal(in: .distantPast...Date.distantFuture, transactions: items)

        let sorted: [Transaction]
        switch sort {
        case .dateDesc: sorted = items.sorted { $0.transactionDate > $1.transactionDate }
        case .dateAsc: sorted = items.sorted { $0.transactionDate < $1.transactionDate }
        case .amountDesc: sorted = items.sorted { $0.amount > $1.amount }
        case .amountAsc: sorted = items.sorted { $0.amount < $1.amount }
        }

        if sort.isAmountBased {
            sections = sorted.isEmpty ? [] : [TransactionSection(id: "amount", title: "按金额排序", date: Date(), items: sorted)]
            return
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M月d日 EEEE"
        var grouped: [Date: [Transaction]] = [:]
        for tx in sorted {
            grouped[calendar.startOfDay(for: tx.transactionDate), default: []].append(tx)
        }
        let days = grouped.keys.sorted(by: sort == .dateDesc ? (>) : (<))
        sections = days.map { day in
            TransactionSection(id: ISO8601DateFormatter().string(from: day), title: df.string(from: day), date: day, items: grouped[day] ?? [])
        }
    }

    func resetFilters() {
        filter = .all
        selectedCategoryID = nil
        sourceFilter = nil
        useMonthFilter = false
        useDateRange = false
        searchText = ""
        refresh()
    }

    func delete(_ transaction: Transaction) {
        guard let context else { return }
        try? TransactionService.delete(transaction, context: context)
        refresh()
    }

    func updateCategory(of transaction: Transaction, to categoryID: UUID, applyToFuture: Bool = true) {
        guard let context else { return }
        transaction.categoryID = categoryID
        transaction.verificationStatus = .edited
        transaction.isVerified = true
        TransactionService.saveCategoryPreference(merchant: transaction.merchant, categoryID: categoryID, applyToFuture: applyToFuture, context: context)
        refresh()
    }

    func notes(for transaction: Transaction) -> String {
        var parts: [String] = [transaction.type.displayName]
        parts.append(categoryName(for: transaction.categoryID) ?? "未分类")
        if let method = transaction.paymentMethod, !method.isEmpty { parts.append(method) }
        return parts.joined(separator: " · ")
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
