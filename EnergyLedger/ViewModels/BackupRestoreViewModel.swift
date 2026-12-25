import Foundation
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

extension UTType {
    /// 完整备份归档类型（对应 Info.plist 中 UTExportedTypeDeclarations）
    static let energyBackup = UTType(exportedAs: "com.energyledger.energybackup", conformingTo: .zip)
}

struct BackupFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.energyBackup, .json, .data, .zip] }

    var data: Data

    init(_ data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupFileExport: Identifiable {
    let id = UUID()
    var data: Data
    var fileName: String
    var isJSON: Bool
    var createdAt: Date
    var totalRecords: Int
}

enum BackupFormatting {
    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func money(_ amountText: String, showSymbol: Bool = true) -> String {
        guard let value = BackupDecimalCodec.decimal(amountText) else { return amountText }
        return MoneyFormatter.string(value, showSymbol: showSymbol)
    }

    static let entityLabels: [(key: String, title: String)] = [
        ("transactions", "账单"),
        ("categories", "分类"),
        ("monthlyBudgets", "月度预算"),
        ("categoryBudgets", "分类预算"),
        ("budgets", "旧版预算"),
        ("merchantRules", "商户规则"),
        ("userClassificationRules", "分类学习规则"),
        ("accounts", "账户"),
        ("importRecords", "导入记录"),
        ("pendingTransactions", "待处理队列"),
        ("categoryPreferences", "商户分类偏好")
    ]

    static func label(_ key: String) -> String {
        entityLabels.first { $0.key == key }?.title ?? key
    }
}

@MainActor
final class BackupRestoreViewModel: ObservableObject {
    @Published var isWorking = false
    @Published var progressValue: Double = 0
    @Published var progressText = ""
    @Published var errorMessage: String?
    /// 失败分类标题（文件无法读取 / 文件格式错误 / JSON 解析失败 / 版本不兼容 / 数据模型转换失败 / 数据库写入失败）
    @Published var failureTitle: String?
    @Published var statusMessage: String?
    @Published var preview: BackupImportCandidate?
    @Published var report: BackupRestoreReport?
    @Published var pendingExport: BackupFileExport?

    // 上次完整备份信息（持久化在 UserDefaults 的独立元数据键；不随备份迁移）
    @Published var lastBackupDate: Date?
    @Published var lastBackupFileName: String?
    @Published var lastBackupSize: Int = 0
    @Published var lastBackupRecordCount: Int = 0
    @Published var lastBackupStatus: String = "尚未创建完整备份"

    // 当前待备份数据数量
    @Published var currentTransactions = 0
    @Published var currentCategories = 0
    @Published var currentBudgets = 0
    @Published var currentRules = 0
    @Published var currentAttachments = 0
    @Published var currentAccounts = 0

    private enum MetaKey {
        static let date = "energyledger.backup.meta.lastDate"
        static let name = "energyledger.backup.meta.lastName"
        static let size = "energyledger.backup.meta.lastSize"
        static let records = "energyledger.backup.meta.lastRecords"
        static let status = "energyledger.backup.meta.lastStatus"
    }

    init() {
        let defaults = UserDefaults.standard
        lastBackupDate = defaults.object(forKey: MetaKey.date) as? Date
        lastBackupFileName = defaults.string(forKey: MetaKey.name)
        lastBackupSize = defaults.integer(forKey: MetaKey.size)
        lastBackupRecordCount = defaults.integer(forKey: MetaKey.records)
        if let saved = defaults.string(forKey: MetaKey.status) {
            lastBackupStatus = saved
        }
    }

    // MARK: 数量刷新

    func refreshCounts(context: ModelContext) {
        currentTransactions = (try? context.fetchCount(FetchDescriptor<Transaction>())) ?? 0
        currentCategories = (try? context.fetchCount(FetchDescriptor<Category>())) ?? 0
        let monthly = (try? context.fetchCount(FetchDescriptor<MonthlyBudget>())) ?? 0
        let categoryBudgets = (try? context.fetchCount(FetchDescriptor<CategoryBudget>())) ?? 0
        let legacy = (try? context.fetchCount(FetchDescriptor<Budget>())) ?? 0
        currentBudgets = monthly + categoryBudgets + legacy
        let merchantRules = (try? context.fetchCount(FetchDescriptor<MerchantRule>())) ?? 0
        let userRules = (try? context.fetchCount(FetchDescriptor<UserClassificationRule>())) ?? 0
        currentRules = merchantRules + userRules
        let pending = (try? context.fetch(FetchDescriptor<PendingTransaction>())) ?? []
        currentAttachments = pending.filter { $0.screenshotData != nil }.count
        currentAccounts = (try? context.fetchCount(FetchDescriptor<Account>())) ?? 0
    }

    // MARK: 完整备份导出

    func createBackup(context: ModelContext) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        defer { isWorking = false }
        setProgress("正在读取 SwiftData 全部实体并创建一致性快照…", 0.18)
        await Task.yield()
        do {
            let result = try BackupService.createBackup(context: context, now: Date(), defaults: .standard)
            setProgress("正在生成 manifest.json、data.json 与 SHA-256 校验文件…", 0.62)
            await Task.yield()
            let payload = BackupFileExport(
                data: result.data, fileName: result.fileName, isJSON: false,
                createdAt: result.manifest.backupCreatedAt, totalRecords: result.totalRecords
            )
            pendingExport = payload
            lastBackupDate = result.manifest.backupCreatedAt
            lastBackupFileName = result.fileName
            lastBackupSize = result.data.count
            lastBackupRecordCount = result.totalRecords
            lastBackupStatus = "等待选择保存位置…"
            persistMetadata()
            setProgress("归档已生成（\(result.data.count / 1024) KB），正在打开系统文件导出界面…", 1.0)
            refreshCounts(context: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: 独立 JSON 导出

    func prepareJSONExport(context: ModelContext) {
        errorMessage = nil
        statusMessage = nil
        do {
            let result = try BackupService.createJSONExport(context: context, now: Date(), defaults: .standard)
            pendingExport = BackupFileExport(
                data: result.data, fileName: result.fileName, isJSON: true,
                createdAt: Date(), totalRecords: result.snapshot.totalRecords
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: 保存结果回调

    func finishExport(_ result: Result<URL, Error>) {
        guard let payload = pendingExport else { return }
        switch result {
        case .success(let url):
            let savedName = url.lastPathComponent
            if payload.isJSON {
                statusMessage = "JSON 已导出：\(savedName)（\(BackupFormatting.bytes(payload.data.count))），仅包含数据与设置，不含附件。"
            } else {
                let folder = url.deletingLastPathComponent().lastPathComponent
                lastBackupFileName = savedName
                lastBackupSize = payload.data.count
                lastBackupRecordCount = payload.totalRecords
                lastBackupStatus = "已保存到 \(folder.isEmpty ? "所选位置" : folder)/\(savedName)"
                persistMetadata()
                statusMessage = "完整备份已保存：\(savedName) · \(BackupFormatting.bytes(payload.data.count)) · \(payload.totalRecords) 条记录"
            }
            errorMessage = nil
        case .failure(let error):
            if isCancellation(error) {
                if payload.isJSON {
                    statusMessage = "已取消导出 JSON。"
                } else {
                    lastBackupStatus = "已取消保存（备份文件尚未写入外部位置）"
                    persistMetadata()
                    statusMessage = "已取消保存完整备份。"
                }
            } else {
                if payload.isJSON {
                    errorMessage = "保存 JSON 失败：\(error.localizedDescription)"
                } else {
                    lastBackupStatus = "保存失败：\(error.localizedDescription)"
                    persistMetadata()
                    errorMessage = "保存完整备份失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.code == NSUserCancelledError || ns.code == 3072
    }

    // MARK: 导入解析（先预览，不立即写入）

    /// 系统文件选择器返回 URL 后的入口：复制到临时目录 → 识别格式 → 解析迁移 → 展示恢复预览。
    /// 不会在解析阶段写入数据库；真正恢复必须在预览页由用户确认恢复方式后执行。
    func handlePickedURL(_ url: URL, context: ModelContext) {
        Task { await self.importFile(url: url, context: context) }
    }

    func handlePickerFailure(_ error: Error) {
        failureTitle = "文件无法读取"
        errorMessage = "无法打开所选文件：\(error.localizedDescription)"
    }

    func importFile(url: URL, context: ModelContext) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        failureTitle = nil
        statusMessage = nil
        report = nil
        let startedAt = Date()
        defer { isWorking = false }
        setProgress("正在读取「\(url.lastPathComponent)」并复制到应用临时目录…", 0.12)
        await Task.yield()
        do {
            let staged = try BackupImportFileStaging.stage(url: url)
            defer { try? FileManager.default.removeItem(at: staged.stagedURL) }
            setProgress("已读取 \(BackupFormatting.bytes(staged.byteCount))，正在识别格式与备份版本…", 0.4)
            await Task.yield()
            let candidate = try BackupService.parse(data: staged.data, fileName: staged.fileName, now: Date())
            setProgress("正在解析并校验金额、分类关联、重复标识与数据模型…", 0.8)
            await Task.yield()
            // 确保系统文件选择器的关闭动画已结束，避免恢复预览 Sheet 与选择器退场冲突
            let elapsed = Date().timeIntervalSince(startedAt)
            if elapsed < 0.65 {
                try? await Task.sleep(nanoseconds: UInt64((0.65 - elapsed) * 1_000_000_000))
            }
            setProgress("校验通过：共 \(candidate.preview.transactionCount) 笔账单，等待确认恢复方式。", 1.0)
            preview = candidate
        } catch {
            let backup = error as? BackupError
            failureTitle = backup?.categoryTitle ?? "导入失败"
            errorMessage = backup?.errorDescription ?? "导入失败：\(error.localizedDescription)"
        }
    }

    // MARK: 执行恢复

    func restore(candidate: BackupImportCandidate, options: BackupRestoreOptions, context: ModelContext) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        setProgress(options.mode == .replaceAll
                    ? "正在创建当前数据安全备份，并准备完整覆盖恢复…"
                    : "正在按 UUID / 唯一编号去重并合并数据…", 0.35)
        await Task.yield()
        do {
            setProgress("正在写入数据库并提交事务…", 0.7)
            await Task.yield()
            let result = try BackupRestoreService.restore(
                candidate: candidate, context: context, options: options,
                now: Date(), defaults: .standard
            )
            setProgress("恢复完成，正在核对数量、关联、统计与预算…", 0.95)
            await Task.yield()
            errorMessage = nil
            failureTitle = nil
            report = result
            refreshCounts(context: context)
            setProgress(result.verificationPassed ? "恢复完成，全部校验通过。" : "恢复完成，但有校验项未通过，请查看报告。", 1.0)
        } catch {
            let backup = error as? BackupError
            failureTitle = backup?.categoryTitle ?? "恢复失败"
            errorMessage = backup?.errorDescription ?? "恢复失败：\(error.localizedDescription)"
            refreshCounts(context: context)
        }
    }

    func dismissFlow() {
        preview = nil
        report = nil
        errorMessage = nil
        failureTitle = nil
    }

    func clearStatus() {
        statusMessage = nil
        errorMessage = nil
        failureTitle = nil
    }

    // MARK: 元数据

    private func setProgress(_ text: String, _ value: Double) {
        progressText = text
        progressValue = value
    }

    private func persistMetadata() {
        let defaults = UserDefaults.standard
        if let lastBackupDate { defaults.set(lastBackupDate, forKey: MetaKey.date) }
        defaults.set(lastBackupFileName, forKey: MetaKey.name)
        defaults.set(lastBackupSize, forKey: MetaKey.size)
        defaults.set(lastBackupRecordCount, forKey: MetaKey.records)
        defaults.set(lastBackupStatus, forKey: MetaKey.status)
    }
}
