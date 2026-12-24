import Foundation
import SwiftData

enum ImportField: String, CaseIterable, Identifiable, Hashable {
    case transactionDate
    case type
    case merchant
    case product
    case amount
    case paymentMethod
    case status
    case orderID
    case remark
    case platform

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transactionDate: return "交易时间"
        case .type: return "收支方向"
        case .merchant: return "交易对方 / 商户"
        case .product: return "商品名称"
        case .amount: return "金额"
        case .paymentMethod: return "支付方式"
        case .status: return "交易状态"
        case .orderID: return "交易订单号"
        case .remark: return "备注"
        case .platform: return "平台"
        }
    }

    var aliases: [String] {
        switch self {
        case .transactionDate:
            return ["交易时间", "时间", "创建时间", "付款时间", "支付时间", "交易日期", "日期", "记账时间", "入账时间", "发生时间", "成交时间"]
        case .type:
            return ["收支", "收支类型", "交易类型", "类型", "交易方向", "方向", "资金方向", "收支方向", "借贷", "借/贷", "收/支"]
        case .merchant:
            return ["交易对方", "商户", "商户名称", "商家", "收款方", "对方", "交易对象", "对方名称", "对方户名", "收款商户", "交易商户"]
        case .product:
            return ["商品名称", "商品", "商品说明", "商品详情", "交易内容", "商品信息", "服务名称"]
        case .amount:
            return ["金额", "交易金额", "实付金额", "收支金额", "订单金额", "付款金额", "金额(元)", "金额（元）", "交易额", "发生额", "实付", "金额元"]
        case .paymentMethod:
            return ["支付方式", "收/付款方式", "付款方式", "支付渠道", "交易渠道", "收款方式", "收付款方式"]
        case .status:
            return ["交易状态", "状态", "当前状态", "交易结果", "订单状态"]
        case .orderID:
            return ["交易订单号", "交易单号", "订单号", "订单编号", "交易号", "流水号", "商户单号", "相关订单号", "交易流水号"]
        case .remark:
            return ["备注", "交易说明", "摘要", "附言", "留言", "说明"]
        case .platform:
            return ["平台", "支付平台", "来源", "账户", "账单来源"]
        }
    }
}

struct ExcelPreviewRow: Identifiable, Sendable {
    let id: Int
    let rowNumber: Int
    let transactionDate: Date
    let type: TransactionType
    let amount: Decimal
    let merchant: String
    let product: String
    let categoryID: UUID?
    let categoryName: String
    let paymentMethod: String?
    let platform: String?
    let orderID: String?
    let remark: String?
    let duplicate: Bool
    let duplicateReason: String?
    let error: String?

    var isImportable: Bool { error == nil && !duplicate }
}

struct ExcelImportPreview: Sendable {
    let fileName: String
    let sheetName: String
    let headerRowNumber: Int
    let headers: [String]
    let mapping: [ImportField: Int]
    let totalRows: Int
    let rows: [ExcelPreviewRow]
    let platformHint: String

    var importableCount: Int { rows.filter { $0.error == nil }.count }
    var duplicateCount: Int { rows.filter { $0.error == nil && $0.duplicate }.count }
    var anomalyCount: Int { rows.filter { $0.error != nil }.count }
    var estimatedNewCount: Int { rows.filter { $0.isImportable }.count }
    var missingRequiredFields: [ImportField] {
        var missing: [ImportField] = []
        if mapping[.transactionDate] == nil { missing.append(.transactionDate) }
        if mapping[.amount] == nil { missing.append(.amount) }
        return missing
    }
}

struct ExcelImportResult {
    let record: ImportRecord
    let preview: ExcelImportPreview
}

/// XLSX/CSV 账单解析、表头自动识别、字段映射、预览去重与批量导入。
/// 所有行先完整验证并生成预览，只有用户确认后才写入 SwiftData；写入失败会回滚，不破坏现有账单。
enum ExcelImportService {
    // MARK: - 表头识别

