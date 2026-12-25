import SwiftUI
import SwiftData
import UniformTypeIdentifiers

extension BackupImportCandidate: Identifiable {
    var id: String { "\(format.rawValue)-\(manifest.backupCreatedAt.timeIntervalSince1970)-\(preview.transactionCount)-\(preview.categoryCount)" }
}

// MARK: - 备份与恢复主页面

struct BackupRestoreView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject var settings: SettingsViewModel
    @StateObject private var vm = BackupRestoreViewModel()

    @State private var showExporter = false
    @State private var showImporter = false

    /// 导入文件选择器统一类型（不随入口切换）：
    /// - `.json`：旧版 v1 / 新版 v2 独立 JSON 备份
    /// - `.energyBackup`：新版 .energybackup 完整备份
    /// - `.zip` / `.data`（public.data）：被改名、经其它 App 转存或扩展名未注册的备份文件也必须可见可选，
    ///   避免出现“文件不是灰的但点不中”；文件内容由 BackupService.parse 严格校验并给出中文失败原因。
    static let importAllowedTypes: [UTType] = [.energyBackup, .json, .zip, .data]

    var body: some View {
        List {
            backupSection
            currentDataSection
            restoreSection
            if let status = vm.statusMessage { statusSection(status) }
            if let error = vm.errorMessage, vm.preview == nil { errorSection(error) }
            guideSection
            safetySection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vm.refreshCounts(context: context) }
        .onChange(of: vm.report?.id) { _, newValue in
            if newValue != nil { settings.refresh() }
        }
        .sheet(item: $vm.preview) { candidate in
            BackupFlowSheet(candidate: candidate, vm: vm)
        }
        .fileExporter(
            isPresented: $showExporter,
            document: vm.pendingExport.map { BackupFileDocument($0.data) },
            contentType: vm.pendingExport?.isJSON == true ? .json : .energyBackup,
            defaultFilename: vm.pendingExport?.fileName ?? "EnergyLedger-Backup.energybackup"
        ) { result in
            vm.finishExport(result)
            vm.refreshCounts(context: context)
        }
        // 使用 UIKit 文档选择器（asCopy: true，见 BackupDocumentPickerHost）：
        // 由系统把 iCloud Drive / 文件 App / 第三方提供商的文件复制到 App 临时目录，
        // 不依赖 File Provider 的原地开放权限（SwiftUI 的文件导入器在该场景下会出现选不中/读不到）。
        .background(
            BackupDocumentPickerHost(
                isPresented: showImporter,
                allowedContentTypes: Self.importAllowedTypes,
                onPick: { result in
                    switch result {
                    case .success(let url):
                        vm.handlePickedURL(url, context: context)
                    case .failure(let error):
                        vm.handlePickerFailure(error)
                    }
                },
                onDismiss: { showImporter = false }
            )
            .accessibilityHidden(true)
        )
        .alert(vm.failureTitle ?? "导入失败", isPresented: importFailureAlert) {
            Button("知道了", role: .cancel) { vm.clearStatus() }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    /// 仅当导入阶段失败（尚未显示恢复预览/报告）时弹出明确错误提示；
    /// 恢复阶段的错误在恢复流程 Sheet 内就地显示并支持重试。
    private var importFailureAlert: Binding<Bool> {
        Binding(
            get: { vm.preview == nil && vm.report == nil && vm.errorMessage != nil },
            set: { newValue in
                if !newValue { vm.clearStatus() }
            }
        )
    }

    // MARK: 备份区域

    private var backupSection: some View {
        Section {
            Button {
                Task {
                    await vm.createBackup(context: context)
                    if vm.pendingExport?.isJSON == false { showExporter = true }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.fill").foregroundStyle(AppTheme.energyBlue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("创建完整备份").font(.body.weight(.medium)).foregroundStyle(AppTheme.primaryText)
                        Text("导出全部数据、设置与附件为 .energybackup（ZIP + SHA-256）")
                            .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    if vm.isWorking { ProgressView() }
                }
            }
            .disabled(vm.isWorking)

            Button {
                vm.prepareJSONExport(context: context)
                if vm.pendingExport?.isJSON == true { showExporter = true }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "curlybraces").foregroundStyle(AppTheme.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导出 JSON").font(.body).foregroundStyle(AppTheme.primaryText)
                        Text("仅用于数据交换与查看；不含待处理截图等附件")
                            .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                }
            }
            .disabled(vm.isWorking)

            if vm.isWorking {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: vm.progressValue)
                    Text(vm.progressText).font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                .padding(.vertical, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("上次备份时间").font(.caption).foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Text(vm.lastBackupDate.map(BackupFormatting.dateTime) ?? "尚未创建")
                        .font(.caption.weight(.medium)).foregroundStyle(AppTheme.primaryText)
                }
                if let name = vm.lastBackupFileName {
                    HStack {
                        Text("备份文件").font(.caption).foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(name).font(.caption).foregroundStyle(AppTheme.primaryText).lineLimit(1).truncationMode(.middle)
                    }
                }
                if vm.lastBackupSize > 0 {
                    HStack {
                        Text("文件大小").font(.caption).foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text(BackupFormatting.bytes(vm.lastBackupSize)).font(.caption).foregroundStyle(AppTheme.primaryText)
                    }
                }
                if vm.lastBackupRecordCount > 0 {
                    HStack {
                        Text("备份记录数量").font(.caption).foregroundStyle(AppTheme.secondaryText)
                        Spacer()
                        Text("\(vm.lastBackupRecordCount) 条").font(.caption).foregroundStyle(AppTheme.primaryText)
                    }
                }
                HStack(alignment: .top) {
                    Text("保存状态").font(.caption).foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Text(vm.lastBackupStatus)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(vm.lastBackupStatus.contains("已保存") ? AppTheme.incomeGreen : AppTheme.secondaryText)
                        .multilineTextAlignment(.trailing)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("备份")
        } footer: {
            Text("点击「创建完整备份」后会打开系统文件导出界面，由你选择保存到 iCloud Drive 或「文件」App，不会只留在 App 沙盒内。")
        }
    }

    // MARK: 当前备份数据数量

    private var currentDataSection: some View {
        Section {
            countRow("账单数量", "\(vm.currentTransactions) 笔")
            countRow("分类数量", "\(vm.currentCategories) 个")
            countRow("预算数量", "\(vm.currentBudgets) 条")
            countRow("商户与分类规则", "\(vm.currentRules) 条")
            countRow("待处理加密截图附件", "\(vm.currentAttachments) 个")
            countRow("账户", "\(vm.currentAccounts) 个")
        } header: {
            Text("当前数据（将被备份）")
        } footer: {
            Text("完整备份包含全部 SwiftData 实体（账单、分类、预算、商户规则、学习规则、账户、导入记录、待处理队列、分类偏好）与可移植用户设置。原始截图在入账成功后不保留；语音录音不落盘；Face ID 开关等钥匙串凭据不会导出。")
        }
    }

    private func countRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundStyle(AppTheme.primaryText)
            Spacer()
            Text(value).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.energyBlue).monospacedDigit()
        }
    }

    // MARK: 恢复区域

    private var restoreSection: some View {
        Section {
            Button {
                showImporter = true
            } label: {
                Label("导入完整备份（.energybackup / .json）", systemImage: "square.and.arrow.down.on.square")
                    .foregroundStyle(AppTheme.primaryText)
            }
            .disabled(vm.isWorking)
            Button {
                showImporter = true
            } label: {
                Label("导入旧版 JSON 备份", systemImage: "doc.badge.arrow.up")
                    .foregroundStyle(AppTheme.primaryText)
            }
            .disabled(vm.isWorking)
            if vm.isWorking {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: vm.progressValue)
                    Text(vm.progressText).font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }
            Text("选择文件后先解析并显示恢复预览（账单 / 分类 / 预算 / 规则 / 附件数量），确认恢复方式后才写入数据库；不会选择文件后立即覆盖当前数据。")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        } header: {
            Text("恢复")
        } footer: {
            Text("两个入口都使用系统文档选择器，同时支持 .json 与 .energybackup（以及被改名/转存的文件）。选择后会先把文件复制到应用临时目录再解析，iCloud Drive 与第三方文件提供商的文件也能正常选中读取。文件内容自动识别格式：损坏、空文件、格式错误、版本不兼容或缺少附件的文件会被拒绝并说明具体原因。")
        }
    }

    // MARK: 恢复说明

    private var guideSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("完整覆盖恢复").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primaryText)
                Text("用备份中的完整数据替换当前账本，适用于卸载重装后恢复。恢复前会自动创建一次当前数据的安全备份；保留 UUID 与关联关系，恢复后重建统计与预算。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("合并导入").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primaryText)
                Text("把备份合并进当前账本：按 UUID 去重，并按交易唯一编号辅助去重，不覆盖无关的新账单；冲突时可选择「保留现有数据」或「以备份为准」；同名同类型自定义分类会复用现有 ID；不修改当前设置。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("恢复后需重新配置的项目").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.primaryText)
                Text("Face ID 应用锁与待处理截图加密密钥保存在本机钥匙串，不随备份迁移；通知权限、相机/麦克风/相册/语音识别系统授权，以及快捷指令与「轻点背面」绑定需在新安装环境重新授权或创建。恢复完成后会自动验证数量、关联、统计与预算并显示报告。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        } header: {
            Text("恢复方式与说明")
        }
    }

    // MARK: 安全提示

    private var safetySection: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill").foregroundStyle(AppTheme.expenseRed)
                Text("备份文件请保存在「文件」App、iCloud Drive 或其他 App 沙盒之外的位置。卸载应用前，请务必确认备份文件已经成功保存，并能在「文件」App 中打开看到。App 内部自动安全备份只用于恢复失败时兜底，卸载应用会一并删除。")
                    .font(.caption).foregroundStyle(AppTheme.primaryText)
            }
        } header: {
            Text("安全提示")
        }
    }

    private func statusSection(_ status: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(AppTheme.incomeGreen)
                Text(status).font(.caption).foregroundStyle(AppTheme.primaryText)
            }
        }
    }

    private func errorSection(_ error: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(AppTheme.expenseRed)
                Text(error).font(.caption).foregroundStyle(AppTheme.primaryText)
            }
        }
    }
}

