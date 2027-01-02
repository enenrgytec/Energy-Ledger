import XCTest
import SwiftData
import Foundation
@testable import EnergyLedger

/// 2.9 专项：微信红包详情与三位数及以上转账收款真实截图 OCR → 专用解析器 → 统一入账 / 统一财务 / 日历。
/// 测试 A、B 必须使用真实图片走 Apple Vision OCR；模拟文本行仅用于边界金额 C 与反向归属 D 的坐标逻辑验证。
final class ScreenshotRecognitionV29Tests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        let bundleURL = Bundle(for: ScreenshotRecognitionV29Tests.self).resourceURL?
            .appendingPathComponent("Fixtures/\(name)")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        let url = [bundleURL, sourceURL].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
        guard let url else {
            XCTFail("缺少真实截图样本 \(name)")
            throw XCTSkip("缺少真实截图样本 \(name)")
        }
        return try Data(contentsOf: url)
    }

    private func boxLine(_ text: String, x: CGFloat = 0.28, y: CGFloat = 0.68, w: CGFloat = 0.44, h: CGFloat = 0.05, conf: Float = 1.0) -> OCRLine {
        OCRLine(text: text, confidence: conf, boundingBox: CGRect(x: x, y: y, width: w, height: h))
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func categoryName(_ tx: Transaction, in context: ModelContext) -> String? {
        CategoryRepository.fetchAll(in: context).first { $0.id == tx.categoryID }?.name
    }

    // MARK: - 测试 A：真实微信红包详情截图（Vision OCR + 两条入库链路）

    func testRealRedPacketScreenshotRecognizesIncomeSenderAndOwnAmount() async throws {
        let data = try fixtureData("wechat_red_packet.png")
        let lines = try await OCRService.recognize(imageData: data)
        XCTAssertFalse(lines.isEmpty, "红包详情真实截图 Vision OCR 无输出")
        let dump = lines.map(\.text).joined(separator: " | ")

        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: lines), .weChatRedPacketDetail, "应先识别为红包详情页；\(dump)")
        let parsed = TransactionParser.parse(lines: lines)
        XCTAssertEqual(parsed.amount, Decimal(string: "0.86"), "必须取顶部本人领取金额 0.86，而非列表 0.86/2.44/3.33/3.67；\(dump)")
        XCTAssertEqual(parsed.direction, .income, "「计1王振发出的红包」是别人发给用户的红包，必须为收入；\(dump)")
        XCTAssertEqual(parsed.type, .income)
        XCTAssertEqual(parsed.merchant, "计1王振", "发送者取「发出的红包」前完整原文；\(dump)")
        XCTAssertEqual(parsed.platform, "微信")
        XCTAssertEqual(parsed.paymentMethod, "微信零钱")
        XCTAssertEqual(parsed.categoryHint, "红包收入")
        XCTAssertEqual(parsed.status, .posted)
        XCTAssertTrue(parsed.autoPostable)
        XCTAssertNil(parsed.transactionDate, "不得拿领取列表里他人的 01-01 08:55 当交易时间；\(dump)")
        for forbidden in ["新年快乐", "超能力", "计1周玮健", "发出的红包", "领取"] {
            XCTAssertFalse((parsed.merchant ?? "").contains(forbidden), "商户不得为祝福语/列表昵称；\(dump)")
        }
        XCTAssertEqual(parsed.remark, "新年快乐", "祝福语可存备注，但绝不能当发送者；\(dump)")

        let recognized = ScreenshotRecognitionService.recognize(lines: lines, imageData: data, captureDate: Date())
        XCTAssertEqual(recognized.draft.type, .income)
        XCTAssertEqual(recognized.draft.amount, Decimal(string: "0.86"))
        XCTAssertEqual(recognized.draft.categoryHint, "红包收入")
        XCTAssertEqual(recognized.draft.sourceLabel, "微信红包截图")
        XCTAssertEqual(recognized.draft.includeInBudget, false, "红包收入不计入消费预算")

        // 链路 1：相册/照片统一入口（ImageTransactionRecognitionService → TransactionIngestionService）
        let ctx1 = try makeContext()
        let saved1 = try ImageTransactionRecognitionService.recognizeAndSave(
            lines: lines, imageData: data, now: Date(), context: ctx1
        )
        guard case .posted(let tx1) = saved1.outcome else {
            XCTFail("红包收入必须直接自动保存，实际 \(saved1.outcome.summary)；\(dump)")
            return
        }
        XCTAssertEqual(tx1.amount, Decimal(string: "0.86"))
        XCTAssertEqual(tx1.type, .income)
        XCTAssertEqual(tx1.merchant, "计1王振")
        XCTAssertEqual(tx1.paymentMethod, "微信零钱")
        XCTAssertEqual(tx1.source, "微信红包截图")
        XCTAssertTrue(tx1.hasAmount)
        XCTAssertEqual(tx1.includeInBudget, false)
        XCTAssertEqual(categoryName(tx1, in: ctx1), "红包收入")

        // 链路 2：快捷指令/自动记账主链路（TransactionService.process）
        let ctx2 = try makeContext()
        let outcome2 = try TransactionService.process(
            lines: lines, screenshotHash: ScreenshotProcessor.sha256Hex(of: data), now: Date(), context: ctx2
        )
        guard case .posted(let tx2) = outcome2 else {
            XCTFail("主链路也必须直接入账而非待核实/待补充，实际 \(outcome2.summary)；\(dump)")
            return
        }
        XCTAssertEqual(tx2.amount, Decimal(string: "0.86"))
        XCTAssertEqual(tx2.type, .income)
        XCTAssertEqual(tx2.merchant, "计1王振")
        XCTAssertEqual(tx2.source, "微信红包截图")
        XCTAssertEqual(categoryName(tx2, in: ctx2), "红包收入")
    }

    // MARK: - 测试 B：真实 ¥520.00 微信转账收款截图

    func testRealTransfer520ScreenshotRecognizesLargeIncomeAndReceiptTime() async throws {
        let data = try fixtureData("wechat_transfer_520.png")
        let lines = try await OCRService.recognize(imageData: data)
        XCTAssertFalse(lines.isEmpty, "转账收款真实截图 Vision OCR 无输出")
        let dump = lines.map(\.text).joined(separator: " | ")

        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: lines), .weChatTransferReceipt, "应识别为微信转账收款页；\(dump)")
        let parsed = TransactionParser.parse(lines: lines, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "520.00"), "必须识别 ¥520.00（白底实测 OCR 为 *520.00），绝不出现金额待补充；\(dump)")
        XCTAssertEqual(parsed.direction, .income)
        XCTAssertEqual(parsed.type, .income)
        XCTAssertEqual(parsed.merchant, "微信收款", "对方未知，不编造姓名；\(dump)")
        XCTAssertEqual(parsed.platform, "微信")
        XCTAssertEqual(parsed.paymentMethod, "微信零钱")
        XCTAssertEqual(parsed.status, .posted)
        XCTAssertTrue(parsed.autoPostable)
        XCTAssertEqual(parsed.categoryHint, "转账收入")

        guard let date = parsed.transactionDate else {
            XCTFail("应识别收款时间 2027-01-02 09:24:10；\(dump)")
            return
        }
        let comps = TestFixtures.fixedCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([comps.year, comps.month, comps.day, comps.hour, comps.minute, comps.second],
                       [2027, 1, 2, 9, 24, 10], "必须取收款时间 09:24:10 而非转账时间 09:23:29；\(dump)")

        // 链路 1：主链路 TransactionService.process 直接入账（有金额 → hasAmount=true → 不显示「金额待补充」）
        let ctx1 = try makeContext()
        let outcome1 = try TransactionService.process(
            lines: lines, screenshotHash: ScreenshotProcessor.sha256Hex(of: data), now: Date(), context: ctx1
        )
        guard case .posted(let tx1) = outcome1 else {
            XCTFail("¥520.00 必须直接自动入账，实际 \(outcome1.summary)；\(dump)")
            return
        }
        XCTAssertTrue(tx1.hasAmount, "入库后不得再显示金额待补充")
        XCTAssertEqual(tx1.amount, Decimal(string: "520.00"))
        XCTAssertEqual(tx1.type, .income)
        XCTAssertEqual(tx1.merchant, "微信收款")
        XCTAssertEqual(tx1.paymentMethod, "微信零钱")
        XCTAssertEqual(tx1.source, "微信收款截图")
        XCTAssertEqual(tx1.includeInBudget, false)
        XCTAssertNil(tx1.reviewReason)
        XCTAssertEqual(categoryName(tx1, in: ctx1), "转账收入")
        // TransactionService.process 使用本地默认日历解析与展示交易墙钟时间（如 09:24:10）
        let t1Comps = Calendar.current.dateComponents([.hour, .minute, .second], from: tx1.transactionDate)
        XCTAssertEqual([t1Comps.hour, t1Comps.minute, t1Comps.second], [9, 24, 10])

        // 链路 2：照片/相册统一入口入库后，统一财务计算计入收入、不计预算支出
        let ctx2 = try makeContext()
        let saved2 = try await ScreenshotRecognitionService.recognizeAndSave(imageData: data, now: Date(), context: ctx2)
        guard case .posted = saved2.outcome else {
            XCTFail("recognizeAndSave 应直接入账，实际 \(saved2.outcome.summary)")
            return
        }
        let all = TransactionRepository.fetchAll(in: ctx2)
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(all.allSatisfy { $0.hasAmount })
        let summary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: all, in: Date.distantPast...Date.distantFuture, calendar: TestFixtures.fixedCalendar
        )
        XCTAssertEqual(summary.totalIncome, Decimal(string: "520.00"))
        XCTAssertEqual(summary.totalExpense, 0)
        XCTAssertEqual(summary.net, Decimal(string: "520.00"))
        XCTAssertEqual(
            FinanceCalculationService.budgetExpenseNet(in: Date.distantPast...Date.distantFuture, transactions: all), 0,
            "微信转账收入绝不能进入预算支出"
        )
    }

    // MARK: - 测试 C：边界金额、千分位、货币/数字拆块

    func testBoundaryAmountsAndSplitCurrencyBlocks() {
        let cases: [(String, String)] = [
            ("0.01", "0.01"), ("0.86", "0.86"), ("9.99", "9.99"), ("12.00", "12.00"), ("99.99", "99.99"),
            ("100.00", "100.00"), ("¥520.00", "520.00"), ("￥520.00", "520.00"), ("520.00元", "520.00"),
            ("520元", "520.00"), ("520", "520.00"), ("1,520.00", "1520.00"), ("1000.00", "1000.00"),
            ("10000.00", "10000.00"), ("100000.00", "100000.00"), ("*520.00", "520.00"), ("·14.70", "14.70")
        ]
        for (text, expected) in cases {
            let lines = [
                boxLine("你已收款，资金已存入零钱", y: 0.728, h: 0.023),
                boxLine(text, y: 0.65, h: 0.056),
                boxLine("零钱余额 88888.88", x: 0.20, y: 0.622, w: 0.60, h: 0.016),
                boxLine("转账时间 2027年01月02日 09:23:29", x: 0.06, y: 0.552, w: 0.86, h: 0.018),
                boxLine("收款时间 2027年01月02日 09:24:10", x: 0.06, y: 0.526, w: 0.86, h: 0.018)
            ]
            let parsed = WeChatTransferReceiptParser.parse(lines: lines, calendar: TestFixtures.fixedCalendar)
            XCTAssertEqual(parsed.amount, Decimal(string: expected), "金额候选 \(text) 解析错误")
            XCTAssertEqual(parsed.direction, .income)
            XCTAssertTrue(parsed.autoPostable)
        }

        // 货币符号与数字分成两个 OCR 文本块（无空格合并）
        let symbolSeparated = [
            boxLine("你已收款，资金已存入零钱", y: 0.728, h: 0.023),
            boxLine("¥", x: 0.28, y: 0.65, w: 0.05, h: 0.056),
            boxLine("520.00", x: 0.35, y: 0.65, w: 0.30, h: 0.056),
            boxLine("零钱余额", y: 0.622, h: 0.016),
            boxLine("收款时间", x: 0.06, y: 0.526, w: 0.15, h: 0.018),
            boxLine("2027年01月02日 09:24:10", x: 0.53, y: 0.526, w: 0.40, h: 0.018)
        ]
        let symbolResult = WeChatTransferReceiptParser.parse(lines: symbolSeparated, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(symbolResult.amount, Decimal(string: "520.00"), "¥ 与 520.00 分离时仍须合并识别")
        XCTAssertEqual(TestFixtures.fixedCalendar.dateComponents([.second], from: symbolResult.transactionDate!).second, 10)

        // 数字被拆成相邻块（1, + 520.00）
        let digitsSplit = [
            boxLine("你已收款，资金已存入零钱", y: 0.728, h: 0.023),
            boxLine("1,", x: 0.28, y: 0.65, w: 0.05, h: 0.056),
            boxLine("520.00", x: 0.335, y: 0.65, w: 0.30, h: 0.056),
            boxLine("零钱余额", y: 0.622, h: 0.016)
        ]
        let digitsResult = WeChatTransferReceiptParser.parse(lines: digitsSplit, calendar: TestFixtures.fixedCalendar)
        XCTAssertEqual(digitsResult.amount, Decimal(string: "1520.00"), "相邻数字块 1, 与 520.00 应重组为 1,520.00")
    }

    // MARK: - 测试 D：反向归属（自己发出 vs 收到、付款转账 vs 收到转账）

    func testRedPacketAndTransferDirectionMatrix() throws {
        // 1) 别人发的红包（真实结构坐标模拟：含列表他人大额金额与昵称） → 收入 +0.86，对方张三
        let receivedDetail = [
            boxLine("李四发出的红包", y: 0.805, h: 0.023, conf: 1.0),
            boxLine("恭喜发财", y: 0.775, h: 0.018),
            boxLine("2.50 =", y: 0.69, h: 0.06),
            boxLine("已存入零钱，可直接提现", y: 0.662, h: 0.019),
            boxLine("领取 10/20 个", x: 0.03, y: 0.52, w: 0.25, h: 0.018),
            boxLine("王五", x: 0.15, y: 0.47, w: 0.18, h: 0.02),
            boxLine("5.88元", x: 0.85, y: 0.47, w: 0.12, h: 0.02)
        ]
        let receivedParsed = WeChatRedPacketDetailParser.parse(lines: receivedDetail)
        XCTAssertEqual(receivedParsed.direction, .income)
        XCTAssertEqual(receivedParsed.amount, Decimal(string: "2.50"))
        XCTAssertEqual(receivedParsed.merchant, "李四")
        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: receivedDetail), .weChatRedPacketDetail)

        // 2) 用户自己发出的红包（你发出的红包） → 支出，金额取顶部总额而不是别人领取金额
        let selfSentDetail = [
            boxLine("你发出的红包", y: 0.805, h: 0.023, conf: 1.0),
            boxLine("恭喜发财", y: 0.775, h: 0.018),
            boxLine("88.00", x: 0.38, y: 0.69, w: 0.24, h: 0.06),
            boxLine("元", x: 0.62, y: 0.69, w: 0.05, h: 0.025),
            boxLine("领取 3/10 个", x: 0.03, y: 0.52, w: 0.25, h: 0.018),
            boxLine("赵六", x: 0.15, y: 0.47, w: 0.18, h: 0.02),
            boxLine("40.00元", x: 0.85, y: 0.47, w: 0.12, h: 0.02)
        ]
        XCTAssertEqual(ScreenshotRecognitionService.detectPageKind(lines: selfSentDetail), .weChatRedPacketDetail)
        let selfSentParsed = TransactionParser.parse(lines: selfSentDetail)
        XCTAssertEqual(selfSentParsed.direction, .expense, "用户自己发出的红包必须记为支出")
        XCTAssertEqual(selfSentParsed.type, .expense)
        XCTAssertEqual(selfSentParsed.amount, Decimal(string: "88.00"))
        let selfSentDraft = ScreenshotRecognitionService.recognize(lines: selfSentDetail).draft
        XCTAssertEqual(selfSentDraft.type, .expense)
        XCTAssertNotEqual(selfSentDraft.categoryHint, "红包收入")
        XCTAssertTrue(selfSentDraft.includeInBudget)
        // 统一分类器同样不能把「你发出的红包」判成收入（即使下方列表有「领取」字样）
        let classifiedSelf = TransactionDirectionClassifier.classify(
            lines: selfSentDetail + [boxLine("赵六领取了你的红包", y: 0.44, h: 0.018)],
            status: .posted
        )
        XCTAssertEqual(classifiedSelf.direction, .expense)

        // 3) 用户支付转账（微信支付/向某人转账） → 仍为支出，不能被新增收入关键词误伤
        let payTransfer = [
            TestFixtures.line("微信支付", y: 0.90, height: 0.02),
            TestFixtures.line("支付成功", y: 0.80, height: 0.03),
            TestFixtures.line("¥520.00", y: 0.65, height: 0.05),
            TestFixtures.line("转账给 李四", y: 0.50),
            TestFixtures.line("支付方式：零钱", y: 0.42),
            TestFixtures.line("交易时间：2027-01-02 09:23", y: 0.34)
        ]
        let payParsed = TransactionParser.parse(lines: payTransfer)
        XCTAssertEqual(payParsed.direction, .expense, "用户支付转账必须为支出")
        XCTAssertEqual(payParsed.type, .expense)
        XCTAssertEqual(payParsed.amount, Decimal(string: "520.00"))
        let ctx = try makeContext()
        let payOutcome = try TransactionService.process(lines: payTransfer, now: Date(), context: ctx)
        guard case .posted(let payTx) = payOutcome else {
            XCTFail("付款截图应正常入账，实际 \(payOutcome.summary)")
            return
        }
        XCTAssertEqual(payTx.type, .expense)
        XCTAssertEqual(payTx.includeInBudget, true)

        // 4) 用户收到转账（微信转账收款） → 收入；5) 红包无标题但明确已存入零钱且无法识别发送者 → 收入，发送者兜底「未知发送者」但不丢金额
        let noSenderRedPacket = [
            boxLine("恭喜发财", y: 0.78, h: 0.018),
            boxLine("6.66", x: 0.38, y: 0.69, w: 0.24, h: 0.06),
            boxLine("元", x: 0.62, y: 0.69, w: 0.05, h: 0.025),
            boxLine("已存入零钱", y: 0.66, h: 0.018)
        ]
        let noSenderResult = ScreenshotRecognitionService.recognize(lines: noSenderRedPacket)
        XCTAssertEqual(noSenderResult.draft.type, .income)
        XCTAssertEqual(noSenderResult.draft.amount, Decimal(string: "6.66"))
        XCTAssertEqual(noSenderResult.draft.merchant, "未知发送者", "识别不到发送者标记未知发送者，不能阻止金额入账")
        let rpCtx = try makeContext()
        let rpOutcome = try TransactionIngestionService.ingest([noSenderResult.draft], context: rpCtx)
        guard case .posted = rpOutcome.first else {
            XCTFail("未知发送者的红包也必须直接自动保存")
            return
        }
        XCTAssertEqual(TransactionRepository.fetchAll(in: rpCtx).first?.merchant, "未知发送者")
        XCTAssertEqual(categoryName(TransactionRepository.fetchAll(in: rpCtx).first!, in: rpCtx), "红包收入")
    }

    // MARK: - 统一财务计算与每日日历（收入计入收入统计、不进预算、日历实时一致）

    @MainActor
    func testNewIncomesFeedUnifiedFinanceCalendarAndExcludeBudget() throws {
        let ctx = try makeContext()
        let calendar = TestFixtures.fixedCalendar
        var comps = DateComponents()
        comps.calendar = calendar; comps.timeZone = calendar.timeZone
        comps.year = 2027; comps.month = 1; comps.day = 2
        let dayStart = calendar.date(from: comps)!
        let redPacketDate = calendar.date(bySettingHour: 8, minute: 55, second: 0, of: dayStart)!

        let redDraft = TransactionDraft(
            amount: Decimal(string: "0.86"), type: .income, merchant: "计1王振", categoryHint: "红包收入",
            transactionDate: redPacketDate, paymentMethod: "微信零钱", platform: "微信", remark: "新年快乐",
            sourceKind: .screenshot, includeInIncomeExpense: true, includeInBudget: false, sourceLabel: "微信红包截图"
        )
        let transferDraft = TransactionDraft(
            amount: Decimal(string: "520.00"), type: .income, merchant: "微信收款", categoryHint: "转账收入",
            transactionDate: calendar.date(bySettingHour: 9, minute: 24, second: 10, of: dayStart)!,
            paymentMethod: "微信零钱", platform: "微信", remark: "微信收款",
            sourceKind: .screenshot, includeInIncomeExpense: true, includeInBudget: false, sourceLabel: "微信收款截图"
        )
        _ = try TransactionIngestionService.ingest([redDraft, transferDraft], context: ctx)

        // 同一天再加一笔 10 元真实支出，验证收支混合口径
        let expenseTx = Transaction(
            amount: Decimal(string: "10.00")!, type: .expense, merchant: "便利店", transactionDate: dayStart.addingTimeInterval(3600),
            status: .posted, isVerified: true, hasAmount: true, includeInIncomeExpense: true, includeInBudget: true
        )
        ctx.insert(expenseTx)
        try ctx.save()

        let all = TransactionRepository.fetchAll(in: ctx)
        XCTAssertEqual(all.count, 3)
        let rangeSummary = FinanceCalculationService.calculateStatisticsRangeSummary(
            transactions: all, in: dayStart...dayStart.addingTimeInterval(86399), calendar: calendar
        )
        XCTAssertEqual(rangeSummary.totalIncome, Decimal(string: "520.86"), "红包 0.86 + 转账 520.00 都计入收入")
        XCTAssertEqual(rangeSummary.totalExpense, Decimal(string: "10.00"), "两笔收入均不计入支出")
        XCTAssertEqual(rangeSummary.net, Decimal(string: "510.86"))
        XCTAssertEqual(rangeSummary.transactionCount, 3)

        let vm = StatisticsViewModel()
        vm.bind(ctx)
        vm.select(day: dayStart, calendar: calendar)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "520.86"))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "10.00"))
        XCTAssertEqual(vm.drilldownTransactions.count, 3)
        let budgetNet = FinanceCalculationService.budgetExpenseNet(
            in: dayStart...dayStart.addingTimeInterval(86399), transactions: all
        )
        XCTAssertEqual(budgetNet, Decimal(string: "10.00"), "预算消费口径只含真实支出 10.00，红包/转账收入完全不计入")
    }
}
