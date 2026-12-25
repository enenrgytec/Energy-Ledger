import XCTest
import SwiftData
@testable import EnergyLedger

/// XLSX 解析、表头识别、预览、去重、批量写入与异常回滚测试。
final class XLSXImportTests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    private func fixtureData(_ name: String) throws -> Data {
        let fileName = "\(name).xlsx"
        let bundleURL = Bundle(for: XLSXImportTests.self).resourceURL?
            .appendingPathComponent("Fixtures/xlsx/\(fileName)")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/xlsx/\(fileName)")
        let url = [bundleURL, sourceURL].compactMap { $0 }.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard let url else { throw XCTSkip("缺少 XLSX 夹具 \(fileName)，请运行 Tools/generate_xlsx_fixtures.py") }
        return try Data(contentsOf: url)
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    // MARK: - ZIP / XML 解析

    func testWorkbookReaderParsesSheetsSharedStringsAndDateStyles() throws {
        let workbook = try XLSXWorkbookReader.read(data: fixtureData("wechat_bill"), fileName: "wechat_bill.xlsx")
        XCTAssertEqual(workbook.sheets.count, 2)
        XCTAssertEqual(workbook.sheets[0].name, "微信支付账单")
        XCTAssertEqual(workbook.sheets[1].name, "说明")
        XCTAssertEqual(workbook.sheets[0].rows.count, 9)
        XCTAssertEqual(workbook.sheets[0].rows[0].text(0), "微信支付账单明细（脱敏测试夹具）")
        XCTAssertEqual(workbook.sheets[0].rows[1].text(0), "交易时间")
        XCTAssertEqual(workbook.sheets[0].rows[2].text(5), "¥32.50")

        let bank = try XLSXWorkbookReader.read(data: fixtureData("bank_simple"), fileName: "bank_simple.xlsx")
        let dateCell = try XCTUnwrap(bank.sheets[0].rows[1].cell(0))
        XCTAssertTrue(dateCell.isDate)
        let date = try XCTUnwrap(dateCell.dateValue)
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)
        let bankAmount = try XCTUnwrap(try XCTUnwrap(bank.sheets[0].rows[1].cell(3)).numericValue)
        XCTAssertEqual(bankAmount, -58.20, accuracy: 0.0001)
    }

    func testColumnReferenceParsing() {
        XCTAssertEqual(ExcelImportService.columnLetter(0), "A")
        XCTAssertEqual(ExcelImportService.columnLetter(25), "Z")
        XCTAssertEqual(ExcelImportService.columnLetter(26), "AA")
        XCTAssertEqual(ExcelImportService.columnLetter(27), "AB")
    }

    // MARK: - 表头识别与字段映射

    func testHeaderAutoDetectionFindsWechatHeaderRow() throws {
        let workbook = try XLSXWorkbookReader.read(data: fixtureData("wechat_bill"), fileName: "wechat_bill.xlsx")
        let detected = ExcelImportService.headerRowAndMapping(rows: workbook.sheets[0].rows)
        XCTAssertEqual(detected.rowOffset, 1)
        XCTAssertEqual(detected.mapping[.transactionDate], 0)
        XCTAssertEqual(detected.mapping[.type], 4, "收/支列优先于交易类型列")
        XCTAssertEqual(detected.mapping[.merchant], 2)
        XCTAssertEqual(detected.mapping[.product], 3)
        XCTAssertEqual(detected.mapping[.amount], 5)
        XCTAssertEqual(detected.mapping[.paymentMethod], 6)
        XCTAssertEqual(detected.mapping[.status], 7)
        XCTAssertEqual(detected.mapping[.orderID], 8)
        XCTAssertEqual(detected.mapping[.remark], 9)
    }

    func testHeaderAliasMatching() {
        XCTAssertEqual(ExcelImportService.matchField(for: "交易时间(北京时间)"), .transactionDate)
        XCTAssertEqual(ExcelImportService.matchField(for: "金额（元）"), .amount)
        XCTAssertEqual(ExcelImportService.matchField(for: "收/支"), .type)
        XCTAssertEqual(ExcelImportService.matchField(for: "对方户名"), .merchant)
        XCTAssertEqual(ExcelImportService.matchField(for: "交易状态明细"), .status)
        XCTAssertNil(ExcelImportService.matchField(for: "随便一列"))
    }

    func testManualMappingOverrideIsRespected() throws {
        let workbook = try XLSXWorkbookReader.read(data: fixtureData("wechat_bill"), fileName: "wechat_bill.xlsx")
        let mapping: [ImportField: Int] = [.transactionDate: 0, .amount: 5, .merchant: 2, .type: 4]
        let preview = try XCTUnwrap(ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: 0, mapping: mapping,
            existing: [], categories: CategoryRepository.defaultSeeds.map {
                Category(name: $0.name, icon: $0.icon, color: $0.color, type: $0.type, keywords: $0.keywords)
            },
            calendar: calendar
        ))
        XCTAssertEqual(preview.mapping[.amount], 5)
        XCTAssertEqual(preview.rows.first?.merchant, "美团外卖")
        XCTAssertEqual(preview.rows.first?.type, .expense)
        XCTAssertEqual(preview.rows.first?.amount, Decimal(string: "32.50"))
    }

    // MARK: - 预览与分类

    func testWechatPreviewCountsAndClassification() throws {
        let context = try makeContext()
        let workbook = try XLSXWorkbookReader.read(data: fixtureData("wechat_bill"), fileName: "wechat_bill.xlsx")
        let preview = try XCTUnwrap(ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: 0, existing: [],
            categories: CategoryRepository.fetchAll(in: context), calendar: calendar
        ))
        XCTAssertEqual(preview.sheetName, "微信支付账单")
        XCTAssertEqual(preview.headerRowNumber, 2)
        XCTAssertEqual(preview.totalRows, 7)
        XCTAssertEqual(preview.duplicateCount, 1, "文件内相同交易单号应标记为重复")
        XCTAssertEqual(preview.anomalyCount, 1, "支付失败行应标记为异常")
        XCTAssertEqual(preview.estimatedNewCount, 5)
        XCTAssertEqual(preview.platformHint, "微信支付")

        let meituan = preview.rows[0]
        XCTAssertEqual(meituan.type, .expense)
        XCTAssertEqual(meituan.amount, Decimal(string: "32.50"))
        XCTAssertEqual(meituan.merchant, "美团外卖")
        XCTAssertEqual(meituan.categoryName, "餐饮美食")
        XCTAssertFalse(meituan.duplicate)

        let refund = preview.rows[3]
        XCTAssertEqual(refund.type, .refund)
        XCTAssertEqual(refund.categoryName, "退款收入")

        let failed = preview.rows[4]
        XCTAssertNotNil(failed.error)

        let duplicate = preview.rows[6]
        XCTAssertTrue(duplicate.duplicate)
        XCTAssertEqual(duplicate.duplicateReason, DuplicateReason.transactionID.rawValue)

        let mouse = preview.rows[5]
        XCTAssertEqual(mouse.merchant, "京东")
        XCTAssertEqual(mouse.type, .expense)
        XCTAssertEqual(mouse.categoryName, "数码产品", "综合电商必须优先看具体商品")
    }

    // MARK: - 写入、去重与记录

    func testImportCommitAndSecondImportDeduplicates() throws {
        let context = try makeContext()
        let data = try fixtureData("wechat_bill")
        let first = try ExcelImportService.importXLSX(
            data: data, fileName: "wechat_bill.xlsx", calendar: calendar, context: context
        )
        XCTAssertEqual(first.record.totalRows, 7)
        XCTAssertEqual(first.record.successRows, 5)
        XCTAssertEqual(first.record.duplicateRows, 1)
        XCTAssertEqual(first.record.failedRows, 1)
        XCTAssertEqual(first.record.sourceKind, "XLSX")

        let saved = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(saved.count, 5)
        XCTAssertTrue(saved.allSatisfy { $0.sourceKind == .excel })
        XCTAssertEqual(saved.first { $0.merchant == "美团外卖" }?.amount, Decimal(string: "32.50"))
        XCTAssertEqual(saved.first { $0.type == .refund }?.status, .refunded)
        XCTAssertEqual(saved.first { $0.type == .income }?.amount, Decimal(string: "200.00"))

        let second = try ExcelImportService.importXLSX(
            data: data, fileName: "wechat_bill.xlsx", calendar: calendar, context: context
        )
        XCTAssertEqual(second.record.successRows, 0)
        XCTAssertEqual(second.record.duplicateRows, 6)
        XCTAssertEqual(second.record.failedRows, 1)
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 5, "重复导入不得新增账单")
        let records = TransactionRepository.fetchImportRecords(in: context)
        XCTAssertEqual(records.count, 2)
    }

    func testBankSignedAmountsAndExcelSerialDates() throws {
        let context = try makeContext()
        let result = try ExcelImportService.importXLSX(
            data: fixtureData("bank_simple"), fileName: "bank_simple.xlsx",
            calendar: calendar, context: context
        )
        XCTAssertEqual(result.preview.headerRowNumber, 1)
        XCTAssertEqual(result.record.successRows, 3)
        XCTAssertEqual(result.record.failedRows, 0)

        let saved = TransactionRepository.fetchAll(in: context)
        let grocery = try XCTUnwrap(saved.first { $0.merchant == "某超市" })
        XCTAssertEqual(grocery.type, .expense)
        XCTAssertEqual(grocery.amount, Decimal(string: "58.20")!)
        let comps = calendar.dateComponents([.year, .month, .day], from: grocery.transactionDate)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)

        let salary = try XCTUnwrap(saved.first { $0.merchant == "某公司" })
        XCTAssertEqual(salary.type, .income)
        XCTAssertEqual(salary.amount, Decimal(string: "5000.00")!)

        let water = try XCTUnwrap(saved.first { $0.merchant == "某水务" })
        XCTAssertEqual(water.type, .expense)
        XCTAssertEqual(water.amount, Decimal(string: "46.50")!)
    }

    func testFormulaCellUsesCachedValueOnly() throws {
        let context = try makeContext()
        let workbook = try XLSXWorkbookReader.read(data: fixtureData("formula_cache"), fileName: "formula_cache.xlsx")
        let cell = try XCTUnwrap(workbook.sheets[0].rows[1].cell(2))
        let cachedValue = try XCTUnwrap(cell.numericValue)
        XCTAssertEqual(cachedValue, 88.8, accuracy: 0.0001)

        let result = try ExcelImportService.importXLSX(
            data: fixtureData("formula_cache"), fileName: "formula_cache.xlsx",
            calendar: calendar, context: context
        )
        XCTAssertEqual(result.record.successRows, 1)
        let saved = try XCTUnwrap(TransactionRepository.fetchAll(in: context).first)
        XCTAssertEqual(saved.amount, Decimal(string: "88.80")!)
        XCTAssertEqual(saved.merchant, "测试商户")
        XCTAssertEqual(saved.type, .expense)
    }

    // MARK: - 异常与回滚

    func testInvalidFileThrowsWithoutTouchingExistingData() throws {
        let context = try makeContext()
        let existing = Transaction(amount: Decimal(string: "18.50")!, type: .expense, merchant: "原有账单",
                                   transactionDate: TestFixtures.captureDate)
        context.insert(existing)
        try context.save()

        XCTAssertThrowsError(try ExcelImportService.importXLSX(
            data: Data("not an xlsx file".utf8), fileName: "broken.xlsx", context: context
        ))
        let saved = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.id, existing.id)
        XCTAssertEqual(saved.first?.amount, Decimal(string: "18.50"))
    }

    func testCommitMissingMappingThrowsAndKeepsData() throws {
        let context = try makeContext()
        let existing = Transaction(amount: Decimal(string: "10.00")!, type: .expense, merchant: "原有账单",
                                   transactionDate: TestFixtures.captureDate)
        context.insert(existing)
        try context.save()

        let workbook = try XLSXWorkbookReader.read(data: fixtureData("wechat_bill"), fileName: "wechat_bill.xlsx")
        let preview = try XCTUnwrap(ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: 0, mapping: [.transactionDate: 0],
            existing: TransactionRepository.fetchAll(in: context),
            categories: CategoryRepository.fetchAll(in: context), calendar: calendar
        ))
        XCTAssertTrue(preview.missingRequiredFields.contains(.amount))
        XCTAssertThrowsError(try ExcelImportService.commit(preview: preview, context: context))
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 1)
        XCTAssertTrue(TransactionRepository.fetchImportRecords(in: context).isEmpty)
    }

    func testUnsupportedSheetIndexThrows() throws {
        let context = try makeContext()
        XCTAssertThrowsError(try ExcelImportService.importXLSX(
            data: fixtureData("bank_simple"), fileName: "bank_simple.xlsx", sheetIndex: 5, context: context
        ))
    }

    // MARK: - 2.1 咔皮记账真实账单

    func testKapiRealBillPreviewRecognizesTypeMerchantAndCategory() throws {
        let context = try makeContext()
        let workbook = try XLSXWorkbookReader.read(data: try fixtureData("kapi_bill"), fileName: "kapi_bill.xlsx")
        XCTAssertEqual(workbook.sheets.map(\.name), ["收支账单", "内部转账"])

        let detected = ExcelImportService.headerRowAndMapping(rows: workbook.sheets[0].rows)
        XCTAssertEqual(detected.rowOffset, 0)
        XCTAssertEqual(detected.mapping[.transactionDate], 0)
        XCTAssertEqual(detected.mapping[.time], 1)
        XCTAssertEqual(detected.mapping[.type], 2)
        XCTAssertEqual(detected.mapping[.amount], 3)
        XCTAssertEqual(detected.mapping[.category], 4)
        XCTAssertEqual(detected.mapping[.subCategory], 5)
        XCTAssertEqual(detected.mapping[.includeIncomeExpense], 8)
        XCTAssertEqual(detected.mapping[.includeBudget], 9)
        XCTAssertEqual(detected.mapping[.remark], 11)

        let preview = try XCTUnwrap(ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: 0, existing: [],
            categories: CategoryRepository.fetchAll(in: context), calendar: calendar
        ))
        XCTAssertEqual(preview.sheetName, "收支账单")
        XCTAssertEqual(preview.totalRows, 1112)
        XCTAssertEqual(preview.expenseCount, 926, "类型=支出必须全部识别为支出")
        XCTAssertEqual(preview.incomeCount, 186, "类型=收入必须识别为收入，不得被统一转成支出")
        XCTAssertEqual(preview.transferCount, 0)
        XCTAssertEqual(preview.duplicateCount, 0)
        XCTAssertEqual(preview.anomalyCount, 0)
        XCTAssertEqual(preview.recognizedMerchantCount, 1111, "仅备注为空且无其他信息的 1 行允许为未知商户")
        XCTAssertEqual(preview.estimatedNewCount, 1112)
        XCTAssertTrue(preview.rows.allSatisfy { $0.includeInIncomeExpense && $0.includeInBudget })
        XCTAssertTrue(preview.rows.allSatisfy { $0.merchant != "未知商户" } || preview.rows.filter { $0.merchant == "未知商户" }.count == 1)

        // 日期 + 时间合并
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: preview.rows[0].transactionDate)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 24)
        XCTAssertEqual(comps.hour, 18)
        XCTAssertEqual(comps.minute, 1)
        XCTAssertEqual(comps.second, 14)

        // 商户提取示例
        func row(_ remark: String) -> ExcelPreviewRow? {
            preview.rows.first { $0.originalDescription == remark }
        }
        XCTAssertEqual(row("朴大叔拌饭消费")?.merchant, "朴大叔拌饭")
        XCTAssertEqual(row("酸辣粉(汤)购买")?.merchant, "酸辣粉(汤)")
        XCTAssertEqual(row("哈啰骑行卡券购买")?.merchant, "哈啰")
        XCTAssertEqual(row("沪上阿姨团购消费")?.merchant, "沪上阿姨")
        XCTAssertEqual(row("美团外卖消费")?.merchant, "美团外卖")
        XCTAssertEqual(row("收到转账")?.merchant, "转账")
        XCTAssertEqual(row("余额结算")?.merchant, "余额结算")

        // 分类映射与原始分类保留
        let lunch = try XCTUnwrap(row("朴大叔拌饭消费"))
        XCTAssertEqual(lunch.type, .expense)
        XCTAssertEqual(lunch.categoryName, "餐饮美食", "餐饮 → 餐饮美食")
        XCTAssertEqual(lunch.originalCategory, "餐饮")

        let transferIn = try XCTUnwrap(row("收到转账"))
        XCTAssertEqual(transferIn.type, .income)
        XCTAssertEqual(transferIn.categoryName, "资金往来")
        XCTAssertEqual(transferIn.originalCategory, "资金往来/人情往来")

        let settlement = try XCTUnwrap(row("余额结算"))
        XCTAssertEqual(settlement.type, .income)
        XCTAssertEqual(settlement.categoryName, "经营收入")
        XCTAssertEqual(settlement.originalCategory, "经营收入/个体经营")

        // 内部转账工作表（样本为空，但表头与独立解析需可用）
        let transferPreview = try XCTUnwrap(ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: 1, existing: [],
            categories: CategoryRepository.fetchAll(in: context), calendar: calendar
        ))
        XCTAssertEqual(transferPreview.sheetName, "内部转账")
        XCTAssertEqual(transferPreview.totalRows, 0)
        XCTAssertEqual(transferPreview.mapping[.transferInAccount], 4)
        XCTAssertEqual(transferPreview.mapping[.transferOutAccount], 5)
        XCTAssertEqual(transferPreview.mapping[.remark], 6)
    }

    func testKapiRealBillImportPreservesAllRowsAndAmounts() throws {
        let context = try makeContext()
        let result = try ExcelImportService.importXLSX(
            data: try fixtureData("kapi_bill"), fileName: "kapi_bill.xlsx",
            calendar: calendar, context: context
        )
        XCTAssertEqual(result.record.totalRows, 1112)
        XCTAssertEqual(result.record.successRows, 1112)
        XCTAssertEqual(result.record.duplicateRows, 0)
        XCTAssertEqual(result.record.failedRows, 0)

        let saved = TransactionRepository.fetchAll(in: context)
        XCTAssertEqual(saved.count, 1112)
        XCTAssertEqual(saved.filter { $0.type == .expense }.count, 926)
        XCTAssertEqual(saved.filter { $0.type == .income }.count, 186)
        XCTAssertTrue(saved.allSatisfy { $0.sourceKind == .excel })
        XCTAssertTrue(saved.allSatisfy { $0.originalDescription != nil || $0.remark == nil })

        let expenseTotal = saved.filter { $0.type == .expense }.reduce(Decimal(0)) { $0 + $1.amount }
        let incomeTotal = saved.filter { $0.type == .income }.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(NSDecimalNumber(decimal: expenseTotal).doubleValue, 25793.37, accuracy: 0.01)
        XCTAssertEqual(NSDecimalNumber(decimal: incomeTotal).doubleValue, 18930.41, accuracy: 0.01)

        let income = try XCTUnwrap(saved.first { $0.originalDescription == "收到转账" })
        XCTAssertEqual(income.type, .income)
        XCTAssertEqual(income.originalCategory, "资金往来/人情往来")
        XCTAssertEqual(income.merchant, "转账")
        XCTAssertEqual(income.remark, "收到转账")

        let expense = try XCTUnwrap(saved.first { $0.originalDescription == "朴大叔拌饭消费" })
        XCTAssertEqual(expense.type, .expense)
        XCTAssertEqual(expense.originalCategory, "餐饮")
        XCTAssertEqual(expense.merchant, "朴大叔拌饭")
        XCTAssertEqual(expense.remark, "朴大叔拌饭消费")

        let categories = CategoryRepository.fetchAll(in: context)
        let expenseCategory = categories.first { $0.id == expense.categoryID }
        XCTAssertEqual(expenseCategory?.name, "餐饮美食")
        let incomeCategory = categories.first { $0.id == income.categoryID }
        XCTAssertEqual(incomeCategory?.name, "资金往来")

        // 再次导入全部判重，不新增账单
        let second = try ExcelImportService.importXLSX(
            data: try fixtureData("kapi_bill"), fileName: "kapi_bill.xlsx",
            calendar: calendar, context: context
        )
        XCTAssertEqual(second.record.successRows, 0)
        XCTAssertEqual(second.record.duplicateRows, 1112)
        XCTAssertEqual(TransactionRepository.fetchAll(in: context).count, 1112)
    }

    func testIncludeFlagsAndBooleanParsing() {
        XCTAssertEqual(ExcelImportService.parseBoolFlag("是"), true)
        XCTAssertEqual(ExcelImportService.parseBoolFlag("否"), false)
        XCTAssertEqual(ExcelImportService.parseBoolFlag("TRUE"), true)
        XCTAssertNil(ExcelImportService.parseBoolFlag(""))

        let cats = CategoryRepository.defaultSeeds.map {
            Category(name: $0.name, icon: $0.icon, color: $0.color, type: $0.type, keywords: $0.keywords)
        }
        let excluded = Transaction(amount: Decimal(string: "50")!, type: .expense, merchant: "测试商户",
                                   categoryID: cats.first { $0.name == "其他支出" }?.id,
                                   transactionDate: TestFixtures.captureDate,
                                   includeInIncomeExpense: false, includeInBudget: true)
        let budgetExcluded = Transaction(amount: Decimal(string: "30")!, type: .expense, merchant: "测试商户",
                                         categoryID: cats.first { $0.name == "其他支出" }?.id,
                                         transactionDate: TestFixtures.captureDate,
                                         includeInIncomeExpense: true, includeInBudget: false)
        let normal = Transaction(amount: Decimal(string: "20")!, type: .expense, merchant: "测试商户",
                                 categoryID: cats.first { $0.name == "其他支出" }?.id,
                                 transactionDate: TestFixtures.captureDate)
        XCTAssertFalse(FinanceCalculationService.isCounted(excluded))
        XCTAssertTrue(FinanceCalculationService.isBudgetCounted(excluded), "计入预算与计入收支是独立开关")
        XCTAssertTrue(FinanceCalculationService.isCounted(budgetExcluded))
        XCTAssertFalse(FinanceCalculationService.isBudgetCounted(budgetExcluded))
        let range = TestFixtures.captureDate.addingTimeInterval(-3600)...TestFixtures.captureDate.addingTimeInterval(3600)
        XCTAssertEqual(FinanceCalculationService.expenseNet(in: range, transactions: [excluded, budgetExcluded, normal]), Decimal(string: "50"))
        XCTAssertEqual(FinanceCalculationService.budgetExpenseNet(in: range, transactions: [excluded, budgetExcluded, normal]), Decimal(string: "70"))
    }

    // MARK: - 字段解析

    func testParseMoneyFormats() {
        XCTAssertEqual(ExcelImportService.parseMoney("¥1,234.50")?.value, Decimal(string: "1234.50"))
        XCTAssertEqual(ExcelImportService.parseMoney("¥1,234.50")?.negative, false)
        XCTAssertEqual(ExcelImportService.parseMoney("-12.30")?.value, Decimal(string: "12.30"))
        XCTAssertEqual(ExcelImportService.parseMoney("-12.30")?.negative, true)
        XCTAssertEqual(ExcelImportService.parseMoney("(12.30)")?.negative, true)
        XCTAssertEqual(ExcelImportService.parseMoney("12.30元")?.value, Decimal(string: "12.30"))
        XCTAssertEqual(ExcelImportService.parseMoney("支出 20.00")?.negative, true)
        XCTAssertNil(ExcelImportService.parseMoney(""))
        XCTAssertNil(ExcelImportService.parseMoney("无金额"))
        XCTAssertNil(ExcelImportService.parseMoney("0.00"))
    }

    func testParseDateFormats() throws {
        let fixed = calendar
        let iso = try XCTUnwrap(ExcelImportService.parseDate("2026-12-24 18:20", calendar: fixed))
        var comps = fixed.dateComponents([.year, .month, .day, .hour, .minute], from: iso)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 24)
        XCTAssertEqual(comps.hour, 18)
        XCTAssertEqual(comps.minute, 20)

        let cn = try XCTUnwrap(ExcelImportService.parseDate("2026年12月24日", calendar: fixed))
        XCTAssertEqual(fixed.dateComponents([.year, .month, .day], from: cn).day, 24)
        let compact = try XCTUnwrap(ExcelImportService.parseDate("20261224", calendar: fixed))
        XCTAssertEqual(fixed.dateComponents([.year, .month, .day], from: compact).month, 12)
        let slash = try XCTUnwrap(ExcelImportService.parseDate("2026/12/24", calendar: fixed))
        XCTAssertEqual(fixed.dateComponents([.year, .month, .day], from: slash).year, 2026)
        let serial = try XCTUnwrap(ExcelImportService.parseDate("46357", calendar: fixed))
        comps = fixed.dateComponents([.year, .month, .day], from: serial)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)
        XCTAssertNil(ExcelImportService.parseDate("", calendar: fixed))
        XCTAssertNil(ExcelImportService.parseDate("不是日期", calendar: fixed))
    }

    func testResolveTypeRules() {
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "支出", amountNegative: false, amountText: "", statusText: ""), .expense)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "收入", amountNegative: false, amountText: "", statusText: ""), .income)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "不计收支", amountNegative: false, amountText: "", statusText: ""), .transfer)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "退款", amountNegative: false, amountText: "", statusText: ""), .refund)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "借", amountNegative: false, amountText: "", statusText: ""), .expense)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "贷", amountNegative: true, amountText: "", statusText: ""), .income)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "", amountNegative: true, amountText: "", statusText: "", signedConvention: true), .expense)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "", amountNegative: false, amountText: "", statusText: "", signedConvention: true), .income)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "", amountNegative: false, amountText: "", statusText: "", signedConvention: false), .expense)
        XCTAssertEqual(ExcelImportService.resolveType(directionRaw: "", amountNegative: false, amountText: "", statusText: "退款成功", signedConvention: false), .refund)
    }
}