    static func normalizeHeader(_ value: String) -> String {
        let lowered = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "\u{4e00}"..."\u{9fff}"))
        return String(lowered.unicodeScalars.filter { allowed.contains($0) })
    }

    static func matchField(for header: String) -> ImportField? {
        let normalized = normalizeHeader(header)
        guard normalized.count >= 1 else { return nil }
        // 精确匹配优先
        for field in ImportField.allCases {
            if field.aliases.contains(where: { normalizeHeader($0) == normalized }) { return field }
        }
        // 包含匹配：处理「交易时间(北京时间)」「金额（元）」等
        let candidateOrder: [ImportField] = [.orderID, .transactionDate, .type, .paymentMethod, .status, .amount, .merchant, .product, .remark, .platform]
        for field in candidateOrder {
            if field.aliases.contains(where: { alias in
                let a = normalizeHeader(alias)
                return a.count >= 2 && normalized.contains(a)
            }) { return field }
        }
        return nil
    }

    /// 表头候选列打分：微信/支付宝账单同时存在「交易类型」和「收/支」时，方向字段必须落在「收/支」。
    static func headerMappingScore(_ header: String, field: ImportField) -> Int {
        let normalized = normalizeHeader(header)
        let exact = field.aliases.contains { normalizeHeader($0) == normalized }
        var score = exact ? 3 : 2
        if field == .type {
            if normalized.contains("收支") || normalized.contains("方向") || normalized.contains("借贷") {
                score += 10
            } else if normalized == "交易类型" || normalized == "类型" {
                // 交易类型常表示「商户消费 / 转账」，不等同于资金方向
                score = 1
            }
        }
        return score
    }

    static func columnLetter(_ index: Int) -> String {
        var value = index
        var result = ""
        repeat {
            let remainder = value % 26
            result = String(UnicodeScalar(65 + remainder)!) + result
            value = value / 26 - 1
        } while value >= 0
        return result
    }

    static func headerRowAndMapping(rows: [XLSXRow]) -> (rowOffset: Int?, mapping: [ImportField: Int], headers: [String]) {
        var best: (offset: Int, mapping: [ImportField: Int], score: Int)?
        for (offset, row) in rows.prefix(15).enumerated() {
            var mapping: [ImportField: Int] = [:]
            var bestScore: [ImportField: Int] = [:]
            var headersByColumn: [Int: String] = [:]
            for cell in row.cells {
                let text = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if headersByColumn[cell.column] == nil { headersByColumn[cell.column] = text }
                guard let field = matchField(for: text) else { continue }
                let score = headerMappingScore(text, field: field)
                if mapping[field] == nil || score > (bestScore[field] ?? 0) {
                    mapping[field] = cell.column
                    bestScore[field] = score
                }
            }
            let score = mapping.count
            guard mapping[.transactionDate] != nil, mapping[.amount] != nil else { continue }
            if best == nil || score > best!.score { best = (offset, mapping, score) }
        }
        if let best {
            let row = rows[best.offset]
            let maxCol = max(row.cells.map(\.column).max() ?? 0, best.mapping.values.max() ?? 0)
            var headers = (0...maxCol).map { "列 \(columnLetter($0))" }
            for cell in row.cells where cell.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                if cell.column < headers.count { headers[cell.column] = cell.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            return (best.offset, best.mapping, headers)
        }
        // 找不到表头：给出前 20 列供手动映射
        let columnCount = max(1, rows.prefix(20).flatMap(\.cells).map(\.column).max().map { $0 + 1 } ?? 1)
        return (nil, [:], (0..<columnCount).map { "列 \(columnLetter($0))" })
    }

    static func detectPlatformHint(fileName: String, sheetName: String) -> String? {
        let text = (fileName + " " + sheetName).lowercased()
        if text.contains("微信") { return "微信支付" }
        if text.contains("支付宝") || text.contains("alipay") { return "支付宝" }
        return nil
    }

    // MARK: - 预览

    static func buildPreview(
        workbook: XLSXWorkbook,
        sheetIndex: Int,
        mapping overrideMapping: [ImportField: Int]? = nil,
        existing: [Transaction],
        categories: [Category],
        preferences: [CategoryPreference] = [],
        userRules: [UserClassificationRule] = [],
        merchantRules: [MerchantRule] = [],
        calendar: Calendar = .current
    ) -> ExcelImportPreview? {
        guard sheetIndex >= 0, sheetIndex < workbook.sheets.count else { return nil }
        let sheet = workbook.sheets[sheetIndex]
        let detected = headerRowAndMapping(rows: sheet.rows)
        let headerOffset = detected.rowOffset
        let mapping = overrideMapping ?? detected.mapping
        let headers = detected.headers
        let dataRows = headerOffset.map { Array(sheet.rows.dropFirst($0 + 1)) } ?? sheet.rows
        let platformHint = detectPlatformHint(fileName: workbook.fileName, sheetName: sheet.name)

        var working = existing
        var previewRows: [ExcelPreviewRow] = []
        let now = Date()
        // 没有收支方向列时：若全表存在负数金额，按银行流水符号约定（负=支出，正=收入）；
        // 若全为正数，则按支出处理，绝不因缺少方向信息就把消费默认成收入。
        let signedConvention = mapping[.type] == nil && dataRows.contains { row in
            guard let col = mapping[.amount], let cell = row.cell(col) else { return false }
            if let number = cell.numericValue { return number < 0 }
            return parseMoney(cell.text)?.negative == true
        }

        for (offset, row) in dataRows.enumerated() {
            // 完全空白行跳过
            let nonEmpty = row.cells.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !nonEmpty { continue }

            let rowId = offset
            let rowNumber = row.index
            var error: String?

            let date: Date?
            if let c = mapping[.transactionDate] {
                let cell = row.cell(c)
                date = cell?.dateValue ?? parseDate(cell?.text ?? "", calendar: calendar)
            } else {
                date = nil
                error = "未映射交易时间列"
            }

            let money = mapping[.amount].flatMap { col -> (value: Decimal, negative: Bool)? in
                let cell = row.cell(col)
                if let number = cell?.numericValue, number != 0 {
                    let dec = Decimal(abs(number))
                    return (roundMoney(dec), number < 0)
                }
                return parseMoney(cell?.text ?? "")
            }
            if error == nil && (money == nil || money!.value <= 0) { error = "金额无法解析" }
            if error == nil && date == nil { error = "日期无法解析" }

            let directionText = mapping[.type].map { row.text($0) } ?? ""
            let statusText = mapping[.status].map { row.text($0) } ?? ""
            let amountText = mapping[.amount].map { row.text($0) } ?? ""
            var type = resolveType(
                directionRaw: directionText,
                amountNegative: money?.negative ?? false,
                amountText: amountText,
                statusText: statusText,
                signedConvention: signedConvention
            )

            // 状态校验：失败/关闭/待付款不生成正常账单
            if error == nil {
                if ["失败", "关闭", "取消", "超时"].contains(where: { statusText.contains($0) }) {
                    error = "交易状态为失败/关闭，不入账"
                } else if statusText.contains("待付款") || statusText.contains("待支付") || statusText.contains("处理中") {
                    error = "交易未完成（\(statusText)），不入账"
                } else if statusText.contains("退款") && type != .refund {
                    type = .refund
                }
            }

            let merchantRaw = mapping[.merchant].map { row.text($0) } ?? ""
            let productRaw = mapping[.product].map { row.text($0) } ?? ""
            let orderID = mapping[.orderID].map { row.text($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let remarkRaw = mapping[.remark].map { row.text($0) } ?? ""
            let paymentMethod = mapping[.paymentMethod].map { row.text($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let platformRaw = mapping[.platform].map { row.text($0) }.flatMap { $0.isEmpty ? nil : $0 }
            let platform = platformRaw ?? platformHint

            if error == nil {
                if statusText.contains("退款") { type = .refund }
                if type == nil { error = "无法判断收支方向" }
            }

            let merchant = !merchantRaw.isEmpty ? merchantRaw : (!productRaw.isEmpty ? productRaw : (platform ?? "未知商户"))
            let product = !productRaw.isEmpty ? productRaw : remarkRaw
            let finalType = type ?? .unknown

            let classification = CategoryClassifier.classify(
                merchant: merchant,
                remark: remarkRaw.isEmpty ? nil : remarkRaw,
                type: finalType,
                platform: platform,
                productText: product.isEmpty ? nil : product,
                extraText: [statusText, directionText, row.text(mapping[.remark] ?? -1)].joined(separator: " "),
                categories: categories,
                preferences: preferences,
                userRules: userRules,
                merchantRules: merchantRules
            )

            var duplicate = false
            var duplicateReason: String?
            if error == nil, let money, let date, let type {
                let candidate = DuplicateCandidate(
                    amount: money.value,
                    merchant: merchant,
                    platform: platform,
                    type: type,
                    transactionDate: date,
                    transactionIdentifier: orderID,
                    screenshotHash: nil
                )
                if let hit = DuplicateDetector.isDuplicate(
                    candidate: candidate,
                    existing: working,
                    maxAge: .greatestFiniteMagnitude,
                    now: now
                ) {
                    duplicate = true
                    duplicateReason = hit.reason.rawValue
                } else {
                    // 模拟已接受行，避免同一文件内部重复行重复导入
                    let placeholder = Transaction(
                        amount: money.value, type: type, merchant: merchant, categoryID: classification.categoryID,
                        platform: platform, transactionDate: date, transactionIdentifier: orderID,
                        source: "Excel", status: type == .refund ? .refunded : .posted,
                        verificationStatus: .confirmed
                    )
                    working.append(placeholder)
                }
            }

            previewRows.append(ExcelPreviewRow(
                id: rowId,
                rowNumber: rowNumber,
                transactionDate: date ?? Date(),
                type: finalType,
                amount: money?.value ?? 0,
                merchant: merchant,
                product: product,
                categoryID: classification.categoryID,
                categoryName: classification.categoryName ?? "未分类",
                paymentMethod: paymentMethod,
                platform: platform,
                orderID: orderID,
                remark: remarkRaw.isEmpty ? nil : remarkRaw,
                duplicate: duplicate,
                duplicateReason: duplicateReason,
                error: error
            ))
        }

        return ExcelImportPreview(
            fileName: workbook.fileName,
            sheetName: sheet.name,
            headerRowNumber: headerOffset.map { sheet.rows[$0].index } ?? 0,
            headers: headers,
            mapping: mapping,
            totalRows: previewRows.count,
            rows: previewRows,
            platformHint: platformHint ?? ""
        )
    }

    // MARK: - 写入

    @discardableResult
    static func commit(preview: ExcelImportPreview, context: ModelContext) throws -> ImportRecord {
        guard preview.missingRequiredFields.isEmpty else {
            throw LedgerError.storageFailed("请先完成必填列映射：交易时间、金额")
        }
        let existing = TransactionRepository.fetchAll(in: context)
        var working = existing
        var inserted = 0
        var duplicates = 0
        var failed = 0
        var newTransactions: [Transaction] = []

        for row in preview.rows {
            if row.error != nil { failed += 1; continue }
            let candidate = DuplicateCandidate(
                amount: row.amount, merchant: row.merchant, platform: row.platform,
                type: row.type, transactionDate: row.transactionDate,
                transactionIdentifier: row.orderID, screenshotHash: nil
            )
            if DuplicateDetector.isDuplicate(candidate: candidate, existing: working, maxAge: .greatestFiniteMagnitude) != nil {
                duplicates += 1
                continue
            }
            let tx = Transaction(
                amount: row.amount,
                type: row.type,
                merchant: row.merchant,
                categoryID: row.categoryID,
                paymentMethod: row.paymentMethod,
                platform: row.platform,
                transactionDate: row.transactionDate,
                remark: row.remark ?? (row.product.isEmpty ? nil : row.product),
                transactionIdentifier: row.orderID,
                source: "Excel 导入",
                status: row.type == .refund ? .refunded : .posted,
                isVerified: true,
                hasAmount: true,
                recognitionConfidence: 1.0,
                verificationStatus: .confirmed,
                productName: row.product.isEmpty ? nil : row.product
            )
            context.insert(tx)
            working.append(tx)
            newTransactions.append(tx)
            inserted += 1
        }

        let record = ImportRecord(
            fileName: preview.fileName,
            totalRows: preview.totalRows,
            successRows: inserted,
            duplicateRows: duplicates,
            failedRows: failed,
            sheetName: preview.sheetName,
            sourceKind: "XLSX"
        )
        context.insert(record)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw LedgerError.storageFailed("保存导入账单失败：\(error.localizedDescription)")
        }
        return record
    }

    /// 一步导入（测试与后台复用）。
    @discardableResult
    static func importXLSX(
        data: Data,
        fileName: String,
        sheetIndex: Int = 0,
        mapping: [ImportField: Int]? = nil,
        calendar: Calendar = .current,
        context: ModelContext
    ) throws -> ExcelImportResult {
        let workbook = try XLSXWorkbookReader.read(data: data, fileName: fileName)
        let categories = CategoryRepository.fetchAll(in: context)
        let existing = TransactionRepository.fetchAll(in: context)
        let preferences = (try? context.fetch(FetchDescriptor<CategoryPreference>())) ?? []
        let userRules = (try? context.fetch(FetchDescriptor<UserClassificationRule>())) ?? []
        let merchantRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        guard let preview = buildPreview(
            workbook: workbook, sheetIndex: sheetIndex, mapping: mapping,
            existing: existing, categories: categories,
            preferences: preferences, userRules: userRules, merchantRules: merchantRules,
            calendar: calendar
        ) else {
            throw XLSXReadError.noSheets
        }
        let record = try commit(preview: preview, context: context)
        return ExcelImportResult(record: record, preview: preview)
    }

    // MARK: - 字段解析

    static func resolveType(
        directionRaw: String,
        amountNegative: Bool,
        amountText: String,
        statusText: String,
        signedConvention: Bool = true
    ) -> TransactionType? {
        let direction = directionRaw.lowercased().replacingOccurrences(of: " ", with: "")
        if !direction.isEmpty {
            if direction.contains("退款") || direction.contains("退货") || direction.contains("退回") { return .refund }
            if direction.contains("不计收支") || direction.contains("中性") || direction.contains("转账") || direction.contains("提现") || direction.contains("还款") { return .transfer }
            if direction.contains("支出") || direction.contains("付款") || direction.contains("消费") || direction.contains("扣款") || direction.contains("转出") || direction == "借" || direction == "借方" { return .expense }
            if direction.contains("收入") || direction.contains("收款") || direction.contains("入账") || direction.contains("转入") || direction == "贷" || direction == "贷方" { return .income }
        }
        let lowerStatus = statusText.lowercased()
        if lowerStatus.contains("退款") { return .refund }
        if amountText.contains("支出") { return .expense }
        if amountText.contains("收入") { return .income }
        // 无方向列：负数为支出；正数只在整表采用有符号流水约定时才视为收入
        if amountNegative { return .expense }
        return signedConvention ? .income : .expense
    }

    static func roundMoney(_ value: Decimal) -> Decimal {
        FinanceCalculationService.roundCurrency(value)
    }

    /// 解析金额：支持 ¥1,234.50、-12.30、+12.30、(12.30)、12.30元 等格式。
    static func parseMoney(_ raw: String) -> (value: Decimal, negative: Bool)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var negative = false
        if text.hasPrefix("-") || text.hasPrefix("−") || text.hasPrefix("－") {
            negative = true
            text.removeFirst()
        } else if text.hasPrefix("+") {
            text.removeFirst()
        }
        if text.hasPrefix("(") && text.hasSuffix(")") {
            negative = true
            text = String(text.dropFirst().dropLast())
        }
        if text.contains("支出") || text.contains("付款") { negative = true }
        let pattern = "[0-9][0-9,]*(?:\\.[0-9]+)?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text) else { return nil }
        let numeric = String(text[range]).replacingOccurrences(of: ",", with: "")
        guard let decimal = Decimal(string: numeric), decimal > 0 else { return nil }
        return (roundMoney(decimal), negative)
    }

    static func parseDate(_ raw: String, calendar: Calendar = .current) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // 纯数字：可能是 Excel 序列日期或 yyyyMMdd
        if let number = Double(text), text.range(of: "^[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil {
            if number >= 20_000 && number <= 60_000, let date = XLSXWorkbookReader.date(fromExcelSerial: number) {
                return date
            }
            if text.count == 8, let date = formatter("yyyyMMdd", calendar: calendar).date(from: text) { return date }
            if text.count == 14, let date = formatter("yyyyMMddHHmmss", calendar: calendar).date(from: text) { return date }
        }
        // ISO8601
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }

        let cleaned = text.replacingOccurrences(of: "T", with: " ")
            .replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-")
            .replacingOccurrences(of: "日", with: "")
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
            "yyyy-M-d H:mm:ss", "yyyy-M-d H:mm", "yyyy-M-d",
            "M-d-yyyy H:mm", "M-d-yyyy"
        ]
        for pattern in patterns {
            if let date = formatter(pattern, calendar: calendar).date(from: cleaned) { return date }
        }
        return nil
    }

    private static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        f.isLenient = false
        return f
    }
}
