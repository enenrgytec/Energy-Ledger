import XCTest
import SwiftData
@testable import EnergyLedger

/// 手动记账、编辑、删除、分类学习与自定义分类安全删除测试。
final class ManualTransactionTests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func category(named name: String, in context: ModelContext) throws -> EnergyLedger.Category {
        let all = CategoryRepository.fetchAll(in: context)
        return try XCTUnwrap(all.first { $0.name == name })
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        return calendar.date(from: comps)!
    }

    private func reviewCount(_ context: ModelContext) throws -> Int {
        let all = try context.fetch(FetchDescriptor<Transaction>())
        return all.filter { $0.verificationStatus == .needsReview && $0.status != .failed }.count
    }

    // MARK: - 新增

    func testCreateManualExpenseAndIncome() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let salary = try category(named: "工资收入", in: context)

        let expense = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "45.60")!, type: .expense, merchant: "某面馆",
                categoryID: food.id, transactionDate: date(2026, 12, 24, 12),
                paymentMethod: "微信支付", platform: nil, remark: "午餐", applyRuleToFuture: false
            ),
            context: context
        )
        XCTAssertEqual(expense.amount, Decimal(string: "45.60"))
        XCTAssertEqual(expense.type, .expense)
        XCTAssertEqual(expense.sourceKind, .manual)
        XCTAssertEqual(expense.verificationStatus, .confirmed)
        XCTAssertEqual(expense.status, .posted)
        XCTAssertTrue(expense.hasAmount)
        XCTAssertEqual(expense.paymentMethod, "微信支付")
        XCTAssertEqual(expense.remark, "午餐")

        let income = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "8000.00")!, type: .income, merchant: "某公司",
                categoryID: salary.id, transactionDate: date(2026, 12, 10, 9),
                paymentMethod: "银行卡", platform: nil, remark: "12月工资", applyRuleToFuture: false
            ),
            context: context
        )
        XCTAssertEqual(income.type, .income)
        XCTAssertEqual(income.status, .posted)

        let all = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.id == expense.id }?.amount, Decimal(string: "45.60"))
    }

    func testManualEntryValidation() throws {
        let context = try makeContext()
        let base = ManualTransactionInput(
            amount: 0, type: .expense, merchant: "测试", categoryID: nil,
            transactionDate: date(2026, 12, 24), paymentMethod: nil, platform: nil, remark: nil
        )
        XCTAssertThrowsError(try TransactionService.saveManual(base, context: context))

        var noMerchant = base
        noMerchant.amount = Decimal(string: "10.00")!
        noMerchant.merchant = "   "
        XCTAssertThrowsError(try TransactionService.saveManual(noMerchant, context: context))

        var unknownType = base
        unknownType.amount = Decimal(string: "10.00")!
        unknownType.merchant = "测试"
        unknownType.type = .unknown
        XCTAssertThrowsError(try TransactionService.saveManual(unknownType, context: context))
        XCTAssertTrue(TransactionRepository.fetchAll(in: context).isEmpty)
    }

    // MARK: - 编辑与删除

    func testEditExistingTransaction() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let shopping = try category(named: "购物消费", in: context)
        let original = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "30.00")!, type: .expense, merchant: "某小店",
                categoryID: food.id, transactionDate: date(2026, 12, 20), paymentMethod: nil, platform: nil, remark: nil,
                applyRuleToFuture: false
            ),
            context: context
        )
        let edited = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "68.00")!, type: .expense, merchant: "某商场",
                categoryID: shopping.id, transactionDate: date(2026, 12, 21, 15),
                paymentMethod: "支付宝", platform: "淘宝", remark: "改后备注", applyRuleToFuture: false
            ),
            editing: original,
            context: context
        )
        XCTAssertEqual(edited.id, original.id)
        XCTAssertEqual(edited.amount, Decimal(string: "68.00"))
        XCTAssertEqual(edited.merchant, "某商场")
        XCTAssertEqual(edited.categoryID, shopping.id)
        XCTAssertEqual(edited.paymentMethod, "支付宝")
        XCTAssertEqual(edited.platform, "淘宝")
        XCTAssertEqual(edited.remark, "改后备注")
        XCTAssertEqual(edited.verificationStatus, .edited)
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 1)
    }

    func testEditResolvesNeedsReviewTransaction() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let pending = Transaction(amount: 0, type: .unknown, merchant: "未知商户", transactionDate: date(2026, 12, 20),
                                  status: .needsReview, hasAmount: false, reviewReason: "金额缺失",
                                  verificationStatus: .needsReview)
        context.insert(pending)
        try context.save()
        XCTAssertEqual(try reviewCount(context), 1)

        let edited = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "25.00")!, type: .expense, merchant: "某早餐店",
                categoryID: food.id, transactionDate: date(2026, 12, 20, 8),
                paymentMethod: nil, platform: nil, remark: nil, applyRuleToFuture: false
            ),
            editing: pending,
            context: context
        )
        XCTAssertTrue(edited.hasAmount)
        XCTAssertEqual(edited.status, .posted)
        XCTAssertEqual(edited.verificationStatus, .edited)
        XCTAssertNil(edited.reviewReason)
        XCTAssertEqual(try reviewCount(context), 0)
    }

    func testDeleteTransaction() throws {
        let context = try makeContext()
        let tx = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "15.00")!, type: .expense, merchant: "某便利店",
                categoryID: nil, transactionDate: date(2026, 12, 20),
                paymentMethod: nil, platform: nil, remark: nil, applyRuleToFuture: false
            ),
            context: context
        )
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 1)
        try TransactionService.delete(tx, context: context)
        XCTAssertTrue(TransactionRepository.fetchAll(in: context).isEmpty)
    }

    // MARK: - 学习规则

    func testCategoryCorrectionIsLearnedAndAppliedToFuture() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let shopping = try category(named: "购物消费", in: context)
        _ = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "32.00")!, type: .expense, merchant: "某咖啡店",
                categoryID: shopping.id, transactionDate: date(2026, 12, 20),
                paymentMethod: nil, platform: nil, remark: nil, applyRuleToFuture: true
            ),
            context: context
        )
        let rules = try context.fetch(FetchDescriptor<UserClassificationRule>())
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.originalMerchant, "某咖啡店")
        XCTAssertEqual(rules.first?.correctedCategoryID, shopping.id)

        let categories = CategoryRepository.fetchAll(in: context)
        let result = CategoryClassifier.classify(
            merchant: "某咖啡店", type: .expense, productText: "拿铁咖啡",
            categories: categories, userRules: rules
        )
        XCTAssertEqual(result.categoryName, "购物消费")
        XCTAssertEqual(result.source, "用户规则")

        // 仅修改本笔：撤销已学习规则，后续恢复按默认关键词分类
        TransactionService.saveCategoryPreference(merchant: "某咖啡店", categoryID: food.id,
                                                  applyToFuture: false, context: context)
        let remainingRules = try context.fetch(FetchDescriptor<UserClassificationRule>())
        let remainingPrefs = try context.fetch(FetchDescriptor<CategoryPreference>())
        XCTAssertTrue(remainingRules.isEmpty)
        XCTAssertTrue(remainingPrefs.isEmpty)
        let after = CategoryClassifier.classify(
            merchant: "某咖啡店", type: .expense, productText: "拿铁咖啡",
            categories: categories, preferences: remainingPrefs, userRules: remainingRules
        )
        XCTAssertEqual(after.categoryName, "餐饮美食")
        XCTAssertNotEqual(after.source, "用户规则")
    }

    func testCorrectingSameMerchantUpdatesSingleRule() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let shopping = try category(named: "购物消费", in: context)
        TransactionService.saveCategoryPreference(merchant: "某咖啡店", categoryID: food.id, context: context)
        TransactionService.saveCategoryPreference(merchant: "某咖啡店", categoryID: shopping.id, context: context)
        let rules = try context.fetch(FetchDescriptor<UserClassificationRule>())
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.correctedCategoryID, shopping.id)
        XCTAssertEqual(rules.first?.hitCount, 2)
    }

    // MARK: - 自定义分类安全删除

    func testDeleteCustomCategoryMigratesTransactionsAndBudgets() throws {
        let context = try makeContext()
        let custom = EnergyLedger.Category(name: "宠物开支", icon: "pawprint.fill", color: "#FF9500",
                                           type: .expense, keywords: ["猫粮"], sortOrder: 99)
        context.insert(custom)
        try context.save()

        let tx = Transaction(amount: Decimal(string: "88.00")!, type: .expense, merchant: "宠物店",
                             categoryID: custom.id, transactionDate: date(2026, 12, 20))
        let budget = CategoryBudget(categoryID: custom.id, amount: Decimal(string: "300.00")!,
                                    year: 2026, month: 12)
        let rule = UserClassificationRule(originalMerchant: "宠物店", correctedCategoryID: custom.id)
        let preference = CategoryPreference(merchant: "宠物店", categoryID: custom.id)
        context.insert(tx)
        context.insert(budget)
        context.insert(rule)
        context.insert(preference)
        try context.save()

        CategoryRepository.deleteSafely(custom, in: context)

        let other = try category(named: "其他支出", in: context)
        let fetchedTx = try XCTUnwrap(TransactionRepository.fetchAll(in: context).first { $0.id == tx.id })
        XCTAssertEqual(fetchedTx.categoryID, other.id, "删除分类后账单必须迁移，不能丢失关联")
        XCTAssertEqual(fetchedTx.verificationStatus, .edited)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CategoryBudget>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<UserClassificationRule>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<CategoryPreference>()).isEmpty)
        XCTAssertFalse(CategoryRepository.fetchAll(in: context).contains { $0.id == custom.id })
    }

    func testProtectedFallbackCategoryCannotBeDeleted() throws {
        let context = try makeContext()
        let other = try category(named: "其他支出", in: context)
        XCTAssertTrue(CategoryRepository.isProtectedDefault(other))
        CategoryRepository.deleteSafely(other, in: context)
        XCTAssertTrue(CategoryRepository.fetchAll(in: context).contains { $0.id == other.id })
    }

    func testEnsureDefaultsPreservesUserEditedCategory() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        food.name = "我的餐饮"
        food.keywords = ["我的关键词"]
        try context.save()
        CategoryRepository.ensureDefaults(in: context)
        let all = CategoryRepository.fetchAll(in: context)
        XCTAssertEqual(all.filter { $0.name == "餐饮美食" }.count, 1, "缺失的默认分类会补齐")
        XCTAssertTrue(all.contains { $0.name == "我的餐饮" }, "用户改名后的分类不被覆盖")
    }
}
