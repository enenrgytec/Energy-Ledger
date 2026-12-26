import XCTest
import SwiftData
import UIKit
@testable import EnergyLedger

/// 2.7：账单 Tab 性能优化（当前月优先 + 60 条分页 + 版本化缓存 + O(N) 单次聚合）、
/// 校园卡流水真实截图 OCR（一图 7 笔，合计 25.55）与批量入库、
/// 首页近七日柱顶金额标签、统计点击后的整段收支汇总与列表同范围一致性。
final class BookkeepingV27Tests: XCTestCase {
    private var cal: Calendar { Calendar.current }

    // MARK: - 夹具与工具

    private func day(_ year: Int, _ month: Int, _ dayValue: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0,
                     calendar: Calendar? = nil) -> Date {
        let c = calendar ?? cal
        var comps = DateComponents()
        comps.calendar = c
        comps.timeZone = c.timeZone
        comps.year = year
        comps.month = month
        comps.day = dayValue
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return c.date(from: comps)!
    }

    private func line(_ text: String, y: CGFloat, x: CGFloat = 0.04, width: CGFloat = 0.5,
                      height: CGFloat = 0.03, confidence: Float = 0.97) -> OCRLine {
        OCRLine(text: text, confidence: confidence,
                boundingBox: CGRect(x: x, y: y - height / 2, width: width, height: height))
    }

    private func makeContext() throws -> ModelContext {
        LedgerDataCache.shared.resetForTesting()
        LedgerDataVersion.bump()
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func fixtureData(_ name: String) throws -> Data {
        let bundleURL = Bundle(for: BookkeepingV27Tests.self).resourceURL?
            .appendingPathComponent("Fixtures/\(name)")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        let url = [bundleURL, sourceURL].compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard let url else { throw XCTSkip("缺少测试夹具 \(name)") }
        return try Data(contentsOf: url)
    }

    private func tx(
        _ amount: String,
        _ type: TransactionType = .expense,
        merchant: String = "测试商户",
        at date: Date,
        status: TransactionStatus = .posted,
        hasAmount: Bool = true,
        includeInIncomeExpense: Bool? = nil,
        includeInBudget: Bool? = nil,
        verification: VerificationStatus? = nil,
        related: UUID? = nil
    ) -> Transaction {
        Transaction(
            amount: Decimal(string: amount)!,
            type: type,
            merchant: merchant,
            transactionDate: date,
            status: status,
            isVerified: true,
            hasAmount: hasAmount,
            relatedTransactionID: related,
            verificationStatus: verification,
            includeInIncomeExpense: includeInIncomeExpense,
            includeInBudget: includeInBudget
        )
    }

    private func postedCount(_ outcomes: [ImportOutcome]) -> Int {
        outcomes.filter { if case .posted = $0 { return true }; return false }.count
    }

    private func duplicateCount(_ outcomes: [ImportOutcome]) -> Int {
        outcomes.filter { if case .duplicate = $0 { return true }; return false }.count
    }

    /// 输出实测数据到 stderr（xcodebuild 日志可见；不使用 print）
    private func report(_ text: String) {
        FileHandle.standardError.write(Data(("V27_PERF " + text + "\n").utf8))
    }

    // MARK: - 一、校园卡流水 OCR（真实截图）

    /// 真实校园卡流水截图（Tests/Fixtures/campus_card_7.png）必须逐笔识别 7 笔，合计 25.55，两日 14.00 / 11.55。
    func testCampusCardRealScreenshotRecognizesSevenTransactionsAndTotals() async throws {
        let data = try fixtureData("campus_card_7.png")
        let result = try await CampusCardOCRService.recognize(imageData: data)
        let dump = result.recognizedLines.joined(separator: " | ")
        XCTAssertEqual(result.records.count, 7, "应识别 7 笔，实际 \(result.records.count)；OCR=\(dump)")

        // (日期, 时间, 商户, 金额)
        let expected: [(String, String, String, String)] = [
            ("2026-12-25", "11:57:50", "学一食堂二层15", "2.00"),
            ("2026-12-25", "09:32:51", "学一食堂一层10", "12.00"),
            ("2026-12-24", "23:32:00", "德士能公寓浴室", "0.75"),
            ("2026-12-24", "08:29:25", "学一食堂一层5", "2.50"),
            ("2026-12-24", "08:29:10", "学一食堂一层3", "2.50"),
            ("2026-12-24", "08:28:25", "学一食堂一层26", "0.80"),
            ("2026-12-24", "08:27:51", "学一食堂一层13", "5.00")
        ]
        for item in expected {
            guard let record = result.records.first(where: { $0.dateText == item.0 && $0.timeText == item.1 }) else {
                XCTFail("缺少交易 \(item.0) \(item.1) \(item.2) \(item.3)；OCR=\(dump)")
                continue
            }
            XCTAssertEqual(record.merchant, item.2, "商户错误 \(record.timeText)；OCR=\(dump)")
            XCTAssertEqual(record.amount, Decimal(string: item.3), "金额错误 \(record.timeText)；OCR=\(dump)")
            XCTAssertEqual(record.type, .expense)
            XCTAssertNotEqual(record.amount, record.balance, "余额绝不能作为交易金额")
        }
        XCTAssertTrue(result.records.allSatisfy { $0.type == .expense })
        XCTAssertTrue(result.records.allSatisfy { $0.merchant != "校园卡消费" && $0.merchant != "校园卡充值" }, "真实截图商户不应回退为兜底名称")
        XCTAssertEqual(result.totalExpense, Decimal(string: "25.55"), "七笔支出合计 25.55")
        XCTAssertEqual(result.totalIncome, 0)

        let byDay = Dictionary(grouping: result.records, by: \.dateText)
        XCTAssertEqual(byDay["2026-12-25"]?.count, 2)
        XCTAssertEqual(byDay["2026-12-25"]?.reduce(Decimal(0)) { $0 + $1.amount }, Decimal(string: "14.00"), "12-25 两笔合计 14.00")
        XCTAssertEqual(byDay["2026-12-24"]?.count, 5)
        XCTAssertEqual(byDay["2026-12-24"]?.reduce(Decimal(0)) { $0 + $1.amount }, Decimal(string: "11.55"), "12-24 五笔合计 11.55")

        // 余额单独记录且不是金额
        XCTAssertEqual(result.records.compactMap(\.balance).first, Decimal(string: "180.66"))
        XCTAssertFalse(result.records.contains { $0.amount == Decimal(string: "180.66") }, "余额 180.66 不得被当作交易金额")
        XCTAssertFalse(result.records.contains { $0.amount == Decimal(string: "15") || $0.amount == Decimal(string: "10") || $0.amount == Decimal(string: "26") || $0.amount == Decimal(string: "13") },
                       "商户末尾窗口号 15/10/26/13 不得被当作金额")

        // 分类 / 账户 / 支付方式
        let canteen = result.records.filter { $0.merchant.contains("食堂") }
        XCTAssertEqual(canteen.count, 6)
        XCTAssertTrue(canteen.allSatisfy { $0.categoryHint == "餐饮美食" })
        XCTAssertTrue(canteen.allSatisfy { $0.paymentMethod == "扫码支付" })
        let bath = try XCTUnwrap(result.records.first { $0.merchant.contains("浴室") })
        XCTAssertEqual(bath.categoryHint, "生活服务")
        XCTAssertEqual(bath.paymentMethod, "代扣代缴")
        XCTAssertTrue(result.records.allSatisfy { $0.account == "卡账户" })
        for record in result.records {
            for banned in CampusCardOCRService.merchantBlacklist {
                XCTAssertNotEqual(record.merchant, banned, "状态/账户词不得成为商户")
            }
            XCTAssertFalse(record.merchant.contains("卡账户"))
            XCTAssertFalse(record.merchant.contains("扫码支付"))
            XCTAssertFalse(record.merchant.contains("代扣代缴"))
            XCTAssertFalse(record.merchant.contains("余额"))
            XCTAssertFalse(record.merchant.contains("2026"))
        }
        // 识别结果时间按倒序排列
        let dates = result.records.map(\.transactionDate)
        XCTAssertEqual(dates, dates.sorted(by: >))
    }

    /// 真实截图识别的 7 笔必须真正写入 SwiftData 并立即显示在账单页（日期标题收支、总计、统计口径一致）。
    @MainActor
    func testCampusCardPersistsSevenBillsIntoDatabaseAndAppearsInLedgerList() async throws {
        let context = try makeContext()
        let data = try fixtureData("campus_card_7.png")
        let result = try await CampusCardOCRService.recognize(imageData: data)
        XCTAssertEqual(result.records.count, 7)
        let hash = ScreenshotProcessor.sha256Hex(of: data) ?? "campus-hash"
        let drafts = result.drafts(imageHash: hash)
        XCTAssertEqual(drafts.count, 7)
        XCTAssertTrue(drafts.allSatisfy { $0.sourceKind == .campusCard })
        XCTAssertTrue(drafts.allSatisfy { $0.transactionIdentifier?.hasPrefix("CAMPUS-") == true })

        let outcomes = try TransactionIngestionService.ingest(drafts, now: Date(), checkBudgetAlerts: false, context: context)
        XCTAssertEqual(postedCount(outcomes), 7, "识别到有效金额直接批量保存 7 笔（不逐笔确认）")
        XCTAssertEqual(duplicateCount(outcomes), 0)
        XCTAssertEqual(TransactionRepository.count(in: context), 7)

        let stored = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(stored.count, 7)
        XCTAssertEqual(stored.reduce(Decimal(0)) { $0 + $1.amount }, Decimal(string: "25.55"))
        XCTAssertTrue(stored.allSatisfy {
            $0.type == .expense && $0.status == .posted && $0.verificationStatus == .confirmed && $0.isVerified
        }, "有效金额直接入账为正常已确认账单")
        XCTAssertTrue(stored.allSatisfy { $0.source == "校园卡识别" && $0.sourceKind == .campusCard })
        XCTAssertTrue(stored.allSatisfy { $0.transactionIdentifier?.hasPrefix("CAMPUS-") == true })
        XCTAssertEqual(Set(stored.map(\.transactionIdentifier)).count, 7, "每笔有唯一标识")

        let categories = CategoryRepository.fetchAll(in: context)
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let canteen = stored.filter { $0.merchant.contains("食堂") }
        XCTAssertEqual(canteen.count, 6)
        XCTAssertTrue(canteen.allSatisfy { $0.categoryID.flatMap { names[$0] } == "餐饮美食" })
        let bath = try XCTUnwrap(stored.first { $0.merchant.contains("浴室") })
        XCTAssertEqual(bath.categoryID.flatMap { names[$0] }, "生活服务")
        XCTAssertEqual(bath.paymentMethod, "代扣代缴")
        XCTAssertEqual(bath.platform, "卡账户")
        XCTAssertTrue((bath.remark ?? "").contains("卡账户"))
        XCTAssertTrue((bath.remark ?? "").contains("代扣代缴"))
        XCTAssertTrue((bath.remark ?? "").contains("余额"))
        XCTAssertEqual(bath.merchant, "德士能公寓浴室")

        // 保存后立即刷新账单页（真实 SwiftData 读取 + 日期分组）
        let vm = TransactionViewModel()
        vm.bind(context)
        let items = vm.sections.flatMap(\.items)
        XCTAssertEqual(items.count, 7, "7 笔全部显示在账单页")
        XCTAssertEqual(Set(items.map(\.id)), Set(stored.map(\.id)))
        XCTAssertEqual(vm.sections.count, 2, "12-25 与 12-24 两个日期分组")
        let section25 = try XCTUnwrap(vm.sections.first { $0.title.contains("12月25日") })
        let section24 = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(section25.expense, Decimal(string: "14.00"))
        XCTAssertEqual(section24.expense, Decimal(string: "11.55"))
        XCTAssertEqual(section25.items.count, 2)
        XCTAssertEqual(section24.items.count, 5)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "25.55"))
        XCTAssertEqual(vm.totalIncome, 0)

