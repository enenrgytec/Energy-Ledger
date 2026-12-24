import Foundation
import SwiftData
import SwiftUI

struct BudgetUsage: Identifiable {
    let id: UUID
    let budget: Budget
    let used: Decimal
    let remaining: Decimal
    let ratio: Double
    let isOver: Bool
}

@MainActor
final class BudgetViewModel: ObservableObject {
    @Published var usages: [BudgetUsage] = []
    @Published var categories: [Category] = []
    @Published var monthExpense: Decimal = 0
    @Published var monthBudget: Decimal = 0

    private var context: ModelContext?

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        let transactions = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)

        let month = StatisticsService.monthRange()
        monthExpense = StatisticsService.summarize(transactions: transactions, categories: categories, in: month).totalExpense

        usages = budgets.map { budget in
            var used: Decimal = 0
            let range = budget.startDate...budget.endDate
            for t in transactions where StatisticsService.isCounted(t) && range.contains(t.transactionDate) {
                if let cid = budget.categoryID {
                    if t.categoryID == cid && t.type == .expense { used += t.amount }
                    if t.type == .refund && t.relatedTransactionID != nil { used -= t.amount }
                } else {
                    if t.type == .expense { used += t.amount }
                    if t.type == .refund { used -= t.amount }
                }
            }
            let ratio = budget.amount > 0 ? NSDecimalNumber(decimal: used / budget.amount).doubleValue : 0
            return BudgetUsage(
                id: budget.id,
                budget: budget,
                used: max(0, used),
                remaining: budget.amount - used,
                ratio: ratio,
                isOver: used > budget.amount
            )
        }.sorted { $0.budget.categoryID == nil && $1.budget.categoryID != nil }

        monthBudget = usages.first { $0.budget.categoryID == nil }?.budget.amount ?? 0
    }

    func saveBudget(name: String, amount: Decimal, categoryID: UUID?, startDate: Date, endDate: Date, existing: Budget? = nil) {
        guard let context else { return }
        if let existing {
            existing.name = name
            existing.amount = amount
            existing.categoryID = categoryID
            existing.startDate = startDate
            existing.endDate = endDate
        } else {
            context.insert(Budget(name: name, amount: amount, categoryID: categoryID, startDate: startDate, endDate: endDate))
        }
        try? context.save()
        refresh()
    }

    func delete(_ budget: Budget) {
        guard let context else { return }
        context.delete(budget)
        try? context.save()
        refresh()
    }

    func categoryName(for id: UUID?) -> String {
        guard let id else { return "月度总预算" }
        return categories.first { $0.id == id }?.name ?? "分类预算"
    }
}
