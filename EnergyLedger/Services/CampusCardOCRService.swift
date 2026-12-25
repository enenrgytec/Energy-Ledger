import Foundation
import UIKit
import Vision

/// 图片内容类型（自动识别结果）。
enum PhotoImportContentKind: String, CaseIterable, Identifiable, Sendable {
    case paymentScreenshot
    case takeaway
    case campusCard
    case receipt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paymentScreenshot: return "普通支付截图"
        case .takeaway: return "外卖订单"
        case .campusCard: return "校园卡流水"
        case .receipt: return "普通消费小票"
        }
    }
}

/// 照片导入时用户可选的识别目标（默认自动识别；可手动指定校园卡流水等）。
enum PhotoRecognitionTarget: String, CaseIterable, Identifiable, Sendable {
    case auto
    case campusCard
    case paymentScreenshot
    case takeaway
    case receipt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动识别"
        case .campusCard: return "校园卡流水识别"
        case .paymentScreenshot: return "普通支付截图"
        case .takeaway: return "外卖订单"
        case .receipt: return "普通消费小票"
        }
    }

    var forcedContentKind: PhotoImportContentKind? {
        switch self {
        case .auto: return nil
        case .campusCard: return .campusCard
        case .paymentScreenshot: return .paymentScreenshot
        case .takeaway: return .takeaway
        case .receipt: return .receipt
        }
    }
}

/// 校园卡流水中的一笔完整交易（一行）。
struct CampusCardRecord: Sendable, Equatable {
    /// 交易时间（本地时区）
    let transactionDate: Date
    let dateText: String
    let timeText: String
    /// 金额绝对值（方向由 type 表达）
    let amount: Decimal
    let type: TransactionType
    let merchant: String
    /// 右侧「余额」字段（绝不作为消费金额）
    let balance: Decimal?
    /// 账户（如「卡账户」）
    let account: String?
    /// 支付方式（如「扫码支付」「代扣代缴」）
    let paymentMethod: String?
    let rawText: String
    let confidence: Double
    /// 该交易行在页面上的纵向范围（归一化坐标，仅用于同一行内二次拆分）
    let bandTop: CGFloat
    let bandBottom: CGFloat

    /// 去重键：交易日期 + 交易时间 + 金额 + 商户 + 方向（不合并同商户同金额但时间不同的两笔消费）。
    var dedupeKey: String {
        "\(dateText)|\(timeText)|\(type.rawValue)|\(CampusCardOCRService.amountText(amount))|\(merchant)"
    }

    var identifier: String {
        let compactDate = dateText.replacingOccurrences(of: "-", with: "")
        let compactTime = timeText.replacingOccurrences(of: ":", with: "")
        return "CAMPUS-\(compactDate)-\(compactTime)-\(type.rawValue)-\(CampusCardOCRService.amountText(amount))-\(merchant)"
    }

    /// 分类提示：学校食堂 → 餐饮美食；公寓浴室 → 生活服务。
    var categoryHint: String? {
        if type == .refund { return "退款收入" }
        if type == .income { return "其他收入" }
        if merchant.contains("食堂") || merchant.contains("餐厅") || merchant.contains("美食")
            || merchant.contains("饭") || merchant.contains("面馆") || merchant.contains("小吃")
            || merchant.contains("奶茶") || merchant.contains("咖啡") || merchant.contains("水果") {
            return "餐饮美食"
        }
        if merchant.contains("浴室") || merchant.contains("公寓") || merchant.contains("淋浴")
            || merchant.contains("水房") || merchant.contains("洗衣") || merchant.contains("澡堂") {
            return "生活服务"
        }
        if merchant.contains("超市") || merchant.contains("便利店") || merchant.contains("商店") {
            return "购物消费"
        }
        return nil
    }
}

/// 一张校园卡截图批量识别结果。
struct CampusCardRecognitionResult: Sendable {
    let records: [CampusCardRecord]
    let recognizedLines: [String]

    var totalExpense: Decimal {
        records.filter { $0.type == .expense }.reduce(0) { $0 + $1.amount }
    }

    var totalIncome: Decimal {
        records.filter { $0.type == .income }.reduce(0) { $0 + $1.amount }
    }

