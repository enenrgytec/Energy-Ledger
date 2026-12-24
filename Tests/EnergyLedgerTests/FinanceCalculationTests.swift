import XCTest
import SwiftData
@testable import EnergyLedger

/// 统一财务口径与预算算法测试：首页、预算、统计全部依赖 FinanceCalculationService。
final class FinanceCalculationTests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
        super.tearDown()
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return calendar.date(from: comps)!
    }

    private func seedCategories() -> [EnergyLedger.Category] {
        CategoryRepository.defaultSeeds.enumerated().map { index, seed in
            EnergyLedger.Category(name: seed.name, icon: seed.icon, color: seed.color,
                                  type: seed.type, keywords: seed.keywords, sortOrder: index)
        }
    }

    private func tx(_ amount: String, _ type: TransactionType = .expense, _ date: Date,
                    status: TransactionStatus = .posted, categoryID: UUID? = nil,
                    merchant: String = "测试商户", hasAmount: Bool = true) -> Transaction {
        Transaction(amount: Decimal(string: amount)!, type: type, merchant: merchant,
                    categoryID: categoryID, transactionDate: date, status: status,
                    hasAmount: hasAmount)
    }

    // MARK: - 月天数

    func testDaysInMonthHandlesLeapYearsAndMonthLengths() {
        XCTAssertEqual(FinanceCalculationService.daysInMonth(year: 2024, month: 2, calendar: calendar), 29)
        XCTAssertEqual(FinanceCalculationService.daysInMonth(year: 2025, month: 2, calendar: calendar), 28)
        XCTAssertEqual(FinanceCalculationService.daysInMonth(year: 2026, month: 4, calendar: calendar), 30)
        XCTAssertEqual(FinanceCalculationService.daysInMonth(year: 2026, month: 12, calendar: calendar), 31)
    }

    // MARK: - 动态每日预算

    func testDailyBaseAndDynamicRemainingBudget() {
        let spent = tx("1000.00", .expense, date(2026, 12, 5))
        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12,
            transactions: [spent],
            budgets: [MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "3100.00")!)],
            categoryBudgets: [],
            categories: seedCategories(),
            now: date(2026, 12, 10),
            calendar: calendar,
            warningThreshold: 0.8
        )
        XCTAssertTrue(snapshot.hasBudget)
        XCTAssertFalse(snapshot.isDefaultBudget)
        XCTAssertEqual(snapshot.daysInMonth, 31)
        XCTAssertEqual(snapshot.dayOfMonth, 10)
        XCTAssertEqual(snapshot.totalBudget, Decimal(string: "3100.00"))
        XCTAssertEqual(snapshot.spent, Decimal(string: "1000.00"))
        XCTAssertEqual(snapshot.remaining, Decimal(string: "2100.00"))
        XCTAssertEqual(snapshot.dailyBaseBudget, Decimal(string: "100.00"))
        XCTAssertEqual(snapshot.remainingDaysIncludingToday, 22)
        XCTAssertEqual(snapshot.remainingDailySuggested, Decimal(string: "95.45"))
        XCTAssertEqual(snapshot.todaySpent, 0)
        XCTAssertEqual(snapshot.todayRemaining, Decimal(string: "100.00"))
        XCTAssertEqual(snapshot.projectedMonthEnd, Decimal(string: "3100.00"))
        XCTAssertEqual(snapshot.status, .normal)
        XCTAssertEqual(snapshot.overAmount, 0)
    }

    func testLastDayOfMonthUsesOneRemainingDay() {
        let earlier = tx("1000.00", .expense, date(2026, 12, 5))
        let today = tx("100.00", .expense, date(2026, 12, 31, 9))
        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12,
            transactions: [earlier, today],
            budgets: [MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "3100.00")!)],
            categoryBudgets: [],
            categories: seedCategories(),
            now: date(2026, 12, 31, 10),
            calendar: calendar,
            warningThreshold: 0.8
        )
        XCTAssertEqual(snapshot.remainingDaysIncludingToday, 1)
        XCTAssertEqual(snapshot.remaining, Decimal(string: "2000.00"))
        XCTAssertEqual(snapshot.remainingDailySuggested, Decimal(string: "2000.00"))
        XCTAssertEqual(snapshot.todaySpent, Decimal(string: "100.00"))
        XCTAssertEqual(snapshot.todayRemaining, 0)
    }

    func testLeapFebruaryBudgetUses29Days() {
        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: 2024, month: 2,
            transactions: [],
            budgets: [MonthlyBudget(year: 2024, month: 2, amount: Decimal(string: "290.00")!)],
            categoryBudgets: [],
            categories: seedCategories(),
            now: date(2024, 2, 15),
            calendar: calendar,
            warningThreshold: 0.8
        )
        XCTAssertEqual(snapshot.daysInMonth, 29)
        XCTAssertEqual(snapshot.dailyBaseBudget, Decimal(string: "10.00"))
        XCTAssertEqual(snapshot.remainingDaysIncludingToday, 15)
        XCTAssertEqual(snapshot.remainingDailySuggested, Decimal(string: "19.33"))
    }

    func testBudgetStatusesWarningUsedUpAndOver() {
        let cats = seedCategories()
        let budget = [MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "3000.00")!)]
        let now = date(2026, 12, 10)

        let warning = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [tx("2400.00", .expense, date(2026, 12, 2))],
            budgets: budget, categoryBudgets: [], categories: cats, now: now, calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(warning.status, .warning)
        XCTAssertTrue(warning.statusText.contains("即将"))

        let usedUp = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [tx("3000.00", .expense, date(2026, 12, 2))],
            budgets: budget, categoryBudgets: [], categories: cats, now: now, calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(usedUp.status, .usedUp)
        XCTAssertEqual(usedUp.remaining, 0)

        let over = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [tx("3500.00", .expense, date(2026, 12, 2))],
            budgets: budget, categoryBudgets: [], categories: cats, now: now, calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(over.status, .over)
        XCTAssertEqual(over.overAmount, Decimal(string: "500.00"))
        XCTAssertEqual(over.remaining, Decimal(string: "-500.00"))
        XCTAssertTrue(over.statusText.contains("已超支"))

        let customThreshold = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [tx("1500.00", .expense, date(2026, 12, 2))],
            budgets: budget, categoryBudgets: [], categories: cats, now: now, calendar: calendar, warningThreshold: 0.5
        )
        XCTAssertEqual(customThreshold.status, .warning)
    }

    func testNoBudgetAndDefaultBudgetFallback() {
        let cats = seedCategories()
        let now = date(2026, 12, 10)
        let none = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [], budgets: [], categoryBudgets: [],
            categories: cats, now: now, calendar: calendar
        )
        XCTAssertFalse(none.hasBudget)
        XCTAssertEqual(none.dailyBaseBudget, 0)
        XCTAssertEqual(none.remainingDailySuggested, 0)
        XCTAssertEqual(none.statusText, "尚未设置本月预算")

        UserDefaults.standard.set("3000", forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
        let fallback = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: [], budgets: [], categoryBudgets: [],
            categories: cats, now: now, calendar: calendar
        )
        XCTAssertTrue(fallback.hasBudget)
        XCTAssertTrue(fallback.isDefaultBudget)
        XCTAssertEqual(fallback.totalBudget, Decimal(string: "3000.00"))
        XCTAssertEqual(FinanceCalculationService.defaultMonthlyBudget(), Decimal(string: "3000.00"))
    }

    func testHistoryUsesDifferentBudgetsPerMonth() {
        let cats = seedCategories()
        let transactions = [
            tx("500.00", .expense, date(2026, 11, 10), merchant: "十一月消费"),
            tx("1200.00", .expense, date(2026, 12, 5), merchant: "十二月消费")
        ]
        let budgets = [
            MonthlyBudget(year: 2026, month: 11, amount: Decimal(string: "2000.00")!),
            MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "3100.00")!)
        ]
        let history = FinanceCalculationService.budgetHistory(
            monthsBack: 3, now: date(2026, 12, 15), transactions: transactions,
            budgets: budgets, categoryBudgets: [], categories: cats, calendar: calendar
        )
        XCTAssertEqual(history.map(\.id), ["2026-12", "2026-11", "2026-10"])
        XCTAssertEqual(history[0].totalBudget, Decimal(string: "3100.00"))
        XCTAssertEqual(history[0].spent, Decimal(string: "1200.00"))
        XCTAssertEqual(history[1].totalBudget, Decimal(string: "2000.00"))
        XCTAssertEqual(history[1].spent, Decimal(string: "500.00"))
        XCTAssertFalse(history[2].hasBudget)
        XCTAssertEqual(history[2].spent, 0)
    }

    // MARK: - 分类预算

    func testCategoryBudgetIsIndependentFromTotalBudget() {
        let cats = seedCategories()
        let food = cats.first { $0.name == "餐饮美食" }!
        let original = tx("400.00", .expense, date(2026, 12, 3), categoryID: food.id, merchant: "餐厅")
        let second = tx("250.00", .expense, date(2026, 12, 4), categoryID: food.id, merchant: "餐厅")
        let refund = Transaction(amount: Decimal(string: "50.00")!, type: .refund, merchant: "餐厅",
                                 categoryID: food.id, transactionDate: date(2026, 12, 5),
                                 status: .refunded, relatedTransactionID: original.id)
        let txns = [original, second, refund]
        let categoryBudget = CategoryBudget(categoryID: food.id, amount: Decimal(string: "500.00")!,
                                            year: 2026, month: 12)
        let categorySnapshots = FinanceCalculationService.categoryBudgetSnapshots(
            year: 2026, month: 12, transactions: txns, categoryBudgets: [categoryBudget],
            categories: cats, calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(categorySnapshots.count, 1)
        XCTAssertEqual(categorySnapshots[0].spent, Decimal(string: "600.00"))
        XCTAssertEqual(categorySnapshots[0].remaining, Decimal(string: "-100.00"))
        XCTAssertEqual(categorySnapshots[0].overAmount, Decimal(string: "100.00"))
        XCTAssertEqual(categorySnapshots[0].status, .over)

        let total = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: txns, budgets: [MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "1000.00")!)],
            categoryBudgets: [categoryBudget], categories: cats,
            now: date(2026, 12, 10), calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(total.spent, Decimal(string: "600.00"), "分类预算不得重复累加进总预算")
        XCTAssertEqual(total.remaining, Decimal(string: "400.00"))
    }

    // MARK: - 统一统计口径

    func testSummaryExcludesInvalidAndNetsRefunds() {
        let cats = seedCategories()
        let expense = tx("100.00", .expense, date(2026, 12, 3), merchant: "某餐厅")
        let refund = Transaction(amount: Decimal(string: "30.00")!, type: .refund, merchant: "某餐厅",
                                 transactionDate: date(2026, 12, 4), status: .refunded,
                                 relatedTransactionID: expense.id)
        let extraExpense = tx("20.00", .expense, date(2026, 12, 4), merchant: "某便利店")
        let income = tx("50.00", .income, date(2026, 12, 4), merchant: "报销")
        let transfer = tx("999.00", .transfer, date(2026, 12, 4))
        let unknown = tx("888.00", .unknown, date(2026, 12, 4))
        let failed = tx("777.00", .expense, date(2026, 12, 4), status: .failed)
        let pending = tx("666.00", .expense, date(2026, 12, 4), status: .pending)
        let missing = tx("555.00", .expense, date(2026, 12, 4), hasAmount: false)
        let range = FinanceCalculationService.monthRange(year: 2026, month: 12, calendar: calendar)
        let summary = FinanceCalculationService.summary(
            transactions: [expense, refund, extraExpense, income, transfer, unknown, failed, pending, missing],
            categories: cats, in: range, calendar: calendar
        )
        XCTAssertEqual(summary.totalExpense, Decimal(string: "90.00"))
        XCTAssertEqual(summary.totalIncome, Decimal(string: "50.00"))
        XCTAssertEqual(summary.refundTotal, Decimal(string: "30.00"))
        XCTAssertEqual(summary.net, Decimal(string: "-40.00"))
        XCTAssertEqual(summary.transactionCount, 4)
        XCTAssertEqual(summary.maxSingleExpense?.amount, Decimal(string: "100.00"))
    }

    func testStatisticsFacadeMatchesFinanceService() {
        let cats = seedCategories()
        let food = cats.first { $0.name == "餐饮美食" }!
        let transactions = [
            tx("50.00", .expense, date(2026, 12, 3), categoryID: food.id, merchant: "餐厅A"),
            tx("30.00", .expense, date(2026, 12, 4), categoryID: food.id, merchant: "餐厅A"),
            tx("20.00", .expense, date(2026, 12, 5), categoryID: food.id, merchant: "餐厅B"),
            tx("100.00", .income, date(2026, 12, 6), merchant: "工资")
        ]
        let range = FinanceCalculationService.monthRange(year: 2026, month: 12, calendar: calendar)
        let finance = FinanceCalculationService.summary(transactions: transactions, categories: cats, in: range, calendar: calendar)
        let stats = StatisticsService.summarize(transactions: transactions, categories: cats, in: range, calendar: calendar)
        XCTAssertEqual(stats.totalExpense, finance.totalExpense)
        XCTAssertEqual(stats.totalIncome, finance.totalIncome)
        XCTAssertEqual(stats.net, finance.net)
        XCTAssertEqual(stats.transactionCount, finance.transactionCount)
        XCTAssertEqual(stats.topCategory?.name, "餐饮美食")
        XCTAssertEqual(stats.topCategory?.amount, Decimal(string: "100.00"))
        XCTAssertEqual(stats.topMerchants.first?.name, "餐厅A")
        XCTAssertEqual(stats.topMerchants.first?.amount, Decimal(string: "80.00"))
        XCTAssertEqual(stats.topExpenseCategoryCount, 3)
        XCTAssertEqual(stats.averageDailyExpense, FinanceCalculationService.roundCurrency(Decimal(string: "100.00")! / 31))
    }

    func testDailyExpenseCalendarNetRefund() {
        let day = date(2026, 12, 24)
        let transactions = [
            tx("80.00", .expense, date(2026, 12, 24, 9)),
            tx("20.00", .expense, date(2026, 12, 24, 10)),
            tx("15.00", .refund, date(2026, 12, 24, 11)),
            tx("999.00", .expense, date(2026, 12, 25, 9))
        ]
        let total = StatisticsService.dailyExpense(transactions: transactions, day: day, calendar: calendar)
        XCTAssertEqual(total, Decimal(string: "85.00"))
    }

    func testOverBudgetStillAllowsManualSaving() throws {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        let category = CategoryRepository.fetchAll(in: context).first { $0.name == "餐饮美食" }!
        context.insert(MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "100.00")!))
        try context.save()

        let input = ManualTransactionInput(
            amount: Decimal(string: "500.00")!, type: .expense, merchant: "某餐厅",
            categoryID: category.id, transactionDate: date(2026, 12, 24),
            paymentMethod: "微信支付", platform: nil, remark: nil
        )
        let saved = try TransactionService.saveManual(input, context: context)
        XCTAssertEqual(saved.amount, Decimal(string: "500.00"))

        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: TransactionRepository.fetchAll(in: context),
            budgets: [MonthlyBudget(year: 2026, month: 12, amount: Decimal(string: "100.00")!)],
            categoryBudgets: [], categories: CategoryRepository.fetchAll(in: context),
            now: date(2026, 12, 24), calendar: calendar, warningThreshold: 0.8
        )
        XCTAssertEqual(snapshot.status, .over)
        XCTAssertEqual(snapshot.overAmount, Decimal(string: "400.00"))
    }
}
