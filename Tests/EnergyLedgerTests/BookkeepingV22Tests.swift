import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.2：OCR 商户提取（坐标/页面结构）、去除核实门槛、账单页当日收支、自然周期统计与单个数据点/分类下钻。
final class BookkeepingV22Tests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    // MARK: - 夹具

    /// 以「垂直中心 midY」定位 OCR 行（Vision 坐标：左下原点，midY 越大越靠上）。
    private func ln(_ text: String, midY: CGFloat, x: CGFloat = 0.06, width: CGFloat = 0.6,
                    height: CGFloat = 0.022, confidence: Float = 0.95) -> OCRLine {
        OCRLine(text: text, confidence: confidence,
                boundingBox: CGRect(x: x, y: midY - height / 2, width: width, height: height))
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return calendar.date(from: comps)!
    }

    private func seedCategories() -> [EnergyLedger.Category] {
        CategoryRepository.defaultSeeds.enumerated().map { index, seed in
            EnergyLedger.Category(name: seed.name, icon: seed.icon, color: seed.color,
                                  type: seed.type, keywords: seed.keywords, sortOrder: index)
        }
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    // MARK: - 美团外卖订单详情页（按真实截图版面坐标构造）

    private func meituanOrderLines(merchantLine: String) -> [OCRLine] {
        [
            ln("16:21", midY: 0.972, x: 0.05, width: 0.10, height: 0.018),
            ln("17:19", midY: 0.905, x: 0.04, width: 0.17, height: 0.045, confidence: 0.98),
            ln("预计送达", midY: 0.905, x: 0.23, width: 0.13, height: 0.022),
            ln("商家已接单，骑手正在赶往商家", midY: 0.845, x: 0.04, width: 0.55, height: 0.028),
            ln("骑手正在赶往商家取餐，如有问题请联系商家或配送站", midY: 0.72, x: 0.18, width: 0.62, height: 0.020),
            ln("更多", midY: 0.56, x: 0.04, width: 0.08, height: 0.020),
            ln("申请售后", midY: 0.56, x: 0.20, width: 0.14, height: 0.020),
            ln("联系商家", midY: 0.56, x: 0.80, width: 0.14, height: 0.020),
            ln("今天强风 6级", midY: 0.46, x: 0.04, width: 0.16, height: 0.018),
            ln("订单信息", midY: 0.39, x: 0.03, width: 0.13, height: 0.024),
            ln("配送地址", midY: 0.335, x: 0.05, width: 0.11, height: 0.018),
            ln("理工生活区学舍-12栋（南区12栋男生宿舍）", midY: 0.295, x: 0.05, width: 0.62, height: 0.020),
            ln("曹**(先生) 188****0102", midY: 0.262, x: 0.05, width: 0.36, height: 0.018),
            ln("支付方式/期望时间", midY: 0.222, x: 0.06, width: 0.24, height: 0.018),
            ln("商品费用", midY: 0.172, x: 0.03, width: 0.13, height: 0.024),
            ln(merchantLine, midY: 0.135, x: 0.05, width: 0.62, height: 0.020, confidence: 0.96),
            ln("共2件", midY: 0.092, x: 0.08, width: 0.08, height: 0.018),
            ln("合计 ¥ 12.9", midY: 0.092, x: 0.80, width: 0.17, height: 0.028, confidence: 0.97),
            ln("费用明细", midY: 0.052, x: 0.44, width: 0.13, height: 0.018)
        ]
    }

    func testMeituanOrderDetailPicksStoreNameAndNeverStatusWords() {
        let lines = meituanOrderLines(merchantLine: "花小小新疆炒米粉（西青大学城店） > 进商家粉丝群")
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: calendar)

        XCTAssertEqual(parsed.amount, Decimal(string: "12.90"))
        XCTAssertEqual(parsed.merchant, "花小小新疆炒米粉（西青大学城店）")
        XCTAssertEqual(parsed.merchantSource, "商品费用区域")
        XCTAssertEqual(parsed.direction, .expense)
        XCTAssertEqual(parsed.type, .expense)
        XCTAssertEqual(parsed.platform, "美团外卖")
        XCTAssertEqual(parsed.remark, "外卖订单")
        XCTAssertEqual(parsed.status, .posted, "商家已接单/骑手正在赶往商家代表已支付订单")
        XCTAssertEqual(parsed.pageType, .orderDetail)
        XCTAssertNil(parsed.transactionDate, "17:19 是预计送达时间，绝不能当作交易时间")
        XCTAssertTrue(parsed.autoPostable)
        XCTAssertTrue(parsed.blockingReasons.isEmpty, "实际阻断: \(parsed.blockingReasons)")

        let merchant = parsed.merchant ?? ""
        for forbidden in ["商家已接单", "骑手", "预计送达", "处理中", "订单信息", "商品费用", "强风"] {
            XCTAssertFalse(merchant.contains(forbidden), "商户混入了状态/界面文案：\(forbidden) -> \(merchant)")
        }
    }

    func testMeituanMerchantStillExtractedWhenFanGroupButtonMergedWithoutArrow() {
        let lines = meituanOrderLines(merchantLine: "花小小新疆炒米粉（西青大学城店） 进商家粉丝群")
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.merchant, "花小小新疆炒米粉（西青大学城店）", "OCR 合并且没有 > 分隔符时也要截掉「进商家粉丝群」")
        XCTAssertEqual(parsed.amount, Decimal(string: "12.90"))
        XCTAssertTrue(parsed.autoPostable)
    }

    func testMeituanStoreNameStillFoundWhenProductHeaderMissed() {
        // 模拟 OCR 漏掉「商品费用」小表头：仍应优先识别门店名，而不是把平台名当商户。
        let lines = meituanOrderLines(merchantLine: "花小小新疆炒米粉（西青大学城店） > 进商家粉丝群")
            .filter { $0.text != "商品费用" }
        let parsed = TransactionParser.parse(lines: lines, captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.merchant, "花小小新疆炒米粉（西青大学城店）")
        XCTAssertEqual(parsed.amount, Decimal(string: "12.90"))
    }

    // MARK: - 学校食堂卡账户流水列表（7 行，最上面一笔才是本次交易）

    private struct CanteenRow {
        let date: String
        let time: String
        let amountLine: String
        let method: String
        let balance: String
        let splitAmountAndName: Bool
    }

    private func canteenLines(rows: [CanteenRow]) -> [OCRLine] {
        var lines: [OCRLine] = []
        for (index, row) in rows.enumerated() {
            let top = CGFloat(0.90) - CGFloat(index) * 0.128
            lines.append(ln(row.date, midY: top, x: 0.03, width: 0.20, height: 0.022, confidence: 0.95))
            lines.append(ln(row.time, midY: top - 0.046, x: 0.035, width: 0.19, height: 0.022, confidence: 0.95))
            if row.splitAmountAndName {
                // OCR 把金额与商户名拆成两个文本框（同一水平带）：金额框 "-2.00"，商户框 "学一食堂二层15"
                let body = row.amountLine.hasPrefix("-") ? String(row.amountLine.dropFirst()) : row.amountLine
                let parts = body.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                let amountText = "-" + (parts.first ?? "")
                let nameText = parts.count > 1 ? parts[1] : ""
                lines.append(ln(amountText, midY: top - 0.012, x: 0.34, width: 0.15, height: 0.030, confidence: 0.96))
                lines.append(ln(nameText, midY: top - 0.012, x: 0.53, width: 0.30, height: 0.030, confidence: 0.93))
            } else {
                lines.append(ln(row.amountLine, midY: top - 0.012, x: 0.34, width: 0.45, height: 0.030, confidence: 0.96))
            }
            lines.append(ln(row.method, midY: top - 0.048, x: 0.34, width: 0.30, height: 0.020, confidence: 0.93))
            lines.append(ln(row.balance, midY: top - 0.012, x: 0.79, width: 0.18, height: 0.020, confidence: 0.95))
        }
        return lines
    }

    private var canteenRows: [CanteenRow] {
        [
            CanteenRow(date: "2026-12-25", time: "11:57:50", amountLine: "-2.00-学一食堂二层15", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-25", time: "09:32:51", amountLine: "-12.00-学一食堂一层10", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-24", time: "23:32:00", amountLine: "-0.75-德士能公寓浴室", method: "卡账户 - 代扣代缴", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-24", time: "08:29:25", amountLine: "-2.50-学一食堂一层5", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-24", time: "08:29:10", amountLine: "-2.50-学一食堂一层3", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-24", time: "08:28:25", amountLine: "-0.80-学一食堂一层26", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false),
            CanteenRow(date: "2026-12-24", time: "08:27:51", amountLine: "-5.00-学一食堂一层13", method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: false)
        ]
    }

    func testSchoolCanteenListPicksTopRecordAndNeverTreatsNameDigitsAsAmount() {
        let parsed = TransactionParser.parse(lines: canteenLines(rows: canteenRows),
                                             captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "2.00"), "应为最上面一笔 2.00，而不是 15 / 180.66 / 列表中重复出现的 2.50")
        XCTAssertNotEqual(parsed.amount, Decimal(15))
        XCTAssertNotEqual(parsed.amount, Decimal(string: "180.66"))
        XCTAssertEqual(parsed.merchant, "学一食堂二层15")
        XCTAssertEqual(parsed.merchantSource, "金额同行")
        XCTAssertEqual(parsed.direction, .expense, "负金额流水必须是支出")
        XCTAssertEqual(parsed.type, .expense)
        XCTAssertTrue((parsed.paymentMethod ?? "").contains("卡账户"))
        XCTAssertTrue((parsed.paymentMethod ?? "").contains("扫码支付"))
        XCTAssertTrue(parsed.autoPostable)
        guard let txDate = parsed.transactionDate else {
            return XCTFail("未解析到交易时间")
        }
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: txDate)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 25)
        XCTAssertEqual(comps.hour, 11)
        XCTAssertEqual(comps.minute, 57)
        XCTAssertEqual(comps.second, 50)
    }

    func testSchoolCanteenWorksWhenOcrSplitsAmountAndMerchantIntoSeparateBoxes() {
        var rows = canteenRows
        rows[0] = CanteenRow(date: "2026-12-25", time: "11:57:50", amountLine: "-2.00-学一食堂二层15",
                             method: "卡账户 - 扫码支付", balance: "余额: 180.66", splitAmountAndName: true)
        let parsed = TransactionParser.parse(lines: canteenLines(rows: rows),
                                             captureDate: TestFixtures.captureDate, calendar: calendar)
        XCTAssertEqual(parsed.amount, Decimal(string: "2.00"))
        XCTAssertEqual(parsed.merchant, "学一食堂二层15", "金额右侧同一水平带的文本块应识别为商户")
        XCTAssertEqual(parsed.merchantSource, "金额同行")
    }

    func testCanteenServiceFlowPostsExpenseWithFoodCategoryAndLedgerAccount() throws {
        let context = try makeContext()
        let outcome = try TransactionService.process(lines: canteenLines(rows: canteenRows),
                                                     now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else {
            return XCTFail("食堂流水金额有效必须直接入账：\(outcome.summary)")
        }
        XCTAssertEqual(tx.amount, Decimal(string: "2.00"))
        XCTAssertEqual(tx.merchant, "学一食堂二层15")
        XCTAssertEqual(tx.type, .expense)
        XCTAssertEqual(tx.status, .posted)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertNil(tx.reviewReason)
        XCTAssertTrue(tx.isCountedForFinance)
        XCTAssertTrue((tx.paymentMethod ?? "").contains("卡账户"))
        let categories = CategoryRepository.fetchAll(in: context)
        XCTAssertEqual(categories.first { $0.id == tx.categoryID }?.name, "餐饮美食")
        // 入库时间按运行环境本地日历解析自 2026-12-25 11:57:50（不能用固定 UTC+8 日历直接比较绝对时刻）
        let stored = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: tx.transactionDate)
        XCTAssertEqual(stored.year, 2026)
        XCTAssertEqual(stored.month, 12)
        XCTAssertEqual(stored.day, 25)
        XCTAssertEqual(stored.hour, 11)
        XCTAssertEqual(stored.minute, 57)
    }

    // MARK: - 黑名单与商户清洗

    func testSpecifiedStatusBlacklistWordsAreNeverValidMerchants() {
        let blacklist = ["处理中", "支付中", "支付成功", "商家已接单", "骑手正在赶往商家", "骑手已取货",
                         "配送中", "预计送达", "订单已完成", "退款处理中", "联系商家", "联系骑手",
                         "申请售后", "订单详情", "更多", "分享"]
        for word in blacklist {
            XCTAssertTrue(MerchantExtractionService.isBlacklistedStatus(word), "\(word) 应在黑名单内")
            XCTAssertFalse(MerchantExtractionService.isValidMerchant(word), "\(word) 绝不能作为商户名")
        }
    }

    func testMerchantNameCleaningAndInlineExtraction() {
        XCTAssertEqual(MerchantExtractionService.cleanMerchantName("花小小新疆炒米粉（西青大学城店） > 进商家粉丝群"),
                       "花小小新疆炒米粉（西青大学城店）")
        XCTAssertEqual(MerchantExtractionService.cleanMerchantName("花小小新疆炒米粉（西青大学城店） 进商家粉丝群"),
                       "花小小新疆炒米粉（西青大学城店）")
        XCTAssertEqual(MerchantExtractionService.cleanMerchantName("学一食堂二层15 卡账户-扫码支付"), "学一食堂二层15")
        XCTAssertEqual(MerchantExtractionService.cleanMerchantName("商户：某便利店"), "某便利店")

        XCTAssertEqual(MerchantExtractionService.inlineMerchant(in: "-2.00-学一食堂二层15"), "学一食堂二层15")
        XCTAssertEqual(MerchantExtractionService.inlineMerchant(in: "−12.00−学一食堂一层10"), "学一食堂一层10")
        XCTAssertEqual(MerchantExtractionService.inlineMerchant(in: "-2.00 - 学一食堂二层15"), "学一食堂二层15")
        XCTAssertNil(MerchantExtractionService.inlineMerchant(in: "合计 ¥ 12.9"))
        XCTAssertNil(MerchantExtractionService.inlineMerchant(in: "-2.00"))
    }

    // MARK: - 取消手动核实：金额有效即入账

    func testValidAmountAutoPostsWithoutVerificationGateAndPersistsToDatabase() throws {
        let context = try makeContext()
        let lines: [OCRLine] = [
            ln("支付成功", midY: 0.82, x: 0.1, width: 0.3, height: 0.03),
            ln("¥12.90", midY: 0.62, x: 0.2, width: 0.35, height: 0.045, confidence: 0.99),
            ln("商家已接单，骑手正在赶往商家", midY: 0.50, x: 0.08, width: 0.6),
            ln("2026-12-24 18:20", midY: 0.36, x: 0.1, width: 0.5)
        ]
        let exp = expectation(description: "ledgerTransactionsDidChange")
        let token = NotificationCenter.default.addObserver(forName: .ledgerTransactionsDidChange, object: nil, queue: nil) { _ in
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let outcome = try TransactionService.process(lines: lines, now: TestFixtures.captureDate, context: context)
        wait(for: [exp], timeout: 2)

        guard case .posted(let tx) = outcome else {
            return XCTFail("金额有效必须直接入账，实际：\(outcome.summary)")
        }
        XCTAssertEqual(tx.amount, Decimal(string: "12.90"))
        XCTAssertEqual(tx.type, .expense)
        XCTAssertEqual(tx.status, .posted)
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertTrue(tx.isVerified)
        XCTAssertNil(tx.reviewReason, "自动入账不应带核实原因")
        XCTAssertEqual(tx.merchant, "未知商户", "状态词不能冒充商户，识别不到用未知商户")
        for forbidden in ["商家已接单", "骑手", "预计送达", "处理中"] {
            XCTAssertFalse(tx.merchant.contains(forbidden))
        }
        XCTAssertTrue(tx.isCountedForFinance)

        let stored = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.id, tx.id)
        let categories = CategoryRepository.fetchAll(in: context)
        let categoryName = categories.first { $0.id == tx.categoryID }?.name
        // 页面有「骑手/商家已接单」外卖上下文 → 备注「外卖订单」→ 可判断时分类为餐饮美食；
        // 无论何种兜底都绝不落入任何收入分类。
        XCTAssertEqual(categoryName, "餐饮美食")
        XCTAssertNotEqual(categoryName, "其他收入")
    }

    func testLowConfidenceAndAmbiguousCandidatesStillAutoPost() throws {
        let context = try makeContext()
        let lines: [OCRLine] = [
            ln("订单金额 ¥50.00", midY: 0.70, x: 0.1, width: 0.5, height: 0.03, confidence: 0.42),
            ln("实付 ¥45.00", midY: 0.60, x: 0.1, width: 0.5, height: 0.04, confidence: 0.41),
            ln("收款方：某某餐饮店", midY: 0.48, x: 0.1, width: 0.6, confidence: 0.40),
            ln("2026-12-24 12:00", midY: 0.36, x: 0.1, width: 0.5, confidence: 0.40)
        ]
        let outcome = try TransactionService.process(lines: lines, now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else {
            return XCTFail("置信度低不能阻止保存，实际：\(outcome.summary)")
        }
        XCTAssertEqual(tx.amount, Decimal(string: "45.00"))
        XCTAssertEqual(tx.merchant, "某某餐饮店")
        XCTAssertEqual(tx.verificationStatus, .confirmed)
        XCTAssertNil(tx.reviewReason)
        XCTAssertTrue(tx.isCountedForFinance)
    }

    func testUserCanStillEditAutoPostedTransaction() throws {
        let context = try makeContext()
        let outcome = try TransactionService.process(lines: [ln("¥12.90", midY: 0.6, x: 0.2, width: 0.35, height: 0.045)],
                                                     now: TestFixtures.captureDate, context: context)
        guard case .posted(let tx) = outcome else { return XCTFail("应自动入账") }
        let categories = CategoryRepository.fetchAll(in: context)
        let food = categories.first { $0.name == "餐饮美食" }!
        let input = ManualTransactionInput(
            amount: Decimal(string: "12.90")!, type: .expense, merchant: "花小小新疆炒米粉",
            categoryID: food.id, transactionDate: tx.transactionDate,
            paymentMethod: "微信支付", platform: "美团外卖", remark: "外卖订单"
        )
        let edited = try TransactionService.saveManual(input, editing: tx, context: context)
        XCTAssertEqual(edited.merchant, "花小小新疆炒米粉")
        XCTAssertEqual(edited.categoryID, food.id)
        XCTAssertEqual(edited.verificationStatus, .edited, "用户修改后标记为已修改")
        XCTAssertEqual(edited.status, .posted)
        XCTAssertTrue(edited.isCountedForFinance)
    }

    // MARK: - 统一日期范围（自然日 / 自然周 / 自然月 / 自然年）

    func testNaturalPeriodIntervalsRespectCalendarBoundaries() {
        let dec24 = date(2026, 12, 24, 18, 25)

        let day = FinanceCalculationService.dayInterval(for: dec24, calendar: calendar)
        XCTAssertEqual(day.start, date(2026, 12, 24, 0, 0))
        XCTAssertEqual(day.end, date(2026, 12, 25, 0, 0))

        // 2026-12-24 是周四 → 自然周 2026-12-21（周一）至 2026-12-28（下周一）之前
        let week = FinanceCalculationService.weekInterval(for: dec24, calendar: calendar)
        XCTAssertEqual(week.start, date(2026, 12, 21, 0, 0))
        XCTAssertEqual(week.end, date(2026, 12, 28, 0, 0))
        XCTAssertEqual(calendar.component(.weekday, from: week.start), 2, "周一为一周起点")
        // 周日仍属于同一周
        XCTAssertEqual(FinanceCalculationService.weekInterval(for: date(2026, 12, 27, 23, 59), calendar: calendar).start,
                       date(2026, 12, 21, 0, 0))
        // 周一 00:00 开启新的一周
        XCTAssertEqual(FinanceCalculationService.weekInterval(for: date(2026, 12, 28, 0, 0), calendar: calendar).start,
                       date(2026, 12, 28, 0, 0))
        // 跨年周：2027-01-01（周五）属于 2026-12-28 ~ 2027-01-04
        let crossYearWeek = FinanceCalculationService.weekInterval(for: date(2027, 1, 1, 9), calendar: calendar)
        XCTAssertEqual(crossYearWeek.start, date(2026, 12, 28, 0, 0))
        XCTAssertEqual(crossYearWeek.end, date(2027, 1, 4, 0, 0))

        let month = FinanceCalculationService.monthInterval(for: dec24, calendar: calendar)
        XCTAssertEqual(month.start, date(2026, 12, 1, 0, 0))
        XCTAssertEqual(month.end, date(2027, 1, 1, 0, 0))

        // 闰年 2 月 29 天
        let leapFeb = FinanceCalculationService.monthInterval(for: date(2024, 2, 10), calendar: calendar)
        XCTAssertEqual(leapFeb.start, date(2024, 2, 1, 0, 0))
        XCTAssertEqual(leapFeb.end, date(2024, 3, 1, 0, 0))
        XCTAssertEqual(FinanceCalculationService.inclusiveDayCount(in: FinanceCalculationService.closedRange(leapFeb), calendar: calendar), 29)
        XCTAssertEqual(calendar.range(of: .day, in: .month, for: leapFeb.start)?.count, 29)

        let year = FinanceCalculationService.yearInterval(for: dec24, calendar: calendar)
        XCTAssertEqual(year.start, date(2026, 1, 1, 0, 0))
        XCTAssertEqual(year.end, date(2027, 1, 1, 0, 0))

        // 闭区间严格排除次日/下月/次年 00:00:00
        let dayRange = FinanceCalculationService.dayRange(for: dec24, calendar: calendar)
        XCTAssertTrue(dayRange.contains(date(2026, 12, 24, 0, 0, 0)))
        XCTAssertTrue(dayRange.contains(date(2026, 12, 24, 23, 59, 59)))
        XCTAssertFalse(dayRange.contains(date(2026, 12, 25, 0, 0, 0)), "次日 00:00 不属于前一天")
        let yearRange = FinanceCalculationService.yearRange(for: dec24, calendar: calendar)
        XCTAssertFalse(yearRange.contains(date(2027, 1, 1, 0, 0, 0)), "次年 1 月 1 日 00:00 不属于当年")
        XCTAssertEqual(FinanceCalculationService.inclusiveMonthCount(in: yearRange, calendar: calendar), 12)
    }

    func testStatisticsServiceUsesNaturalPeriodsForSummaryAndChartPoints() {
        let cats = seedCategories()
        let food = cats.first { $0.name == "餐饮美食" }!
        let transactions = [
            Transaction(amount: Decimal(string: "30.00")!, type: .expense, merchant: "食堂A", categoryID: food.id, transactionDate: date(2026, 12, 24, 9)),
            Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "食堂B", categoryID: food.id, transactionDate: date(2026, 12, 23, 10)),
            Transaction(amount: Decimal(string: "50.00")!, type: .expense, merchant: "食堂C", categoryID: food.id, transactionDate: date(2026, 12, 21, 8)),
            Transaction(amount: Decimal(string: "100.00")!, type: .income, merchant: "兼职工资", transactionDate: date(2026, 12, 24, 10)),
            Transaction(amount: Decimal(string: "70.00")!, type: .expense, merchant: "食堂D", categoryID: food.id, transactionDate: date(2026, 12, 28, 8)),
            Transaction(amount: Decimal(string: "999.00")!, type: .expense, merchant: "上个月", categoryID: food.id, transactionDate: date(2026, 11, 30, 23, 59)),
            Transaction(amount: Decimal(string: "888.00")!, type: .income, merchant: "下一年", transactionDate: date(2027, 1, 1, 0, 0))
        ]
        let anchor = date(2026, 12, 24, 18, 25)

        let dayRange = StatisticsService.range(for: .day, anchor: anchor, calendar: calendar)
        XCTAssertEqual(dayRange.lowerBound, date(2026, 12, 24, 0, 0))
        XCTAssertEqual(dayRange.upperBound, date(2026, 12, 25, 0, 0).addingTimeInterval(-0.001))
        let day = StatisticsService.summarize(transactions: transactions, categories: cats, in: dayRange, calendar: calendar)
        XCTAssertEqual(day.totalExpense, Decimal(string: "30.00"))
        XCTAssertEqual(day.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(day.net, Decimal(string: "70.00"))
        XCTAssertEqual(day.transactionCount, 2)
        XCTAssertEqual(day.averageDailyExpense, Decimal(string: "30.00"))
        XCTAssertEqual(StatisticsService.rangeTitle(for: .day, anchor: anchor, calendar: calendar), "2026年12月24日")

        let weekRange = StatisticsService.range(for: .week, anchor: anchor, calendar: calendar)
        XCTAssertEqual(weekRange.lowerBound, date(2026, 12, 21, 0, 0))
        XCTAssertEqual(weekRange.upperBound, date(2026, 12, 28, 0, 0).addingTimeInterval(-0.001))
        let week = StatisticsService.summarize(transactions: transactions, categories: cats, in: weekRange, calendar: calendar)
        XCTAssertEqual(week.totalExpense, Decimal(string: "100.00"), "本周 12-21~12-27：30+20+50，不含 12-28 的 70")
        XCTAssertEqual(week.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(week.transactionCount, 4)
        XCTAssertEqual(week.averageDailyExpense, Decimal(string: "14.29"), "100 / 7 天 = 14.29，不是除以 30 天或最近 7 天")
        XCTAssertEqual(StatisticsService.rangeTitle(for: .week, anchor: anchor, calendar: calendar), "12月21日 - 12月27日")

        let monthRange = StatisticsService.range(for: .month, anchor: anchor, calendar: calendar)
        XCTAssertEqual(monthRange.lowerBound, date(2026, 12, 1, 0, 0))
        XCTAssertEqual(monthRange.upperBound, date(2027, 1, 1, 0, 0).addingTimeInterval(-0.001))
        let month = StatisticsService.summarize(transactions: transactions, categories: cats, in: monthRange, calendar: calendar)
        XCTAssertEqual(month.totalExpense, Decimal(string: "170.00"), "12 月：30+20+50+70，不含 11-30 的 999")
        XCTAssertEqual(month.totalIncome, Decimal(string: "100.00"), "不含 2027-01-01 的 888")
        XCTAssertEqual(month.transactionCount, 5)
        XCTAssertEqual(month.averageDailyExpense, FinanceCalculationService.roundCurrency(Decimal(string: "170.00")! / Decimal(31)))
        XCTAssertEqual(StatisticsService.rangeTitle(for: .month, anchor: anchor, calendar: calendar), "2026年12月")

        let yearRange = StatisticsService.range(for: .year, anchor: anchor, calendar: calendar)
        XCTAssertEqual(yearRange.lowerBound, date(2026, 1, 1, 0, 0))
        XCTAssertEqual(yearRange.upperBound, date(2027, 1, 1, 0, 0).addingTimeInterval(-0.001))
        let year = StatisticsService.summarize(transactions: transactions, categories: cats, in: yearRange, calendar: calendar)
        XCTAssertEqual(year.totalExpense, Decimal(string: "1169.00"), "全年 170 + 11-30 的 999")
        XCTAssertEqual(year.totalIncome, Decimal(string: "100.00"), "不含 2027 年的 888")
        XCTAssertEqual(year.transactionCount, 6)
        XCTAssertEqual(year.averageMonthlyExpense, FinanceCalculationService.roundCurrency(Decimal(string: "1169.00")! / Decimal(12)))
        XCTAssertEqual(StatisticsService.rangeTitle(for: .year, anchor: anchor, calendar: calendar), "2026年")

        // 2.7.1 图表数据点：日 = 24 小时、周 = 7 天、月 = 当月自然周（裁切到当月）、年 = 12 个月
        let dayPoints = StatisticsService.chartPoints(transactions: transactions, period: .day, anchor: anchor, calendar: calendar)
        XCTAssertEqual(dayPoints.count, 24)
        XCTAssertEqual(dayPoints.map(\.label), (0..<24).map { String(format: "%02d时", $0) })
        XCTAssertEqual(dayPoints[9].expense, 30, accuracy: 0.001, "09 时是 12-24 09:00 的 30")
        XCTAssertEqual(dayPoints[9].income, 0, accuracy: 0.001)
        XCTAssertEqual(dayPoints[10].income, 100, accuracy: 0.001, "10 时是 12-24 10:00 的收入 100")
        XCTAssertEqual(dayPoints.reduce(0) { $0 + $1.expense }, 30, accuracy: 0.001)
        XCTAssertEqual(dayPoints.reduce(0) { $0 + $1.income }, 100, accuracy: 0.001)
        XCTAssertEqual(dayPoints[9].drilldownTitle, "2026年12月24日 09:00–09:59")
        XCTAssertEqual(dayPoints[9].periodType, .hour)
        XCTAssertEqual(dayPoints[9].startDate, date(2026, 12, 24, 9, 0))
        XCTAssertEqual(dayPoints[9].endDate, date(2026, 12, 24, 10, 0))

        let weekPoints = StatisticsService.chartPoints(transactions: transactions, period: .week, anchor: anchor, calendar: calendar)
        XCTAssertEqual(weekPoints.count, 7)
        XCTAssertEqual(weekPoints.map(\.label), ["周一", "周二", "周三", "周四", "周五", "周六", "周日"])
        XCTAssertEqual(weekPoints[3].expense, 30, accuracy: 0.001, "周四是 12-24")
        XCTAssertEqual(weekPoints[3].income, 100, accuracy: 0.001)
        XCTAssertEqual(weekPoints[3].transactionCount, 2)
        XCTAssertEqual(weekPoints[0].expense, 50, accuracy: 0.001, "周一是 12-21")
        XCTAssertEqual(weekPoints[3].drilldownTitle, "2026年12月24日（星期四）")
        XCTAssertEqual(weekPoints[3].startDate, date(2026, 12, 24, 0, 0))
        XCTAssertEqual(weekPoints[3].endDate, date(2026, 12, 25, 0, 0))

        // 2026-12-01 是周二：第1周 12/1–12/6、第2周 12/7–12/13、第3周 12/14–12/20、第4周 12/21–12/27、第5周 12/28–12/31
        let monthPoints = StatisticsService.chartPoints(transactions: transactions, period: .month, anchor: anchor, calendar: calendar)
        XCTAssertEqual(monthPoints.count, 5)
        XCTAssertEqual(monthPoints.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周"])
        XCTAssertEqual(monthPoints[3].expense, 100, accuracy: 0.001, "第4周（12/21–12/27）：12-21 的 50 + 12-23 的 20 + 12-24 的 30")
        XCTAssertEqual(monthPoints[0].expense, 0, accuracy: 0.001)
        XCTAssertEqual(monthPoints.reduce(0) { $0 + $1.expense }, 170, accuracy: 0.001)
        XCTAssertEqual(monthPoints.reduce(0) { $0 + $1.income }, 100, accuracy: 0.001)
        XCTAssertEqual(monthPoints[0].startDate, date(2026, 12, 1, 0, 0), "跨月周裁切到当月 1 日")
        XCTAssertEqual(monthPoints[0].endDate, date(2026, 12, 7, 0, 0))
        XCTAssertEqual(monthPoints[3].startDate, date(2026, 12, 21, 0, 0))
        XCTAssertEqual(monthPoints[3].endDate, date(2026, 12, 28, 0, 0))
        XCTAssertEqual(monthPoints[4].startDate, date(2026, 12, 28, 0, 0))
        XCTAssertEqual(monthPoints[4].endDate, date(2027, 1, 1, 0, 0), "跨月周裁切到当月最后一天结束")
        XCTAssertEqual(monthPoints[3].drilldownTitle, "2026年12月 第4周（12月21日 - 12月27日）")

        let yearPoints = StatisticsService.chartPoints(transactions: transactions, period: .year, anchor: anchor, calendar: calendar)
        XCTAssertEqual(yearPoints.count, 12)
        XCTAssertEqual(yearPoints.map(\.label), (1...12).map { "\($0)月" })
        XCTAssertEqual(yearPoints[11].expense, 170, accuracy: 0.001)
        XCTAssertEqual(yearPoints[10].expense, 999, accuracy: 0.001)
        XCTAssertEqual(yearPoints[11].drilldownTitle, "2026年12月")

        // 2024 闰年 2 月（2/1 周四）：2/1–2/4、2/5–2/11、2/12–2/18、2/19–2/25、2/26–2/29 共 5 个自然周
        let leapPoints = StatisticsService.chartPoints(transactions: [], period: .month, anchor: date(2024, 2, 15), calendar: calendar)
        XCTAssertEqual(leapPoints.count, 5)
        XCTAssertEqual(leapPoints.last?.endDate, date(2024, 3, 1, 0, 0))
    }

    // MARK: - 账单页日期分组「当日收支」与统计页 VM 交互

    @MainActor
    func testTransactionDailySummaryUsesRealDatabaseAndUnifiedFinanceRules() throws {
        let context = try makeContext()
        let cal = Calendar.current
        let day = cal.startOfDay(for: cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12))!)
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(byAdding: DateComponents(hour: hour, minute: minute), to: day)!
        }
        let expense = Transaction(amount: Decimal(string: "100.00")!, type: .expense, merchant: "餐厅", transactionDate: at(9))
        let income = Transaction(amount: Decimal(string: "50.00")!, type: .income, merchant: "兼职", transactionDate: at(10))
        let refund = Transaction(amount: Decimal(string: "30.00")!, type: .refund, merchant: "餐厅",
                                 transactionDate: at(11), status: .refunded, relatedTransactionID: expense.id)
        let transfer = Transaction(amount: Decimal(string: "999.00")!, type: .transfer, merchant: "转账", transactionDate: at(12))
        let excluded = Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "不计收支",
                                   transactionDate: at(13), includeInIncomeExpense: false)
        let failed = Transaction(amount: Decimal(string: "888.00")!, type: .expense, merchant: "失败", transactionDate: at(14), status: .failed)
        let pending = Transaction(amount: Decimal(string: "777.00")!, type: .expense, merchant: "待付款", transactionDate: at(15), status: .pending)
        // 待核实但方向明确且已入账：仍按支出正常计入；方向未知的待核实记录不计入
        let reviewExpense = Transaction(amount: Decimal(string: "15.00")!, type: .expense, merchant: "待核实支出",
                                        transactionDate: at(16), status: .posted, verificationStatus: .needsReview)
        let unknown = Transaction(amount: Decimal(string: "10.00")!, type: .unknown, merchant: "方向未知",
                                  transactionDate: at(17), status: .posted, verificationStatus: .needsReview)
        let nextDay = Transaction(amount: Decimal(string: "66.00")!, type: .expense, merchant: "次日", transactionDate: at(24))
        for tx in [expense, income, refund, transfer, excluded, failed, pending, reviewExpense, unknown, nextDay] {
            context.insert(tx)
        }
        try context.save()

        let vm = TransactionViewModel()
        vm.bind(context)
        // 日期分组标题右侧的当日收支：读取真实数据库 + 统一财务口径
        let dec24 = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(dec24.expense, Decimal(string: "85.00"), "支出 100 + 待核实支出 15 - 退款 30；转账/不计收支/方向未知/失败/待付款/次日都不计入")
        XCTAssertEqual(dec24.income, Decimal(string: "50.00"), "退款不得计入收入")
        XCTAssertTrue(dec24.showsDailyTotals)
        XCTAssertEqual(dec24.items.count, 8, "列表仍展示当天全部非失败账单（含转账/待核实/方向未知等）")

        let dec25 = try XCTUnwrap(vm.sections.first { $0.title.contains("12月25日") })
        XCTAssertEqual(dec25.expense, Decimal(string: "66.00"))
        XCTAssertEqual(dec25.income, 0, "没有收入的日期为 0")

        // 当日收支不受列表筛选影响：切换筛选条件后日期分组汇总保持不变
        vm.filter = .income
        vm.refresh()
        let dec24Filtered = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(dec24Filtered.expense, Decimal(string: "85.00"))
        XCTAssertEqual(dec24Filtered.income, Decimal(string: "50.00"))
        vm.filter = .all
        vm.refresh()

        // 与统计页面选择同一天的有效支出/收入完全一致
        let statDay = StatisticsService.summarize(
            transactions: TransactionRepository.fetchAll(in: context),
            categories: vm.categories,
            in: FinanceCalculationService.dayRange(for: day, calendar: cal),
            calendar: cal
        )
        XCTAssertEqual(statDay.totalExpense, dec24.expense)
        XCTAssertEqual(statDay.totalIncome, dec24.income)

        // 新自动入账写入同一数据库后，账单页刷新即可看到实时变化
        let outcome = try TransactionService.process(
            lines: [ln("支付成功", midY: 0.82, x: 0.1, width: 0.3, height: 0.03),
                    ln("¥12.90", midY: 0.62, x: 0.2, width: 0.35, height: 0.045),
                    ln("2026-12-24 20:10", midY: 0.4, x: 0.1, width: 0.5)],
            now: TestFixtures.captureDate, context: context
        )
        guard case .posted(let posted) = outcome else { return XCTFail("应自动入账：\(outcome.summary)") }
        vm.refresh()
        let dec24AfterPost = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(dec24AfterPost.expense, Decimal(string: "97.90"), "新入账 12.90 立即反映到该日期支出")
        XCTAssertTrue(dec24AfterPost.items.contains { $0.id == posted.id })
        XCTAssertEqual(vm.totalExpense, Decimal(string: "163.90"))
    }

    @MainActor
    func testTransactionSectionTotalsRefreshAfterEditDeleteAndUndo() throws {
        let context = try makeContext()
        let cal = Calendar.current
        let day = cal.startOfDay(for: cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12))!)
        let expense = Transaction(amount: Decimal(string: "35.50")!, type: .expense, merchant: "餐厅", transactionDate: day.addingTimeInterval(9 * 3600))
        let salary = Transaction(amount: Decimal(string: "100.00")!, type: .income, merchant: "工资", transactionDate: day.addingTimeInterval(10 * 3600))
        let nextDay = Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "次日商户", transactionDate: day.addingTimeInterval(30 * 3600))
        for tx in [expense, salary, nextDay] { context.insert(tx) }
        try context.save()

        let vm = TransactionViewModel()
        vm.bind(context)
        let day0 = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(day0.expense, Decimal(string: "35.50"))
        XCTAssertEqual(day0.income, Decimal(string: "100.00"))

        // 编辑金额与方向：saveManual 后 refresh 立即更新日期汇总
        var edit = ManualTransactionInput(amount: Decimal(string: "50.00")!, type: .expense, merchant: "餐厅",
                                          categoryID: nil, transactionDate: day.addingTimeInterval(9 * 3600),
                                          paymentMethod: nil, platform: nil, remark: nil)
        edit.applyRuleToFuture = false
        _ = try TransactionService.saveManual(edit, editing: expense, context: context)
        vm.refresh()
        XCTAssertEqual(try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") }).expense, Decimal(string: "50.00"))

        var directionEdit = edit
        directionEdit.type = .income
        directionEdit.amount = Decimal(string: "50.00")!
        _ = try TransactionService.saveManual(directionEdit, editing: expense, context: context)
        vm.refresh()
        let editedDay = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(editedDay.expense, 0, "改为收入后不再计入当日支出")
        XCTAssertEqual(editedDay.income, Decimal(string: "150.00"))

        // 左滑删除后日期汇总立即刷新；撤销恢复原记录与原汇总
        vm.deleteWithUndo(expense)
        let afterDelete = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(afterDelete.expense, 0)
        XCTAssertEqual(afterDelete.income, Decimal(string: "100.00"))
        XCTAssertEqual(vm.sections.first { $0.title.contains("12月25日") }?.expense, Decimal(string: "20.00"))
        vm.undoDelete()
        let restored = try XCTUnwrap(vm.sections.first { $0.title.contains("12月24日") })
        XCTAssertEqual(restored.income, Decimal(string: "150.00"), "撤销后恢复原记录（含改后的方向）")
        XCTAssertEqual(restored.items.count, 2)

        // 按金额排序时不是日期分组，不显示「当日收支」
        vm.sort = .amountDesc
        vm.refresh()
        XCTAssertEqual(vm.sections.count, 1)
        XCTAssertFalse(vm.sections[0].showsDailyTotals)
    }

    @MainActor
    func testStatisticsViewModelSingleTapDrilldownAndClassification() throws {
        let context = try makeContext()
        let cal = Calendar.current
        let food = CategoryRepository.fetchAll(in: context).first { $0.name == "餐饮美食" }!
        func localDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        let anchor = localDate(2026, 12, 24, 12)
        let expense = Transaction(amount: Decimal(string: "30.00")!, type: .expense, merchant: "食堂", categoryID: food.id, transactionDate: localDate(2026, 12, 24, 9))
        let income = Transaction(amount: Decimal(string: "100.00")!, type: .income, merchant: "兼职", transactionDate: localDate(2026, 12, 24, 10))
        let refund = Transaction(amount: Decimal(string: "5.00")!, type: .refund, merchant: "食堂",
                                 transactionDate: localDate(2026, 12, 24, 11), status: .refunded, relatedTransactionID: expense.id)
        let earlier = Transaction(amount: Decimal(string: "20.00")!, type: .expense, merchant: "食堂", categoryID: food.id, transactionDate: localDate(2026, 12, 23, 10))
        let monday = Transaction(amount: Decimal(string: "50.00")!, type: .expense, merchant: "食堂", categoryID: food.id, transactionDate: localDate(2026, 12, 21, 8))
        let nextWeek = Transaction(amount: Decimal(string: "70.00")!, type: .expense, merchant: "食堂", categoryID: food.id, transactionDate: localDate(2026, 12, 28, 8))
        for tx in [expense, income, refund, earlier, monday, nextWeek] { context.insert(tx) }
        try context.save()

        let vm = StatisticsViewModel()
        vm.bind(context)
        vm.anchorDate = anchor

        // 日：24 小时柱；顶部是全天汇总，点击某小时只显示该小时账单
        vm.period = .day
        vm.refresh()
        XCTAssertEqual(vm.rangeTitle, "2026年12月24日")
        XCTAssertEqual(vm.points.count, 24)
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "25.00"), "全天：30 - 退款 5")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.averageLabel, "当日支出")
        vm.select(point: vm.points[9])
        XCTAssertEqual(vm.drilldownTransactions.count, 1, "09 时只有 09:00 的支出 30")
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日 09:00–09:59")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "30.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-30.00"))
        XCTAssertEqual(vm.drilldownRange?.lowerBound, localDate(2026, 12, 24, 9, 0))
        XCTAssertEqual(vm.drilldownRange?.upperBound, localDate(2026, 12, 24, 10, 0).addingTimeInterval(-0.001))
        vm.select(point: vm.points[10])
        XCTAssertEqual(vm.drilldownTransactions.count, 1, "10 时只有 10:00 的收入 100")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00"))
        vm.select(point: vm.points[11])
        XCTAssertEqual(vm.drilldownTransactions.count, 1, "11 时只有退款 5；无支出时退款不把支出减为负")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, 0)
        vm.select(point: vm.points[12])
        XCTAssertTrue(vm.drilldownTransactions.isEmpty, "12 时无账单")

        // 周：7 天柱；顶部是整周汇总，点击某天只显示被点击当天账单（不再打开整周）
        vm.period = .week
        vm.refresh()
        XCTAssertEqual(vm.rangeTitle, "12月21日 - 12月27日")
        XCTAssertEqual(vm.points.count, 7)
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "95.00"), "30+20+50-5，不含 12-28 的 70")
        XCTAssertEqual(vm.summary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.averageLabel, "平均每日支出")
        vm.select(point: vm.points[4]) // 周五 12/25
        XCTAssertTrue(vm.drilldownTransactions.isEmpty, "点击周五只显示 12-25 当天账单，不能弹出整周")
        XCTAssertEqual(vm.drilldownTitle, "2026年12月25日（星期五）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, 0)
        vm.select(point: vm.points[3]) // 周四 12/24
        XCTAssertEqual(vm.drilldownTransactions.count, 3, "12-24 当天：支出 30、收入 100、退款 5")
        XCTAssertEqual(vm.drilldownTitle, "2026年12月24日（星期四）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "25.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "75.00"))
        vm.select(point: vm.points[0]) // 周一 12/21
        XCTAssertEqual(vm.drilldownTransactions.count, 1)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月21日（星期一）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "50.00"))

        // 月：当月自然周 5 根柱；顶部是整月汇总，点击某周只显示该周在当月范围内的账单
        vm.period = .month
        vm.refresh()
        XCTAssertEqual(vm.rangeTitle, "2026年12月")
        XCTAssertEqual(vm.points.count, 5)
        XCTAssertEqual(vm.points.map(\.label), ["第1周", "第2周", "第3周", "第4周", "第5周"])
        XCTAssertEqual(vm.summary?.totalExpense, Decimal(string: "165.00"), "月内 95 + 12-28 的 70")
        vm.select(point: vm.points[3]) // 第4周 12/21–12/27
        XCTAssertEqual(vm.drilldownTransactions.count, 5, "第4周：12-21 的 50、12-23 的 20、12-24 的支出/收入/退款")
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第4周（12月21日 - 12月27日）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "95.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00"))
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "5.00"))
        vm.select(point: vm.points[4]) // 第5周 12/28–12/31
        XCTAssertEqual(vm.drilldownTransactions.count, 1)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月 第5周（12月28日 - 12月31日）")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "70.00"))

        // 年：12 个月柱；顶部是全年汇总，点击 12 月只显示该月全部账单及汇总
        vm.period = .year
        vm.refresh()
        XCTAssertEqual(vm.rangeTitle, "2026年")
        XCTAssertEqual(vm.points.count, 12)
        XCTAssertEqual(vm.averageLabel, "月均消费")
        vm.select(point: vm.points[11])
        XCTAssertEqual(vm.drilldownTransactions.count, 6)
        XCTAssertEqual(vm.drilldownTitle, "2026年12月")
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "165.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, Decimal(string: "100.00"))

        // 分类下钻：当前周期内该分类账单（支出 + 关联退款）
        let share = try XCTUnwrap(vm.shares.first { $0.name == "餐饮美食" })
        XCTAssertEqual(share.amount, Decimal(string: "165.00"))
        vm.period = .month
        vm.refresh()
        let monthShare = try XCTUnwrap(vm.shares.first { $0.name == "餐饮美食" })
        vm.selectCategory(monthShare)
        XCTAssertEqual(vm.drilldownTransactions.count, 5, "12 月分类账单：支出 30、20、50、70 + 关联退款 5")
        XCTAssertTrue(vm.drilldownTitle.contains("餐饮美食"))
        XCTAssertEqual(vm.drilldownSummary?.totalExpense, Decimal(string: "165.00"))
        XCTAssertEqual(vm.drilldownSummary?.totalIncome, 0)
        XCTAssertEqual(vm.drilldownSummary?.net, Decimal(string: "-165.00"))

        // 上一周期/下一周期
        vm.period = .day
        vm.anchorDate = anchor
        vm.refresh()
        vm.step(by: 1)
        XCTAssertEqual(cal.component(.day, from: vm.anchorDate), 25)
        vm.step(by: -2)
        XCTAssertEqual(cal.component(.day, from: vm.anchorDate), 23)
        vm.anchorDate = anchor
        vm.period = .month
        vm.refresh()
        vm.step(by: 1)
        XCTAssertEqual(vm.rangeTitle, "2027年1月")
        vm.step(by: -1)
        XCTAssertEqual(vm.rangeTitle, "2026年12月")
    }
}