    var balance: Decimal? { records.compactMap(\.balance).first }

    /// 把识别出的多笔交易转成统一草稿（一张图 7 笔 → 7 个草稿，一次批量入账）。
    func drafts(imageHash baseHash: String) -> [TransactionDraft] {
        records.map { record in
            let balanceText = record.balance.map { "余额 \(MoneyFormatter.string($0))" }
            let remark = [record.account, record.paymentMethod, balanceText]
                .compactMap { $0 }
                .joined(separator: " · ")
            let uniqueHash = ScreenshotProcessor.sha256Hex(of: Data("\(baseHash)|\(record.dedupeKey)".utf8))
            return TransactionDraft(
                amount: record.amount,
                type: record.type,
                merchant: record.merchant,
                categoryHint: record.categoryHint,
                transactionDate: record.transactionDate,
                paymentMethod: record.paymentMethod,
                platform: record.account,
                remark: remark.isEmpty ? nil : remark,
                originalDescription: record.rawText,
                transactionIdentifier: record.identifier,
                imageHash: uniqueHash,
                sourceKind: .campusCard,
                recognitionConfidence: record.confidence,
                ocrSummary: String(record.rawText.prefix(600))
            )
        }
    }
}

/// 图片类型自动识别：校园卡流水 / 普通支付截图 / 外卖订单 / 普通消费小票。
enum PhotoImportKindDetector {
    static func detect(lines: [OCRLine]) -> PhotoImportContentKind {
        if CampusCardOCRService.looksLikeCampusCard(lines: lines) { return .campusCard }
        let joined = lines.map(\.text).joined(separator: " ")
        if joined.contains("美团外卖") || joined.contains("饿了么") || joined.contains("订单号")
            || joined.contains("预计送达") || joined.contains("配送费") || joined.contains("外卖订单") {
            return .takeaway
        }
        if joined.contains("小票") || joined.contains("收银") || joined.contains("结账单")
            || joined.contains("发票") || joined.contains("找零") || joined.contains("实收")
            || joined.contains("商品名称") || joined.contains("单价") {
            return .receipt
        }
        return .paymentScreenshot
    }
}

/// 校园卡流水专用 OCR 服务（独立于普通支付页面解析）：
/// Apple Vision 文字识别 → 按文字坐标划分交易行（日期锚点 / 余额锚点）→ 行内提取日期、时间、交易金额、
/// 商户、账户、支付方式、余额 → 生成多笔交易草稿。
/// 规则：右侧「余额」单独识别、绝不作为消费金额；商户末尾数字（窗口号，如 学一食堂二层15）保留为商户一部分；
/// 「卡账户 / 扫码支付 / 代扣代缴 / 余额」永远不会被识别为商户。
enum CampusCardOCRService {
    // MARK: - OCR

