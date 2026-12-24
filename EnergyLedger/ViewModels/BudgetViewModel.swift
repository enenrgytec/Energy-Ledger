import Foundation
import SwiftData
import SwiftUI

@MainActor
final class BudgetViewModel: ObservableObject {
    @Published var selectedMonth: Date = Date()
    @Published var snapshot: MonthlyBudgetSnapshot?
    @Published var categoryBudgets: [CategoryBudgetSnapshot] = []
    @Published var history: [MonthlyBudgetSnapshot] = []
    @Published var categories: [Category] = []
    @Published private var monthCategoryBudgets: [CategoryBudget] = []

    private var context: ModelContext?

    func bind(_ context: ModelContext) {
        self.context = context
        CategoryRepository.ensureDefaults(in: context)
        selectedMonth = startOfMonth(Date())
        refresh()
    }

    var selectedYear: Int { Calendar.current.component(.year, from: selectedMonth) }
    var selectedMonthNumber: Int { Calendar.current.component(.month, from: selectedMonth) }

    func changeMonth(by offset: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: offset, to: selectedMonth) {
            selectedMonth = startOfMonth(next)
            refresh()
        }
    }

    func goToCurrentMonth() {
        selectedMonth = startOfMonth(Date())
        refresh()
    }

    func refresh() {
        guard let context else { return }
        let now = Date()
        let all = TransactionRepository.fetchAll(in: context)
        categories = CategoryRepository.fetchAll(in: context)
        let budgets = (try? context.fetch(FetchDescriptor<MonthlyBudget>())) ?? []
        let catBudgets = (try? context.fetch(FetchDescriptor<CategoryBudget>())) ?? []
        monthCategoryBudgets = catBudgets.filter { $0.year == selectedYear && $0.month == selectedMonthNumber }

        snapshot = FinanceCalculationService.budgetSnapshot(
            year: selectedYear, month: selectedMonthNumber,
            transactions: all, budgets: budgets, categoryBudgets: catBudgets,
            categories: categories, now: now
        )
        categoryBudgets = FinanceCalculationService.categoryBudgetSnapshots(
            year: selectedYear, month: selectedMonthNumber,
            transactions: all, categoryBudgets: catBudgets, categories: categories
        )
        history = FinanceCalculationService.budgetHistory(
            monthsBack: 6, now: now, transactions: all, budgets: budgets,
            categoryBudgets: catBudgets, categories: categories
        )
    }

    func setTotalBudget(_ amount: Decimal) {
        guard let context, amount > 0 else { return }
        let year = selectedYear
        let month = selectedMonthNumber
        let budgets = (try? context.fetch(FetchDescriptor<MonthlyBudget>())) ?? []
        if let existing = budgets.first(where: { $0.year == year && $0.month == month }) {
            existing.amount = amount
            existing.updatedAt = Date()
        } else {
            context.insert(MonthlyBudget(year: year, month: month, amount: amount))
        }
        try? context.save()
        refresh()
    }

    func clearTotalBudget() {
        guard let context else { return }
        let year = selectedYear
        let month = selectedMonthNumber
        let budgets = (try? context.fetch(FetchDescriptor<MonthlyBudget>())) ?? []
        for budget in budgets where budget.year == year && budget.month == month { context.delete(budget) }
        try? context.save()
        refresh()
    }

    func setCategoryBudget(categoryID: UUID, amount: Decimal) {
        guard let context else { return }
        let year = selectedYear
        let month = selectedMonthNumber
        let all = (try? context.fetch(FetchDescriptor<CategoryBudget>())) ?? []
        if amount <= 0 {
            for budget in all where budget.categoryID == categoryID && budget.year == year && budget.month == month {
                context.delete(budget)
            }
        } else if let existing = all.first(where: { $0.categoryID == categoryID && $0.year == year && $0.month == month }) {
            existing.amount = amount
            existing.updatedAt = Date()
        } else {
            context.insert(CategoryBudget(categoryID: categoryID, amount: amount, year: year, month: month))
        }
        try? context.save()
        refresh()
    }

    func removeCategoryBudget(categoryID: UUID) {
        setCategoryBudget(categoryID: categoryID, amount: 0)
    }

    func categoryBudgetAmount(for categoryID: UUID) -> Decimal {
        monthCategoryBudgets.first { $0.categoryID == categoryID }?.amount ?? 0
    }

    func categoryName(for id: UUID?) -> String {
        guard let id else { return "月度总预算" }
        return categories.first { $0.id == id }?.name ?? "分类预算"
    }

    private func startOfMonth(_ date: Date) -> Date {
        let comps = Calendar.current.dateComponents([.year, .month], from: date)
        return Calendar.current.date(from: comps) ?? date
    }
}