        // 预算 / 统计口径一致
        let dec25 = FinanceCalculationService.calculateDailySummary(transactions: stored, for: day(2026, 12, 25), calendar: cal)
        let dec24 = FinanceCalculationService.calculateDailySummary(transactions: stored, for: day(2026, 12, 24), calendar: cal)
        XCTAssertEqual(dec25.totalExpense, Decimal(string: "14.00"))
        XCTAssertEqual(dec24.totalExpense, Decimal(string: "11.55"))
        let month = FinanceCalculationService.calculateMonthlySummary(transactions: stored, for: day(2026, 12, 25), calendar: cal)
        XCTAssertEqual(month.totalExpense, Decimal(string: "25.55"))
        let stat = StatisticsViewModel()
        stat.bind(context)
        stat.anchorDate = day(2026, 12, 25)
        stat.period = .month
        stat.refresh()
        XCTAssertEqual(stat.summary?.totalExpense, Decimal(string: "25.55"))
        let budget = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: stored, budgets: [], categoryBudgets: [],
            categories: categories, now: day(2026, 12, 25), calendar: cal
        )
        XCTAssertEqual(budget.spent, Decimal(string: "25.55"), "校园卡消费计入预算支出")

        // 重复导入同一截图：按「日期+时间+金额+商户+方向」全部跳过，不产生重复账单
        let again = try TransactionIngestionService.ingest(
            result.drafts(imageHash: hash), now: Date(), checkBudgetAlerts: false, context: context
        )
        XCTAssertEqual(postedCount(again), 0)
        XCTAssertEqual(duplicateCount(again), 7)
        XCTAssertEqual(TransactionRepository.count(in: context), 7)
    }

    /// 余额与商户窗口号不得作为金额；真实截图的每笔余额独立于交易金额。
    func testCampusCardNeverTreatsBalanceOrWindowDigitsAsAmount() throws {
        XCTAssertNil(CampusCardOCRService.scanAmount("学一食堂二层15"))
        XCTAssertNil(CampusCardOCRService.scanAmount("余额：180.66"))
        XCTAssertNil(CampusCardOCRService.scanAmount("2026-12-25"))
        XCTAssertNil(CampusCardOCRService.scanAmount("11:57:50"))
        XCTAssertNil(CampusCardOCRService.scanAmount("卡账户 - 扫码支付"))

        let parsed = try XCTUnwrap(CampusCardOCRService.scanAmount("-2.00—学一食堂二层15"))
        XCTAssertEqual(parsed.amount, Decimal(string: "2.00"))
        XCTAssertEqual(parsed.sign, "-")
        XCTAssertEqual(CampusCardOCRService.cleanMerchantCandidate(parsed.remainder), "学一食堂二层15")
        XCTAssertEqual(CampusCardOCRService.scanAmount("-2.00")?.amount, Decimal(string: "2.00"))
        let plain = try XCTUnwrap(CampusCardOCRService.scanAmount("2.00"))
        XCTAssertEqual(plain.amount, Decimal(string: "2.00"))
        XCTAssertNil(plain.sign)

        // 单笔合成版式：左侧日期/时间，中间金额—商户，次行账户—支付方式，右侧余额
        let lines = [
            line("2026-12-25", y: 0.90, x: 0.03),
            line("11:57:50", y: 0.84, x: 0.06),
            line("-2.00—学一食堂二层15", y: 0.90, x: 0.30, width: 0.45),
            line("卡账户 - 扫码支付", y: 0.84, x: 0.30, width: 0.35),
            line("余额：180.66", y: 0.84, x: 0.75, width: 0.22)
        ]
        let result = try CampusCardOCRService.recognize(lines: lines, now: day(2026, 12, 26), calendar: cal)
        XCTAssertEqual(result.records.count, 1)
        let record = try XCTUnwrap(result.records.first)
        XCTAssertEqual(record.amount, Decimal(string: "2.00"), "金额是 -2.00，不是余额 180.66，也不是窗口号 15")
        XCTAssertEqual(record.balance, Decimal(string: "180.66"))
        XCTAssertEqual(record.merchant, "学一食堂二层15")
        XCTAssertEqual(record.type, .expense)
        XCTAssertEqual(record.account, "卡账户")
        XCTAssertEqual(record.paymentMethod, "扫码支付")
        XCTAssertEqual(record.dateText, "2026-12-25")
        XCTAssertEqual(record.timeText, "11:57:50")
        XCTAssertEqual(result.totalExpense, Decimal(string: "2.00"))
        XCTAssertEqual(result.balance, Decimal(string: "180.66"))

        // OCR 将负号识别成「一」、全角破折号、缺空格等情况
        let fuzzy = [
            line("2026-12-24", y: 0.70, x: 0.03),
            line("08:29:10", y: 0.64, x: 0.06),
            line("一2.50——学一食堂一层3", y: 0.70, x: 0.30, width: 0.45),
            line("卡账户-扫码支付", y: 0.64, x: 0.30, width: 0.35),
            line("余额 197.91", y: 0.64, x: 0.75, width: 0.22)
        ]
        let fuzzyResult = try CampusCardOCRService.recognize(lines: fuzzy, now: day(2026, 12, 26), calendar: cal)
        let fuzzyRecord = try XCTUnwrap(fuzzyResult.records.first)
        XCTAssertEqual(fuzzyRecord.amount, Decimal(string: "2.50"))
        XCTAssertEqual(fuzzyRecord.type, .expense)
        XCTAssertEqual(fuzzyRecord.merchant, "学一食堂一层3")
        XCTAssertEqual(fuzzyRecord.balance, Decimal(string: "197.91"))
    }

    /// 正数充值/补助 → 收入；卡账户/扫码支付/代扣代缴/余额/日期等永不成为商户。
    func testCampusCardIncomeAndBlacklistedAccountWords() throws {
        let lines = [
            // 12-25 圈存充值 +100.00（带 + 号与「充值」）
            line("2026-12-25", y: 0.92, x: 0.03),
            line("08:00:00", y: 0.86, x: 0.06),
            line("+100.00—校园卡充值", y: 0.92, x: 0.30, width: 0.45),
            line("卡账户 - 圈存", y: 0.86, x: 0.30, width: 0.35),
            line("余额：280.66", y: 0.86, x: 0.75, width: 0.22),
            // 12-24 补助 50.00（无符号，仅靠「补助」判定收入；金额行没有商户文本）
            line("2026-12-24", y: 0.62, x: 0.03),
            line("09:00:00", y: 0.56, x: 0.06),
            line("50.00", y: 0.62, x: 0.30, width: 0.15),
            line("卡账户 - 补助", y: 0.56, x: 0.30, width: 0.35),
            line("余额：230.66", y: 0.56, x: 0.75, width: 0.22)
        ]
        let result = try CampusCardOCRService.recognize(lines: lines, now: day(2026, 12, 26), calendar: cal)
        XCTAssertEqual(result.records.count, 2)
        let top = try XCTUnwrap(result.records.first { $0.dateText == "2026-12-25" })
        XCTAssertEqual(top.type, .income)
        XCTAssertEqual(top.amount, Decimal(string: "100.00"))
        XCTAssertEqual(top.categoryHint, "其他收入")
        XCTAssertNotEqual(top.merchant, "扫码支付")
        XCTAssertNotEqual(top.merchant, "卡账户")
        XCTAssertEqual(top.paymentMethod, "圈存")
        let subsidy = try XCTUnwrap(result.records.first { $0.dateText == "2026-12-24" })
        XCTAssertEqual(subsidy.type, .income, "补助应识别为收入")
        XCTAssertEqual(subsidy.amount, Decimal(string: "50.00"))
        XCTAssertFalse(subsidy.merchant.contains("卡账户"))
        XCTAssertEqual(subsidy.paymentMethod, "补助")
        XCTAssertEqual(result.totalIncome, Decimal(string: "150.00"))
        XCTAssertEqual(result.totalExpense, 0)
        for record in result.records {
            for banned in CampusCardOCRService.merchantBlacklist {
                XCTAssertNotEqual(record.merchant, banned)
            }
            XCTAssertFalse(record.merchant.contains("卡账户"))
            XCTAssertFalse(record.merchant.contains("余额"))
        }
        // 草稿方向与分类提示
        let drafts = result.drafts(imageHash: "income-hash")
        XCTAssertTrue(drafts.allSatisfy { $0.type == .income && $0.categoryHint == "其他收入" })
        XCTAssertTrue(drafts.allSatisfy { $0.amount != nil && ($0.amount ?? 0) > 0 })
    }

    /// 去重键 = 日期 + 时间 + 金额 + 商户 + 方向：同商户同金额但时间不同必须保留两笔。
    @MainActor
    func testCampusCardDedupeKeepsSameMerchantAmountAtDifferentTimes() throws {
        let context = try makeContext()
        func draft(at date: Date, identifier: String, imageHash: String) -> TransactionDraft {
            TransactionDraft(
                amount: Decimal(string: "2.50")!,
                type: .expense,
                merchant: "学一食堂一层5",
                categoryHint: "餐饮美食",
                transactionDate: date,
                paymentMethod: "扫码支付",
                platform: "卡账户",
                remark: "卡账户 · 扫码支付 · 余额 ¥190.00",
                originalDescription: "2026-12-24 08:29:25 -2.50—学一食堂一层5",
                transactionIdentifier: identifier,
                imageHash: imageHash,
                sourceKind: .campusCard,
                recognitionConfidence: 0.96
            )
        }
        let first = draft(at: day(2026, 12, 24, 8, 29, 25), identifier: "CAMPUS-20261224-082925-expense-2.5-学一食堂一层5", imageHash: "img-a")
        let second = draft(at: day(2026, 12, 24, 8, 29, 10), identifier: "CAMPUS-20261224-082910-expense-2.5-学一食堂一层5", imageHash: "img-b")
        let outcomes = try TransactionIngestionService.ingest([first, second], now: day(2026, 12, 26), checkBudgetAlerts: false, context: context)
        XCTAssertEqual(postedCount(outcomes), 2, "同商户同金额但时间不同必须保留两笔")
        XCTAssertEqual(TransactionRepository.count(in: context), 2)

        // 同一批再次导入：按唯一标识全部跳过
        let again = try TransactionIngestionService.ingest([first, second], now: day(2026, 12, 26), checkBudgetAlerts: false, context: context)
        XCTAssertEqual(postedCount(again), 0)
        XCTAssertEqual(duplicateCount(again), 2)
        XCTAssertEqual(TransactionRepository.count(in: context), 2)

        // 同一图同一秒重复也不重复入账
        let twin = draft(at: day(2026, 12, 24, 8, 29, 25), identifier: "CAMPUS-20261224-082925-expense-2.5-学一食堂一层5-ALT", imageHash: "img-a")
        let twinOutcome = try TransactionIngestionService.ingest([twin], now: day(2026, 12, 26), checkBudgetAlerts: false, context: context)
        XCTAssertEqual(postedCount(twinOutcome), 0)
        XCTAssertEqual(duplicateCount(twinOutcome), 1)
        XCTAssertEqual(TransactionRepository.count(in: context), 2)
    }

    /// 四种照片内容类型：自动识别不把普通支付截图误判为校园卡流水，也可手动指定识别目标。
    func testPhotoImportKindDetectorDistinguishesCampusCardFromOtherScreenshots() {
        XCTAssertEqual(PhotoImportContentKind.allCases.count, 4)
        XCTAssertEqual(PhotoImportContentKind.allCases.map(\.title),
                       ["普通支付截图", "外卖订单", "校园卡流水", "普通消费小票"])
        XCTAssertEqual(PhotoRecognitionTarget.allCases.count, 5)
        XCTAssertNil(PhotoRecognitionTarget.auto.forcedContentKind)
        XCTAssertEqual(PhotoRecognitionTarget.campusCard.forcedContentKind, .campusCard)
        XCTAssertEqual(PhotoRecognitionTarget.campusCard.title, "校园卡流水识别")
        XCTAssertEqual(PhotoRecognitionTarget.paymentScreenshot.forcedContentKind, .paymentScreenshot)
        XCTAssertEqual(PhotoRecognitionTarget.takeaway.forcedContentKind, .takeaway)
        XCTAssertEqual(PhotoRecognitionTarget.receipt.forcedContentKind, .receipt)
        XCTAssertEqual(TransactionSourceKind.campusCard.displayName, "校园卡识别")
        XCTAssertEqual(TransactionSourceKind.from("校园卡识别"), .campusCard)
        XCTAssertEqual(TransactionSourceKind.from("CAMPUS-OCR"), .campusCard)

        let campusLines = [
            line("2026-12-25", y: 0.90), line("-2.00—学一食堂二层15", y: 0.90, x: 0.3),
            line("余额：180.66", y: 0.84, x: 0.75), line("2026-12-24", y: 0.6), line("余额：182.66", y: 0.54, x: 0.75)
        ]
        XCTAssertTrue(CampusCardOCRService.looksLikeCampusCard(lines: campusLines))
        XCTAssertEqual(PhotoImportKindDetector.detect(lines: campusLines), .campusCard)

        XCTAssertEqual(PhotoImportKindDetector.detect(lines: TestFixtures.wechatSuccess), .paymentScreenshot)
        XCTAssertEqual(PhotoImportKindDetector.detect(lines: [
            line("美团外卖", y: 0.9), line("订单号 123456", y: 0.8), line("预计送达 17:19", y: 0.7), line("配送费 ¥3.00", y: 0.6)
        ]), .takeaway)
        XCTAssertEqual(PhotoImportKindDetector.detect(lines: [
            line("欢迎光临 某超市", y: 0.9), line("商品名称 单价 数量", y: 0.8), line("实收 25.00", y: 0.6), line("找零 5.00", y: 0.5)
        ]), .receipt)
        XCTAssertFalse(CampusCardOCRService.looksLikeCampusCard(lines: TestFixtures.wechatSuccess), "普通支付截图不能误判为校园卡流水")
    }

    // MARK: - 二、首页近七日柱顶金额（统一财务口径）

    func testRollingSevenDayExpensesReturnSevenNaturalDaysWithLabels() {
        let fixed = TestFixtures.fixedCalendar
        let end = day(2026, 12, 26, 10, calendar: fixed)
        let items: [Transaction] = [
            tx("7.00", at: day(2026, 12, 20, 9, calendar: fixed)),
            tx("8.00", at: day(2026, 12, 19, 9, calendar: fixed)),           // 窗口外
            tx("10.00", at: day(2026, 12, 24, 12, calendar: fixed)),
            tx("3.00", .refund, at: day(2026, 12, 24, 13, calendar: fixed)),  // 同日退款冲减
            tx("50.00", .income, at: day(2026, 12, 26, 9, calendar: fixed)),  // 收入不混入支出
            tx("20.00", at: day(2026, 12, 25, 9, calendar: fixed), includeInIncomeExpense: false),
            tx("99.00", at: day(2026, 12, 25, 10, calendar: fixed), status: .failed),
            tx("77.00", at: day(2026, 12, 25, 11, calendar: fixed), status: .pending),
            tx("500.00", .transfer, at: day(2026, 12, 23, 9, calendar: fixed)),
            tx("10.00", .unknown, at: day(2026, 12, 22, 9, calendar: fixed))
        ]
        let days = FinanceCalculationService.calculateRollingSevenDayExpenses(transactions: items, endingOn: end, calendar: fixed)
        XCTAssertEqual(days.count, 7, "始终返回 7 个自然日")
        XCTAssertEqual(days.map(\.label), ["12/20", "12/21", "12/22", "12/23", "12/24", "12/25", "12/26"])
        XCTAssertEqual(days.map(\.id), ["t-2026-12-20", "t-2026-12-21", "t-2026-12-22", "t-2026-12-23", "t-2026-12-24", "t-2026-12-25", "t-2026-12-26"])
        XCTAssertEqual(days.map(\.expense), [Decimal(string: "7.00")!, 0, 0, 0, Decimal(string: "7.00")!, 0, 0])
        XCTAssertEqual(days.last?.income, Decimal(string: "50.00"))
        XCTAssertEqual(days[5].income, 0)
        // 每个点覆盖完整自然日
        XCTAssertEqual(days[4].start, day(2026, 12, 24, 0, calendar: fixed))
        XCTAssertEqual(days[4].end, day(2026, 12, 25, 0, calendar: fixed).addingTimeInterval(-0.001))

        // 统一汇总 API：日/周/月/年与区间汇总同一口径
        let daily = FinanceCalculationService.calculateDailySummary(transactions: items, for: end, calendar: fixed)
        XCTAssertEqual(daily.totalExpense, 0)
        XCTAssertEqual(daily.totalIncome, Decimal(string: "50.00"))
        XCTAssertEqual(daily.net, Decimal(string: "50.00"))
        let weekly = FinanceCalculationService.calculateWeeklySummary(transactions: items, for: end, calendar: fixed)
        XCTAssertEqual(weekly.totalExpense, Decimal(string: "7.00"), "本周 12-21~12-27：12-24 的 10-3")
        let monthly = FinanceCalculationService.calculateMonthlySummary(transactions: items, for: end, calendar: fixed)
        XCTAssertEqual(monthly.totalExpense, Decimal(string: "22.00"), "12 月：12-20 的 7 + 12-24 的 10-3 + 12-19 的 8 = 22")
        let yearly = FinanceCalculationService.calculateYearlySummary(transactions: items, for: end, calendar: fixed)
        XCTAssertEqual(yearly.totalExpense, monthly.totalExpense)
        XCTAssertEqual(yearly.totalIncome, Decimal(string: "50.00"))

        // 跨月/跨年：12-31 结束的 7 天窗口跨到 12-25
        let crossEnd = day(2027, 1, 2, 8, calendar: fixed)
        let cross = FinanceCalculationService.calculateRollingSevenDayExpenses(transactions: items, endingOn: crossEnd, calendar: fixed)
        XCTAssertEqual(cross.map(\.label), ["12/27", "12/28", "12/29", "12/30", "12/31", "1/1", "1/2"])
        XCTAssertEqual(cross.count, 7)
    }

    @MainActor
    func testDashboardTrendPointLabelsUseUnifiedFinanceAmounts() throws {
        let context = try makeContext()
        let fixed = TestFixtures.fixedCalendar
        let end = day(2026, 12, 25, 18, calendar: fixed)
        let entries: [Transaction] = [
            tx("30.00", at: day(2026, 12, 24, 9, calendar: fixed)),
            tx("5.00", .refund, at: day(2026, 12, 24, 10, calendar: fixed)),
            tx("100.00", .income, at: day(2026, 12, 24, 11, calendar: fixed)),
            tx("12.50", at: day(2026, 12, 25, 8, calendar: fixed)),
            tx("500.00", .transfer, at: day(2026, 12, 23, 8, calendar: fixed)),
            tx("88.00", at: day(2026, 12, 22, 8, calendar: fixed), status: .failed),
            tx("20.00", at: day(2026, 12, 21, 8, calendar: fixed), includeInIncomeExpense: false)
        ]
        for item in entries { context.insert(item) }
        try context.save()

        let vm = DashboardViewModel()
        vm.bind(context, now: end, calendar: fixed)
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.points.map(\.label), ["12/19", "12/20", "12/21", "12/22", "12/23", "12/24", "12/25"])
        XCTAssertEqual(vm.points.map(\.expenseDecimal),
                       [0, 0, 0, 0, 0, Decimal(string: "25.00")!, Decimal(string: "12.50")!])
        // 每根柱子都有金额标签（含零消费 ¥0.00）
        XCTAssertEqual(vm.points.count, 7)
        for (index, point) in vm.points.enumerated() {
            XCTAssertEqual(point.expenseLabel, MoneyFormatter.string(point.expenseDecimal), "第 \(index) 根柱子标签")
            XCTAssertFalse(point.expenseLabel.isEmpty)
            XCTAssertTrue(point.expenseLabel.contains("0.00") || point.expenseLabel.contains("25.00") || point.expenseLabel.contains("12.50"))
        }
        XCTAssertEqual(vm.points[0].expenseLabel, MoneyFormatter.string(0))
        XCTAssertTrue(vm.points[0].expenseLabel.hasSuffix("0.00"), "零消费显示 ¥0.00")
        XCTAssertEqual(vm.points[5].expenseLabel, MoneyFormatter.string(Decimal(string: "25.00")!))
        XCTAssertEqual(vm.points[6].expenseLabel, MoneyFormatter.string(Decimal(string: "12.50")!))
        XCTAssertEqual(vm.points.reduce(Decimal(0)) { $0 + $1.expenseDecimal }, Decimal(string: "37.50"))
        // 柱顶金额与滚动态数据一致
        let rolling = FinanceCalculationService.calculateRollingSevenDayExpenses(transactions: entries, endingOn: end, calendar: fixed)
        XCTAssertEqual(vm.points.map(\.expenseDecimal), rolling.map(\.expense))

        // 点击 12-24：顶部汇总与列表范围一致
        let target = try XCTUnwrap(vm.points.first { $0.label == "12/24" })
        vm.select(point: target)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "25.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "75.00"))
        let range = target.start...target.end
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), entries.filter { range.contains($0.transactionDate) && $0.status != .failed && $0.status != .pending }.sorted { $0.transactionDate > $1.transactionDate }.map(\.id))
    }

    // MARK: - 三、统计点击后整段收支汇总

    @MainActor
    func testStatisticsTapDrilldownUsesWholeRangeSummaryMatchingList() throws {
        let context = try makeContext()
        func at(_ mo: Int, _ d: Int, _ h: Int) -> Date {
            if mo == 11 { return day(2026, 11, d, h) }
            if mo == 13 { return day(2027, 1, d, h) }
            return day(2026, mo, d, h)
        }
        let dec1 = tx("10.00", at: at(12, 1, 9))
        let dec24Expense = tx("30.00", at: at(12, 24, 9))
        let dec24Income = tx("100.00", .income, at: at(12, 24, 10))
        let dec24Refund = tx("5.00", .refund, at: at(12, 24, 11), related: dec24Expense.id)
        let dec24Transfer = tx("500.00", .transfer, at: at(12, 24, 12))
        let dec24Review = tx("15.00", at: at(12, 24, 13), verification: .needsReview)
        let dec24Unknown = tx("10.00", .unknown, at: at(12, 24, 14), verification: .needsReview)
        let dec24Excluded = tx("20.00", at: at(12, 24, 15), includeInIncomeExpense: false)
        let dec21 = tx("50.00", at: at(12, 21, 8))
        let dec28 = tx("70.00", at: at(12, 28, 8))
        let dec31 = tx("40.00", at: at(12, 31, 8))
        let nov30 = tx("999.00", at: at(11, 30, 8))
        let jan1 = tx("888.00", .income, at: at(13, 1, 8))
        let failed = tx("777.00", at: at(12, 24, 16), status: .failed)
        let pending = tx("666.00", at: at(12, 24, 17), status: .pending)
        let all = [dec1, dec24Expense, dec24Income, dec24Refund, dec24Transfer, dec24Review, dec24Unknown,
                   dec24Excluded, dec21, dec28, dec31, nov30, jan1, failed, pending]
        for item in all { context.insert(item) }
        try context.save()

        let vm = StatisticsViewModel()
        vm.bind(context)
        let anchor = day(2026, 12, 24, 12)
        vm.anchorDate = anchor
        let categories = CategoryRepository.fetchAll(in: context)
        let date12_24 = day(2026, 12, 24)

        // 日（2.7.1）：顶部是当天全天汇总；24 根小时柱，点击某小时只显示该小时账单
        vm.period = .day
        vm.refresh()
        XCTAssertEqual(vm.points.count, 24)
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "40.00"), "全天：30 + 待核实支出 15 - 退款 5；转账/不计收支/方向未知/失败/待付款不计入")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.summary?.net, Decimal(string: "60.00"))

        vm.select(point: vm.points[9]) // 09 时：dec24Expense 30
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日 09:00–09:59")
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec24Expense.id])
        let hour9 = try XCTUnwrap(vm.drilldownSummary)
        XCTAssertEqual(hour9.totalExpense, Decimal(string: "30.00"))
        XCTAssertEqual(hour9.totalIncome, 0)
        XCTAssertEqual(hour9.net, Decimal(string: "-30.00"))
        XCTAssertEqual(vm.drilldownRange?.lowerBound, day(2026, 12, 24, 9))
        XCTAssertEqual(vm.drilldownRange?.upperBound, day(2026, 12, 24, 10).addingTimeInterval(-0.001))

        vm.select(point: vm.points[11]) // 11 时：仅退款 5 → 单小时支出不小于 0
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec24Refund.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0, "只有退款的小时支出不为负")
        XCTAssertEqual(vm.drilldownSummary?.net, 0)

        vm.select(point: vm.points[12]) // 12 时：转账 500 显示在账单列表但按统一规则不计入收支
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec24Transfer.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)

        vm.select(point: vm.points[13]) // 13 时：待核实支出 15 正常参与
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "15.00"))

        vm.select(point: vm.points[15]) // 15 时：不计收支 20 → 列表可见、汇总为 0
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [dec24Excluded.id])
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)

        vm.select(point: vm.points[16]) // 16 时：失败账单不进入列表
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)

        // 周（2.7.1）：7 天柱；顶部是整周汇总，点击某天只显示当天（不再整周）
        vm.period = .week
        vm.refresh()
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "90.00"), "整周：12-21 的 50 + 12-24 的 40")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.summary?.net, Decimal(string: "10.00"))

        vm.select(point: vm.points[4]) // 周五 12/25：当天无账单，不能弹出整周
        XCTAssertEqual(vm.drilldownTitle, "2026年12月25日（星期五）")
        XCTAssertTrue(vm.drilldownTransactions.isEmpty, "点击周五必须只查 12-25，不能显示整周")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownRange?.lowerBound, day(2026, 12, 25, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, day(2026, 12, 26, 0).addingTimeInterval(-0.001))

        vm.select(point: vm.points[3]) // 周四 12/24：当天 7 笔有效账单
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日（星期四）")
        XCTAssertEqual(vm.drilldownTransactions.count, 7, "12-24 当天有效账单（失败/待付款排除）")
        let dec24Summary = try XCTUnwrap(vm.drilldownSummary)
        XCTAssertEqual(dec24Summary.totalExpense, Decimal(string: "40.00"))
        XCTAssertEqual(dec24Summary.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(dec24Summary.net, Decimal(string: "60.00"))
        let dec24Range = FinanceCalculationService.dayRange(for: day(2026, 12, 24, 0))
        XCTAssertEqual(vm.drilldownRange, dec24Range)
        XCTAssertEqual(FinanceCalculationService.calculateRangeSummary(transactions: vm.drilldownTransactions, in: dec24Range), dec24Summary, "顶部汇总与列表使用同一范围、同一口径")
        XCTAssertEqual(dec24Summary, FinanceCalculationService.calculateDailySummary(transactions: all, for: day(2026, 12, 24), calendar: cal))
        let weekStat = StatisticsService.summarize(transactions: all, categories: categories, in: FinanceCalculationService.weekRange(for: anchor), calendar: cal)
        XCTAssertEqual(weekStat.totalExpense, vm.summary?.totalExpense)
        XCTAssertEqual(weekStat.totalIncome, vm.summary?.totalIncome)

        // 月（2.7.1）：按自然周 5 根柱，跨月周裁切到当月；点击某周只显示该周在当月内的账单
        vm.period = .month
        vm.refresh()
        XCTAssertEqual(vm.points.count, 5)
        XCTAssertEqual(vm.points.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周"])
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "210.00"), "整月：10 + 50 + 40 + 70 + 40")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.summary?.net, Decimal(string: "-110.00"))

        vm.select(point: vm.points[3]) // 第4周：12/21–12/27（整周都在 12 月内）
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第4周（12月21日 - 12月27日）")
        XCTAssertEqual(vm.drilldownRange?.lowerBound, day(2026, 12, 21, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, day(2026, 12, 28, 0).addingTimeInterval(-0.001))
        XCTAssertEqual(vm.drilldownTransactions.count, 8, "第4周：12-21 的 50 + 12-24 的 7 笔")
        let week4Summary = try XCTUnwrap(vm.drilldownSummary)
        XCTAssertEqual(week4Summary.totalExpense, Decimal(string: "90.00"))
        XCTAssertEqual(week4Summary.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(week4Summary.net, Decimal(string: "10.00"))
        XCTAssertTrue(vm.drilldownTransactions.allSatisfy { $0.transactionDate >= day(2026, 12, 21, 0) && $0.transactionDate < day(2026, 12, 28, 0) })
        XCTAssertEqual(FinanceCalculationService.calculateRangeSummary(transactions: vm.drilldownTransactions, in: try XCTUnwrap(vm.drilldownRange)), week4Summary)

        vm.select(point: vm.points[4]) // 第5周：12/28–12/31（跨月周裁切到 12 月内）
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第5周（12月28日 - 12月31日）")
        XCTAssertEqual(vm.drilldownRange?.lowerBound, day(2026, 12, 28, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, day(2027, 1, 1, 0).addingTimeInterval(-0.001), "跨月周右边界停在当月最后一天")
        XCTAssertEqual(Set(vm.drilldownTransactions.map(\.id)), Set([dec28.id, dec31.id]))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "110.00"), "12-28 的 70 + 12-31 的 40")
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        // 1 月 1 日的收入不能漏进 12 月任何一周
        XCTAssertFalse(vm.drilldownTransactions.contains { $0.id == jan1.id })

        let monthRange = FinanceCalculationService.monthRange(for: anchor)
        let monthSummary = FinanceCalculationService.calculateStatisticsRangeSummary(transactions: all, in: monthRange, calendar: cal)
        XCTAssertEqual(monthSummary.totalExpense, Decimal(string: "210.00"))
        XCTAssertEqual(monthSummary.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(monthSummary.net, Decimal(string: "-110.00"))
        XCTAssertEqual(vm.summary?.totalExpense, monthSummary.totalExpense)
        XCTAssertEqual(monthSummary, FinanceCalculationService.calculateMonthlySummary(transactions: all, for: anchor, calendar: cal))

        // 年：12 个月柱；顶部全年汇总；点击某月只显示该月账单
        vm.period = .year
        vm.refresh()
        XCTAssertEqual(vm.points.count, 12)
        XCTAssertEqual(vm.points.map(\.label), (1...12).map { "\($0)月" })
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "1209.00"), "全年 210 + 11-30 的 999（不含 2027 年）")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))

        vm.select(point: vm.points[11]) // 12 月
        XCTAssertEqual(vm.drilldownTitle, "2026年12月")
        XCTAssertEqual(vm.drilldownSummary, monthSummary)
        XCTAssertEqual(vm.drilldownTransactions.count, 11)
        XCTAssertEqual(vm.drilldownRange, monthRange)

        vm.select(point: vm.points[10]) // 11 月：仅 11-30 的 999
        XCTAssertEqual(vm.drilldownTitle, "2026年11月")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "999.00"))
        XCTAssertEqual(vm.drilldownTransactions.map(\.id), [nov30.id])

        vm.select(point: vm.points[0]) // 1 月（2026-01）无账单
        XCTAssertEqual(vm.drilldownTitle, "2026年1月")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertTrue(vm.drilldownTransactions.isEmpty)
    }

    // MARK: - 四、账单 Tab 分页 / 缓存 / 性能

    @MainActor
    func testTransactionListPagesSixtyAtATimeAndCacheHitSkipsReload() throws {
        let context = try makeContext()
        let today = cal.startOfDay(for: Date())
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        let daysInMonth = cal.range(of: .day, in: .month, for: monthStart)?.count ?? 28
        // 当前月：75 笔（每天 3 笔，最多到 25 号），确保首屏按 60 条分页
        var inserted: [Transaction] = []
        for i in 0..<75 {
            let dayOffset = i / 3
            let hour = 8 + (i % 3)
            let date = cal.date(byAdding: DateComponents(day: dayOffset, hour: hour, minute: i % 60), to: monthStart)!
            inserted.append(tx("\(i % 20 + 1).00", merchant: "本月商户\(i)", at: date))
        }
        XCTAssertLessThan(75 / 3, daysInMonth)
        // 历史两个月：45 笔
        for i in 0..<45 {
            let date = cal.date(byAdding: DateComponents(day: -(i + 1), hour: 9), to: monthStart)!
            inserted.append(tx("\(i % 10 + 1).50", merchant: "历史商户\(i)", at: date))
        }
        for item in inserted { context.insert(item) }
        try context.save()
        XCTAssertEqual(TransactionRepository.count(in: context), 120)

        let vm = TransactionViewModel()
        vm.bind(context)
        XCTAssertEqual(vm.loadedCount, 60, "首屏只加载当前月第一批 60 条")
        XCTAssertTrue(vm.hasMoreHistory, "仍有更早历史")
        XCTAssertEqual(vm.sections.count, 20, "60 条 / 每天 3 条 = 20 个日期分组")
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 60)
        let loadedDates = vm.sections.flatMap(\.items).map(\.transactionDate)
        XCTAssertTrue(loadedDates.allSatisfy { $0 >= monthStart }, "首屏优先当前月份，不加载历史月份")
        XCTAssertEqual(vm.totalExpense, inserted.reduce(Decimal(0)) { $0 + $1.amount }, "合计仍反映全部有效账单")
        XCTAssertEqual(LedgerDataCache.shared.lastLoadCount, 120)

        // 缓存命中：再次刷新 / 切回 Tab 不重新读库
        let reloadsAfterBind = LedgerDataCache.shared.reloadCount
        let refreshCountAfterBind = vm.refreshCount
        vm.refresh()
        XCTAssertTrue(vm.lastCacheHit, "数据版本未变时命中缓存")
        XCTAssertEqual(LedgerDataCache.shared.reloadCount, reloadsAfterBind, "缓存命中不重新读取数据库")
        XCTAssertEqual(vm.refreshCount, refreshCountAfterBind + 1)
        vm.bind(context)
        XCTAssertEqual(vm.refreshCount, refreshCountAfterBind + 1, "数据未变且上下文相同时切回 Tab 直接复用，不刷新")

        // 滚动到历史边界加载下一批（剩余：当前月 15 条 + 历史 45 条，全部在下一批 60 条内）
        vm.loadNextPage()
        XCTAssertEqual(vm.loadedCount, 120, "第二批加载完剩余 60 条")
        XCTAssertFalse(vm.hasMoreHistory, "全部 120 条已加载完毕")
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 120)
        XCTAssertEqual(vm.sections.count, 70, "当前月 25 天 + 历史 45 天")
        XCTAssertEqual(vm.totalExpense, inserted.reduce(Decimal(0)) { $0 + $1.amount })

        // 全量模式：搜索时使用完整数据集
        vm.searchText = "历史商户"
        vm.refresh()
        XCTAssertTrue(vm.fullScanMode)
        let matched = vm.sections.flatMap(\.items)
        XCTAssertEqual(matched.count, 45, "搜索历史商户返回全部 45 条历史账单")
        XCTAssertEqual(Set(matched.map(\.merchant)).count, 45)
        XCTAssertFalse(matched.contains { $0.merchant.hasPrefix("本月商户") })
        vm.searchText = ""
        vm.refresh()
        XCTAssertFalse(vm.fullScanMode)
        XCTAssertEqual(vm.loadedCount, 60, "退出搜索后回到分页首屏")
        XCTAssertTrue(vm.lastCacheHit)
    }

    @MainActor
    func testLedgerCacheInvalidatesAfterIngestAndDelete() throws {
        let context = try makeContext()
        let now = Date()
        let base = cal.date(byAdding: .hour, value: -3, to: now)!
        let first = tx("10.00", merchant: "缓存测试A", at: base)
        let second = tx("20.00", merchant: "缓存测试B", at: cal.date(byAdding: .hour, value: -2, to: now)!)
        let third = tx("30.00", merchant: "缓存测试C", at: cal.date(byAdding: .hour, value: -1, to: now)!)
        for item in [first, second, third] { context.insert(item) }
        try context.save()

        let vm = TransactionViewModel()
        vm.bind(context)
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 3)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "60.00"))
        let cache = LedgerDataCache.shared
        let reloadsAfterBind = cache.reloadCount

        // 新数据写入（统一草稿入口，批量）→ 版本递增 → 缓存失效并精准重读
        let draft = TransactionDraft(
            amount: Decimal(string: "5.25")!, type: .expense, merchant: "校园卡新消费", categoryHint: "餐饮美食",
            transactionDate: cal.date(byAdding: .minute, value: -10, to: now)!,
            paymentMethod: "扫码支付", platform: "卡账户", remark: "卡账户 · 扫码支付",
            originalDescription: "测试", transactionIdentifier: "CAMPUS-CACHE-TEST-1",
            imageHash: "cache-hash", sourceKind: .campusCard, recognitionConfidence: 0.99
        )
        let versionBefore = LedgerDataVersion.current
        let outcomes = try TransactionIngestionService.ingest([draft], now: now, checkBudgetAlerts: false, context: context)
        XCTAssertEqual(postedCount(outcomes), 1)
        XCTAssertEqual(LedgerDataVersion.current, versionBefore + 1, "入账后数据版本递增")
        vm.refresh()
        XCTAssertFalse(vm.lastCacheHit, "版本变化后缓存失效")
        XCTAssertEqual(cache.reloadCount, reloadsAfterBind + 1, "只重读一次")
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 4)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "65.25"))
        XCTAssertEqual(vm.sections.flatMap(\.items).first?.merchant, "校园卡新消费", "按时间倒序新账单在最前")
        XCTAssertEqual(vm.sections.flatMap(\.items).first?.source, "校园卡识别")

        // 再次刷新仍命中缓存
        vm.refresh()
        XCTAssertTrue(vm.lastCacheHit)
        XCTAssertEqual(cache.reloadCount, reloadsAfterBind + 1)

        // 左滑删除 → 立即失效、日期分组与合计同步更新；撤销恢复
        let target = try XCTUnwrap(vm.sections.flatMap(\.items).first { $0.id == third.id })
        vm.deleteWithUndo(target)
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 3)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "35.25"))
        vm.undoDelete()
        XCTAssertEqual(vm.sections.flatMap(\.items).count, 4)
        XCTAssertEqual(vm.totalExpense, Decimal(string: "65.25"))
        XCTAssertFalse(vm.lastCacheHit, "撤销后应重新读取最新数据")
    }

    /// 优化前后实测：旧实现（全量读取 + 每天一次全表 summary + 每组新建格式化器）对比新实现
    /// （版本化缓存 + 当前月 60 条分页 + O(N) 单次聚合）。分别测量 1000 / 5000 条数据。
    @MainActor
    func testTransactionListPerformanceBeforeAfterFor1000And5000Records() throws {
        let sizes = [1000, 5000]
        var summaryLines: [String] = []
        for size in sizes {
            let context = try makeContext()
            let base = cal.startOfDay(for: Date())
            // 365 个自然日的账单（跨年），每天均匀分布
            let dateCount = 365
            for i in 0..<size {
                let offset = i % dateCount
                let date = cal.date(byAdding: DateComponents(day: -offset, hour: 9 + (i % 10), minute: i % 60), to: base)!
                let amount = Decimal(string: "\(i % 40 + 1).50")!
                let item = Transaction(amount: amount, type: .expense, merchant: "压测商户\(i % 120)", transactionDate: date,
                                       status: .posted, isVerified: true, hasAmount: true, verificationStatus: .confirmed)
                context.insert(item)
            }
            try context.save()
            XCTAssertEqual(TransactionRepository.count(in: context), size)

            // —— 优化前：旧版刷新路径（全量 fetchAll + 按日期分组 + 每天 summary 扫全部账单 + 每组新建格式化器）——
            LedgerDataCache.shared.resetForTesting()
            let oldStart = CFAbsoluteTimeGetCurrent()
            let all = TransactionRepository.fetchAll(in: context)
            let cats = CategoryRepository.fetchAll(in: context)
            let cal2 = Calendar.current
            let grouped = Dictionary(grouping: all.filter { $0.status != .failed }) { cal2.startOfDay(for: $0.transactionDate) }
            var legacyTotal: Decimal = 0
            for dayKey in grouped.keys {
                let range = FinanceCalculationService.dayRange(for: dayKey, calendar: cal2)
                let daySummary = FinanceCalculationService.summary(transactions: all, categories: cats, in: range, calendar: cal2)
                legacyTotal += daySummary.totalExpense
                _ = LedgerFormatters.monthDayWeekday.string(from: dayKey)
                _ = ISO8601DateFormatter().string(from: dayKey)
            }
            let oldDuration = CFAbsoluteTimeGetCurrent() - oldStart
            XCTAssertGreaterThan(legacyTotal, 0)

            // —— 优化后：首次进入（缓存重建 + 当前月首屏分页）——
            let vm = TransactionViewModel()
            let coldStart = CFAbsoluteTimeGetCurrent()
            vm.bind(context)
            let coldDuration = CFAbsoluteTimeGetCurrent() - coldStart
            XCTAssertLessThan(vm.loadedCount, size, "首屏只渲染一批分页数据，不加载全部历史")
            XCTAssertLessThanOrEqual(vm.loadedCount, TransactionViewModel.pageSize + 20, "首屏不超过一批 + 当天补齐")

            // —— 优化后：数据未变的缓存命中刷新 ——
            let warmStart = CFAbsoluteTimeGetCurrent()
            vm.refresh()
            let warmDuration = CFAbsoluteTimeGetCurrent() - warmStart
            XCTAssertTrue(vm.lastCacheHit)

            // —— 优化后：切走再切回账单 Tab（bind 直接复用内存状态）——
            let tabStart = CFAbsoluteTimeGetCurrent()
            vm.bind(context)
            let tabDuration = CFAbsoluteTimeGetCurrent() - tabStart
            XCTAssertLessThan(tabDuration, 0.05, "数据未变时切换回账单 Tab 不应重新查询/重算")

            // —— 优化后：滚动到历史边界加载下一批 ——
            var pageDuration = 0.0
            if vm.hasMoreHistory {
                let pageStart = CFAbsoluteTimeGetCurrent()
                vm.loadNextPage()
                pageDuration = CFAbsoluteTimeGetCurrent() - pageStart
            }

            let line = String(format: "n=%d old=%.4fs newCold=%.4fs newWarmCacheHit=%.4fs tabSwitch=%.5fs nextPage=%.4fs loaded=%d oldTotal=%@",
                              size, oldDuration, coldDuration, warmDuration, tabDuration, pageDuration,
                              vm.loadedCount, "\(legacyTotal)")
            report(line)
            summaryLines.append(line)

            let n = "\(size)"
            XCTAssertLessThan(oldDuration, 600, "\(n) 条旧算法应在可测范围内完成")
            XCTAssertLessThan(warmDuration, 0.5, "\(n) 条缓存命中刷新应 ≤ 0.5s，实测 \(warmDuration)")
            XCTAssertLessThan(tabDuration, 0.05, "\(n) 条切换 Tab 应即时（<0.05s），实测 \(tabDuration)")
            XCTAssertLessThan(coldDuration, oldDuration, "\(n) 条首次加载应显著快于旧实现（新 \(coldDuration)s vs 旧 \(oldDuration)s）")
            XCTAssertLessThan(coldDuration, 5.0, "\(n) 条冷启动应在 5s 内，实测 \(coldDuration)")
            XCTAssertLessThan(warmDuration, oldDuration)
            XCTAssertLessThan(tabDuration, oldDuration)
        }
        XCTAssertEqual(summaryLines.count, 2)
    }
}
