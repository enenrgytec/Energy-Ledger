import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.0 方向识别、商户识别与 OCR 整链路测试（2.2 规则已更新）。
/// 重点回归：消费绝不能被识别成「其他收入」；有效金额一律自动入账，不进入待核实；缺失金额绝不伪造。
final class DirectionAndMerchantTests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    private func seedCategories() -> [EnergyLedger.Category] {
        CategoryRepository.defaultSeeds.enumerated().map { index, seed in
            EnergyLedger.Category(name: seed.name, icon: seed.icon, color: seed.color,
                                  type: seed.type, keywords: seed.keywords, sortOrder: index)
        }
    }

    private func categoryID(_ name: String, in categories: [EnergyLedger.Category]) -> UUID {
        categories.first { $0.name == name }!.id
    }

    // MARK: - 页面分类与方向

    func testMeituanWaimaiPageIsExpense() {
        let lines: [OCRLine] = [
            TestFixtures.line("美团外卖", y: 0.90, height: 0.020),
            TestFixtures.line("支付成功", y: 0.80, height: 0.030),
            TestFixtures.line("¥32.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：美团外卖", y: 0.50),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.pageType, .paymentSuccess)
        XCTAssertEqual(parsed.direction, .expense)
        XCTAssertEqual(parsed.type, .expense)
        XCTAssertEqual(parsed.platform, "美团外卖")
        XCTAssertEqual(parsed.merchant, "美团外卖")
        XCTAssertTrue(parsed.autoPostable, "阻断: \(parsed.blockingReasons)")

        let result = CategoryClassifier.classify(merchant: parsed.merchant ?? "", type: .expense,
                                                 platform: parsed.platform, categories: seedCategories())
        XCTAssertEqual(result.categoryName, "餐饮美食")
    }

    func testIncomePageStaysIncome() {
        let lines: [OCRLine] = [
            TestFixtures.line("收款成功", y: 0.80, height: 0.030),
            TestFixtures.line("¥200.00", y: 0.60, height: 0.045),
            TestFixtures.line("收款方：张三", y: 0.48),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.direction, .income)
        XCTAssertEqual(parsed.type, .income)
        XCTAssertFalse(parsed.direction == .expense)
    }

    func testMerchantNamedShouKuanFangIsNotIncomeEvidence() {
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", y: 0.80, height: 0.030),
            TestFixtures.line("¥28.00", y: 0.60, height: 0.045),
            TestFixtures.line("收款方：某便利店", y: 0.48),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let classified = TransactionDirectionClassifier.classify(lines: lines, status: .posted)
        XCTAssertEqual(classified.direction, .expense, "「收款方」是字段标签，不是收入证据")
    }

    func testRefundIsRefundNotIncome() {
        let classified = TransactionDirectionClassifier.classify(lines: TestFixtures.refundPage, status: .refunded)
        XCTAssertEqual(classified.direction, .refund)
        let parsed = TransactionParser.parse(lines: TestFixtures.refundPage,
                                             captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.type, .refund)
        let result = CategoryClassifier.classify(merchant: "某便利店", type: .refund, categories: seedCategories())
        XCTAssertEqual(result.categoryName, "退款收入")
    }

    func testUnknownDirectionNeverDefaultsToIncome() {
        let lines: [OCRLine] = [
            TestFixtures.line("¥20.00", y: 0.60, height: 0.045)
        ]
        let classified = TransactionDirectionClassifier.classify(lines: lines, status: .needsReview)
        XCTAssertEqual(classified.direction, .unknown)
        XCTAssertTrue(classified.isAmbiguous)
        let result = CategoryClassifier.classify(merchant: "未知商户", type: .unknown, categories: seedCategories())
        XCTAssertEqual(result.categoryName, "其他支出")
        XCTAssertNotEqual(result.categoryName, "其他收入")
    }

    // MARK: - 商户 / 商品分类优先级

    func testTaobaoShanggouFoodOrderIsFood() {
        let result = CategoryClassifier.classify(
            merchant: "淘宝闪购",
            type: .expense,
            platform: "淘宝闪购",
            productText: "麻辣烫套餐",
            categories: seedCategories()
        )
        XCTAssertEqual(result.categoryName, "餐饮美食")
    }

    func testTaobaoShanggouClothingProductBeatsPlatformDefault() {
        let result = CategoryClassifier.classify(
            merchant: "淘宝闪购",
            type: .expense,
            platform: "淘宝闪购",
            productText: "夏季连衣裙",
            categories: seedCategories()
        )
        XCTAssertEqual(result.categoryName, "购物消费", "具体商品优先于平台默认餐饮场景")
    }

    func testMarketplaceProductOverridesPlatform() {
        let cats = seedCategories()
        let digital = CategoryClassifier.classify(
            merchant: "京东", type: .expense, platform: "京东", productText: "无线鼠标", categories: cats
        )
        XCTAssertEqual(digital.categoryName, "数码产品")
        let food = CategoryClassifier.classify(
            merchant: "京东", type: .expense, platform: "京东", productText: "速溶咖啡", categories: cats
        )
        XCTAssertEqual(food.categoryName, "餐饮美食")
    }

    func testMeituanWaimaiProfileWorksWithoutProduct() {
        let cats = seedCategories()
        let result = CategoryClassifier.classify(merchant: "美团外卖", type: .expense, categories: cats)
        XCTAssertEqual(result.categoryName, "餐饮美食")
        let transport = CategoryClassifier.classify(merchant: "滴滴出行", type: .expense, categories: cats)
        XCTAssertEqual(transport.categoryName, "交通出行")
        let video = CategoryClassifier.classify(merchant: "腾讯视频", type: .expense, categories: cats)
        XCTAssertEqual(video.categoryName, "娱乐休闲")
    }

    func testExpenseFallbackIsNeverIncome() {
        let result = CategoryClassifier.classify(merchant: "完全未知的个体户", type: .expense, categories: seedCategories())
        XCTAssertEqual(result.categoryName, "其他支出")
        XCTAssertEqual(result.source, "默认")
    }

    func testUserRuleHasHighestPriority() {
        let cats = seedCategories()
        let shoppingID = categoryID("购物消费", in: cats)
        let rule = UserClassificationRule(originalMerchant: "星巴克咖啡", correctedCategoryID: shoppingID)
        let result = CategoryClassifier.classify(
            merchant: "星巴克咖啡", type: .expense, productText: "拿铁咖啡",
            categories: cats, userRules: [rule]
        )
        XCTAssertEqual(result.categoryName, "购物消费")
        XCTAssertEqual(result.source, "用户规则")
    }

    func testCustomMerchantRuleBeatsKeywords() {
        let cats = seedCategories()
        let petID = categoryID("日常用品", in: cats)
        let rule = MerchantRule(merchantName: "猫咖", categoryID: petID, keywords: ["猫咖"])
        let result = CategoryClassifier.classify(
            merchant: "猫咖", type: .expense, categories: cats, merchantRules: [rule]
        )
        XCTAssertEqual(result.categoryName, "日常用品")
        XCTAssertEqual(result.source, "商户规则")
    }

    // MARK: - 整链路（OCR 行 -> SwiftData）

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    func testProcessMeituanOrderPostsExpenseWithFoodCategory() throws {
        let context = try makeContext()
        let lines: [OCRLine] = [
            TestFixtures.line("美团外卖", y: 0.90, height: 0.020),
            TestFixtures.line("支付成功", y: 0.80, height: 0.030),
            TestFixtures.line("¥32.50", y: 0.62, height: 0.045),
            TestFixtures.line("商户：美团外卖", y: 0.50),
            TestFixtures.line("交易时间：2026-12-24 18:20", y: 0.34)
        ]
        let outcome = try TransactionService.process(lines: lines, now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else {
            return XCTFail("应自动入账，实际: \(outcome.summary)")
        }
        XCTAssertEqual(tx.amount, Decimal(string: "32.50"))
        XCTAssertEqual(tx.type, .expense)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        let categories = CategoryRepository.fetchAll(in: context)
        let category = categories.first { $0.id == tx.categoryID }
        XCTAssertEqual(category?.name, "餐饮美食")
        XCTAssertNotEqual(category?.name, "其他收入")
    }

    func testProcessUnknownDirectionAutoPostsAsExpenseNeverIncome() throws {
        // 2.2：只有金额、没有方向/商户证据时，按合理默认方向（支出）直接入账，不再进入待核实，绝不默认成收入。
        let context = try makeContext()
        let lines: [OCRLine] = [TestFixtures.line("¥20.00", y: 0.60, height: 0.045)]
        let outcome = try TransactionService.process(lines: lines, now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else {
            return XCTFail("有效金额应直接入账，实际: \(outcome.summary)")
        }
        XCTAssertEqual(tx.type, .expense, "方向不明默认支出，绝不默认收入")
        XCTAssertEqual(tx.status, .posted)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertEqual(tx.amount, Decimal(string: "20.00"))
        XCTAssertTrue(tx.hasAmount)
        XCTAssertTrue(tx.isCountedForFinance, "默认支出应直接计入统计/预算，用户可随时自行修改")
        XCTAssertNil(tx.reviewReason)
        let categories = CategoryRepository.fetchAll(in: context)
        let category = categories.first { $0.id == tx.categoryID }
        XCTAssertEqual(category?.name, "其他支出")
        XCTAssertNotEqual(category?.name, "其他收入")
    }

    func testProcessMissingAmountKeepsHasAmountFalse() throws {
        let context = try makeContext()
        let lines: [OCRLine] = [
            TestFixtures.line("支付成功", y: 0.80, height: 0.030),
            TestFixtures.line("商户：某便利店", y: 0.50),
            TestFixtures.line("2026-12-24 18:20", y: 0.34)
        ]
        let outcome = try TransactionService.process(lines: lines, now: TestFixtures.captureDate, context: context)
        guard case .needsReview(let tx) = outcome else {
            return XCTFail("金额缺失必须保存待核实，实际: \(outcome.summary)")
        }
        XCTAssertFalse(tx.hasAmount, "不得把缺失金额伪装成 0 元正常账单")
        XCTAssertEqual(tx.amount, 0)
        XCTAssertEqual(tx.verificationStatus, .needsReview)
        XCTAssertNotNil(tx.reviewReason)
        XCTAssertFalse(tx.isCountedForFinance)
    }

    func testProcessFailedPaymentCreatesNoTransaction() throws {
        let context = try makeContext()
        _ = try TransactionService.process(lines: TestFixtures.failedPayment, now: TestFixtures.captureDate, context: context)
        let fetched = TransactionRepository.fetchAll(in: context)
        XCTAssertTrue(fetched.isEmpty)
    }

    func testProcessRefundSavesAsRefundNotIncome() throws {
        let context = try makeContext()
        let outcome = try TransactionService.process(lines: TestFixtures.refundPage, now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else {
            return XCTFail("退款金额有效应直接入账（退款类型），实际: \(outcome.summary)")
        }
        XCTAssertEqual(tx.type, .refund)
        XCTAssertEqual(tx.status, .refunded)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertNotEqual(tx.type, .income)
        let categories = CategoryRepository.fetchAll(in: context)
        XCTAssertEqual(categories.first { $0.id == tx.categoryID }?.name, "退款收入")
        XCTAssertEqual(FinanceCalculationService.incomeTotal(in: .distantPast...Date.distantFuture, transactions: [tx]), 0,
                       "退款不得计入收入")
    }
}
