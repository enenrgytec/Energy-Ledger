import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct DataTransferView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject var settings: SettingsViewModel
    @State private var exportCSVData: Data?
    @State private var exportJSONData: Data?
    @State private var showCSVExporter = false
    @State private var showJSONExporter = false
    @State private var showImporter = false
    @State private var message: String?

    var body: some View {
        List {
            Section("导出") {
                Button("导出 CSV（Excel 兼容）") {
                    let txs = TransactionRepository.fetchAll(in: context)
                    exportCSVData = ExportImportService.exportCSV(transactions: txs, categories: CategoryRepository.fetchAll(in: context))
                    showCSVExporter = true
                }
                Button("导出 JSON 完整备份") {
                    let txs = TransactionRepository.fetchAll(in: context)
                    let cats = CategoryRepository.fetchAll(in: context)
                    let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
                    exportJSONData = try? ExportImportService.exportJSON(transactions: txs, categories: cats, budgets: budgets)
                    showJSONExporter = true
                }
            }
            Section("导入") {
                NavigationLink {
                    ExcelImportView()
                } label: {
                    Label("导入 Excel（XLSX）账单", systemImage: "tablecells")
                }
                Button("从 CSV 导入账单") {
                    showImporter = true
                }
                Text("Excel 导入支持自动识别表头、手动字段映射、预览与去重；CSV 导入逐行校验金额（Decimal）、类型与日期，非法行自动跳过。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            let records = TransactionRepository.fetchImportRecords(in: context)
            if !records.isEmpty {
                Section("最近导入记录") {
                    ForEach(records.prefix(8)) { record in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.fileName).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(record.sheetName ?? "工作表") · 总 \(record.totalRows) / 成功 \(record.successRows) / 重复 \(record.duplicateRows) / 异常 \(record.failedRows)")
                                .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                            Text(DateFormatter.localizedString(from: record.importDate, dateStyle: .short, timeStyle: .short))
                                .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                }
            }
            if let message {
                Section { Text(message).font(.subheadline) }
            }
        }
        .navigationTitle("导入 / 导出账单")
        .fileExporter(isPresented: $showCSVExporter, document: exportCSVData.map(PlainFileDocument.init), contentType: .commaSeparatedText, defaultFilename: "EnergyLedger.csv") { result in
            switch result {
            case .success: message = "CSV 已导出"
            case .failure: message = "CSV 导出失败"
            }
        }
        .fileExporter(isPresented: $showJSONExporter, document: exportJSONData.map(PlainFileDocument.init), contentType: .json, defaultFilename: "EnergyLedger-backup.json") { result in
            switch result {
            case .success: message = "JSON 备份已导出"
            case .failure: message = "JSON 导出失败"
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.commaSeparatedText], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    let outcome = ExportImportService.importCSV(data: data, into: context)
                    settings.refresh()
                    message = "导入 \(outcome.imported) 笔，跳过 \(outcome.skipped) 行"
                } else {
                    message = "无法读取所选文件"
                }
            case .failure(let error):
                message = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}

struct PlainFileDocument: FileDocument {
    static var readableContentTypes: [UTType] = [.plainText, .commaSeparatedText, .json]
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
