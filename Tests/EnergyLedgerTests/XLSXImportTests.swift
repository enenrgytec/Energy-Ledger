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