// MARK: - 导入预览 / 恢复方式 / 结果 单页流程

private struct BackupFlowSheet: View {
    @Environment(\.modelContext) private var context
    let candidate: BackupImportCandidate
    @ObservedObject var vm: BackupRestoreViewModel

    @State private var mode: BackupRestoreMode = .merge
    @State private var policy: BackupMergePolicy = .keepExisting

    var body: some View {
        NavigationStack {
            Group {
                if let report = vm.report {
                    BackupReportContent(report: report)
                } else {
                    previewList
                }
            }
            .navigationTitle(vm.report == nil ? "恢复预览" : "恢复完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if vm.report != nil {
                        Button("完成") { vm.dismissFlow() }
                    } else {
                        Button("取消") { vm.dismissFlow() }.disabled(vm.isWorking)
                    }
                }
            }
            .interactiveDismissDisabled(vm.isWorking)
        }
    }

    private var previewList: some View {
        List {
            Section("备份信息") {
                row("备份格式", candidate.preview.format.displayName)
                row("备份创建时间", BackupFormatting.dateTime(candidate.preview.createdAt))
                row("备份应用版本", candidate.preview.appVersion)
                row("数据版本", "v\(candidate.preview.databaseSchemaVersion) · 备份格式 v\(candidate.manifest.backupFormatVersion)")
                row("默认货币", candidate.preview.currency)
            }

            Section("恢复预览（真实内容统计）") {
                row("账单数量", "\(candidate.preview.transactionCount) 笔")
                row("收入数量", "\(candidate.preview.incomeCount) 笔")
                row("支出数量", "\(candidate.preview.expenseCount) 笔")
                row("转账数量", "\(candidate.preview.transferCount) 笔")
                row("退款数量", "\(candidate.preview.refundCount) 笔")
                row("分类数量", "\(candidate.preview.categoryCount) 个")
                row("预算数量", "\(candidate.preview.budgetCount) 条")
                row("商户规则数量", "\(candidate.preview.merchantRuleCount) 条（含分类学习规则）")
                row("附件数量", "\(candidate.preview.attachmentCount) 个")
                row("待处理队列", "\(candidate.preview.pendingCount) 条")
                row("其他记录", "账户 \(candidate.preview.accountCount) · 导入记录 \(candidate.preview.importRecordCount) · 商户偏好 \(candidate.preview.preferenceCount)")
            }

            ForEach(candidate.preview.notes, id: \.self) { note in
                Section {
                    Text(note).font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }

            if !candidate.warnings.isEmpty {
                Section("提示") {
                    ForEach(Array(candidate.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.caption).foregroundStyle(AppTheme.expenseRed)
                    }
                }
            }

            Section("选择恢复方式") {
                Picker("恢复方式", selection: $mode) {
                    ForEach(BackupRestoreMode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(vm.isWorking)
                Text(mode.detail).font(.caption).foregroundStyle(AppTheme.secondaryText)

                if mode == .merge {
                    Picker("冲突处理策略", selection: $policy) {
                        ForEach(BackupMergePolicy.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(vm.isWorking)
                    Text(policy.detail).font(.caption).foregroundStyle(AppTheme.secondaryText)
                } else {
                    Text("⚠️ 完整覆盖恢复会用备份内容替换当前全部账单、分类、预算、规则与附件。恢复前会自动创建一次当前数据的安全备份，若写入失败会保留原始数据库。")
                        .font(.caption).foregroundStyle(AppTheme.expenseRed)
                }
            }

            if vm.isWorking {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: vm.progressValue)
                        Text(vm.progressText).font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                }
            }

            if let error = vm.errorMessage {
                Section(vm.failureTitle ?? "恢复失败") {
                    Text(error).font(.caption).foregroundStyle(AppTheme.expenseRed)
                    Text("原始数据库已保留（未发生部分覆盖），你可以重新尝试或取消。").font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section {
                Button {
                    Task {
                        await vm.restore(
                            candidate: candidate,
                            options: BackupRestoreOptions(mode: mode, mergePolicy: policy, safetyBackupDirectory: nil),
                            context: context
                        )
                    }
                } label: {
                    HStack {
                        Spacer()
                        Text(vm.isWorking ? "正在恢复…" : (vm.errorMessage == nil ? "开始恢复" : "重试恢复"))
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(vm.isWorking)
            } footer: {
                Text("恢复完成后会自动校验账单/分类/预算/规则/附件数量、数据关联、统计与预算重建，并显示恢复报告。")
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).font(.subheadline).foregroundStyle(AppTheme.secondaryText)
            Spacer(minLength: 12)
            Text(value).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 恢复报告

private struct BackupReportContent: View {
    let report: BackupRestoreReport

    var body: some View {
        List {
            Section("恢复结果") {
                row("恢复方式", report.mode.title)
                if report.mode == .merge {
                    row("冲突策略", report.mergePolicy.title)
                }
                row("完成时间", BackupFormatting.dateTime(report.restoredAt))
                HStack {
                    Text("恢复后校验").font(.subheadline).foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Text(report.verificationPassed ? "全部通过" : "有校验项未通过")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(report.verificationPassed ? AppTheme.incomeGreen : AppTheme.expenseRed)
                }
            }

            Section("写入统计") {
                ForEach(BackupFormatting.entityLabels, id: \.key) { item in
                    let ins = report.insertedCounts[item.key] ?? 0
                    let upd = report.updatedCounts[item.key] ?? 0
                    let skip = report.skippedCounts[item.key] ?? 0
                    if ins + upd + skip > 0 {
                        HStack {
                            Text(item.title).font(.subheadline).foregroundStyle(AppTheme.primaryText)
                            Spacer()
                            Text("新增 \(ins) · 更新 \(upd) · 跳过 \(skip)")
                                .font(.caption.weight(.medium)).foregroundStyle(AppTheme.secondaryText).monospacedDigit()
                        }
                    }
                }
                if report.remappedCategoryCount > 0 {
                    Text("已复用当前账本中的同名同类型分类 \(report.remappedCategoryCount) 次，避免重复分类。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section("附件与设置") {
                row("恢复的附件", "\(report.attachmentsRestored) 个（待处理加密截图）")
                row("恢复的设置项", report.settingsRestored.isEmpty ? "未改动当前设置" : report.settingsRestored.joined(separator: "、"))
                if let name = report.safetyBackupFileName {
                    row("恢复前安全备份", "\(name)（\(BackupFormatting.bytes(report.safetyBackupSize))）")
                }
            }

            Section("恢复后验证") {
                ForEach(report.verification) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(item.passed ? AppTheme.incomeGreen : AppTheme.expenseRed)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText)
                            Text(item.detail).font(.caption).foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                }
            }

            Section("恢复后统计与预算（本月）") {
                row("本月支出", BackupFormatting.money(report.monthExpenseAfter))
                row("本月收入", BackupFormatting.money(report.monthIncomeAfter))
                row("本月预算已用", BackupFormatting.money(report.budgetSpentAfter))
            }

            if !report.warnings.isEmpty {
                Section("提示") {
                    ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                        Text(warning).font(.caption).foregroundStyle(AppTheme.secondaryText)
                    }
                }
            }

            Section {
                Text("Face ID 应用锁、待处理截图加密密钥存于本机钥匙串，不随备份迁移；通知 / 相机 / 麦克风 / 语音识别 / 相册权限与快捷指令、轻点背面绑定需在本机重新配置。恢复前安全备份保存在 App 沙盒内，卸载应用会被清除，请确保完整备份已保存到「文件」App 或 iCloud Drive。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).font(.subheadline).foregroundStyle(AppTheme.secondaryText)
            Spacer(minLength: 12)
            Text(value).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).multilineTextAlignment(.trailing)
        }
    }
}