    static func recognize(
        imageData: Data,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async throws -> CampusCardRecognitionResult {
        let state = LedgerPerformance.begin(.campusOCR)
        defer { LedgerPerformance.end(.campusOCR, state) }
        let lines = try await OCRService.recognize(imageData: imageData)
        return try recognize(lines: lines, now: now, calendar: calendar)
    }

    static func recognize(
        lines: [OCRLine],
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> CampusCardRecognitionResult {
        let records = parse(lines: lines, now: now, calendar: calendar)
        return CampusCardRecognitionResult(records: records, recognizedLines: lines.map(\.text))
    }

    /// 粗判是否像校园卡流水：至少 2 个「余额」或（卡账户 + 余额 + 日期）。
    static func looksLikeCampusCard(lines: [OCRLine]) -> Bool {
        let texts = lines.map(\.text)
        let balanceCount = texts.filter { balanceRegex.firstMatch(in: $0) != nil }.count
        let hasAccount = texts.contains { $0.contains("卡账户") || $0.contains("校园卡") }
        let hasDate = texts.contains { dateRegex.firstMatch(in: $0) != nil }
        return balanceCount >= 2 || (hasAccount && balanceCount >= 1 && hasDate)
    }

    // MARK: - 解析

    /// 按 y 坐标把 OCR 行分组成交易行，再逐行解析。
    static func parse(
        lines: [OCRLine],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [CampusCardRecord] {
        let usable = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty else { return [] }
        let sorted = usable.sorted { $0.boundingBox.midY > $1.boundingBox.midY }

        var anchors = sorted.filter { dateRegex.firstMatch(in: $0.text) != nil }
        var fallbackBalanceAnchors = false
        if anchors.isEmpty {
            anchors = sorted.filter { balanceRegex.firstMatch(in: $0.text) != nil }
            fallbackBalanceAnchors = true
        }
        guard !anchors.isEmpty else { return [] }

        var bands: [[OCRLine]] = []
        let anchorYs = anchors.map { $0.boundingBox.midY }
        for (index, anchorY) in anchorYs.enumerated() {
            let top: CGFloat = index == 0 ? 2.0 : (anchorYs[index - 1] + anchorY) / 2
            let bottom: CGFloat = index == anchorYs.count - 1 ? -1.0 : (anchorY + anchorYs[index + 1]) / 2
            let band = sorted.filter { line in
                let y = line.boundingBox.midY
                return y <= top && y > bottom
            }
            if !band.isEmpty { bands.append(band) }
        }

        var records: [CampusCardRecord] = []
        for band in bands {
            if let record = parseBand(band, fallbackBalanceAnchor: fallbackBalanceAnchors, now: now, calendar: calendar) {
                records.append(record)
            }
        }
        // 若同一 band 中因漏识别日期锚点而混入多笔（多个余额行），按余额行再拆一次
        if !fallbackBalanceAnchors {
            records = splitMergedBands(records: records, lines: sorted, calendar: calendar)
        }
        return records.sorted { $0.transactionDate > $1.transactionDate }
    }

    /// 同一 band 里出现多于 1 个「余额」时，以余额行 y 为行中心把该 band 再切分成多条记录。
    private static func splitMergedBands(records: [CampusCardRecord], lines: [OCRLine], calendar: Calendar) -> [CampusCardRecord] {
        var result: [CampusCardRecord] = []
        for record in records {
            let balanceAnchors = lines.filter {
                let y = $0.boundingBox.midY
                return y <= record.bandTop && y > record.bandBottom && balanceRegex.firstMatch(in: $0.text) != nil
            }
            if balanceAnchors.count <= 1 {
                result.append(record)
                continue
            }
            let ys = balanceAnchors.map { $0.boundingBox.midY }.sorted(by: >)
            var subRecords: [CampusCardRecord] = []
            for (index, y) in ys.enumerated() {
                let top: CGFloat = index == 0 ? record.bandTop : (ys[index - 1] + y) / 2
                let bottom: CGFloat = index == ys.count - 1 ? record.bandBottom : (y + ys[index + 1]) / 2
                let subBand = lines.filter { line in
                    let lineY = line.boundingBox.midY
                    return lineY <= top && lineY > bottom
                }
                if let sub = parseBand(subBand, fallbackBalanceAnchor: false, now: record.transactionDate, calendar: calendar) {
                    subRecords.append(sub)
                }
            }
            if subRecords.isEmpty { result.append(record) } else { result.append(contentsOf: subRecords) }
        }
        return result
    }

    private static func parseBand(
        _ band: [OCRLine],
        fallbackBalanceAnchor: Bool,
        now: Date,
        calendar: Calendar
    ) -> CampusCardRecord? {
        let bandText = band.map(\.text).joined(separator: " ")
        let sortedByY = band.sorted { $0.boundingBox.midY > $1.boundingBox.midY }

        // 1) 日期 + 时间
        guard let (year, month, day, dateText) = parseDate(from: bandText) else { return nil }
        guard let (hour, minute, second, timeText) = parseTime(from: bandText) else { return nil }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        guard let date = calendar.date(from: comps),
              calendar.component(.year, from: date) == year,
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day,
              calendar.component(.hour, from: date) == hour else { return nil }

        // 2) 余额（只从「余额」字段读取，不作为金额）
        var balance: Decimal? = nil
        var balanceLineIDs: Set<Int> = []
        for (index, line) in band.enumerated() {
            if let match = balanceRegex.firstMatch(in: line.text) {
                balance = parseDecimal(match.group(1, in: line.text))
                balanceLineIDs.insert(index)
                break
            }
        }

        // 3) 交易金额 + 商户
        var candidates: [AmountCandidateBox] = []
        for (index, line) in band.enumerated() {
            if balanceLineIDs.contains(index) { continue }
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if dateRegex.firstMatch(in: text) != nil && timeRegex.firstMatch(in: text) != nil { continue }
            if balanceRegex.firstMatch(in: text) != nil {
                // 行内可能同时有金额与余额（极端合并），先剔除余额片段再尝试
                let stripped = balanceRegex.replacingMatches(in: text, with: " ")
                if let candidate = makeAmountCandidate(index: index, line: line, text: stripped) {
                    candidates.append(candidate)
                }
                continue
            }
            if let candidate = makeAmountCandidate(index: index, line: line, text: text) {
                candidates.append(candidate)
            }
        }
        guard !candidates.isEmpty else { return nil }

        // 选择交易金额：与商户同行的合并行优先、其次带正负号、再次位置靠左中区域
        let sortedCandidates = candidates.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.line.boundingBox.midY > rhs.line.boundingBox.midY
        }
        guard let picked = sortedCandidates.first else { return nil }

        let sign = picked.sign
        let isNegative = sign.map { "-−–—﹣－一".contains($0) } ?? false
        let isPositive = sign.map { "+＋".contains($0) } ?? false
        let amount = picked.amount
        guard amount > 0 else { return nil }

        let type: TransactionType
        if isNegative {
            type = .expense
        } else if bandText.contains("退款") || bandText.contains("退货") || bandText.contains("退回") {
            type = .refund
        } else if isPositive || bandText.contains("充值") || bandText.contains("圈存") || bandText.contains("补助")
                    || bandText.contains("奖学金") || bandText.contains("转入") || bandText.contains("存入") {
            type = .income
        } else {
            type = .expense
        }

        // 4) 商户：合并行剩余部分优先；否则取与金额行同一水平带、位于金额右侧/附近的非黑名单文本
        let merchant = resolveMerchant(
            picked: picked,
            band: band,
            balanceLineIDs: balanceLineIDs,
            mergedText: bandText
        ) ?? (type == .income ? "校园卡充值" : "校园卡消费")

        // 5) 账户 + 支付方式
        let account = firstMatch(accountRegex, in: bandText, group: 1) ?? (bandText.contains("卡账户") ? "卡账户" : nil)
        let paymentMethod = paymentMethods.first { bandText.contains($0) }

        let confidence = band.isEmpty ? 0 : Double(band.map { $0.confidence }.reduce(0, +)) / Double(band.count)
        let bandTop = band.map { $0.boundingBox.midY }.max() ?? 0
        let bandBottom = band.map { $0.boundingBox.midY }.min() ?? 0

        return CampusCardRecord(
            transactionDate: date,
            dateText: dateText,
            timeText: timeText,
            amount: amount,
            type: type,
            merchant: merchant,
            balance: balance,
            account: account,
            paymentMethod: paymentMethod,
            rawText: bandText,
            confidence: confidence,
            bandTop: bandTop + 0.0001,
            bandBottom: bandBottom - 0.0001
        )
    }

    struct AmountScan {
        let amount: Decimal
        let sign: Character?
        let remainder: String
    }

    private static func makeAmountCandidate(index: Int, line: OCRLine, text: String) -> AmountCandidateBox? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if dateRegex.firstMatch(in: trimmed) != nil && timeRegex.firstMatch(in: trimmed) != nil { return nil }
        guard let scan = scanAmount(trimmed) else { return nil }
        // 排除时间戳/纯整数等：金额必须有小数位（scanAmount 已保证）
        let remainderClean = cleanMerchantCandidate(scan.remainder)
        var score = 0
        if !remainderClean.isEmpty { score += 4 }       // 金额与商户合并为一行：最可信
        if scan.sign != nil { score += 2 }              // 带 +/- 号
        if balanceRegex.firstMatch(in: trimmed) == nil { score += 1 }
        let midX = line.boundingBox.midX
        if midX > 0.2 && midX < 0.8 { score += 1 }
        // 排除日期/时间/账户/支付方式行被误当金额行（例如金额行被识别成 "2026-12-25" 已在 scanAmount 拦掉）
        return AmountCandidateBox(index: index, line: line, amount: scan.amount, sign: scan.sign, remainder: remainderClean, score: score)
    }

    private struct AmountCandidateBox {
        let index: Int
        let line: OCRLine
        let amount: Decimal
        let sign: Character?
        let remainder: String
        let score: Int
    }

    /// 从一行文本开头识别金额：可选正负号（含 OCR 把负号识别成「一/—/–」）、可选 ¥、数字（必须带 1~2 位小数），
    /// 其余部分作为商户候选。不会把「学一食堂二层15」这类末尾数字当金额（要求行首为金额）。
    static func scanAmount(_ text: String) -> AmountScan? {
        guard let regex = amountHeadRegex else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let signRange = match.range(at: 1)
        var sign: Character? = nil
        if signRange.location != NSNotFound, let swiftRange = Range(signRange, in: text) {
            sign = text[swiftRange].first
        }
        let numberText = ns.substring(with: match.range(at: 2))
        guard let value = parseDecimal(numberText), value > 0 else { return nil }
        let remainder = ns.substring(with: match.range(at: 3))
        return AmountScan(amount: value, sign: sign, remainder: remainder)
    }

    private static func resolveMerchant(
        picked: AmountCandidateBox,
        band: [OCRLine],
        balanceLineIDs: Set<Int>,
        mergedText: String
    ) -> String? {
        if !picked.remainder.isEmpty, isReasonableMerchant(picked.remainder) {
            return picked.remainder
        }
        let pickedY = picked.line.boundingBox.midY
        let pickedMinX = picked.line.boundingBox.minX
        var best: (text: String, score: Double)? = nil
        for (index, line) in band.enumerated() {
            if index == picked.index || balanceLineIDs.contains(index) { continue }
            let raw = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if dateRegex.firstMatch(in: raw) != nil || timeRegex.firstMatch(in: raw) != nil { continue }
            if balanceRegex.firstMatch(in: raw) != nil { continue }
            let cleaned = cleanMerchantCandidate(raw)
            guard isReasonableMerchant(cleaned) else { continue }
            // 商户与金额同一水平线、且位于金额右侧为最佳；不同行（如下方账户行）已被黑名单过滤
            let dy = abs(line.boundingBox.midY - pickedY)
            let dxBonus: Double = line.boundingBox.minX >= pickedMinX - 0.01 ? 1.0 : 0.0
            guard dy < 0.075 else { continue }
            let score = dxBonus - dy
            if best == nil || score > best!.score {
                best = (cleaned, score)
            }
        }
        return best?.text
    }

    /// 清理商户候选：去首尾分隔符/标点；中文之间不留空格；保留末尾窗口编号（如「二层15」）。
    static func cleanMerchantCandidate(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimSet = CharacterSet(charactersIn: " \t\n-—–−﹣－一~〜_:：,，.。;；·•|/+＋=*※")
        // 注意：不要剥掉末尾数字（窗口号），只在两端去掉分隔符；先去掉前导分隔符
        while let first = text.unicodeScalars.first, trimSet.contains(first), text.count > 1 {
            let without = String(text.unicodeScalars.dropFirst())
            // 仅剥离前导符号（保留可能会作为负号的一/一不是商户开头）
            text = without
        }
        while let last = text.unicodeScalars.last, "-—–−﹣－~〜_:：,，.。;；·•|/+＋=*※ \t\n".unicodeScalars.contains(last), text.count > 1 {
            text = String(text.unicodeScalars.dropLast())
        }
        if text.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) {
            text = text.replacingOccurrences(of: " ", with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let merchantBlacklist: [String] = [
        "卡账户", "扫码支付", "代扣代缴", "账户余额", "余额", "交易日期", "交易时间", "交易状态",
        "已入账", "支付成功", "消费", "支出", "收入", "充值", "退款", "转账", "圈存", "补助",
        "当前余额", "可用余额", "校园卡"
    ]

    static func isReasonableMerchant(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2 else { return false }
        let hasLetterOrCJK = cleaned.unicodeScalars.contains { scalar in
            (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF) || (scalar.value >= 0x41 && scalar.value <= 0x7A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }
        guard hasLetterOrCJK else { return false }
        if dateRegex.firstMatch(in: cleaned) != nil && timeRegex.firstMatch(in: cleaned) != nil { return false }
        for banned in merchantBlacklist {
            if cleaned == banned { return false }
            if banned.count >= 3 && cleaned.contains(banned) && !cleaned.contains("食堂") && !cleaned.contains("餐厅") {
                return false
            }
        }
        if cleaned.contains("余额") || cleaned.contains("卡账户") { return false }
        // 纯数字 / 纯金额不是商户
        if cleaned.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) || ".-−+¥￥,， ".unicodeScalars.contains($0) }) {
            return false
        }
        return true
    }

    static let paymentMethods: [String] = [
        "扫码支付", "代扣代缴", "圈存", "水控", "电控", "线上支付", "二维码", "刷卡", "现金", "转账", "充值", "补助", "退款"
    ]

    static func amountText(_ amount: Decimal) -> String {
        var value = amount
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    // MARK: - 正则与字段解析

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [])
    }

