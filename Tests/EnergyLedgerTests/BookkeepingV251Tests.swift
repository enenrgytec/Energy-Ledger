import XCTest
import SwiftData
import UniformTypeIdentifiers
@testable import EnergyLedger

/// 2.5.1：旧版 JSON 选择与导入专项修复。
///
/// 使用用户提供的真实旧版导出文件 `Tests/Fixtures/legacy_real_export.json`
/// （v1 结构：app/budgets/categories/exportedAt/transactions/version，1116 笔账单、23 个分类）
/// 验证：文件选择器类型配置、外部文件暂存与权限释放、旧版字段迁移（逐字段核对）、
/// 从外部文件恢复后的账单/分类/统计一致、合并去重、空文件/损坏/不兼容/BOM 等错误分级。
final class BookkeepingV251Tests: XCTestCase {
    private let ownCategoryID = UUID(uuidString: "12121212-0000-4000-8000-000000000001")!
    private let ownTransactionID = UUID(uuidString: "12121212-0000-4000-8000-000000000002")!

    private var suiteNames: [String] = []
    private var tempDirectories: [URL] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        for dir in tempDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    // MARK: - 工具

    private func realFixtureURL() throws -> URL {
        let base = Bundle(for: BookkeepingV251Tests.self).resourceURL
        let url = try XCTUnwrap(base?.appendingPathComponent("Fixtures/legacy_real_export.json"),
                                "测试包缺少真实旧版 JSON 夹具（Tests/Fixtures/legacy_real_export.json）")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "真实旧版 JSON 夹具文件不存在：\(url.path)")
        return url
    }

    private func realFixtureData() throws -> Data {
        try Data(contentsOf: try realFixtureURL())
    }

    private func rawFixtureObject() throws -> [String: Any] {
        let data = try realFixtureData()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func parseRealCandidate(now: Date = TestFixtures.captureDate) throws -> BackupImportCandidate {
        try BackupService.parse(data: try realFixtureData(), fileName: "EnergyLedger-backup.json", now: now)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "EnergyLedgerV251Tests.\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EnergyLedgerV251-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeContext() throws -> ModelContext {
        ModelContext(try TestFixtures.makeContainer())
    }

    private func backupError<T>(_ expression: @autoclosure () throws -> T,
                                file: StaticString = #filePath, line: UInt = #line) -> BackupError? {
        do {
            _ = try expression()
            XCTFail("应当抛出 BackupError", file: file, line: line)
            return nil
        } catch let error as BackupError {
            return error
        } catch {
            XCTFail("应抛出 BackupError，实际为 \(error)", file: file, line: line)
            return nil
        }
    }

    private func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private func restore(
        _ candidate: BackupImportCandidate,
        into context: ModelContext,
        mode: BackupRestoreMode,
        policy: BackupMergePolicy = .keepExisting,
        defaults: UserDefaults,
        now: Date = TestFixtures.captureDate
    ) throws -> BackupRestoreReport {
        let safetyDir = makeTempDirectory()
        return try BackupRestoreService.restore(
            candidate: candidate, context: context,
            options: BackupRestoreOptions(mode: mode, mergePolicy: policy, safetyBackupDirectory: safetyDir),
            now: now, defaults: defaults, calendar: TestFixtures.fixedCalendar
        )
    }

    private func fixtureTotals() throws -> (expense: Decimal, income: Decimal, transactions: Int, categories: Int) {
        let root = try rawFixtureObject()
        let txs = try XCTUnwrap(root["transactions"] as? [[String: Any]])
        let cats = try XCTUnwrap(root["categories"] as? [[String: Any]])
        var expense = Decimal(0)
        var income = Decimal(0)
        for raw in txs {
            let amount = Decimal(string: raw["amount"] as? String ?? "") ?? 0
            switch raw["type"] as? String {
            case "expense": expense += amount
            case "income": income += amount
            default: break
            }
        }
        return (expense, income, txs.count, cats.count)
    }

    // MARK: - 1. 真实旧版 JSON 逐字段迁移

    func testRealLegacyJSONFileMigratesAllRecordsWithFieldParity() throws {
        let data = try realFixtureData()
        XCTAssertEqual(data.count, 436_965, "夹具应为用户提供的真实 1,116 笔旧版导出文件")
        let candidate = try BackupService.parse(data: data, fileName: "EnergyLedger-backup.json", now: TestFixtures.captureDate)

        XCTAssertEqual(candidate.format, .jsonV1)
        XCTAssertEqual(candidate.snapshot.transactions.count, 1116)
        XCTAssertEqual(candidate.snapshot.categories.count, 23)
        XCTAssertEqual(candidate.snapshot.budgets.count, 0)
        XCTAssertEqual(candidate.preview.transactionCount, 1116)
        XCTAssertEqual(candidate.preview.incomeCount, 187)
        XCTAssertEqual(candidate.preview.expenseCount, 929)
        XCTAssertEqual(candidate.preview.transferCount, 0)
        XCTAssertEqual(candidate.preview.refundCount, 0)
        XCTAssertEqual(candidate.preview.categoryCount, 23)
        XCTAssertEqual(candidate.preview.budgetCount, 0)
        XCTAssertEqual(candidate.preview.attachmentCount, 0)
        XCTAssertEqual(candidate.preview.totalRecords, 1139)
        XCTAssertTrue(candidate.warnings.isEmpty, "真实旧版文件不应产生迁移警告：\(candidate.warnings)")
        XCTAssertEqual(candidate.manifest.appName, "Energy Ledger")
        XCTAssertEqual(candidate.manifest.appVersion, "旧版 JSON")
        XCTAssertEqual(candidate.manifest.backupCreatedAt, isoDate("2026-12-25T15:11:05Z"))
        XCTAssertEqual(candidate.preview.format, .jsonV1)
        XCTAssertTrue(candidate.preview.notes.contains { $0.contains("旧版 JSON") })

        // 逐字段与原始 JSON 核对：UUID、金额（Decimal 精确）、方向、商户、分类关联、日期、状态、
        // 来源、备注、平台、支付方式、交易编号
        let root = try rawFixtureObject()
        let rawTransactions = try XCTUnwrap(root["transactions"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: candidate.snapshot.transactions.map { ($0.id.uuidString.uppercased(), $0) })
        XCTAssertEqual(byID.count, 1116, "恢复 UUID 必须唯一且保留原值")
        for raw in rawTransactions {
            let rawID = try XCTUnwrap(raw["id"] as? String).uppercased()
            let dto = try XCTUnwrap(byID[rawID], "缺少账单 \(rawID)")
            XCTAssertEqual(BackupDecimalCodec.decimal(dto.amount), BackupDecimalCodec.decimal(raw["amount"] as? String ?? ""),
                           "金额不一致：\(rawID)")
            XCTAssertEqual(dto.type, raw["type"] as? String)
            XCTAssertEqual(dto.merchant, raw["merchant"] as? String)
            XCTAssertEqual(dto.categoryID?.uuidString.uppercased(), (raw["categoryID"] as? String)?.uppercased())
            XCTAssertEqual(dto.transactionDate, isoDate(raw["transactionDate"] as? String ?? ""))
            XCTAssertEqual(dto.createdAt, dto.transactionDate, "旧版无 createdAt，应回退为交易时间")
            XCTAssertEqual(dto.status, "posted")
            XCTAssertEqual(dto.isVerified, true)
            XCTAssertEqual(dto.source, raw["source"] as? String)
            XCTAssertEqual(dto.remark, raw["remark"] as? String)
            XCTAssertEqual(dto.platform, raw["platform"] as? String)
            XCTAssertEqual(dto.paymentMethod, raw["paymentMethod"] as? String)
            XCTAssertEqual(dto.transactionIdentifier, raw["transactionIdentifier"] as? String)
        }

        let rawCategories = try XCTUnwrap(root["categories"] as? [[String: Any]])
        let byCategoryID = Dictionary(uniqueKeysWithValues: candidate.snapshot.categories.map { ($0.id.uuidString.uppercased(), $0) })
        for raw in rawCategories {
            let rawID = try XCTUnwrap(raw["id"] as? String).uppercased()
            let dto = try XCTUnwrap(byCategoryID[rawID], "缺少分类 \(rawID)")
            XCTAssertEqual(dto.name, raw["name"] as? String)
            XCTAssertEqual(dto.icon, raw["icon"] as? String)
            XCTAssertEqual(dto.color, raw["color"] as? String)
            XCTAssertEqual(dto.type, raw["type"] as? String)
            XCTAssertEqual(dto.keywords, raw["keywords"] as? [String])
            XCTAssertEqual(dto.sortOrder, raw["sortOrder"] as? Int)
        }
        // 真实文件中的自定义分类「餐饮美食」必须保留原 UUID 与关键词
        let foodID = UUID(uuidString: "968B5B99-0E3F-4C07-A305-32C04794DD71")!
        let food = try XCTUnwrap(byCategoryID[foodID.uuidString])
        XCTAssertEqual(food.name, "餐饮美食")
        XCTAssertGreaterThan(food.keywords.count, 30)
    }

    // MARK: - 2. 真实旧版 JSON 完整恢复后的统计一致性

    func testRealLegacyJSONRestoresFullyIntoCleanContainerAndStatsMatch() throws {
        let candidate = try parseRealCandidate()
        let context = try makeContext()
        let defaults = makeDefaults()
        let report = try restore(candidate, into: context, mode: .replaceAll, defaults: defaults)

        XCTAssertTrue(report.verificationPassed,
                      "校验项未通过：\(report.verification.filter { !$0.passed }.map { "\($0.name)=\($0.detail)" })")
        XCTAssertEqual(report.insertedCounts["transactions"], 1116)
        XCTAssertEqual(report.insertedCounts["categories"], 23)
        XCTAssertEqual(report.attachmentsRestored, 0)
        XCTAssertTrue(report.settingsRestored.isEmpty, "旧版 JSON 不包含设置，不应改动当前设置")
        XCTAssertNotNil(report.safetyBackupFileName)

        let transactions = try context.fetch(FetchDescriptor<Transaction>())
        let categories = try context.fetch(FetchDescriptor<EnergyLedger.Category>())
        XCTAssertEqual(transactions.count, 1116)
        XCTAssertEqual(categories.count, 23)

        let totals = try fixtureTotals()
        XCTAssertEqual(totals.transactions, 1116)
        XCTAssertEqual(totals.categories, 23)
        let restoredExpense = transactions.filter { $0.type == .expense }.reduce(Decimal(0)) { $0 + $1.amount }
        let restoredIncome = transactions.filter { $0.type == .income }.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(restoredExpense, totals.expense, "恢复后支出合计必须与原始备份一致（Decimal）")
        XCTAssertEqual(restoredIncome, totals.income, "恢复后收入合计必须与原始备份一致（Decimal）")

        // 统计服务按交易时间区间汇总，结果与文件金额一致
        let dates = transactions.map(\.transactionDate)
        let minDate = try XCTUnwrap(dates.min())
        let maxDate = try XCTUnwrap(dates.max())
        let range = minDate...maxDate
        let summary = FinanceCalculationService.summary(
            transactions: transactions, categories: categories, in: range, calendar: TestFixtures.fixedCalendar
        )
        XCTAssertEqual(summary.totalExpense, totals.expense)
        XCTAssertEqual(summary.totalIncome, totals.income)
        XCTAssertEqual(summary.transactionCount, 1116)

        // 自定义分类与关联：餐饮食谱分类 UUID 保留，账单引用保持有效
        let foodID = UUID(uuidString: "968B5B99-0E3F-4C07-A305-32C04794DD71")!
        XCTAssertTrue(categories.contains { $0.id == foodID && $0.name == "餐饮美食" })
        let foodTransactions = transactions.filter { $0.categoryID == foodID }
        XCTAssertGreaterThan(foodTransactions.count, 0)
        let categoryIDs = Set(categories.map(\.id))
        XCTAssertTrue(transactions.allSatisfy { tx in tx.categoryID.map { categoryIDs.contains($0) } ?? true },
                      "恢复后所有账单的分类引用都必须有效")

        // 具体交易内容抽查：保留来源、商户、平台
        let sample = try XCTUnwrap(transactions.first { $0.id == UUID(uuidString: "3016ABEC-450A-411D-8821-CC809C8DECC9") })
        XCTAssertEqual(sample.amount, Decimal(string: "25.00")!)
        XCTAssertEqual(sample.merchant, "支付宝")
        XCTAssertEqual(sample.platform, "支付宝")
        XCTAssertEqual(sample.source, "OCR")
        XCTAssertEqual(sample.type, .expense)
    }

    // MARK: - 3. 模拟卸载重装：从外部目录的真实旧版 JSON 恢复

    func testRealLegacyJSONFromExternalFileRestoresAfterSimulatedReinstall() throws {
        // “安装 A”导出的旧版 JSON 已保存到 App 沙盒之外的位置（模拟文件 App / iCloud Drive）
        let externalDirectory = makeTempDirectory()
        let externalFile = externalDirectory.appendingPathComponent("EnergyLedger-backup.json")
        try FileManager.default.copyItem(at: try realFixtureURL(), to: externalFile)

        // “卸载重装”：全新空内存数据库 + 全新 UserDefaults，不携带任何旧容器状态
        let context = try makeContext()
        let defaults = makeDefaults()

        // 选择外部文件 → 复制到应用临时目录 → 校验 → 解析迁移
        let staged = try BackupImportFileStaging.stage(url: externalFile)
        defer { try? FileManager.default.removeItem(at: staged.stagedURL) }
        XCTAssertEqual(staged.fileName, "EnergyLedger-backup.json")
        XCTAssertEqual(staged.byteCount, 436_965)
        XCTAssertEqual(staged.data, try Data(contentsOf: externalFile))
        let candidate = try BackupService.parse(data: staged.data, fileName: staged.fileName)

        let report = try restore(candidate, into: context, mode: .replaceAll, defaults: defaults)
        XCTAssertTrue(report.verificationPassed)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Transaction>()), 1116)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<EnergyLedger.Category>()), 23)
        XCTAssertNil(defaults.object(forKey: AppConfiguration.DefaultsKey.currency), "旧版 JSON 无设置时不应写入新偏好")

        let transactions = try context.fetch(FetchDescriptor<Transaction>())
        let totals = try fixtureTotals()
        XCTAssertEqual(transactions.filter { $0.type == .expense }.reduce(Decimal(0)) { $0 + $1.amount }, totals.expense)
        XCTAssertEqual(transactions.filter { $0.type == .income }.reduce(Decimal(0)) { $0 + $1.amount }, totals.income)
    }

    // MARK: - 4. 真实旧版 JSON 合并进已有账本、重复导入幂等

    func testRealLegacyJSONMergesWithExistingLedgerAndRepeatedImportIsIdempotent() throws {
        let existingJSON: [String: Any] = [
            "version": 1,
            "categories": [
                ["id": ownCategoryID.uuidString, "name": "本地分类", "type": "expense"]
            ],
            "transactions": [
                ["id": ownTransactionID.uuidString, "amount": "9.90", "type": "expense",
                 "merchant": "本地新账单", "categoryID": ownCategoryID.uuidString,
                 "transactionDate": "2026-12-25T16:00:00Z"]
            ]
        ]
        let existingData = try JSONSerialization.data(withJSONObject: existingJSON)
        let existing = try BackupService.parse(data: existingData)
        let context = try makeContext()
        let defaults = makeDefaults()
        _ = try restore(existing, into: context, mode: .replaceAll, defaults: defaults)

        let real = try parseRealCandidate()
        let mergeOptions = BackupRestoreOptions(mode: .merge, mergePolicy: .keepExisting, safetyBackupDirectory: makeTempDirectory())
        let report = try BackupRestoreService.restore(
            candidate: real, context: context, options: mergeOptions,
            now: TestFixtures.captureDate, defaults: defaults, calendar: TestFixtures.fixedCalendar
        )
        XCTAssertTrue(report.verificationPassed)
        XCTAssertEqual(report.insertedCounts["transactions"], 1116)
        XCTAssertEqual(report.insertedCounts["categories"], 23)
        XCTAssertEqual(report.skippedCounts["transactions"] ?? 0, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Transaction>()), 1117)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<EnergyLedger.Category>()), 24)
        let txs = try context.fetch(FetchDescriptor<Transaction>())
        XCTAssertTrue(txs.contains { $0.id == self.ownTransactionID && $0.merchant == "本地新账单" },
                      "合并导入不得覆盖/删除当前账本已有账单")

        // 重复导入同一真实文件：按 UUID 全部跳过，不产生重复
        let again = try BackupRestoreService.restore(
            candidate: real, context: context, options: mergeOptions,
            now: TestFixtures.captureDate, defaults: defaults, calendar: TestFixtures.fixedCalendar
        )
        XCTAssertTrue(again.verificationPassed)
        XCTAssertEqual(again.insertedCounts["transactions"] ?? 0, 0)
        XCTAssertEqual(again.skippedCounts["transactions"], 1116)
        XCTAssertEqual(again.insertedCounts["categories"] ?? 0, 0)
        XCTAssertEqual(again.skippedCounts["categories"], 23)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Transaction>()), 1117)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<EnergyLedger.Category>()), 24)
    }

    // MARK: - 5. 外部文件暂存：复制到临时目录、释放权限、错误分级

    func testStagingCopiesExternalFileIntoSandboxTempAndPreservesBytes() throws {
        let external = makeTempDirectory().appendingPathComponent("带空格 的旧备份.json")
        let sourceData = try realFixtureData()
        try sourceData.write(to: external)

        let staged = try BackupImportFileStaging.stage(url: external)
        defer { try? FileManager.default.removeItem(at: staged.stagedURL) }

        let tempRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let stagedPath = staged.stagedURL.resolvingSymlinksInPath().standardizedFileURL.path
        XCTAssertTrue(stagedPath.hasPrefix(tempRoot + "/EnergyLedgerImport/"),
                      "暂存副本必须位于 App 临时目录的 EnergyLedgerImport 子目录：\(stagedPath) / \(tempRoot)")
        XCTAssertNotEqual(staged.stagedURL.standardizedFileURL, external.standardizedFileURL)
        XCTAssertEqual(staged.stagedURL.deletingLastPathComponent().lastPathComponent, "EnergyLedgerImport")
        XCTAssertTrue(staged.stagedURL.lastPathComponent.hasSuffix("带空格 的旧备份.json"),
                      "暂存文件名保留原文件名：\(staged.stagedURL.lastPathComponent)")
        XCTAssertEqual(staged.fileName, "带空格 的旧备份.json")
        XCTAssertEqual(staged.byteCount, sourceData.count)
        XCTAssertEqual(staged.data, sourceData)
        XCTAssertEqual(try Data(contentsOf: staged.stagedURL), sourceData, "临时副本字节必须与源文件一致")
        XCTAssertEqual(try Data(contentsOf: external), sourceData, "不得修改/移动外部原始文件")

        // 文件不存在 / 选中目录 → 明确的“文件无法读取”错误
        let missing = makeTempDirectory().appendingPathComponent("不存在.json")
        if let err = backupError(try BackupImportFileStaging.stage(url: missing)) {
            guard case .fileReadFailed = err else { return XCTFail("期望 fileReadFailed，实际 \(err)") }
            XCTAssertEqual(err.categoryTitle, "文件无法读取")
        }
        if let err = backupError(try BackupImportFileStaging.stage(url: makeTempDirectory())) {
            guard case .fileReadFailed = err else { return XCTFail("期望 fileReadFailed，实际 \(err)") }
            XCTAssertTrue(err.errorDescription?.contains("文件夹") ?? false)
        }
    }

    func testEmptyMalformedFormatVersionAndBOMErrors() throws {
        // 空文件（0 字节）
        if let err = backupError(try BackupService.parse(data: Data())) {
            XCTAssertEqual(err, .emptyFile)
            XCTAssertEqual(err.categoryTitle, "文件无法读取")
            XCTAssertTrue(err.errorDescription?.contains("为空") ?? false)
        }
        // 纯空白 → JSON 解析失败
        if let err = backupError(try BackupService.parse(data: Data("  \n\t ".utf8))) {
            XCTAssertEqual(err.categoryTitle, "JSON 解析失败")
            guard case .invalidJSON = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
        }
        // 损坏 JSON
        if let err = backupError(try BackupService.parse(data: Data("{\"version\": 1, \"transactions\": [".utf8))) {
            guard case .invalidJSON(let reason) = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
            XCTAssertTrue(reason.contains("不是合法的 JSON 文本"))
        }
        // 空对象
        if let err = backupError(try BackupService.parse(data: Data("{}".utf8))) {
            guard case .invalidJSON(let reason) = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
            XCTAssertTrue(reason.contains("未找到任何可导入的账本数据"))
        }
        // 顶层数组（非对象、非账单数组）
        if let err = backupError(try BackupService.parse(data: Data("[1, 2, 3]".utf8))) {
            guard case .invalidJSON(let reason) = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
            XCTAssertTrue(reason.contains("顶层必须是 JSON 对象"))
        }
        // 非 JSON、非 ZIP 的普通文本
        if let err = backupError(try BackupService.parse(data: Data("hello world".utf8))) {
            XCTAssertEqual(err, .invalidFormat)
            XCTAssertEqual(err.categoryTitle, "文件格式错误")
        }
        // 不兼容的 JSON 版本
        let future = try JSONSerialization.data(withJSONObject: [
            "version": 3,
            "transactions": [["id": UUID().uuidString, "amount": "1.00", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: future)) {
            XCTAssertEqual(err, .unsupportedJSONVersion(3))
            XCTAssertEqual(err.categoryTitle, "备份版本不兼容")
        }
        // 不兼容的数据库结构版本
        let futureSchema = try JSONSerialization.data(withJSONObject: [
            "version": 1, "databaseSchemaVersion": 99,
            "transactions": [["id": UUID().uuidString, "amount": "1.00", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: futureSchema)) {
            XCTAssertEqual(err, .unsupportedSchemaVersion(99))
            XCTAssertEqual(err.categoryTitle, "备份版本不兼容")
        }
        // 非法金额 / 非法交易类型 / 非法 UUID → 数据模型转换失败
        let badAmount = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": UUID().uuidString, "amount": "abc", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: badAmount)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
            XCTAssertEqual(err.categoryTitle, "数据模型转换失败")
        }
        let badID = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": "not-a-uuid", "amount": "1.00", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: badID)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
        }

        // UTF-8 BOM + 真实旧版 JSON：仍必须成功导入 1116 笔
        let realData = try realFixtureData()
        var utf8BOM = Data([0xEF, 0xBB, 0xBF])
        utf8BOM.append(realData)
        let bomCandidate = try BackupService.parse(data: utf8BOM)
        XCTAssertEqual(bomCandidate.format, .jsonV1)
        XCTAssertEqual(bomCandidate.snapshot.transactions.count, 1116)
        XCTAssertEqual(bomCandidate.snapshot.categories.count, 23)

        // UTF-16LE BOM（被其他工具转存的旧 JSON）
        let text = try XCTUnwrap(String(data: realData, encoding: .utf8))
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(try XCTUnwrap(text.data(using: .utf16LittleEndian)))
        let utf16Candidate = try BackupService.parse(data: utf16)
        XCTAssertEqual(utf16Candidate.snapshot.transactions.count, 1116)
        XCTAssertEqual(utf16Candidate.snapshot.categories.count, 23)
    }

    // MARK: - 6. 旧版字段名/金额/方向/日期别名兼容

    func testLegacyFieldAliasesAmountsDirectionsAndDates() throws {
        let categoryID = UUID(uuidString: "22222222-0000-4000-8000-000000000001")!
        let secondCategoryID = UUID(uuidString: "22222222-0000-4000-8000-000000000002")!
        let t1 = UUID(uuidString: "33333333-0000-4000-8000-000000000001")!
        let t2 = UUID(uuidString: "33333333-0000-4000-8000-000000000002")!
        let t3 = UUID(uuidString: "33333333-0000-4000-8000-000000000003")!

        let json: [String: Any] = [
            "version": "1",
            "exportedAt": "2025-03-06 09:00:00",
            "categories": [
                ["uuid": categoryID.uuidString, "title": "旧分类", "type": "支出"],
                ["id": secondCategoryID.uuidString, "name": "工资", "type": "income", "keywords": "工资，奖金、年终"]
            ],
            "transactions": [
                ["uuid": t1.uuidString, "money": "¥1,234.50", "direction": "支出",
                 "merchantName": "旧商户甲", "date": "2025/03/05 08:30",
                 "category": "旧分类", "note": "含中文备注", "status": "success"],
                ["id": t2.uuidString, "amount": 88.8, "transactionType": "income",
                 "merchant": "旧商户乙", "date": 1_740_000_000_000,
                 "category": "旧分类", "state": "completed"],
                ["id": t3.uuidString, "amount": "5.00", "direction": "支出",
                 "merchant": "旧商户丙", "date": 1_740_000_000,
                 "categoryID": "not-a-uuid", "status": "weird"]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let candidate = try BackupService.parse(data: data, now: TestFixtures.captureDate)

        XCTAssertEqual(candidate.format, .jsonV1)
        XCTAssertEqual(candidate.snapshot.transactions.count, 3)
        XCTAssertEqual(candidate.snapshot.categories.count, 2)
        let incomeCategory = try XCTUnwrap(candidate.snapshot.categories.first { $0.id == secondCategoryID })
        XCTAssertEqual(incomeCategory.type, "income")
        XCTAssertEqual(incomeCategory.keywords, ["工资", "奖金", "年终"])
        let expenseCategory = try XCTUnwrap(candidate.snapshot.categories.first { $0.id == categoryID })
        XCTAssertEqual(expenseCategory.name, "旧分类")
        XCTAssertEqual(expenseCategory.type, "expense")

        let byID = Dictionary(uniqueKeysWithValues: candidate.snapshot.transactions.map { ($0.id, $0) })
        let first = try XCTUnwrap(byID[t1])
        XCTAssertEqual(BackupDecimalCodec.decimal(first.amount), Decimal(string: "1234.50"))
        XCTAssertEqual(first.type, "expense")
        XCTAssertEqual(first.merchant, "旧商户甲")
        XCTAssertEqual(first.categoryID, categoryID, "旧版按分类名称引用时须按分类表迁移为 UUID")
        XCTAssertEqual(first.remark, "含中文备注")
        XCTAssertEqual(first.status, "posted", "success 等旧状态应迁移为 posted")
        let expectedFirstDate = try XCTUnwrap(LegacyJSONMigrationService.dateValue("2025/03/05 08:30"))
        XCTAssertEqual(first.transactionDate, expectedFirstDate)

        let second = try XCTUnwrap(byID[t2])
        XCTAssertEqual(BackupDecimalCodec.decimal(second.amount), Decimal(string: "88.8"))
        XCTAssertEqual(second.type, "income")
        XCTAssertEqual(second.categoryID, categoryID)
        XCTAssertEqual(second.transactionDate, Date(timeIntervalSince1970: 1_740_000_000),
                       "13 位毫秒时间戳应换算为秒")
        XCTAssertEqual(second.status, "posted")

        let third = try XCTUnwrap(byID[t3])
        XCTAssertNil(third.categoryID, "无效分类 UUID 应置空并记录警告")
        XCTAssertEqual(third.status, "posted")
        XCTAssertEqual(third.transactionDate, Date(timeIntervalSince1970: 1_740_000_000))
        XCTAssertTrue(candidate.warnings.contains { $0.contains("categoryID") && $0.contains("not-a-uuid") })
        XCTAssertTrue(candidate.warnings.contains { $0.contains("status") && $0.contains("weird") })

        // 日期/金额解析器边界
        XCTAssertEqual(LegacyJSONMigrationService.dateValue("2026-12-21T10:00:00.000Z"), isoDate("2026-12-21T10:00:00Z"))
        XCTAssertEqual(LegacyJSONMigrationService.dateValue("2026-12-21T10:00:00Z"), isoDate("2026-12-21T10:00:00Z"))
        XCTAssertEqual(LegacyJSONMigrationService.dateValue("1,740,000,000"), nil)
        XCTAssertEqual(LegacyJSONMigrationService.dateValue(1_740_000_000), Date(timeIntervalSince1970: 1_740_000_000))
        XCTAssertEqual(LegacyJSONMigrationService.dateValue("not-a-date"), nil)
        XCTAssertNil(LegacyJSONMigrationService.dateValue(""))
        XCTAssertEqual(JSONImportService.decimalFromBackupText("1,234.56"), Decimal(string: "1234.56"))
        XCTAssertEqual(JSONImportService.decimalFromBackupText("¥12,345.67"), Decimal(string: "12345.67"))
        XCTAssertNil(JSONImportService.decimalFromBackupText("12,34"))
        XCTAssertNil(JSONImportService.decimalFromBackupText("12abc"))
    }

    // MARK: - 7. 选择器类型与错误分类标题

    func testDocumentPickerAllowedTypesCoverJSONAndEnergyBackup() throws {
        let types = BackupRestoreView.importAllowedTypes
        XCTAssertTrue(types.contains(.json), "文件选择器必须明确允许 .json")
        XCTAssertTrue(types.contains(.energyBackup), "文件选择器必须明确允许 .energybackup")
        XCTAssertTrue(types.contains(.zip), "转存/改名后的 ZIP 备份也应可选")
        XCTAssertTrue(types.contains(.data), "public.data 兜底：扩展名或 UTI 不标准的备份文件也应可选")
        XCTAssertEqual(Set(types), Set(BackupDocumentPickerHost.defaultAllowedContentTypes))

        // 真实旧版 JSON 文件（放在沙盒外临时目录）的 UTI 必须匹配允许类型
        let external = makeTempDirectory().appendingPathComponent("EnergyLedger-backup.json")
        try realFixtureData().write(to: external)
        let values = try external.resourceValues(forKeys: [.contentTypeKey])
        let contentType = try XCTUnwrap(values.contentType)
        XCTAssertTrue(contentType.conforms(to: .json))
        XCTAssertTrue(types.contains { contentType.conforms(to: $0) },
                      "真实 JSON 文件的 UTI \(contentType.identifier) 必须被允许类型列表覆盖")
    }

    func testErrorCategoriesMatchUserFacingTitles() {
        XCTAssertEqual(BackupError.emptyFile.categoryTitle, "文件无法读取")
        XCTAssertEqual(BackupError.fileReadFailed("x").categoryTitle, "文件无法读取")
        XCTAssertEqual(BackupError.fileTooLarge(200 * 1024 * 1024).categoryTitle, "文件无法读取")
        XCTAssertEqual(BackupError.invalidFormat.categoryTitle, "文件格式错误")
        XCTAssertEqual(BackupError.invalidJSON("x").categoryTitle, "JSON 解析失败")
        XCTAssertEqual(BackupError.unsupportedJSONVersion(9).categoryTitle, "备份版本不兼容")
        XCTAssertEqual(BackupError.unsupportedSchemaVersion(9).categoryTitle, "备份版本不兼容")
        XCTAssertEqual(BackupError.unsupportedBackupVersion(9).categoryTitle, "备份版本不兼容")
        XCTAssertEqual(BackupError.invalidRecord("x").categoryTitle, "数据模型转换失败")
        XCTAssertEqual(BackupError.duplicateIdentifier("x").categoryTitle, "数据模型转换失败")
        XCTAssertEqual(BackupError.restoreFailed("x").categoryTitle, "数据库写入失败")
        XCTAssertTrue(BackupError.fileTooLarge(200 * 1024 * 1024).errorDescription?.contains("128 MB") ?? false)
    }
}
