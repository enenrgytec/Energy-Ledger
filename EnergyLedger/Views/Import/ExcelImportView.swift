import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Excel（.xlsx）账单导入：选文件 → 选工作表 → 自动/手动字段映射 → 预览去重 → 批量写入。
struct ExcelImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var workbook: XLSXWorkbook?
    @State private var sheetIndex = 0
    @State private var mapping: [ImportField: Int] = [:]
    @State private var preview: ExcelImportPreview?
    @State private var errorMessage: String?
    @State private var successRecord: ImportRecord?
    @State private var isImporting = false

    private var xlsxType: UTType {
        UTType(filenameExtension: "xlsx") ?? .spreadsheet
    }

    var body: some View {
        Group {
            if let record = successRecord {
                successView(record)
            } else if workbook != nil {
                mappingView
            } else {
                pickerView
            }
        }
        .navigationTitle("导入 Excel 账单")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [xlsxType], allowsMultipleSelection: false) { result in
            handleFileResult(result)
        }
        .alert("导入提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("知道了", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var pickerView: some View {
        ScrollView {
            VStack(spacing: 18) {
                EmptyStateView(
                    icon: "tablecells",
                    title: "选择 XLSX 账单文件",
                    subtitle: "支持微信、支付宝导出的账单及自定义表格；自动识别表头、金额方向、日期与订单号，导入前可预览与去重。"
                )
                Button {
                    showFileImporter = true
                } label: {
                    Label("从文件选择 XLSX", systemImage: "folder.badge.plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.energyBlue)

                VStack(alignment: .leading, spacing: 8) {
                    Label("本地解析，不执行公式与宏", systemImage: "lock.shield")
                        .font(.subheadline.weight(.medium))
                    Text("文件仅在本机读取，不上传服务器；限制文件大小、行数与解压体积，异常文件不会修改现有账单。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface(cornerRadius: AppTheme.compactRadius)
            }
            .padding(AppTheme.pagePadding)
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
    }

    private var mappingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                fileInfoCard
                mappingCard
                if let preview {
                    summaryCard(preview)
                    previewList(preview)
                    confirmButton(preview)
                } else {
                    Text("请完成交易时间与金额列映射后查看预览。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(AppTheme.pagePadding)
            .padding(.bottom, 24)
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
    }

    private var fileInfoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(workbook?.fileName ?? "", systemImage: "doc.text")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Button("重新选择") { workbook = nil; preview = nil; successRecord = nil; showFileImporter = true }
                    .font(.caption)
            }
            if let workbook, workbook.sheets.count > 1 {
                Picker("工作表", selection: $sheetIndex) {
                    ForEach(Array(workbook.sheets.enumerated()), id: \.offset) { index, sheet in
                        Text(sheet.name).tag(index)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: sheetIndex) { _, _ in resetMapping() }
            } else if let sheet = workbook?.sheets.first {
                Text("工作表：\(sheet.name) · \(sheet.rows.count) 行")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private var mappingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("字段映射").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                if let preview, preview.headerRowNumber > 0 {
                    Text("表头第 \(preview.headerRowNumber) 行")
                        .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                }
            }
            Text("已自动识别常见表头；如列对应不准确可手动调整。交易时间、金额为必填。")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
            ForEach(ImportField.allCases) { field in
                HStack {
                    Text(field.title).font(.subheadline).foregroundStyle(AppTheme.primaryText)
                    Spacer()
                    Picker(field.title, selection: Binding(
                        get: { mapping[field] },
                        set: { newValue in
                            mapping[field] = newValue
                            rebuildPreview()
                        }
                    )) {
                        Text("未映射").tag(nil as Int?)
                        if let headers = preview?.headers {
                            ForEach(Array(headers.enumerated()), id: \.offset) { index, title in
                                Text("\(ExcelImportService.columnLetter(index)) · \(title)").tag(Optional(index))
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private func summaryCard(_ preview: ExcelImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("导入预览").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("工作表：\(preview.sheetName)").font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
            Text("文件：\(preview.fileName)").font(.caption).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
            HStack(spacing: 8) {
                statBox("总记录", "\(preview.totalRows)", AppTheme.primaryText)
                statBox("支出", "\(preview.expenseCount)", AppTheme.expenseRed)
                statBox("收入", "\(preview.incomeCount)", AppTheme.incomeGreen)
                statBox("转账", "\(preview.transferCount)", AppTheme.energyBlue)
            }
            HStack(spacing: 8) {
                statBox("重复", "\(preview.duplicateCount)", .orange)
                statBox("异常", "\(preview.anomalyCount)", AppTheme.expenseRed)
                statBox("识别商户", "\(preview.recognizedMerchantCount)", AppTheme.incomeGreen)
                statBox("可新增", "\(preview.estimatedNewCount)", AppTheme.energyBlue)
            }
            Text("重复与异常行不会写入；原始分类与备注会完整保留。无法判断方向的记录会标记待核实并保留金额。")
                .font(.caption).foregroundStyle(AppTheme.secondaryText)
        }
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private func statBox(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(.headline, design: .rounded).weight(.bold)).foregroundStyle(color)
            Text(title).font(.caption2).foregroundStyle(AppTheme.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(AppTheme.separator.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func previewList(_ preview: ExcelImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("账单预览（前 50 条）").font(.headline).foregroundStyle(AppTheme.primaryText)
            ForEach(preview.rows.prefix(50)) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(row.merchant).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                        Spacer()
                        Text(row.type.displayName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(row.type == .income ? AppTheme.incomeGreen : (row.type == .refund ? AppTheme.incomeGreen : AppTheme.expenseRed))
                        Text(MoneyFormatter.string(row.amount))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(AppTheme.primaryText)
                    }
                    Text("\(formatDate(row.transactionDate)) · \(row.categoryName) · 第 \(row.rowNumber) 行")
                        .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    if let original = row.originalCategory, original != row.categoryName {
                        Text("原始分类：\(original)").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    }
                    if !row.includeInIncomeExpense || !row.includeInBudget {
                        Text("\(row.includeInIncomeExpense ? "" : "不计入收支 ")\(row.includeInBudget ? "" : "不计入预算")".trimmingCharacters(in: .whitespaces))
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    if let error = row.error {
                        Text("异常：\(error)").font(.caption2).foregroundStyle(AppTheme.expenseRed)
                    } else if row.duplicate {
                        Text("重复：\(row.duplicateReason ?? "已存在")，将跳过").font(.caption2).foregroundStyle(.orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.cardBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if preview.rows.isEmpty {
                Text("没有可预览的数据行").font(.caption).foregroundStyle(AppTheme.secondaryText)
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppTheme.compactRadius)
    }

    private func confirmButton(_ preview: ExcelImportPreview) -> some View {
        VStack(spacing: 8) {
            if !preview.missingRequiredFields.isEmpty {
                Text("请先映射必填列：" + preview.missingRequiredFields.map(\.title).joined(separator: "、"))
                    .font(.caption).foregroundStyle(.orange)
            }
            Button {
                commit(preview)
            } label: {
                HStack {
                    if isImporting { ProgressView().tint(.white) }
                    Text(isImporting ? "正在导入…" : "确认导入 \(preview.estimatedNewCount) 笔")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.energyBlue)
            .disabled(preview.estimatedNewCount == 0 || isImporting || !preview.missingRequiredFields.isEmpty)
            Button("取消导入") { dismiss() }
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
        }
    }

    private func successView(_ record: ImportRecord) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(AppTheme.incomeGreen)
                Text("导入完成").font(.title2.weight(.bold)).foregroundStyle(AppTheme.primaryText)
                VStack(alignment: .leading, spacing: 8) {
                    summaryRow("文件", record.fileName)
                    if let sheet = record.sheetName { summaryRow("工作表", sheet) }
                    summaryRow("总记录", "\(record.totalRows)")
                    summaryRow("成功新增", "\(record.successRows)")
                    summaryRow("重复跳过", "\(record.duplicateRows)")
                    summaryRow("异常跳过", "\(record.failedRows)")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface()
                Text("新增账单已写入本地数据库，并立即参与首页、统计与预算计算。")
                    .font(.caption).foregroundStyle(AppTheme.secondaryText).multilineTextAlignment(.center)
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.energyBlue)
            }
            .padding(AppTheme.pagePadding)
            .padding(.top, 30)
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
    }

    private func summaryRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key).foregroundStyle(AppTheme.secondaryText)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).foregroundStyle(AppTheme.primaryText)
        }
        .font(.subheadline)
    }

    private func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    // MARK: - 行为

    private func handleFileResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let loaded = try XLSXWorkbookReader.read(data: data, fileName: url.lastPathComponent)
                workbook = loaded
                sheetIndex = 0
                successRecord = nil
                resetMapping()
            } catch {
                errorMessage = error.localizedDescription
            }
        case .failure(let error):
            errorMessage = "选择文件失败：\(error.localizedDescription)"
        }
    }

    private func resetMapping() {
        guard let workbook, sheetIndex < workbook.sheets.count else { return }
        let detected = ExcelImportService.headerRowAndMapping(rows: workbook.sheets[sheetIndex].rows)
        mapping = detected.mapping
        rebuildPreview()
    }

    private func rebuildPreview() {
        guard let workbook, sheetIndex < workbook.sheets.count else { preview = nil; return }
        let all = TransactionRepository.fetchAll(in: context)
        let categories = CategoryRepository.fetchAll(in: context)
        let prefs = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        let rules = (try? context.fetch(FetchDescriptor<UserClassificationRule>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        preview = ExcelImportService.buildPreview(
            workbook: workbook, sheetIndex: sheetIndex, mapping: mapping,
            existing: all, categories: categories, preferences: prefs,
            userRules: rules, merchantRules: merchantRules
        )
    }

    private func commit(_ preview: ExcelImportPreview) {
        isImporting = true
        defer { isImporting = false }
        do {
            let record = try ExcelImportService.commit(preview: preview, context: context)
            successRecord = record
        } catch {
            errorMessage = "导入失败，现有账单未受影响：\(error.localizedDescription)"
        }
    }
}
