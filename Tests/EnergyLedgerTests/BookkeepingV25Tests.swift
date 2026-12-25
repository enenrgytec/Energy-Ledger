import XCTest
import SwiftData
@testable import EnergyLedger

/// 2.5：完整备份与数据恢复系统（.energybackup 打包/校验、恢复预览、完整覆盖、合并导入、
/// 旧版 JSON 兼容、损坏/不兼容拒绝、恢复失败保护、恢复后统计/预算/分类/商户规则一致性、
/// 模拟卸载重装后的完整恢复）。
final class BookkeepingV25Tests: XCTestCase {
    private var calendar: Calendar { TestFixtures.fixedCalendar }

    // 固定 UUID 夹具（保证跨数据库/跨“安装”可比较）
    private let foodID = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!
    private let petsID = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000002")!
    private let incomeID = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000003")!
    private let t1ID = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000001")!
    private let t2ID = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000002")!
    private let t3ID = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000003")!
    private let t4ID = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000004")!
    private let t5ID = UUID(uuidString: "BBBBBBBB-0000-4000-8000-000000000005")!
    private let monthlyBudgetID = UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000001")!
    private let categoryBudgetID = UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000002")!
    private let legacyBudgetID = UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000003")!
    private let accountID = UUID(uuidString: "DDDDDDDD-0000-4000-8000-000000000001")!
    private let merchantRuleID = UUID(uuidString: "EEEEEEEE-0000-4000-8000-000000000001")!
    private let userRuleID = UUID(uuidString: "EEEEEEEE-0000-4000-8000-000000000002")!
    private let importRecordID = UUID(uuidString: "EEEEEEEE-0000-4000-8000-000000000003")!
    private let pendingID = UUID(uuidString: "FFFFFFFF-0000-4000-8000-000000000001")!

    private var defaultsA: UserDefaults!
    private var defaultsB: UserDefaults!
    private var suiteNames: [String] = []
    private var tempDirectories: [URL] = []

    // MARK: - 生命周期

    override func setUp() {
        super.setUp()
        defaultsA = makeDefaults()
        defaultsB = makeDefaults()
    }

    override func tearDown() {
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        for dir in tempDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        defaultsA = nil
        defaultsB = nil
        super.tearDown()
    }

    // MARK: - 基础工具

