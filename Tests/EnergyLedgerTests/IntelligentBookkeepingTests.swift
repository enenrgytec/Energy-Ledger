import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.1：语音记账、照片统一入账、左滑删除撤销与自动入账回归测试。
final class IntelligentBookkeepingTests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    // MARK: - 语音解析

    func testVoiceParserExamples() {
        let now = TestFixtures.captureDate
        let lunch = VoiceTransactionParser.parse("今天中午吃饭花了28块5", now: now, calendar: calendar)
        XCTAssertEqual(lunch.count, 1)
        XCTAssertEqual(lunch[0].amount, Decimal(string: "28.5"))
        XCTAssertEqual(lunch[0].type, .expense)
        XCTAssertEqual(lunch[0].categoryHint, "餐饮美食")
        XCTAssertEqual(lunch[0].merchant, "未知商户")
        XCTAssertEqual(lunch[0].remark, "中午吃饭")
        XCTAssertEqual(lunch[0].sourceKind, .voice)

        let taxi = VoiceTransactionParser.parse("昨天打车花了18元", now: now, calendar: calendar)
        XCTAssertEqual(taxi[0].amount, 18)
        XCTAssertEqual(taxi[0].type, .expense)
        XCTAssertEqual(taxi[0].categoryHint, "交通出行")
        let taxiDay = calendar.component(.day, from: taxi[0].transactionDate)
        XCTAssertEqual(taxiDay, calendar.component(.day, from: now) - 1)

        let living = VoiceTransactionParser.parse("今天收到生活费1000元", now: now, calendar: calendar)
        XCTAssertEqual(living[0].amount, 1000)
        XCTAssertEqual(living[0].type, .income)
        XCTAssertEqual(living[0].categoryHint, "生活费")
        XCTAssertEqual(living[0].merchant, "生活费")

        let coffee = VoiceTransactionParser.parse("刚刚买了一杯瑞幸咖啡，花了16元", now: now, calendar: calendar)
        XCTAssertEqual(coffee[0].amount, 16)
        XCTAssertEqual(coffee[0].type, .expense)
        XCTAssertEqual(coffee[0].merchant, "瑞幸咖啡")
        XCTAssertEqual(coffee[0].categoryHint, "餐饮美食")

        let transfer = VoiceTransactionParser.parse("给朋友转账50元", now: now, calendar: calendar)
        XCTAssertEqual(transfer[0].amount, 50)
        XCTAssertEqual(transfer[0].type, .transfer)
        XCTAssertEqual(transfer[0].merchant, "朋友")
        XCTAssertEqual(transfer[0].categoryHint, "资金往来")

        let repay = VoiceTransactionParser.parse("朋友还了我100元", now: now, calendar: calendar)
        XCTAssertEqual(repay[0].amount, 100)
        XCTAssertEqual(repay[0].type, .income)
        XCTAssertEqual(repay[0].merchant, "朋友")
        XCTAssertEqual(repay[0].categoryHint, "资金往来")
    }

    func testVoiceChineseNumbersAndUnits() {
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "二十八块五"), Decimal(string: "28.5"))
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "一百二十元"), 120)
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "三千五百元"), 3500)
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "五毛"), Decimal(string: "0.5"))
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "3元5角"), Decimal(string: "3.5"))
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "两块五"), Decimal(string: "2.5"))
        XCTAssertEqual(VoiceTransactionParser.extractAmount(from: "花了¥16.80"), Decimal(string: "16.80"))
        XCTAssertNil(VoiceTransactionParser.extractAmount(from: "今天天气不错"))
    }

    func testVoiceMultiTransactionSplitDoesNotFabricate() {
        let drafts = VoiceTransactionParser.parse("今天吃饭花了20元，打车花了15元", now: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts[0].amount, 20)
        XCTAssertEqual(drafts[1].amount, 15)
        XCTAssertEqual(drafts[1].categoryHint, "交通出行")

        let none = VoiceTransactionParser.parse("今天天气不错", now: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(none.count, 1)
        XCTAssertNil(none[0].amount, "无金额不得编造金额")
    }

    func testVoiceIngestionAutoSavesAndClassifies() throws {
        let context = try makeContext()
        let drafts = VoiceTransactionParser.parse("今天收到生活费1000元", now: TestFixtures.captureDate, calendar: calendar)
        let outcomes = try TransactionIngestionService.ingest(drafts, now: TestFixtures.captureDate, context: context)
        XCTAssertEqual(outcomes.count, 1)
        guard case .posted(let tx) = outcomes[0] else {
            return XCTFail("收入生活费应直接自动入账：\(outcomes[0].summary)")
        }
        XCTAssertEqual(tx.type, .income)
        XCTAssertEqual(tx.amount, 1000)
        XCTAssertEqual(tx.sourceKind, .voice)
        let categories = CategoryRepository.fetchAll(in: context)
        XCTAssertEqual(categories.first { $0.id == tx.categoryID }?.name, "生活费")
        XCTAssertEqual(FinanceCalculationService.incomeTotal(in: .distantPast...Date.distantFuture, transactions: [tx]), 1000)

        let lunchDrafts = VoiceTransactionParser.parse("今天中午吃饭花了28块5", now: TestFixtures.captureDate, calendar: calendar)
        let lunchOutcomes = try TransactionIngestionService.ingest(lunchDrafts, now: TestFixtures.captureDate, context: context)
        guard case .posted(let lunch) = lunchOutcomes[0] else {
            return XCTFail("商户未知但金额有效应直接入账，不再进入待核实：\(lunchOutcomes[0].summary)")
        }
        XCTAssertEqual(lunch.type, .expense)
        XCTAssertEqual(lunch.amount, Decimal(string: "28.5"))
        XCTAssertEqual(lunch.verificationStatus, .confirmed)
        XCTAssertNil(lunch.reviewReason)
        XCTAssertEqual(lunch.categoryID, categories.first { $0.name == "餐饮美食" }?.id)
        XCTAssertTrue(lunch.isCountedForFinance)
        XCTAssertEqual(lunch.sourceKind, .voice)
    }

    // MARK: - 照片/相册统一入账

    func testPhotoDraftImageHashPlusTransactionDeduplication() throws {
        let context = try makeContext()
        let draft = TransactionDraft(
            amount: Decimal(string: "16")!,
            type: .expense,
            merchant: "瑞幸咖啡",
            categoryHint: "餐饮美食",
            transactionDate: TestFixtures.captureDate,
            paymentMethod: "零钱",
            platform: "微信支付",
            remark: "瑞幸咖啡订单",
            originalDescription: "瑞幸咖啡订单",
            transactionIdentifier: nil,
            imageHash: "hash-photo-1",
            sourceKind: .photo
        )
        let first = try TransactionIngestionService.ingest([draft], now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = first[0] else {
            return XCTFail("照片识别金额有效应直接入账：\(first[0].summary)")
        }
        XCTAssertEqual(tx.sourceKind, .photo)
        XCTAssertEqual(tx.merchant, "瑞幸咖啡")
        XCTAssertEqual(tx.screenshotHash, "hash-photo-1")

        let again = try TransactionIngestionService.ingest([draft], now: TestFixtures.captureDate, context: context)
        guard case .duplicate(_, let reason) = again[0] else {
            return XCTFail("相同图片且交易信息相同应判重：\(again[0].summary)")
        }
        XCTAssertEqual(reason, .screenshotHash)

        // 同一张图片但交易信息不同（金额不同）不得被判重
        var other = draft
        other.amount = Decimal(string: "22")!
        let second = try TransactionIngestionService.ingest([other], now: TestFixtures.captureDate, context: context)
        XCTAssertNotNil(second[0].transaction)
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 2)
    }

    func testPhotoDraftUnknownDirectionDefaultsToExpenseNeverIncome() throws {
        // 2.2：方向不明但金额有效 → 按支出直接入账（可计入统计），绝不进入待核实，更绝不默认成收入。
        let context = try makeContext()
        let draft = TransactionDraft(
            amount: 40,
            type: .unknown,
            merchant: "某商户",
            categoryHint: "其他支出",
            transactionDate: TestFixtures.captureDate,
            paymentMethod: nil,
            platform: nil,
            remark: "截图",
            originalDescription: "截图",
            transactionIdentifier: nil,
            imageHash: "hash-photo-2",
            sourceKind: .photo
        )
        let outcomes = try TransactionIngestionService.ingest([draft], now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcomes[0] else {
            return XCTFail("金额有效应直接入账：\(outcomes[0].summary)")
        }
        XCTAssertEqual(tx.type, .expense, "方向不明默认支出，绝不能是收入")
        XCTAssertNotEqual(tx.type, .income)
        XCTAssertEqual(tx.status, .posted)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertEqual(tx.amount, 40)
        XCTAssertTrue(tx.isCountedForFinance)
        XCTAssertNil(tx.reviewReason)

        let noAmount = TransactionDraft(
            amount: nil, type: .expense, merchant: "某商户", categoryHint: nil,
            transactionDate: TestFixtures.captureDate, paymentMethod: nil, platform: nil,
            remark: nil, originalDescription: nil, transactionIdentifier: nil, imageHash: "hash-photo-3",
            sourceKind: .photo
        )
        let ignored = try TransactionIngestionService.ingest([noAmount], now: TestFixtures.captureDate, context: context)
        guard case .ignored = ignored[0] else {
            return XCTFail("无金额不得伪造账单")
        }
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 1)
    }

    // MARK: - 左滑删除与撤销

    @MainActor
    func testSwipeDeleteAndUndoRestoresOriginalTransaction() throws {
        let context = try makeContext()
        let categoryID = CategoryRepository.fetchAll(in: context).first { $0.name == "餐饮美食" }?.id
        let tx = Transaction(
            amount: Decimal(string: "28.50")!,
            type: .expense,
            merchant: "朴大叔拌饭",
            categoryID: categoryID,
            platform: nil,
            transactionDate: TestFixtures.captureDate,
            remark: "朴大叔拌饭消费",
            source: "Excel 导入",
            status: .posted,
            isVerified: true,
            verificationStatus: .confirmed,
            originalDescription: "朴大叔拌饭消费",
            originalCategory: "餐饮"
        )
        context.insert(tx)
        try context.save()

        let vm = TransactionViewModel()
        vm.bind(context)
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 1)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "28.50"))

        vm.deleteWithUndo(tx)
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 0, "删除后立即从数据库移除")
        XCTAssertTrue(vm.sections.isEmpty)
        XCTAssertEqual(vm.totalExpense, 0)
        XCTAssertNotNil(vm.lastDeleted)

        vm.undoDelete()
        let restored = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.amount, Decimal(string: "28.50"))
        XCTAssertEqual(restored.first?.merchant, "朴大叔拌饭")
        XCTAssertEqual(restored.first?.originalCategory, "餐饮")
        XCTAssertEqual(restored.first?.originalDescription, "朴大叔拌饭消费")
        XCTAssertNil(vm.lastDeleted)
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 1)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "28.50"))
    }

    // MARK: - 多来源统一入口

    func testMultiSourceDraftsShareSingleDatabaseAndSourceKinds() throws {
        let context = try makeContext()
        let date = TestFixtures.captureDate
        let drafts: [TransactionDraft] = [
            TransactionDraft(amount: 18, type: .expense, merchant: "瑞幸咖啡", categoryHint: "餐饮美食", transactionDate: date, sourceKind: .voice),
            TransactionDraft(amount: 20, type: .expense, merchant: "滴滴出行", categoryHint: "交通出行", transactionDate: date, paymentMethod: "微信支付", imageHash: "img-a", sourceKind: .photo),
            TransactionDraft(amount: 3000, type: .income, merchant: "某公司", categoryHint: "工资收入", transactionDate: date, sourceKind: .voice),
            TransactionDraft(amount: 25, type: .expense, merchant: "未知商户", categoryHint: "其他支出", transactionDate: date, imageHash: "img-b", sourceKind: .photo)
        ]
        let outcomes = try TransactionIngestionService.ingest(drafts, now: date, context: context)
        XCTAssertEqual(outcomes.count, 4)
        let saved = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(saved.count, 4)
        XCTAssertEqual(saved.filter { $0.sourceKind == .voice }.count, 2)
        XCTAssertEqual(saved.filter { $0.sourceKind == .photo }.count, 2)
        XCTAssertEqual(FinanceCalculationService.expenseNet(in: .distantPast...Date.distantFuture, transactions: saved), 63)
        XCTAssertEqual(FinanceCalculationService.incomeTotal(in: .distantPast...Date.distantFuture, transactions: saved), 3000)
    }
}