    private static let dateRegex = regex("(\\d{4})\\s*[-/.年]\\s*(\\d{1,2})\\s*[-/.月]\\s*(\\d{1,2})\\s*日?")!
    private static let timeRegex = regex("(?<!\\d)(\\d{1,2})\\s*[:：]\\s*(\\d{2})(?:\\s*[:：]\\s*(\\d{2}))?(?!\\d)")!
    private static let balanceRegex = regex("余额\\s*[:：]?\\s*[¥￥]?\\s*([0-9][0-9,]*(?:\\.[0-9]{1,2})?)")!
    private static let accountRegex = regex("([\\u4e00-\\u9fa5]{1,6}账户)")!
    /// 行首金额：可选符号（含 OCR 常见的全角/破折号/汉字「一」）、可选货币符号、必须带 1~2 位小数；group3 为剩余文本
    private static let amountHeadRegex = regex("^\\s*([+＋\\-−–—﹣－一])?\\s*[¥￥]?\\s*([0-9][0-9,]*\\.[0-9]{1,2})(?![0-9])\\s*[\\-−–—﹣－~〜:：]?\\s*(.*)$")

    private static func firstMatch(_ regex: NSRegularExpression, in text: String, group: Int) -> String? {
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range(at: group).location != NSNotFound else { return nil }
        return ns.substring(with: match.range(at: group))
    }