    private func d(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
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

    private func makeDefaults() -> UserDefaults {
        let name = "EnergyLedgerV25Tests.\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EnergyLedgerV25-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        return ModelContext(container)
    }

    private func fetch<T: PersistentModel>(_ type: T.Type, in context: ModelContext) throws -> [T] {
        try context.fetch(FetchDescriptor<T>())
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

    // MARK: - 夹具数据

    private struct FullFixture {
        let now: Date
        let screenshot: Data
    }

    private func setFullSettings(_ defaults: UserDefaults) {
        defaults.set(false, forKey: AppConfiguration.DefaultsKey.autoBookEnabled)
        defaults.set(true, forKey: AppConfiguration.DefaultsKey.successNotificationEnabled)
        defaults.set(false, forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled)
        defaults.set(true, forKey: AppConfiguration.DefaultsKey.dailySummaryEnabled)
        defaults.set(false, forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled)
        defaults.set("CNY", forKey: AppConfiguration.DefaultsKey.currency)
        defaults.set("2000", forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
        defaults.set(0.9, forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
        defaults.set("dark", forKey: AppConfiguration.DefaultsKey.appearance)
        defaults.set(true, forKey: AppConfiguration.DefaultsKey.setupCompleted)
        defaults.set(true, forKey: AppConfiguration.DefaultsKey.setupGuideShown)
    }

    @discardableResult
    private func seedFullFixture(context: ModelContext, defaults: UserDefaults) throws -> FullFixture {
        let now = d(2026, 12, 25, 18, 0, 0)
        setFullSettings(defaults)

        let categories = [
            Category(id: foodID, name: "餐饮美食", icon: "fork.knife", color: "#FF9500",
                     type: .expense, keywords: ["便利店", "餐饮"], sortOrder: 0),
            Category(id: petsID, name: "宠物", icon: "pawprint.fill", color: "#FF2D55",
                     type: .expense, keywords: ["宠物"], sortOrder: 1),
            Category(id: incomeID, name: "工资", icon: "banknote.fill", color: "#34C759",
                     type: .income, keywords: ["工资"], sortOrder: 2)
        ]
        for item in categories { context.insert(item) }

        let t1 = Transaction(
            id: t1ID, amount: Decimal(string: "18.50")!, type: .expense, merchant: "某便利店",
            categoryID: foodID, paymentMethod: "零钱", platform: "微信支付",
            transactionDate: d(2026, 12, 25, 12, 0, 0), createdAt: d(2026, 12, 25, 12, 0, 5),
            remark: "午餐", transactionIdentifier: "WX-0001", source: "OCR",
            status: .posted, isVerified: true, screenshotHash: "hash-1"
        )
        let t2 = Transaction(
            id: t2ID, amount: Decimal(string: "100.00")!, type: .expense, merchant: "宠物医院",
            categoryID: petsID, paymentMethod: "银行卡", platform: "支付宝",
            transactionDate: d(2026, 12, 20, 15, 30, 0), createdAt: d(2026, 12, 20, 15, 30, 5),
            transactionIdentifier: "ALI-0002", source: "OCR",
            status: .posted, isVerified: true, ocrSummary: "宠物医院 100.00"
        )
        let t3 = Transaction(
            id: t3ID, amount: Decimal(string: "8000.00")!, type: .income, merchant: "某公司",
            categoryID: incomeID, transactionDate: d(2026, 12, 10, 9, 0, 0),
            createdAt: d(2026, 12, 10, 9, 0, 5), transactionIdentifier: "SAL-0003",
            source: "manual", status: .posted, isVerified: true
        )
        let t4 = Transaction(
            id: t4ID, amount: Decimal(string: "500.00")!, type: .transfer, merchant: "内部转账",
            transactionDate: d(2026, 12, 15, 10, 0, 0), createdAt: d(2026, 12, 15, 10, 0, 5),
            source: "manual", status: .posted, isVerified: true,
            transferInAccount: "零钱", transferOutAccount: "招商银行储蓄卡"
        )
        let t5 = Transaction(
            id: t5ID, amount: Decimal(string: "5.00")!, type: .refund, merchant: "某便利店",
            categoryID: foodID, transactionDate: d(2026, 12, 25, 12, 30, 0),
            createdAt: d(2026, 12, 25, 12, 30, 5), transactionIdentifier: "RF-0005",
            source: "OCR", status: .posted, isVerified: true, relatedTransactionID: t1ID
        )
        for item in [t1, t2, t3, t4, t5] { context.insert(item) }

        context.insert(MonthlyBudget(id: monthlyBudgetID, year: 2026, month: 12,
                                     amount: Decimal(string: "3000")!,
                                     createdAt: d(2026, 12, 1, 0, 0, 0),
                                     updatedAt: d(2026, 12, 1, 0, 0, 0)))
        context.insert(CategoryBudget(id: categoryBudgetID, categoryID: petsID,
                                      amount: Decimal(string: "500")!,
                                      year: 2026, month: 12,
                                      createdAt: d(2026, 12, 1, 0, 0, 0),
                                      updatedAt: d(2026, 12, 1, 0, 0, 0)))
        context.insert(Budget(id: legacyBudgetID, name: "年度预算",
                              amount: Decimal(string: "50000")!, categoryID: nil,
                              startDate: d(2026, 1, 1, 0, 0, 0),
                              endDate: d(2026, 12, 31, 23, 59, 59)))
        context.insert(Account(id: accountID, name: "招商银行储蓄卡", type: .bankCard,
                               balance: Decimal(string: "12345.67")!, lastFourDigits: "8888",
                               isDefault: true))
        context.insert(MerchantRule(id: merchantRuleID, merchantName: "奇妙宠物店",
                                    categoryID: petsID, direction: .expense,
                                    keywords: ["宠物店"], isUserDefined: true,
                                    updatedAt: d(2026, 12, 5, 10, 0, 0)))
        context.insert(UserClassificationRule(id: userRuleID, originalMerchant: "街角咖啡",
                                              correctedCategoryID: petsID,
                                              applyToFutureTransactions: true, hitCount: 3,
                                              updatedAt: d(2026, 12, 6, 10, 0, 0)))
        context.insert(ImportRecord(id: importRecordID, fileName: "wechat_bill.xlsx",
                                    importDate: d(2026, 12, 2, 9, 0, 0), totalRows: 10,
                                    successRows: 8, duplicateRows: 1, failedRows: 1,
                                    sheetName: "账单", sourceKind: "XLSX"))

        var screenshot = Data()
        for index in 0..<64 { screenshot.append(UInt8((index * 7 + 3) % 256)) }
        context.insert(PendingTransaction(
            id: pendingID, recognizedText: "支付失败 ¥88.00", candidateAmount: Decimal(string: "88")!,
            candidateMerchant: "某餐厅", candidateDate: d(2026, 12, 24, 19, 0, 0),
            screenshotData: screenshot, isScreenshotEncrypted: true, confidence: 0.55,
            createdAt: d(2026, 12, 24, 19, 0, 5), failureReason: "金额不明确",
            candidateType: .expense, candidatePlatform: "微信支付", candidatePaymentMethod: "零钱",
            candidateTransactionIdentifier: "WX-9999", suggestedCategoryID: foodID
        ))
        context.insert(CategoryPreference(merchant: "星巴克", categoryID: foodID,
                                          hitCount: 4, updatedAt: d(2026, 12, 7, 10, 0, 0)))
        try context.save()
        return FullFixture(now: now, screenshot: screenshot)
    }

    private func restore(_ candidate: BackupImportCandidate, into context: ModelContext,
                         mode: BackupRestoreMode, policy: BackupMergePolicy = .keepExisting,
                         defaults: UserDefaults, safetyDirectory: URL,
                         now: Date) throws -> BackupRestoreReport {
        try BackupRestoreService.restore(
            candidate: candidate, context: context,
            options: BackupRestoreOptions(mode: mode, mergePolicy: policy, safetyBackupDirectory: safetyDirectory),
            now: now, defaults: defaults, calendar: calendar
        )
    }

    // MARK: - 归档改写工具（用于构造损坏/篡改样本）

    private func rebuiltArchive(from data: Data, mutate: (inout [String: Data]) throws -> Void) throws -> Data {
        var entries = try ZipArchiveReader.extractAll(data: data)
        try mutate(&entries)
        let files: [(name: String, data: Data)] = entries.keys.sorted().compactMap { key -> (name: String, data: Data)? in
            guard let payload = entries[key] else { return nil }
            return (name: key, data: payload)
        }
        return BackupZipWriter.archive(files: files, date: d(2026, 12, 25, 18, 0, 0))
    }

    private func resignChecksums(_ entries: inout [String: Data]) throws {
        var files: [String: String] = [:]
        for (name, payload) in entries where name != BackupFormat.checksumsFile {
            files[name] = BackupCoding.sha256Hex(payload)
        }
        let checksums = BackupChecksums(algorithm: BackupFormat.checksumAlgorithm, files: files)
        entries[BackupFormat.checksumsFile] = try BackupCoding.manifestEncoder().encode(checksums)
    }

    private func mutateManifest(_ entries: inout [String: Data],
                                _ change: (inout BackupManifest) throws -> Void) throws {
        guard let raw = entries[BackupFormat.manifestFile] else {
            throw BackupError.missingFile(BackupFormat.manifestFile)
        }
        var manifest = try BackupCoding.manifestDecoder().decode(BackupManifest.self, from: raw)
        try change(&manifest)
        entries[BackupFormat.manifestFile] = try BackupCoding.manifestEncoder().encode(manifest)
    }

    // MARK: - 1. 创建完整备份

    func testCreateBackupPackagesAllEntitiesAttachmentsAndChecksums() throws {
        let context = try makeContext()
        let fixture = try seedFullFixture(context: context, defaults: defaultsA)
        let result = try BackupService.createBackup(context: context, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)

        XCTAssertEqual(Data(result.data.prefix(2)), Data([0x50, 0x4B]), "应为 ZIP 容器")
        XCTAssertEqual(result.fileName, "EnergyLedger-Backup-\(BackupService.stamp(fixture.now)).energybackup")
        XCTAssertTrue(result.fileName.hasPrefix("EnergyLedger-Backup-20261225-"))
        XCTAssertTrue(result.fileName.hasSuffix(".energybackup"))
        XCTAssertEqual(result.manifest.appName, AppConfiguration.appName)
        XCTAssertEqual(result.manifest.appVersion, "2.5.0")
        XCTAssertEqual(result.manifest.backupFormatVersion, BackupFormat.backupFormatVersion)
        XCTAssertEqual(result.manifest.databaseSchemaVersion, BackupFormat.databaseSchemaVersion)
        XCTAssertEqual(result.manifest.currency, "CNY")
        XCTAssertEqual(result.manifest.backupCreatedAt, fixture.now)
        XCTAssertEqual(result.totalRecords, 17)

        XCTAssertEqual(result.manifest.dataRecordCounts["transactions"], 5)
        XCTAssertEqual(result.manifest.dataRecordCounts["categories"], 3)
        XCTAssertEqual(result.manifest.dataRecordCounts["budgets"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["monthlyBudgets"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["categoryBudgets"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["merchantRules"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["userClassificationRules"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["importRecords"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["accounts"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["pendingTransactions"], 1)
        XCTAssertEqual(result.manifest.dataRecordCounts["categoryPreferences"], 1)
        XCTAssertEqual(result.manifest.attachmentCounts, ["images": 1, "audio": 0, "documents": 0])

        let entries = try ZipArchiveReader.extractAll(data: result.data)
        let attachmentPath = "attachments/images/pending-\(pendingID.uuidString.lowercased()).bin"
        XCTAssertEqual(Set(entries.keys),
                       Set(["manifest.json", "data.json", "checksums.json", attachmentPath]))
        XCTAssertEqual(entries[attachmentPath], fixture.screenshot)

        let checksums = try JSONDecoder().decode(BackupChecksums.self, from: entries["checksums.json"]!)
        XCTAssertEqual(checksums.algorithm, "SHA-256")
        XCTAssertEqual(Set(checksums.files.keys), Set(["manifest.json", "data.json", attachmentPath]))
        for (name, payload) in entries where name != "checksums.json" {
            XCTAssertEqual(checksums.files[name], BackupCoding.sha256Hex(payload), "SHA-256 不一致：\(name)")
        }

        let dataJSON = String(data: entries["data.json"]!, encoding: .utf8) ?? ""
        XCTAssertTrue(dataJSON.contains(t1ID.uuidString), "必须完整序列化 UUID")
        XCTAssertTrue(dataJSON.contains("WX-0001"))
        XCTAssertTrue(dataJSON.contains("hash-1"))
        XCTAssertTrue(dataJSON.contains("宠物医院"))

        let candidate = try BackupService.parse(data: result.data)
        XCTAssertEqual(candidate.format, .energyBackup)
        XCTAssertEqual(candidate.preview.transactionCount, 5)
        XCTAssertEqual(candidate.preview.incomeCount, 1)
        XCTAssertEqual(candidate.preview.expenseCount, 2)
        XCTAssertEqual(candidate.preview.transferCount, 1)
        XCTAssertEqual(candidate.preview.refundCount, 1)
        XCTAssertEqual(candidate.preview.categoryCount, 3)
        XCTAssertEqual(candidate.preview.budgetCount, 3)
        XCTAssertEqual(candidate.preview.merchantRuleCount, 2)
        XCTAssertEqual(candidate.preview.attachmentCount, 1)
        XCTAssertEqual(candidate.preview.pendingCount, 1)
        XCTAssertEqual(candidate.snapshot.transactions.first { $0.id == t1ID }?.remark, "午餐")
        XCTAssertTrue(candidate.warnings.isEmpty)
        XCTAssertEqual(candidate.manifest.dataRecordCounts, result.manifest.dataRecordCounts)
    }

    // MARK: - 2. 导出 JSON（v2，不含附件）

    func testJSONExportV2ContainsAllDataButNoAttachmentBytes() throws {
        let context = try makeContext()
        let fixture = try seedFullFixture(context: context, defaults: defaultsA)
        let exported = try BackupService.createJSONExport(context: context, now: fixture.now,
                                                          appVersion: "2.5.0", defaults: defaultsA)

        XCTAssertEqual(exported.fileName, "EnergyLedger-JSON-\(BackupService.stamp(fixture.now)).json")
        XCTAssertTrue(exported.fileName.hasPrefix("EnergyLedger-JSON-20261225-"))
        XCTAssertTrue(exported.fileName.hasSuffix(".json"))
        let object = try JSONSerialization.jsonObject(with: exported.data) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 2)
        XCTAssertEqual(object?["app"] as? String, AppConfiguration.englishName)
        XCTAssertEqual(object?["appVersion"] as? String, "2.5.0")
        XCTAssertNil(object?["attachments"])
        let note = object?["note"] as? String ?? ""
        XCTAssertTrue(note.contains("不包含"))

        let candidate = try BackupService.parse(data: exported.data)
        XCTAssertEqual(candidate.format, .jsonV2)
        XCTAssertEqual(candidate.snapshot.transactions.count, 5)
        XCTAssertEqual(candidate.snapshot.categories.count, 3)
        XCTAssertEqual(candidate.snapshot.pendingTransactions.count, 1)
        XCTAssertTrue(candidate.snapshot.attachments.isEmpty)
        XCTAssertEqual(candidate.preview.attachmentCount, 0)
        XCTAssertEqual(candidate.snapshot.settings.autoBookEnabled, false)
        XCTAssertEqual(candidate.snapshot.settings.currency, "CNY")
        XCTAssertEqual(candidate.snapshot.settings.appearance, "dark")
        XCTAssertTrue(candidate.warnings.contains { $0.contains("不包含待处理截图附件") })
    }

    // MARK: - 3. 旧版 JSON 兼容

    func testImportLegacyJSONV1AppliesDefaultsRejectsInvalidAndRestores() throws {
        let now = d(2026, 12, 25, 18, 0, 0)
        let legacy: [String: Any] = [
            "version": 1,
            "app": "Energy Ledger",
            "appVersion": "2.2.0",
            "exportedAt": "2026-12-20T08:00:00Z",
            "currency": "CNY",
            "categories": [
                ["id": foodID.uuidString, "name": "餐饮美食", "type": "expense"]
            ],
            "transactions": [
                ["id": t1ID.uuidString, "amount": 12.5, "type": "expense", "merchant": "旧版商户",
                 "transactionDate": 1_797_000_000, "categoryID": foodID.uuidString, "remark": "旧数据"],
                ["id": t2ID.uuidString, "amount": "8.80", "type": "income", "merchant": "旧版收入",
                 "createdAt": "2026-12-21T10:00:00.000Z"],
                ["amount": 3, "type": "expense", "merchant": "缺字段商户", "status": "weird-status"]
            ],
            "budgets": [
                ["id": legacyBudgetID.uuidString, "name": "旧预算", "amount": 1000,
                 "startDate": "2026-12-01T00:00:00Z", "endDate": "2026-12-31T23:59:59Z"]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let candidate = try BackupService.parse(data: data, now: now)

        XCTAssertEqual(candidate.format, .jsonV1)
        XCTAssertEqual(candidate.snapshot.transactions.count, 3)
        XCTAssertEqual(candidate.snapshot.categories.count, 1)
        XCTAssertEqual(candidate.snapshot.budgets.count, 1)
        XCTAssertTrue(candidate.preview.notes.contains { $0.contains("旧版 JSON") })
        XCTAssertTrue(candidate.warnings.contains { $0.contains("status") && $0.contains("posted") })
        XCTAssertTrue(candidate.warnings.contains { $0.contains("缺少 transactionDate") })
        XCTAssertTrue(candidate.warnings.contains { $0.contains("缺失") && $0.contains("UUID") })

        let first = candidate.snapshot.transactions.first { $0.id == t1ID }
        XCTAssertEqual(BackupDecimalCodec.decimal(first?.amount ?? ""), Decimal(string: "12.5"))
        XCTAssertEqual(first?.status, "posted")
        XCTAssertEqual(first?.isVerified, true)
        XCTAssertEqual(first?.source, "OCR")
        XCTAssertEqual(first?.remark, "旧数据")
        XCTAssertEqual(first?.categoryID, foodID)

        let second = candidate.snapshot.transactions.first { $0.id == t2ID }
        XCTAssertNotNil(second)
        XCTAssertEqual(second?.transactionDate, second?.createdAt)
        XCTAssertEqual(BackupDecimalCodec.decimal(second?.amount ?? ""), Decimal(string: "8.8"))

        let third = candidate.snapshot.transactions.first { $0.merchant == "缺字段商户" }
        XCTAssertNotNil(third)
        XCTAssertNotEqual(third?.id, t1ID)
        XCTAssertNotEqual(third?.id, t2ID)
        XCTAssertEqual(third?.status, "posted")

        // 旧版 JSON 导入到全新空库（完整覆盖）
        let context = try makeContext()
        let safetyDir = makeTempDirectory()
        let report = try restore(candidate, into: context, mode: .replaceAll,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: now)
        XCTAssertTrue(report.verificationPassed, "校验项：\(report.verification.map { "\($0.name)=\($0.passed)" })")
        XCTAssertEqual(report.insertedCounts["transactions"], 3)
        XCTAssertEqual(report.insertedCounts["categories"], 1)
        XCTAssertEqual(report.insertedCounts["budgets"], 1)
        let txs = try fetch(Transaction.self, in: context)
        XCTAssertEqual(txs.count, 3)
        XCTAssertEqual(try fetch(Category.self, in: context).count, 1)
        XCTAssertEqual(try fetch(Budget.self, in: context).count, 1)

        // 错误样本
        let badAmount = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": UUID().uuidString, "amount": "abc", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: badAmount, now: now)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
        }

        let badType = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": UUID().uuidString, "amount": 1, "type": "loan", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: badType, now: now)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
        }

        let badID = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": "not-a-uuid", "amount": 1, "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: badID, now: now)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
        }

        let future = try JSONSerialization.data(withJSONObject: [
            "version": 3,
            "transactions": [["id": UUID().uuidString, "amount": 1, "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: future, now: now)) {
            XCTAssertEqual(err, .unsupportedJSONVersion(3))
        }

        let futureSchema = try JSONSerialization.data(withJSONObject: [
            "version": 1, "databaseSchemaVersion": 99,
            "transactions": [["id": UUID().uuidString, "amount": 1, "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: futureSchema, now: now)) {
            XCTAssertEqual(err, .unsupportedSchemaVersion(99))
        }

        let emptyObject = try JSONSerialization.data(withJSONObject: ["version": 1, "foo": "bar"])
        if let err = backupError(try BackupService.parse(data: emptyObject, now: now)) {
            guard case .invalidJSON = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
        }

        // 以 { 开头但语法损坏 → invalidJSON；非 ZIP 非 JSON 文本 → invalidFormat
        if let err = backupError(try BackupService.parse(data: Data("{not valid json".utf8), now: now)) {
            guard case .invalidJSON = err else { return XCTFail("期望 invalidJSON，实际 \(err)") }
        }

        if let err = backupError(try BackupService.parse(data: Data("not-json".utf8), now: now)) {
            XCTAssertEqual(err, .invalidFormat)
        }

        if let err = backupError(try BackupService.parse(data: Data("plain text".utf8), now: now)) {
            XCTAssertEqual(err, .invalidFormat)
        }

        if let err = backupError(try BackupService.parse(data: Data(), now: now)) {
            XCTAssertEqual(err, .invalidFormat)
        }

        let duplicate = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [
                ["id": t1ID.uuidString, "amount": 1, "type": "expense", "merchant": "a"],
                ["id": t1ID.uuidString, "amount": 2, "type": "expense", "merchant": "b"]
            ]
        ])
        if let err = backupError(try BackupService.parse(data: duplicate, now: now)) {
            guard case .duplicateIdentifier = err else { return XCTFail("期望 duplicateIdentifier，实际 \(err)") }
        }

        // 前置空白仍可识别为 JSON
        let whitespace = Data("\n  \t".utf8) + data
        let parsedWhitespace = try BackupService.parse(data: whitespace, now: now)
        XCTAssertEqual(parsedWhitespace.format, .jsonV1)
    }

    // MARK: - 3b. 真实旧版导出 JSON 兼容（ExportImportService.exportJSON 原样导入）

    func testRealLegacyExportJSONV1WithGroupedAmountsImportsCorrectly() throws {
        let now = d(2026, 12, 25, 18, 0, 0)
        let source = try makeContext()
        source.insert(Category(id: foodID, name: "餐饮美食", icon: "fork.knife", color: "#FF9500",
                               type: .expense, keywords: ["餐饮"], sortOrder: 0))
        source.insert(Transaction(
            id: t1ID, amount: Decimal(string: "1234.56")!, type: .expense, merchant: "大额商户",
            categoryID: foodID, paymentMethod: "零钱", platform: "微信支付",
            transactionDate: d(2026, 12, 20, 12, 0, 0), createdAt: d(2026, 12, 20, 12, 0, 5),
            remark: "真实旧版导出", transactionIdentifier: "OLD-1", source: "OCR",
            status: .posted, isVerified: true
        ))
        source.insert(Transaction(
            id: t2ID, amount: Decimal(string: "12345.67")!, type: .income, merchant: "某公司",
            transactionDate: d(2026, 12, 10, 9, 0, 0), createdAt: d(2026, 12, 10, 9, 0, 5),
            transactionIdentifier: "OLD-2", source: "manual", status: .posted, isVerified: true
        ))
        source.insert(Budget(id: legacyBudgetID, name: "年度预算", amount: Decimal(string: "5000.00")!,
                             categoryID: nil, startDate: d(2026, 1, 1, 0, 0, 0),
                             endDate: d(2026, 12, 31, 23, 59, 59)))
        try source.save()

        // 调用项目里仍在使用的旧版导出函数，直接把真实产物喂给导入解析
        let exported = try ExportImportService.exportJSON(
            transactions: try fetch(Transaction.self, in: source),
            categories: try fetch(Category.self, in: source),
            budgets: try fetch(Budget.self, in: source)
        )
        let raw = String(data: exported, encoding: .utf8) ?? ""
        XCTAssertTrue(raw.contains("OLD-1"))
        XCTAssertTrue(raw.contains("\"version\""))
        XCTAssertTrue(raw.contains("transactions") && raw.contains("categories") && raw.contains("budgets"))

        // 金额解析：旧版 MoneyFormatter 可能输出千分位逗号；必须精确解析而不是前缀截断
        XCTAssertNil(BackupDecimalCodec.decimal("12abc"), "带尾随字符的金额必须判非法，不能静默变成 12")
        XCTAssertNil(BackupDecimalCodec.decimal("1,234.56"), "严格解析器不接受千分位，由 JSON 导入器先规范化")
        XCTAssertEqual(JSONImportService.decimalFromBackupText("1,234.56"), Decimal(string: "1234.56"))
        XCTAssertEqual(JSONImportService.decimalFromBackupText("¥12,345.67"), Decimal(string: "12345.67"))
        XCTAssertNil(JSONImportService.decimalFromBackupText("12,34"), "不合法的分组必须拒绝")
        XCTAssertNil(JSONImportService.decimalFromBackupText("12abc"))

        let candidate = try BackupService.parse(data: exported, now: now)
        XCTAssertEqual(candidate.format, .jsonV1)
        XCTAssertEqual(candidate.snapshot.transactions.count, 2)
        XCTAssertEqual(candidate.snapshot.categories.count, 1)
        XCTAssertEqual(candidate.snapshot.budgets.count, 1)
        let oldExpense = candidate.snapshot.transactions.first { $0.id == t1ID }
        XCTAssertEqual(BackupDecimalCodec.decimal(oldExpense?.amount ?? ""), Decimal(string: "1234.56"))
        XCTAssertEqual(oldExpense?.categoryID, foodID)
        XCTAssertEqual(oldExpense?.transactionIdentifier, "OLD-1")
        let oldIncome = candidate.snapshot.transactions.first { $0.id == t2ID }
        XCTAssertEqual(BackupDecimalCodec.decimal(oldIncome?.amount ?? ""), Decimal(string: "12345.67"))
        XCTAssertEqual(BackupDecimalCodec.decimal(candidate.snapshot.budgets.first?.amount ?? ""),
                       Decimal(string: "5000.00"))

        // 明确带千分位的旧版 JSON（模拟历史格式）与非法金额拒绝
        let grouped: [String: Any] = [
            "version": 1,
            "transactions": [[
                "id": t3ID.uuidString, "amount": "1,234,567.89", "type": "expense",
                "merchant": "分组金额", "transactionDate": "2026-12-21T10:00:00Z"
            ]],
            "budgets": [[
                "id": legacyBudgetID.uuidString, "name": "分组预算", "amount": "2,000.00",
                "startDate": "2026-12-01T00:00:00Z", "endDate": "2026-12-31T23:59:59Z"
            ]]
        ]
        let groupedData = try JSONSerialization.data(withJSONObject: grouped)
        let groupedCandidate = try BackupService.parse(data: groupedData, now: now)
        XCTAssertEqual(BackupDecimalCodec.decimal(groupedCandidate.snapshot.transactions.first?.amount ?? ""),
                       Decimal(string: "1234567.89"))
        XCTAssertEqual(BackupDecimalCodec.decimal(groupedCandidate.snapshot.budgets.first?.amount ?? ""),
                       Decimal(string: "2000.00"))

        let target = try makeContext()
        let report = try restore(groupedCandidate, into: target, mode: .replaceAll, defaults: defaultsB,
                                 safetyDirectory: makeTempDirectory(), now: now)
        XCTAssertTrue(report.verificationPassed,
                      "校验项：\(report.verification.map { "\($0.name)=\($0.passed)" })")
        let restored = try fetch(Transaction.self, in: target).first { $0.id == t3ID }
        XCTAssertEqual(restored?.amount, Decimal(string: "1234567.89"))
        XCTAssertEqual(try fetch(Budget.self, in: target).first?.amount, Decimal(string: "2000.00"))

        let malformed = try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "transactions": [["id": UUID().uuidString, "amount": "12,34", "type": "expense", "merchant": "x"]]
        ])
        if let err = backupError(try BackupService.parse(data: malformed, now: now)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
        }
    }

    // MARK: - 4/5/10-15 + 模拟卸载重装：从应用外部文件完整恢复

    func testSimulatedUninstallReinstallRestoresFullLedgerFromExternalBackupFile() throws {
        // 第一次“安装”：写入完整业务数据并生成备份
        var fixture: FullFixture!
        var backupData = Data()
        var backupName = ""
        var expectedSummary: FinanceSummary!
        var expectedBudgetSpent: Decimal = 0
        do {
            let contextA = try makeContext()
            fixture = try seedFullFixture(context: contextA, defaults: defaultsA)
            let result = try BackupService.createBackup(context: contextA, now: fixture.now,
                                                        appVersion: "2.5.0", defaults: defaultsA)
            backupData = result.data
            backupName = result.fileName

            let txsA = try fetch(Transaction.self, in: contextA)
            let catsA = try fetch(Category.self, in: contextA)
            let rangeA = FinanceCalculationService.monthRange(for: fixture.now, calendar: calendar)
            expectedSummary = FinanceCalculationService.summary(transactions: txsA, categories: catsA,
                                                                in: rangeA, calendar: calendar)
            expectedBudgetSpent = FinanceCalculationService.budgetExpenseNet(in: rangeA, transactions: txsA)
        }

        // 模拟卸载：旧数据库容器销毁；备份文件已保存在应用沙盒之外的“文件 App”目录
        let externalDirectory = makeTempDirectory()
        let externalURL = externalDirectory.appendingPathComponent(backupName)
        try backupData.write(to: externalURL, options: [.atomic])
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalURL.path))

        // 重新安装：全新空数据库 + 全新 UserDefaults（无任何旧数据）
        let contextB = try makeContext()
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, 0)
        XCTAssertNil(defaultsB.object(forKey: AppConfiguration.DefaultsKey.appearance))

        // 读取外部文件 → 解析 → 恢复预览（不得直接覆盖）
        let fileData = try Data(contentsOf: externalURL)
        let candidate = try BackupService.parse(data: fileData, fileName: backupName, now: fixture.now)
        XCTAssertEqual(candidate.format, .energyBackup)
        XCTAssertEqual(candidate.preview.createdAt, fixture.now)
        XCTAssertEqual(candidate.preview.appVersion, "2.5.0")
        XCTAssertEqual(candidate.preview.transactionCount, 5)
        XCTAssertEqual(candidate.preview.incomeCount, 1)
        XCTAssertEqual(candidate.preview.expenseCount, 2)
        XCTAssertEqual(candidate.preview.transferCount, 1)
        XCTAssertEqual(candidate.preview.categoryCount, 3)
        XCTAssertEqual(candidate.preview.budgetCount, 3)
        XCTAssertEqual(candidate.preview.merchantRuleCount, 2)
        XCTAssertEqual(candidate.preview.attachmentCount, 1)
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, 0, "预览阶段不得写入数据库")

        // 执行完整覆盖恢复
        let safetyDir = makeTempDirectory()
        let report = try restore(candidate, into: contextB, mode: .replaceAll,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertEqual(report.mode, .replaceAll)
        XCTAssertTrue(report.verificationPassed,
                      "校验失败项：\(report.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(report.verification.count, 10)
        XCTAssertEqual(Set(report.verification.map(\.name)), Set([
            "账单数量", "分类数量", "预算数量", "商户与分类规则数量",
            "账户 / 导入记录 / 偏好数量", "收支结构", "附件数量", "数据关联关系",
            "统计重建（本月）", "预算重建（本月）"
        ]))
        XCTAssertEqual(report.insertedCounts["transactions"], 5)
        XCTAssertEqual(report.insertedCounts["categories"], 3)
        XCTAssertEqual(report.attachmentsRestored, 1)
        XCTAssertNotNil(report.safetyBackupFileName)
        XCTAssertTrue(report.safetyBackupFileName?.hasPrefix("EnergyLedger-Safety-") ?? false)
        XCTAssertTrue(report.safetyBackupFileName?.hasSuffix(".energybackup") ?? false)
        XCTAssertGreaterThan(report.safetyBackupSize, 0)

        // 数据库恢复：数量与 UUID 保留
        let txs = try fetch(Transaction.self, in: contextB)
        let cats = try fetch(Category.self, in: contextB)
        let monthly = try fetch(MonthlyBudget.self, in: contextB)
        let catBudgets = try fetch(CategoryBudget.self, in: contextB)
        let budgets = try fetch(Budget.self, in: contextB)
        let accounts = try fetch(Account.self, in: contextB)
        let rules = try fetch(MerchantRule.self, in: contextB)
        let userRules = try fetch(UserClassificationRule.self, in: contextB)
        let records = try fetch(ImportRecord.self, in: contextB)
        let pending = try fetch(PendingTransaction.self, in: contextB)
        let prefs = try fetch(CategoryPreference.self, in: contextB)

        XCTAssertEqual(txs.count, 5)
        XCTAssertEqual(cats.count, 3)
        XCTAssertEqual(monthly.count, 1)
        XCTAssertEqual(catBudgets.count, 1)
        XCTAssertEqual(budgets.count, 1)
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(userRules.count, 1)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(prefs.count, 1)

        XCTAssertEqual(Set(txs.map(\.id)), Set([t1ID, t2ID, t3ID, t4ID, t5ID]))
        XCTAssertEqual(Set(cats.map(\.id)), Set([foodID, petsID, incomeID]))
        let restoredT1 = txs.first { $0.id == t1ID }
        XCTAssertEqual(restoredT1?.amount, Decimal(string: "18.50"))
        XCTAssertEqual(restoredT1?.merchant, "某便利店")
        XCTAssertEqual(restoredT1?.categoryID, foodID)
        XCTAssertEqual(restoredT1?.paymentMethod, "零钱")
        XCTAssertEqual(restoredT1?.platform, "微信支付")
        XCTAssertEqual(restoredT1?.transactionIdentifier, "WX-0001")
        XCTAssertEqual(restoredT1?.remark, "午餐")
        XCTAssertEqual(restoredT1?.screenshotHash, "hash-1")
        XCTAssertEqual(restoredT1?.transactionDate, d(2026, 12, 25, 12, 0, 0))
        XCTAssertEqual(restoredT1?.isVerified, true)

        let restoredT4 = txs.first { $0.id == t4ID }
        XCTAssertEqual(restoredT4?.type, .transfer)
        XCTAssertEqual(restoredT4?.transferInAccount, "零钱")
        XCTAssertEqual(restoredT4?.transferOutAccount, "招商银行储蓄卡")

        let restoredT5 = txs.first { $0.id == t5ID }
        XCTAssertEqual(restoredT5?.type, .refund)
        XCTAssertEqual(restoredT5?.relatedTransactionID, t1ID)

        XCTAssertEqual(monthly.first?.id, monthlyBudgetID)
        XCTAssertEqual(monthly.first?.amount, Decimal(string: "3000"))
        XCTAssertEqual(catBudgets.first?.id, categoryBudgetID)
        XCTAssertEqual(catBudgets.first?.categoryID, petsID)
        XCTAssertEqual(budgets.first?.id, legacyBudgetID)
        XCTAssertEqual(accounts.first?.id, accountID)
        XCTAssertEqual(accounts.first?.balance, Decimal(string: "12345.67"))
        XCTAssertEqual(accounts.first?.lastFourDigits, "8888")
        XCTAssertEqual(rules.first?.id, merchantRuleID)
        XCTAssertEqual(rules.first?.categoryID, petsID)
        XCTAssertEqual(rules.first?.keywords, ["宠物店"])
        XCTAssertEqual(userRules.first?.id, userRuleID)
        XCTAssertEqual(userRules.first?.correctedCategoryID, petsID)
        XCTAssertEqual(userRules.first?.hitCount, 3)
        XCTAssertEqual(records.first?.id, importRecordID)
        XCTAssertEqual(records.first?.fileName, "wechat_bill.xlsx")
        XCTAssertEqual(records.first?.sheetName, "账单")
        XCTAssertEqual(prefs.first?.merchant, "星巴克")
        XCTAssertEqual(prefs.first?.categoryID, foodID)
        XCTAssertEqual(prefs.first?.hitCount, 4)

        // 附件恢复
        let restoredPending = pending.first
        XCTAssertEqual(restoredPending?.id, pendingID)
        XCTAssertEqual(restoredPending?.screenshotData, fixture.screenshot, "加密截图字节必须完整恢复")
        XCTAssertEqual(restoredPending?.isScreenshotEncrypted, true)
        XCTAssertEqual(restoredPending?.recognizedText, "支付失败 ¥88.00")
        XCTAssertEqual(restoredPending?.candidateAmount, Decimal(string: "88"))
        XCTAssertEqual(restoredPending?.candidateTransactionIdentifier, "WX-9999")
        XCTAssertEqual(restoredPending?.suggestedCategoryID, foodID)
        XCTAssertEqual(restoredPending?.failureReason, "金额不明确")

        // 设置恢复
        XCTAssertEqual(defaultsB.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool, false)
        XCTAssertEqual(defaultsB.object(forKey: AppConfiguration.DefaultsKey.successNotificationEnabled) as? Bool, true)
        XCTAssertEqual(defaultsB.object(forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled) as? Bool, false)
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.currency), "CNY")
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget), "2000")
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.appearance), "dark")
        XCTAssertEqual(defaultsB.double(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold), 0.9, accuracy: 0.0001)
        XCTAssertEqual(defaultsB.bool(forKey: AppConfiguration.DefaultsKey.setupCompleted), true)
        XCTAssertTrue(report.settingsRestored.contains("外观"))

        // 恢复后统计重建一致
        let range = FinanceCalculationService.monthRange(for: fixture.now, calendar: calendar)
        let summary = FinanceCalculationService.summary(transactions: txs, categories: cats,
                                                        in: range, calendar: calendar)
        XCTAssertEqual(summary.totalExpense, expectedSummary.totalExpense)
        XCTAssertEqual(summary.totalIncome, expectedSummary.totalIncome)
        XCTAssertEqual(summary.net, expectedSummary.net)
        XCTAssertEqual(summary.refundTotal, expectedSummary.refundTotal)
        XCTAssertEqual(summary.transactionCount, expectedSummary.transactionCount)
        XCTAssertEqual(report.monthExpenseAfter, BackupDecimalCodec.string(summary.totalExpense))
        XCTAssertEqual(report.monthIncomeAfter, BackupDecimalCodec.string(summary.totalIncome))

        // 恢复后预算重建一致
        let snapshot = FinanceCalculationService.budgetSnapshot(
            year: 2026, month: 12, transactions: txs, budgets: monthly,
            categoryBudgets: catBudgets, categories: cats, now: fixture.now, calendar: calendar
        )
        XCTAssertEqual(snapshot.totalBudget, Decimal(string: "3000"))
        XCTAssertEqual(snapshot.spent, expectedBudgetSpent)
        XCTAssertEqual(report.budgetSpentAfter, BackupDecimalCodec.string(snapshot.spent))
        let categorySnapshots = FinanceCalculationService.categoryBudgetSnapshots(
            year: 2026, month: 12, transactions: txs, categoryBudgets: catBudgets,
            categories: cats, calendar: calendar
        )
        XCTAssertEqual(categorySnapshots.count, 1)
        XCTAssertEqual(categorySnapshots.first?.categoryID, petsID)
        XCTAssertEqual(categorySnapshots.first?.budgetAmount, Decimal(string: "500"))
        XCTAssertNotNil(categorySnapshots.first?.spent)

        // 恢复后自定义分类 + 商户规则 + 学习规则可正常参与分类
        let merchantResult = CategoryClassifier.classify(
            merchant: "奇妙宠物店", type: .expense, categories: cats,
            preferences: prefs, userRules: userRules, merchantRules: rules
        )
        XCTAssertEqual(merchantResult.categoryID, petsID)
        XCTAssertEqual(merchantResult.source, "商户规则")
        let userResult = CategoryClassifier.classify(
            merchant: "街角咖啡", type: .expense, categories: cats,
            preferences: prefs, userRules: userRules, merchantRules: rules
        )
        XCTAssertEqual(userResult.categoryID, petsID)
        XCTAssertEqual(userResult.source, "用户规则")
        let prefResult = CategoryClassifier.classify(
            merchant: "星巴克", type: .expense, categories: cats,
            preferences: prefs, userRules: userRules, merchantRules: rules
        )
        XCTAssertEqual(prefResult.categoryID, foodID)
        XCTAssertEqual(prefResult.source, "用户偏好")
        let customCat = cats.first { $0.id == petsID }
        XCTAssertEqual(customCat?.name, "宠物")
        XCTAssertEqual(customCat?.keywords, ["宠物"])
    }

    // MARK: - 5A. 完整覆盖前安全备份 + 替换现有数据

    func testReplaceRestoreCreatesSafetyBackupOfExistingDataAndReplacesIt() throws {
        let contextA = try makeContext()
        let fixture = try seedFullFixture(context: contextA, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: contextA, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)
        let candidate = try BackupService.parse(data: backup.data)

        // 目标库已有旧数据与不同设置
        let contextB = try makeContext()
        let oldCategory = Category(name: "旧分类", icon: "tag.fill", color: "#8E8E93",
                                   type: .expense, keywords: ["旧"], sortOrder: 0)
        contextB.insert(oldCategory)
        let oldTx = Transaction(amount: Decimal(string: "66.60")!, type: .expense,
                                merchant: "旧账本标记", categoryID: oldCategory.id,
                                transactionDate: d(2026, 12, 24, 9, 0, 0))
        contextB.insert(oldTx)
        try contextB.save()
        defaultsB.set("light", forKey: AppConfiguration.DefaultsKey.appearance)
        defaultsB.set("EUR", forKey: AppConfiguration.DefaultsKey.currency)
        defaultsB.set(true, forKey: AppConfiguration.DefaultsKey.autoBookEnabled)

        let safetyDir = makeTempDirectory()
        let report = try restore(candidate, into: contextB, mode: .replaceAll,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertTrue(report.verificationPassed)
        XCTAssertEqual(report.attachmentsRestored, 1)

        // 恢复前自动创建当前数据安全备份
        guard let safetyName = report.safetyBackupFileName else {
            return XCTFail("完整覆盖前必须生成安全备份")
        }
        let safetyURL = safetyDir.appendingPathComponent(safetyName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: safetyURL.path))
        XCTAssertGreaterThan(report.safetyBackupSize, 0)
        let safetyData = try Data(contentsOf: safetyURL)
        XCTAssertEqual(safetyData.count, report.safetyBackupSize)
        let safetyCandidate = try BackupService.parse(data: safetyData)
        XCTAssertEqual(safetyCandidate.format, .energyBackup)
        XCTAssertEqual(safetyCandidate.snapshot.transactions.count, 1)
        XCTAssertEqual(safetyCandidate.snapshot.transactions.first?.merchant, "旧账本标记")
        XCTAssertEqual(safetyCandidate.snapshot.categories.count, 1)
        XCTAssertEqual(safetyCandidate.snapshot.categories.first?.name, "旧分类")

        // 原数据被完整替换（无残留、无半套数据）
        let txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 5)
        XCTAssertFalse(txs.contains { $0.id == oldTx.id })
        XCTAssertFalse(txs.contains { $0.merchant == "旧账本标记" })
        let cats = try fetch(Category.self, in: contextB)
        XCTAssertEqual(Set(cats.map(\.id)), Set([foodID, petsID, incomeID]))
        XCTAssertFalse(cats.contains { $0.name == "旧分类" })

        // 设置被备份覆盖
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.appearance), "dark")
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.currency), "CNY")
        XCTAssertEqual(defaultsB.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool, false)

        // 二次覆盖恢复（同一数据库、相同 UUID 重建）仍应成功且结果一致
        let reportAgain = try restore(candidate, into: contextB, mode: .replaceAll,
                                      defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertTrue(reportAgain.verificationPassed)
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, 5)
        XCTAssertEqual(try fetch(Category.self, in: contextB).count, 3)
        XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).count, 1)
        XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).first?.screenshotData, fixture.screenshot)
        XCTAssertNotNil(reportAgain.safetyBackupFileName)
        XCTAssertNotEqual(reportAgain.safetyBackupFileName, report.safetyBackupFileName)
    }

    // MARK: - 5B. 合并导入：去重、冲突策略、不修改设置

    func testMergeDeduplicatesByUuidAndHonorsConflictPolicies() throws {
        let contextA = try makeContext()
        let fixture = try seedFullFixture(context: contextA, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: contextA, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)
        let candidate = try BackupService.parse(data: backup.data)

        let contextB = try makeContext()
        let safetyDir = makeTempDirectory()
        _ = try restore(candidate, into: contextB, mode: .replaceAll,
                        defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)

        // 在 B 上制造差异：修改已有账单、删除并重建同月预算（不同 UUID）、新增两笔无关账单
        let txsBefore = try fetch(Transaction.self, in: contextB)
        if let t1 = txsBefore.first(where: { $0.id == t1ID }) {
            t1.amount = Decimal(string: "999")!
            t1.merchant = "被修改商户"
        }
        for mb in try fetch(MonthlyBudget.self, in: contextB) { contextB.delete(mb) }
        try contextB.save()
        contextB.insert(MonthlyBudget(id: UUID(), year: 2026, month: 12,
                                      amount: Decimal(string: "9999")!,
                                      createdAt: d(2026, 12, 1, 0, 0, 0),
                                      updatedAt: d(2026, 12, 1, 0, 0, 0)))
        let newTxID = UUID()
        let dupIdentTxID = UUID()
        contextB.insert(Transaction(id: newTxID, amount: Decimal(string: "7.70")!, type: .expense,
                                    merchant: "合并后新增账单", transactionDate: d(2026, 12, 24, 11, 0, 0),
                                    status: .posted, isVerified: true))
        contextB.insert(Transaction(id: dupIdentTxID, amount: Decimal(string: "66")!, type: .expense,
                                    merchant: "同编号新账单", transactionDate: d(2026, 12, 24, 11, 30, 0),
                                    transactionIdentifier: "WX-0001", status: .posted, isVerified: true))
        try contextB.save()

        defaultsB.set("light", forKey: AppConfiguration.DefaultsKey.appearance)
        defaultsB.set("JPY", forKey: AppConfiguration.DefaultsKey.currency)

        // ---- keepExisting ----
        let keep = try restore(candidate, into: contextB, mode: .merge, policy: .keepExisting,
                               defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertTrue(keep.verificationPassed,
                      "校验失败项：\(keep.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(keep.mode, .merge)
        XCTAssertEqual(keep.insertedTotal, 0, "备份中的全部记录已按 UUID 存在，不应重复插入")
        XCTAssertEqual(keep.updatedTotal, 0)
        XCTAssertEqual(keep.skippedCounts["transactions"], 5)
        XCTAssertEqual(keep.skippedCounts["categories"], 3)
        XCTAssertEqual(keep.skippedCounts["monthlyBudgets"], 1)
        XCTAssertEqual(keep.attachmentsRestored, 0)
        XCTAssertTrue(keep.warnings.contains { $0.contains("合并导入不会覆盖当前设置") })

        var txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 7, "新增的两笔无关账单必须保留")
        XCTAssertEqual(txs.first { $0.id == t1ID }?.amount, Decimal(string: "999"))
        XCTAssertEqual(txs.first { $0.id == t1ID }?.merchant, "被修改商户")
        XCTAssertTrue(txs.contains { $0.id == newTxID })
        XCTAssertTrue(txs.contains { $0.id == dupIdentTxID })
        XCTAssertEqual(try fetch(MonthlyBudget.self, in: contextB).first?.amount, Decimal(string: "9999"))
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.appearance), "light")
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.currency), "JPY")

        // ---- preferBackup ----
        let prefer = try restore(candidate, into: contextB, mode: .merge, policy: .preferBackup,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertTrue(prefer.verificationPassed,
                      "校验失败项：\(prefer.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(prefer.insertedTotal, 0)
        XCTAssertEqual(prefer.updatedCounts["transactions"], 5)
        XCTAssertEqual(prefer.updatedCounts["monthlyBudgets"], 1, "同月不同 UUID 的预算冲突也应以备份为准更新")
        XCTAssertEqual(prefer.updatedCounts["categories"], 3)
        XCTAssertEqual(prefer.skippedTotal, 0)

        txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 7, "无关的新账单不能被删除")
        XCTAssertEqual(txs.first { $0.id == t1ID }?.amount, Decimal(string: "18.50"))
        XCTAssertEqual(txs.first { $0.id == t1ID }?.merchant, "某便利店")
        XCTAssertTrue(txs.contains { $0.id == newTxID })
        let monthly = try fetch(MonthlyBudget.self, in: contextB)
        XCTAssertEqual(monthly.count, 1)
        XCTAssertEqual(monthly.first?.amount, Decimal(string: "3000"))
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.appearance), "light")
        XCTAssertEqual(defaultsB.string(forKey: AppConfiguration.DefaultsKey.currency), "JPY")
    }

    // MARK: - 5B-2. 交易唯一编号辅助去重 + 合并恢复附件

    func testMergeUsesTransactionIdentifierAuxiliaryDeduplicationAndRestoresAttachment() throws {
        let now = d(2026, 12, 25, 18, 0, 0)
        let yID = UUID()
        let zID = UUID()
        let xID = UUID()
        let smallPendingID = UUID()
        let screenshot = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03])

        let contextA = try makeContext()
        contextA.insert(Category(id: foodID, name: "餐饮美食", icon: "fork.knife", color: "#FF9500",
                                 type: .expense, keywords: ["餐饮"], sortOrder: 0))
        contextA.insert(Transaction(id: yID, amount: Decimal(string: "20")!, type: .expense,
                                    merchant: "备份账单", categoryID: foodID,
                                    transactionDate: d(2026, 12, 20, 12, 0, 0),
                                    transactionIdentifier: "DUP-1", status: .posted, isVerified: true))
        contextA.insert(Transaction(id: zID, amount: Decimal(string: "30")!, type: .expense,
                                    merchant: "备份新账单", categoryID: foodID,
                                    transactionDate: d(2026, 12, 21, 12, 0, 0),
                                    status: .posted, isVerified: true))
        contextA.insert(PendingTransaction(id: smallPendingID, recognizedText: "待处理",
                                           candidateAmount: Decimal(string: "45.5")!,
                                           screenshotData: screenshot, isScreenshotEncrypted: true,
                                           confidence: 0.6, createdAt: now))
        try contextA.save()
        let backup = try BackupService.createBackup(context: contextA, now: now, appVersion: "2.5.0",
                                                    defaults: defaultsA)
        let candidate = try BackupService.parse(data: backup.data)
        XCTAssertEqual(candidate.preview.attachmentCount, 1)

        let contextB = try makeContext()
        contextB.insert(Category(id: foodID, name: "餐饮美食", icon: "fork.knife", color: "#FF9500",
                                 type: .expense, keywords: ["餐饮"], sortOrder: 0))
        contextB.insert(Transaction(id: xID, amount: Decimal(string: "10")!, type: .expense,
                                    merchant: "现有账单", categoryID: foodID,
                                    transactionDate: d(2026, 12, 19, 12, 0, 0),
                                    transactionIdentifier: "DUP-1", status: .posted, isVerified: true))
        try contextB.save()

        let safetyDir = makeTempDirectory()
        // keepExisting：同编号不同 UUID 的备份账单单跳过，新账单插入，附件恢复
        let keep = try restore(candidate, into: contextB, mode: .merge, policy: .keepExisting,
                               defaults: defaultsB, safetyDirectory: safetyDir, now: now)
        XCTAssertTrue(keep.verificationPassed,
                      "校验失败项：\(keep.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(keep.insertedCounts["transactions"], 1)
        XCTAssertEqual(keep.skippedCounts["transactions"], 1)
        XCTAssertEqual(keep.remappedCategoryCount, 0)
        XCTAssertEqual(keep.attachmentsRestored, 1)

        var txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 2)
        XCTAssertEqual(txs.first { $0.id == xID }?.amount, Decimal(string: "10"))
        XCTAssertEqual(txs.first { $0.id == xID }?.merchant, "现有账单")
        XCTAssertFalse(txs.contains { $0.id == yID })
        XCTAssertTrue(txs.contains { $0.id == zID })
        let mergedPending = try fetch(PendingTransaction.self, in: contextB).first
        XCTAssertEqual(mergedPending?.id, smallPendingID)
        XCTAssertEqual(mergedPending?.screenshotData, screenshot)
        XCTAssertEqual(mergedPending?.candidateAmount, Decimal(string: "45.5"))

        // preferBackup：编号冲突时用备份内容更新现有记录，但保留现有 UUID
        let prefer = try restore(candidate, into: contextB, mode: .merge, policy: .preferBackup,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: now)
        XCTAssertTrue(prefer.verificationPassed,
                      "校验失败项：\(prefer.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(prefer.updatedCounts["transactions"], 2)
        XCTAssertEqual(prefer.insertedTotal, 0)
        XCTAssertEqual(prefer.skippedTotal, 0)
        txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 2)
        XCTAssertEqual(txs.first { $0.id == xID }?.amount, Decimal(string: "20"))
        XCTAssertEqual(txs.first { $0.id == xID }?.merchant, "备份账单")
        XCTAssertFalse(txs.contains { $0.id == yID }, "冲突时保留现有 UUID，不引入重复记录")
        XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).count, 1)
        XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).first?.screenshotData, screenshot)
    }

    // MARK: - 5B-3. 同名分类别名映射 + 规则引用重映射

    func testMergeRemapsSameNameCategoryReferencesForRulesAndBudgets() throws {
        let now = d(2026, 12, 1, 12, 0, 0)
        let travelID = UUID()
        let existingTravelID = UUID()
        let travelTxID = UUID()
        let travelRuleID = UUID()
        let travelBudgetID = UUID()

        let contextA = try makeContext()
        contextA.insert(Category(id: travelID, name: "旅行", icon: "airplane", color: "#007AFF",
                                 type: .expense, keywords: ["旅行"], sortOrder: 0))
        contextA.insert(Transaction(id: travelTxID, amount: Decimal(string: "88")!, type: .expense,
                                    merchant: "某旅行社", categoryID: travelID,
                                    transactionDate: d(2026, 12, 18, 12, 0, 0),
                                    transactionIdentifier: "TR-0001", status: .posted, isVerified: true))
        contextA.insert(MerchantRule(id: travelRuleID, merchantName: "旅行社", categoryID: travelID,
                                     direction: .expense, keywords: ["旅行"], isUserDefined: true,
                                     updatedAt: d(2026, 12, 1, 0, 0, 0)))
        contextA.insert(CategoryBudget(id: travelBudgetID, categoryID: travelID,
                                       amount: Decimal(string: "500")!, year: 2026, month: 12,
                                       createdAt: d(2026, 12, 1, 0, 0, 0),
                                       updatedAt: d(2026, 12, 1, 0, 0, 0)))
        try contextA.save()
        let backup = try BackupService.createBackup(context: contextA, now: now, appVersion: "2.5.0",
                                                    defaults: defaultsA)
        let candidate = try BackupService.parse(data: backup.data)

        // 目标库已有同名同类型但不同 UUID 的自定义分类
        let contextB = try makeContext()
        contextB.insert(Category(id: existingTravelID, name: "旅行", icon: "airplane", color: "#007AFF",
                                 type: .expense, keywords: ["旅行"], sortOrder: 0))
        try contextB.save()

        let safetyDir = makeTempDirectory()
        let report = try restore(candidate, into: contextB, mode: .merge, policy: .keepExisting,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: now)
        XCTAssertTrue(report.verificationPassed,
                      "校验失败项：\(report.verification.filter { !$0.passed }.map { "\($0.name): \($0.detail)" })")
        XCTAssertEqual(report.remappedCategoryCount, 1)
        XCTAssertEqual(report.skippedCounts["categories"], 1)
        XCTAssertNil(report.insertedCounts["categories"])
        XCTAssertEqual(report.insertedCounts["transactions"], 1)
        XCTAssertEqual(report.insertedCounts["merchantRules"], 1)
        XCTAssertEqual(report.insertedCounts["categoryBudgets"], 1)

        let cats = try fetch(Category.self, in: contextB)
        XCTAssertEqual(cats.count, 1)
        XCTAssertEqual(cats.first?.id, existingTravelID)
        let txs = try fetch(Transaction.self, in: contextB)
        XCTAssertEqual(txs.count, 1)
        XCTAssertEqual(txs.first?.categoryID, existingTravelID)
        let rules = try fetch(MerchantRule.self, in: contextB)
        XCTAssertEqual(rules.first?.categoryID, existingTravelID)
        let catBudgets = try fetch(CategoryBudget.self, in: contextB)
        XCTAssertEqual(catBudgets.first?.categoryID, existingTravelID)
        XCTAssertEqual(catBudgets.first?.amount, Decimal(string: "500"))

        let classified = CategoryClassifier.classify(merchant: "某旅行社门店", type: .expense,
                                                     categories: cats, preferences: [],
                                                     userRules: [], merchantRules: rules)
        XCTAssertEqual(classified.categoryID, existingTravelID)
        XCTAssertEqual(classified.categoryName, "旅行")
        XCTAssertEqual(classified.source, "商户规则")
    }

    // MARK: - 7. 重复导入幂等

    func testRepeatedMergeImportIsIdempotent() throws {
        let contextA = try makeContext()
        let fixture = try seedFullFixture(context: contextA, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: contextA, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)
        let candidate = try BackupService.parse(data: backup.data)

        let contextB = try makeContext()
        let safetyDir = makeTempDirectory()
        _ = try restore(candidate, into: contextB, mode: .replaceAll,
                        defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)

        for round in 1...2 {
            let report = try restore(candidate, into: contextB, mode: .merge, policy: .keepExisting,
                                     defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
            XCTAssertTrue(report.verificationPassed, "第 \(round) 次重复导入校验失败")
            XCTAssertEqual(report.insertedTotal, 0, "第 \(round) 次重复导入不应插入任何记录")
            XCTAssertEqual(report.updatedTotal, 0)
            XCTAssertEqual(report.skippedTotal, 17)
            XCTAssertEqual(report.skippedCounts["transactions"], 5)
            XCTAssertEqual(report.attachmentsRestored, 0)
            XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, 5)
            XCTAssertEqual(try fetch(Category.self, in: contextB).count, 3)
            XCTAssertEqual(try fetch(MonthlyBudget.self, in: contextB).count, 1)
            XCTAssertEqual(try fetch(CategoryBudget.self, in: contextB).count, 1)
            XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).count, 1)
            XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).first?.screenshotData, fixture.screenshot)
        }
    }

    // MARK: - 8/9. 损坏文件与不兼容版本拒绝

    func testCorruptedIncompleteAndTamperedArchivesAreRejected() throws {
        let context = try makeContext()
        let fixture = try seedFullFixture(context: context, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: context, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)
        let originalData = backup.data

        // 8a. 篡改 data.json 但不更新 checksums → checksumMismatch
        let tamperedData = try rebuiltArchive(from: originalData) { entries in
            var data = entries[BackupFormat.dataFile] ?? Data()
            data.append(Data(" ".utf8))
            entries[BackupFormat.dataFile] = data
        }
        if let err = backupError(try BackupService.parse(data: tamperedData)) {
            guard case .checksumMismatch(let file) = err else {
                return XCTFail("期望 checksumMismatch，实际 \(err)")
            }
            XCTAssertEqual(file, "data.json")
            XCTAssertTrue(err.errorDescription?.contains("SHA-256") ?? false)
        }

        // 8b. 原始字节随机损坏（无论解压失败还是校验失败都必须抛错而非崩溃）
        var corrupted = originalData
        let mid = corrupted.count / 2
        corrupted[mid] = corrupted[mid] ^ 0xFF
        if let err = backupError(try BackupService.parse(data: corrupted)) {
            let message = err.errorDescription ?? ""
            XCTAssertTrue(message.contains("备份"), "应给出明确中文原因：\(message)")
        }

        // 8c. 缺少 checksums.json
        let missingChecksums = try rebuiltArchive(from: originalData) { entries in
            entries.removeValue(forKey: BackupFormat.checksumsFile)
        }
        if let err = backupError(try BackupService.parse(data: missingChecksums)) {
            guard case .missingFile(let name) = err else {
                return XCTFail("期望 missingFile，实际 \(err)")
            }
            XCTAssertEqual(name, "checksums.json")
        }

        // 8d. 缺少 data.json
        let missingData = try rebuiltArchive(from: originalData) { entries in
            entries.removeValue(forKey: BackupFormat.dataFile)
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: missingData)) {
            guard case .missingFile(let name) = err else {
                return XCTFail("期望 missingFile，实际 \(err)")
            }
            XCTAssertEqual(name, "data.json")
        }

        // 8e. 多余未登记文件
        let extraFile = try rebuiltArchive(from: originalData) { entries in
            entries["evil.txt"] = Data("unexpected".utf8)
        }
        if let err = backupError(try BackupService.parse(data: extraFile)) {
            guard case .unexpectedFile(let name) = err else {
                return XCTFail("期望 unexpectedFile，实际 \(err)")
            }
            XCTAssertEqual(name, "evil.txt")
        }

        // 8f. 附件被删除但仍被待处理记录引用（同步修正 manifest 附件计数避免先命中数量不一致）
        let attachmentPath = "attachments/images/pending-\(pendingID.uuidString.lowercased()).bin"
        let missingAttachment = try rebuiltArchive(from: originalData) { entries in
            entries.removeValue(forKey: attachmentPath)
            try self.mutateManifest(&entries) { manifest in
                manifest.attachmentCounts["images"] = 0
            }
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: missingAttachment)) {
            guard case .missingFile(let name) = err else {
                return XCTFail("期望 missingFile，实际 \(err)")
            }
            XCTAssertEqual(name, attachmentPath)
        }

        // 8g. manifest 记录数量与 data.json 不一致
        let mismatchedManifest = try rebuiltArchive(from: originalData) { entries in
            try self.mutateManifest(&entries) { manifest in
                manifest.dataRecordCounts["transactions"] = 6
            }
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: mismatchedManifest)) {
            guard case .manifestMismatch(let reason) = err else {
                return XCTFail("期望 manifestMismatch，实际 \(err)")
            }
            XCTAssertTrue(reason.contains("transactions"))
        }

        // 8h. 归档内 checksums.json 被破坏（非 JSON）
        let badChecksums = try rebuiltArchive(from: originalData) { entries in
            entries[BackupFormat.checksumsFile] = Data("not-json".utf8)
        }
        if let err = backupError(try BackupService.parse(data: badChecksums)) {
            guard case .corruptArchive = err else {
                return XCTFail("期望 corruptArchive，实际 \(err)")
            }
        }

        // 8i. 非 ZIP / 截断 ZIP
        if let err = backupError(try BackupService.parse(data: Data([0x50, 0x4B, 0x03, 0x04]))) {
            XCTAssertFalse(err.errorDescription?.isEmpty ?? true)
        }
    }

    func testIncompatibleArchiveVersionsAreRejected() throws {
        let context = try makeContext()
        let fixture = try seedFullFixture(context: context, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: context, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)

        // 9a. 备份格式版本不兼容
        let futureFormat = try rebuiltArchive(from: backup.data) { entries in
            try self.mutateManifest(&entries) { manifest in
                manifest.backupFormatVersion = 99
            }
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: futureFormat)) {
            XCTAssertEqual(err, .unsupportedBackupVersion(99))
            XCTAssertTrue(err.errorDescription?.contains("升级") ?? false)
        }

        // 9b. 数据库结构版本不兼容
        let futureSchema = try rebuiltArchive(from: backup.data) { entries in
            try self.mutateManifest(&entries) { manifest in
                manifest.databaseSchemaVersion = 99
            }
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: futureSchema)) {
            XCTAssertEqual(err, .unsupportedSchemaVersion(99))
        }

        // 9c. data.json 内部格式版本与 manifest 不一致
        let badDocumentVersion = try rebuiltArchive(from: backup.data) { entries in
            guard let raw = entries[BackupFormat.dataFile],
                  var document = try? BackupCoding.dataDecoder().decode(BackupDataDocument.self, from: raw) else {
                throw BackupError.missingFile(BackupFormat.dataFile)
            }
            document.formatVersion = 99
            entries[BackupFormat.dataFile] = try BackupCoding.dataEncoder().encode(document)
            try self.resignChecksums(&entries)
        }
        if let err = backupError(try BackupService.parse(data: badDocumentVersion)) {
            XCTAssertEqual(err, .unsupportedBackupVersion(99))
        }
    }

    // MARK: - 7. 恢复失败保护：原数据库保持不变

    func testRestoreValidationFailureLeavesExistingDatabaseUntouched() throws {
        let contextA = try makeContext()
        let fixture = try seedFullFixture(context: contextA, defaults: defaultsA)
        let backup = try BackupService.createBackup(context: contextA, now: fixture.now,
                                                    appVersion: "2.5.0", defaults: defaultsA)
        let validCandidate = try BackupService.parse(data: backup.data)

        let contextB = try makeContext()
        let markerCategory = Category(name: "保留分类", icon: "tag.fill", color: "#8E8E93",
                                      type: .expense, keywords: [], sortOrder: 0)
        contextB.insert(markerCategory)
        contextB.insert(Transaction(amount: Decimal(string: "42.42")!, type: .expense,
                                    merchant: "失败保护标记", categoryID: markerCategory.id,
                                    transactionDate: d(2026, 12, 24, 12, 0, 0)))
        try contextB.save()
        let beforeCount = try fetch(Transaction.self, in: contextB).count
        let beforeCategoryCount = try fetch(Category.self, in: contextB).count

        // 候选被破坏：金额非法 → 在删除任何现有数据之前失败
        var invalidAmount = validCandidate
        invalidAmount.snapshot.transactions[0].amount = "NaN-amount"
        let safetyDir = makeTempDirectory()
        if let err = backupError(try restore(invalidAmount, into: contextB, mode: .replaceAll,
                                             defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)) {
            guard case .invalidRecord = err else { return XCTFail("期望 invalidRecord，实际 \(err)") }
            XCTAssertTrue(err.errorDescription?.contains("不是有效金额") ?? false)
        }
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, beforeCount)
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).first?.merchant, "失败保护标记")
        XCTAssertEqual(try fetch(Category.self, in: contextB).count, beforeCategoryCount)
        XCTAssertEqual(try fetch(PendingTransaction.self, in: contextB).count, 0)

        // 候选包含重复 UUID → duplicateIdentifier，原库不改
        var duplicate = validCandidate
        duplicate.snapshot.transactions.append(validCandidate.snapshot.transactions[0])
        if let err = backupError(try restore(duplicate, into: contextB, mode: .replaceAll,
                                             defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)) {
            guard case .duplicateIdentifier = err else { return XCTFail("期望 duplicateIdentifier，实际 \(err)") }
        }
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, beforeCount)
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).first?.merchant, "失败保护标记")

        // 失败时未写入安全备份文件（安全备份只在正式执行覆盖前创建）
        let filesAfterFailures = (try? FileManager.default.contentsOfDirectory(atPath: safetyDir.path)) ?? []
        XCTAssertTrue(filesAfterFailures.isEmpty)

        // 之后仍可重新尝试并成功恢复
        let report = try restore(validCandidate, into: contextB, mode: .replaceAll,
                                 defaults: defaultsB, safetyDirectory: safetyDir, now: fixture.now)
        XCTAssertTrue(report.verificationPassed)
        XCTAssertEqual(try fetch(Transaction.self, in: contextB).count, 5)
        let filesAfterSuccess = (try? FileManager.default.contentsOfDirectory(atPath: safetyDir.path)) ?? []
        XCTAssertEqual(filesAfterSuccess.count, 1)
    }

    // MARK: - 设置捕获/写回

    func testBackupSettingsCaptureApplyClampsAndPreservesMissingValues() throws {
        let a = makeDefaults()
        let b = makeDefaults()
        a.set(false, forKey: AppConfiguration.DefaultsKey.autoBookEnabled)
        a.set(true, forKey: AppConfiguration.DefaultsKey.successNotificationEnabled)
        a.set(false, forKey: AppConfiguration.DefaultsKey.budgetAlertEnabled)
        a.set(true, forKey: AppConfiguration.DefaultsKey.dailySummaryEnabled)
        a.set(false, forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled)
        a.set("USD", forKey: AppConfiguration.DefaultsKey.currency)
        a.set("1500.50", forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget)
        a.set(0.1, forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold)
        a.set("dark", forKey: AppConfiguration.DefaultsKey.appearance)
        a.set(true, forKey: AppConfiguration.DefaultsKey.setupCompleted)
        a.set(false, forKey: AppConfiguration.DefaultsKey.setupGuideShown)
        b.set("light", forKey: AppConfiguration.DefaultsKey.appearance)
        b.set(false, forKey: AppConfiguration.DefaultsKey.setupCompleted)

        let captured = BackupSettings.capture(from: a)
        XCTAssertEqual(captured.autoBookEnabled, false)
        XCTAssertEqual(captured.successNotificationEnabled, true)
        XCTAssertEqual(captured.budgetAlertEnabled, false)
        XCTAssertEqual(captured.dailySummaryEnabled, true)
        XCTAssertEqual(captured.monthlyReportEnabled, false)
        XCTAssertEqual(captured.currency, "USD")
        XCTAssertEqual(captured.defaultMonthlyBudget, "1500.50")
        XCTAssertEqual(captured.budgetWarningThreshold ?? -1, 0.1, accuracy: 0.0001)
        XCTAssertEqual(captured.appearance, "dark")
        XCTAssertEqual(captured.setupCompleted, true)
        XCTAssertEqual(captured.setupGuideShown, false)

        let applied = captured.apply(to: b)
        XCTAssertTrue(applied.contains("外观"))
        XCTAssertEqual(b.string(forKey: AppConfiguration.DefaultsKey.currency), "USD")
        XCTAssertEqual(b.string(forKey: AppConfiguration.DefaultsKey.defaultMonthlyBudget), "1500.50")
        XCTAssertEqual(b.string(forKey: AppConfiguration.DefaultsKey.appearance), "dark")
        XCTAssertEqual(b.double(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold), 0.5, accuracy: 0.0001,
                       "低于 0.5 的阈值应被钳制到 0.5")
        XCTAssertEqual(b.object(forKey: AppConfiguration.DefaultsKey.autoBookEnabled) as? Bool, false)
        XCTAssertEqual(b.object(forKey: AppConfiguration.DefaultsKey.monthlyReportEnabled) as? Bool, false)
        XCTAssertEqual(b.bool(forKey: AppConfiguration.DefaultsKey.setupCompleted), true)
        XCTAssertEqual(b.bool(forKey: AppConfiguration.DefaultsKey.setupGuideShown), false)

        // 缺失字段保持当前值不被清空
        let c = makeDefaults()
        c.set("CNY", forKey: AppConfiguration.DefaultsKey.currency)
        c.set("system", forKey: AppConfiguration.DefaultsKey.appearance)
        let appliedPartial = BackupSettings().apply(to: c)
        XCTAssertTrue(appliedPartial.isEmpty)
        XCTAssertEqual(c.string(forKey: AppConfiguration.DefaultsKey.currency), "CNY")
        XCTAssertEqual(c.string(forKey: AppConfiguration.DefaultsKey.appearance), "system")

        // 非法外观不写入；阈值上限钳制 0.95
        var invalid = BackupSettings()
        invalid.appearance = "neon"
        invalid.budgetWarningThreshold = 0.99
        invalid.currency = ""
        let d = makeDefaults()
        let appliedInvalid = invalid.apply(to: d)
        XCTAssertFalse(appliedInvalid.contains("外观"))
        XCTAssertFalse(appliedInvalid.contains("默认货币"))
        XCTAssertNil(d.object(forKey: AppConfiguration.DefaultsKey.appearance))
        XCTAssertNil(d.object(forKey: AppConfiguration.DefaultsKey.currency))
        XCTAssertEqual(d.double(forKey: AppConfiguration.DefaultsKey.budgetWarningThreshold), 0.95, accuracy: 0.0001)

        // 非敏感的系统态键不随设置迁移
        a.set(true, forKey: AppConfiguration.DefaultsKey.lastTestSucceeded)
        a.set("2026-12-25", forKey: AppConfiguration.DefaultsKey.lastTestDate)
        let encoded = String(data: try BackupCoding.manifestEncoder().encode(BackupSettings.capture(from: a)),
                             encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains("last_manual_test"))
        XCTAssertFalse(encoded.contains("keychain"))
        XCTAssertFalse(encoded.contains("app_lock_enabled"))
    }
}
