import Foundation
import SwiftData

enum ExportImportService {
    private static let header = ["id", "amount", "type", "merchant", "category", "paymentMethod", "platform", "transactionDate", "remark", "transactionIdentifier", "status", "source"]

    static func exportCSV(transactions: [Transaction], categories: [Category]) -> Data {
        let categoryNames = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let iso = ISO8601DateFormatter()
        var lines = [header.joined(separator: ",")]
        for t in transactions {
            let row = [
                t.id.uuidString,
                MoneyFormatter.string(t.amount, showSymbol: false),
                t.type.rawValue,
                escape(t.merchant),
                escape(t.categoryID.flatMap { categoryNames[$0] } ?? ""),
                escape(t.paymentMethod ?? ""),
                escape(t.platform ?? ""),
                iso.string(from: t.transactionDate),
                escape(t.remark ?? ""),
                escape(t.transactionIdentifier ?? ""),
                t.status.rawValue,
                escape(t.source)
            ]
            lines.append(row.joined(separator: ","))
        }
        // UTF-8 BOM 便于 Excel 直接打开中文
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(lines.joined(separator: "\r\n").utf8))
        return data
    }

    static func exportJSON(transactions: [Transaction], categories: [Category], budgets: [Budget]) throws -> Data {
        struct Snapshot: Codable {
            let app: String
            let version: Int
            let exportedAt: Date
            let transactions: [Record]
            let categories: [CategoryRecord]
            let budgets: [BudgetRecord]
        }
        struct Record: Codable {
            let id: UUID
            let amount: String
            let type: String
            let merchant: String
            let categoryID: UUID?
            let paymentMethod: String?
            let platform: String?
            let transactionDate: Date
            let remark: String?
            let transactionIdentifier: String?
            let status: String
            let source: String
        }
        struct CategoryRecord: Codable {
            let id: UUID
            let name: String
            let icon: String
            let color: String
            let type: String
            let keywords: [String]
            let sortOrder: Int
        }
        struct BudgetRecord: Codable {
            let id: UUID
            let name: String
            let amount: String
            let categoryID: UUID?
            let startDate: Date
            let endDate: Date
        }
        let snapshot = Snapshot(
            app: AppConfiguration.englishName,
            version: 1,
            exportedAt: Date(),
            transactions: transactions.map {
                Record(id: $0.id, amount: MoneyFormatter.string($0.amount, showSymbol: false), type: $0.type.rawValue,
                       merchant: $0.merchant, categoryID: $0.categoryID, paymentMethod: $0.paymentMethod,
                       platform: $0.platform, transactionDate: $0.transactionDate, remark: $0.remark,
                       transactionIdentifier: $0.transactionIdentifier, status: $0.status.rawValue, source: $0.source)
            },
            categories: categories.map {
                CategoryRecord(id: $0.id, name: $0.name, icon: $0.icon, color: $0.color,
                               type: $0.type.rawValue, keywords: $0.keywords, sortOrder: $0.sortOrder)
            },
            budgets: budgets.map {
                BudgetRecord(id: $0.id, name: $0.name, amount: MoneyFormatter.string($0.amount, showSymbol: false),
                             categoryID: $0.categoryID, startDate: $0.startDate, endDate: $0.endDate)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(snapshot)
    }

    /// 导入 CSV：逐行验证 Decimal、类型与日期，失败行跳过并计数。
    @discardableResult
    static func importCSV(data: Data, into context: ModelContext) -> (imported: Int, skipped: Int) {
        guard var text = String(data: data, encoding: .utf8) else { return (0, 0) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let rows = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard rows.count > 1 else { return (0, 0) }
        let header = parseCSVRow(rows[0])
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }

        guard let amountIdx = column("amount"),
              let merchantIdx = column("merchant"),
              let typeIdx = column("type"),
              let dateIdx = column("transactionDate") else { return (0, 0) }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var imported = 0
        var skipped = 0

        for row in rows.dropFirst() {
            let cells = parseCSVRow(row)
            guard cells.count > max(amountIdx, merchantIdx, typeIdx, dateIdx),
                  let amount = MoneyFormatter.decimal(from: cells[amountIdx]),
                  amount > 0,
                  let type = TransactionType(rawValue: cells[typeIdx]),
                  let date = iso.date(from: cells[dateIdx]) ?? ISO8601DateFormatter().date(from: cells[dateIdx]) else {
                skipped += 1
                continue
            }
            let statusRaw = column("status").flatMap { cells.count > $0 ? cells[$0] : nil }
            let tx = Transaction(
                amount: amount,
                type: type,
                merchant: cells[merchantIdx],
                categoryID: nil,
                paymentMethod: column("paymentMethod").flatMap { cells.count > $0 ? cells[$0] : nil },
                platform: column("platform").flatMap { cells.count > $0 ? cells[$0] : nil },
                transactionDate: date,
                remark: column("remark").flatMap { cells.count > $0 ? cells[$0] : nil },
                transactionIdentifier: column("transactionIdentifier").flatMap { cells.count > $0 && !cells[$0].isEmpty ? cells[$0] : nil },
                source: "导入",
                status: statusRaw.flatMap(TransactionStatus.init(rawValue:)) ?? .posted,
                isVerified: true
            )
            context.insert(tx)
            imported += 1
        }
        try? context.save()
        return (imported, skipped)
    }

    private static func escape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func parseCSVRow(_ row: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var inQuotes = false
        var index = row.startIndex
        while index < row.endIndex {
            let char = row[index]
            if char == "\"" {
                if inQuotes && index < row.index(before: row.endIndex) && row[row.index(after: index)] == "\"" {
                    current.append("\"")
                    index = row.index(after: index)
                } else {
                    inQuotes.toggle()
                }
            } else if char == "," && !inQuotes {
                cells.append(current)
                current = ""
            } else {
                current.append(char)
            }
            index = row.index(after: index)
        }
        cells.append(current)
        return cells
    }
}