    private static func parseDate(from text: String) -> (Int, Int, Int, String)? {
        let ns = text as NSString
        guard let match = dateRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let year = Int(ns.substring(with: match.range(at: 1))),
              let month = Int(ns.substring(with: match.range(at: 2))),
              let day = Int(ns.substring(with: match.range(at: 3))) else { return nil }
        guard (1970...2099).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let formatted = String(format: "%04d-%02d-%02d", year, month, day)
        return (year, month, day, formatted)
    }

    private static func parseTime(from text: String) -> (Int, Int, Int, String)? {
        // 去掉日期片段后再找时间，避免把日期中的数字误当时间
        let stripped = dateRegex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " ")
        let ns = stripped as NSString
        guard let match = timeRegex.firstMatch(in: stripped, range: NSRange(location: 0, length: ns.length)),
              let hour = Int(ns.substring(with: match.range(at: 1))),
              let minute = Int(ns.substring(with: match.range(at: 2))) else { return nil }
        let second = match.range(at: 3).location == NSNotFound ? 0 : (Int(ns.substring(with: match.range(at: 3))) ?? 0)
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        let formatted = String(format: "%02d:%02d:%02d", hour, minute, second)
        return (hour, minute, second, formatted)
    }

    static func parseDecimal(_ raw: String) -> Decimal? {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return value
    }
}

// MARK: - 内部辅助扩展（OCRLine 置信度与坐标）

private extension NSRegularExpression {
    func firstMatch(in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    func replacingMatches(in text: String, with template: String) -> String {
        let ns = text as NSString
        return stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }
}

private extension NSTextCheckingResult {
    func group(_ index: Int, in text: String) -> String {
        let ns = text as NSString
        guard range(at: index).location != NSNotFound else { return "" }
        return ns.substring(with: range(at: index))
    }
}
