import Foundation

/// 逐字段评分结果。严禁把 OCR 平均置信度直接当作最终交易正确率。
struct ParsedTransaction: Sendable {
    let amount: Decimal?
    let amountScore: Double
    let merchant: String?
    let merchantScore: Double
    let transactionDate: Date?
    let dateScore: Double
    let type: TransactionType
    let status: TransactionStatus
    let statusScore: Double
    let platform: String?
    let paymentMethod: String?
    let transactionIdentifier: String?
    let remark: String?
    let overallConfidence: Double
    let blockingReasons: [String]
    let warningReasons: [String]
    let autoPostable: Bool
    let recognizedText: String
}

/// 基于关键词、金额正则、位置与页面特征的综合解析器；不依赖固定坐标。
enum TransactionParser {
    private static let failureKeywords = ["支付失败", "付款失败", "交易失败", "转账失败", "未支付", "待支付", "支付取消", "交易关闭", "订单已关闭", "已取消", "支付超时", "Payment Failed", "Transaction Failed", "Payment Declined"]
    private static let refundKeywords = ["退款成功", "已退款", "退款到账", "全额退款", "部分退款", "交易撤销", "退回", "退款金额", "Refund Successful", "Refunded"]
    private static let successKeywords = ["支付成功", "付款成功", "交易成功", "转账成功", "收款成功", "已支付", "支付完成", "充值成功", "缴费成功", "扣款成功", "交易已完成", "Payment Successful", "Payment Success", "Transaction Successful", "Paid"]
    private static let incomeKeywords = ["收款", "转入", "收到转账", "到账", "收入", "红包", "工资", "薪资", "报销", "返现", "Received", "Transfer In"]
    private static let expenseKeywords = ["付款", "支付", "消费", "支出", "扣款", "转账给", "付款给", "Payment", "Paid"]
    private static let amountLabelKeywords = ["金额", "实付", "合计", "总计", "支付金额", "付款金额", "交易金额", "退款金额", "订单金额", "应付", "Amount", "Total", "Paid"]
    private static let excludeAmountKeywords = ["余额", "可用余额", "账户余额", "优惠", "立减", "折扣", "红包抵扣", "积分", "限额", "免密", "找零", "找赎"]
    private static let paymentMethodKeywords = ["零钱通", "零钱", "余额宝", "余额", "花呗", "借呗", "信用卡", "储蓄卡", "银行卡", "招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "浦发银行", "中信银行", "Apple Pay", "云闪付"]
    private static let labelNoise = Set(["商户", "商家", "付款", "支付", "成功", "失败", "退款", "金额", "时间", "日期", "订单", "单号", "备注", "合计", "实付", "交易", "微信支付", "支付宝", "服务器", "返回", "完成", "详情", "查看", "账单", "零钱", "余额"])

    static func parse(lines: [OCRLine], captureDate: Date = Date(), calendar: Calendar = Calendar.current) -> ParsedTransaction {
        let recognizedText = lines.map(\.text).joined(separator: "\n")
        var blocking: [String] = []
        var warnings: [String] = []

        // 1. 交易状态（硬门槛：没有明确状态不得自动入账）
        let statusResult = detectStatus(lines: lines)
        if statusResult.score < AppConfiguration.minimumStatusScore {
            blocking.append("未明确识别到支付成功状态")
        }

        // 2. 交易类型
        let typeResult = detectType(lines: lines, status: statusResult.status)
        if typeResult.ambiguous {
            blocking.append("无法判断交易性质（收入 / 支出）")
        }

        // 3. 金额（严格验证，绝不猜测）
        let amountResult = detectAmount(lines: lines)
        if amountResult.value == nil || amountResult.score < AppConfiguration.minimumAmountScore {
            blocking.append("金额缺失或置信度不足")
        }
        if amountResult.ambiguous {
            blocking.append("存在多个候选金额，无法唯一确定")
        }

        // 4. 交易时间
        let dateResult = detectDate(lines: lines, captureDate: captureDate, calendar: calendar)
        if dateResult.date == nil || dateResult.score < AppConfiguration.minimumDateScore {
            blocking.append("未识别到可信交易时间")
        } else if dateResult.score < 0.8 {
            warnings.append("交易时间由截图时刻补全，建议核对")
        }

        // 5. 商户：非交易页面（既无金额也无明确交易状态）不臆造商户，避免把欢迎语当成商户名
        let merchantResult: (merchant: String?, score: Double) =
            (amountResult.value == nil && statusResult.status == .needsReview)
                ? (nil, 0)
                : detectMerchant(lines: lines)
        if merchantResult.merchant == nil || merchantResult.score < AppConfiguration.minimumMerchantScore {
            blocking.append("商户信息不足")
        }

        let platform = detectPlatform(lines: lines)
        let paymentMethod = detectPaymentMethod(lines: lines)
        let transactionID = detectTransactionIdentifier(lines: lines)
        let remark = detectRemark(lines: lines)

        let overall = amountResult.score * 0.45
            + statusResult.score * 0.20
            + merchantResult.score * 0.20
            + dateResult.score * 0.15

        if overall < AppConfiguration.minimumOverallConfidence {
            blocking.append("综合识别可信度不足")
        }
        if statusResult.status == .failed {
            blocking.append("页面显示支付失败，不自动记账")
        }
        if statusResult.status == .refunded {
            blocking.append("退款交易需人工确认关联原账单")
        }

        let autoPostable = blocking.isEmpty
            && statusResult.status == .posted
            && amountResult.value != nil

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: merchantResult.merchant,
            merchantScore: merchantResult.score,
            transactionDate: dateResult.date,
            dateScore: dateResult.score,
            type: typeResult.type,
            status: statusResult.status,
            statusScore: statusResult.score,
            platform: platform,
            paymentMethod: paymentMethod,
            transactionIdentifier: transactionID,
            remark: remark,
            overallConfidence: min(1, max(0, overall)),
            blockingReasons: blocking,
            warningReasons: warnings,
            autoPostable: autoPostable,
            recognizedText: recognizedText
        )
    }

    // MARK: - 状态

    private static func detectStatus(lines: [OCRLine]) -> (status: TransactionStatus, score: Double) {
        let lowered = lines.map { $0.text.lowercased() }.joined(separator: " ")
        for keyword in failureKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.failed, min(1.0, 0.85 + 0.15 * conf))
        }
        for keyword in refundKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.refunded, min(1.0, 0.85 + 0.15 * conf))
        }
        for keyword in successKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.posted, min(1.0, 0.85 + 0.15 * conf))
        }
        return (.needsReview, 0)
    }

    private static func confidence(for keyword: String, in lines: [OCRLine]) -> Double {
        var best: Float = 0
        for line in lines where line.text.contains(keyword) {
            best = max(best, line.confidence)
        }
        return Double(best)
    }

    // MARK: - 类型

    private static func detectType(lines: [OCRLine], status: TransactionStatus) -> (type: TransactionType, ambiguous: Bool) {
        if status == .refunded { return (.refund, false) }
        let lowered = lines.map { $0.text.lowercased() }.joined(separator: " ")
        // 明确的收款成功状态优先判定为收入（排除同时出现付款/支付成功的冲突页面）
        if lowered.contains("收款成功") && !lowered.contains("付款成功") && !lowered.contains("支付成功") {
            return (.income, false)
        }
        // 明确的付款/支付状态或收款方标签判定为支出
        if lowered.contains("付款成功") || lowered.contains("支付成功")
            || lowered.contains("收款方") || lowered.contains("付款给") || lowered.contains("转账给") {
            return (.expense, false)
        }
        let incomeHits = incomeKeywords.filter { lowered.contains($0.lowercased()) }.count
        let expenseHits = expenseKeywords.filter { lowered.contains($0.lowercased()) }.count
        if incomeHits > 0 && expenseHits == 0 { return (.income, false) }
        if expenseHits > 0 && incomeHits == 0 { return (.expense, false) }
        if incomeHits == 0 && expenseHits == 0 { return (.expense, true) }
        return (.transfer, true)
    }

    // MARK: - 金额

    private struct AmountCandidate {
        let value: Decimal
        let score: Double
        let box: CGRect
    }

    private static let amountPattern = "(?:[¥￥]|RMB|CNY|人民币|\\$|USD)?\\s*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\\.([0-9]{1,2}))?\\s*(?:元)?"

    private static func detectAmount(lines: [OCRLine]) -> (value: Decimal?, score: Double, ambiguous: Bool) {
        var grouped: [Decimal: (best: Double, count: Int, box: CGRect)] = [:]

        for line in lines {
            var sanitized = stripDateAndIDs(from: line.text)
            let hasExplicitExclusion = excludeAmountKeywords.contains { sanitized.contains($0) }
            let hasAmountLabel = amountLabelKeywords.contains { sanitized.contains($0) }
            if hasExplicitExclusion && !hasAmountLabel { continue }

            let hasCurrency = sanitized.contains("¥") || sanitized.contains("￥")
                || sanitized.contains("RMB") || sanitized.contains("CNY")
                || sanitized.contains("人民币") || sanitized.contains("元")
                || sanitized.contains("$") || sanitized.contains("USD")
            let hasTwoDecimals = sanitized.range(of: "[0-9]+\\.[0-9]{2}", options: .regularExpression) != nil
            guard hasCurrency || hasAmountLabel || hasTwoDecimals else { continue }

            guard let regex = try? NSRegularExpression(pattern: amountPattern) else { continue }
            let nsRange = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
            for match in regex.matches(in: sanitized, options: [], range: nsRange) {
                guard let intRange = Range(match.range(at: 1), in: sanitized) else { continue }
                var numeric = String(sanitized[intRange]).replacingOccurrences(of: ",", with: "")
                if let fracRange = Range(match.range(at: 2), in: sanitized) {
                    numeric += "." + String(sanitized[fracRange])
                }
                guard let value = Decimal(string: numeric), value > 0, value < 99_999_999 else { continue }

                var score: Double = 0
                if hasCurrency { score += 0.35 }
                if hasAmountLabel { score += 0.35 }
                if match.range(at: 2).location != NSNotFound {
                    score += 0.10
                    if hasCurrency { score += 0.05 } // 货币符号 + 两位小数是强金额信号
                }
                score += Double(line.confidence) * 0.15
                if line.boundingBox.height >= 0.022 { score += 0.10 }
                else if line.boundingBox.height >= 0.016 { score += 0.05 }
                if line.boundingBox.midY >= 0.30 && line.boundingBox.midY <= 0.78 { score += 0.05 }
                if hasExplicitExclusion { score -= 0.25 }
                score = min(1.0, max(0, score))

                if let existing = grouped[value] {
                    grouped[value] = (max(existing.best, score), existing.count + 1, existing.box)
                } else {
                    grouped[value] = (score, 1, line.boundingBox)
                }
            }
        }

        let sorted = grouped.map { value, info -> (value: Decimal, score: Double) in
            (value, min(1.0, info.best + (info.count > 1 ? 0.05 : 0)))
        }.sorted { $0.score > $1.score }

        guard let top = sorted.first else { return (nil, 0, false) }
        let ambiguous = sorted.count > 1 && sorted[1].score >= max(AppConfiguration.minimumAmountScore, top.score - 0.12)
        return (top.value, top.score, ambiguous)
    }

    private static func stripDateAndIDs(from text: String) -> String {
        var result = text
        let patterns = [
            "\\d{4}\\s*[-/年.]\\s*\\d{1,2}\\s*[-/月.]\\s*\\d{1,2}\\s*日?",
            "\\d{1,2}:\\d{2}(?::\\d{2})?",
            "[A-Za-z0-9]{16,}"
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return result
    }

    // MARK: - 时间

    private static func detectDate(lines: [OCRLine], captureDate: Date, calendar: Calendar) -> (date: Date?, score: Double) {
        let fullPattern = "(\\d{4})\\s*[-/年.]\\s*(\\d{1,2})\\s*[-/月.]\\s*(\\d{1,2})\\s*日?(?:\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?)?"
        let relativePattern = "(今天|昨日|昨天|今日)\\s*(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
        let timePattern = "(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"

        var best: (date: Date, score: Double)?

        for line in lines {
            let text = line.text
            let ocr = Double(line.confidence)
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)

            if let regex = try? NSRegularExpression(pattern: fullPattern),
               let match = regex.firstMatch(in: text, options: [], range: nsRange),
               match.numberOfRanges >= 4,
               let y = Int(text[Range(match.range(at: 1), in: text)!]),
               let mo = Int(text[Range(match.range(at: 2), in: text)!]),
               let d = Int(text[Range(match.range(at: 3), in: text)!]) {
                var comps = DateComponents()
                comps.calendar = calendar
                comps.timeZone = calendar.timeZone
                comps.year = y
                comps.month = mo
                comps.day = d
                if match.numberOfRanges > 4, let hRange = Range(match.range(at: 4), in: text),
                   let minRange = Range(match.range(at: 5), in: text),
                   let h = Int(text[hRange]), let mi = Int(text[minRange]) {
                    comps.hour = h
                    comps.minute = mi
                    if match.numberOfRanges > 6, let sRange = Range(match.range(at: 6), in: text),
                       let s = Int(text[sRange]) {
                        comps.second = s
                    }
                } else {
                    comps.hour = 12
                }
                if let date = calendar.date(from: comps) {
                    let score = min(1.0, 0.82 + 0.18 * ocr)
                    if best == nil || score > best!.score { best = (date, score) }
                    continue
                }
            }

            if let regex = try? NSRegularExpression(pattern: relativePattern),
               let match = regex.firstMatch(in: text, options: [], range: nsRange),
               let dayToken = Range(match.range(at: 1), in: text),
               let hRange = Range(match.range(at: 2), in: text),
               let mRange = Range(match.range(at: 3), in: text),
               let h = Int(text[hRange]), let mi = Int(text[mRange]) {
                let token = String(text[dayToken])
                let offset = (token == "昨天" || token == "昨日") ? -1 : 0
                guard let baseDay = calendar.date(byAdding: .day, value: offset, to: captureDate),
                      let date = setTime(hour: h, minute: mi, second: nil, on: baseDay, calendar: calendar) else { continue }
                let score = min(1.0, 0.72 + 0.18 * ocr)
                if best == nil || score > best!.score { best = (date, score) }
                continue
            }

            if let regex = try? NSRegularExpression(pattern: timePattern),
               let match = regex.firstMatch(in: text, options: [], range: nsRange),
               let hRange = Range(match.range(at: 1), in: text),
               let mRange = Range(match.range(at: 2), in: text),
               let h = Int(text[hRange]), let mi = Int(text[mRange]) {
                var baseDay = calendar.startOfDay(for: captureDate)
                if let candidate = setTime(hour: h, minute: mi, second: nil, on: baseDay, calendar: calendar),
                   candidate.timeIntervalSince(captureDate) > 7200,
                   let previous = calendar.date(byAdding: .day, value: -1, to: baseDay) {
                    baseDay = previous
                }
                guard let date = setTime(hour: h, minute: mi, second: nil, on: baseDay, calendar: calendar) else { continue }
                let score = min(0.79, 0.55 + 0.20 * ocr)
                if best == nil || score > best!.score { best = (date, score) }
            }
        }
        guard let best else { return (nil, 0) }
        return (best.date, best.score)
    }

    private static func setTime(hour: Int, minute: Int, second: Int?, on day: Date, calendar: Calendar) -> Date? {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.hour = hour
        comps.minute = minute
        comps.second = second ?? 0
        return calendar.date(from: comps)
    }

    // MARK: - 商户

    private static let merchantPattern = "(?:商户名称|收款商户|商家名称|收款方|收款人|付款对象|付款给|转账给|商户|商家|Merchant|Payee)\\s*[:：]?\\s*(.+)"

    private static func detectMerchant(lines: [OCRLine]) -> (merchant: String?, score: Double) {
        var best: (merchant: String, score: Double)?
        for line in lines {
            guard let regex = try? NSRegularExpression(pattern: merchantPattern, options: [.caseInsensitive]) else { continue }
            let nsRange = NSRange(line.text.startIndex..<line.text.endIndex, in: line.text)
            guard let match = regex.firstMatch(in: line.text, options: [], range: nsRange),
                  let valueRange = Range(match.range(at: 1), in: line.text) else { continue }
            let raw = cleanMerchant(String(line.text[valueRange]))
            guard isValidMerchant(raw) else { continue }
            let score = min(1.0, 0.75 + 0.20 * Double(line.confidence))
            if best == nil || score > best!.score { best = (raw, score) }
        }
        if let best { return (best.merchant, best.score) }

        // 无标签兜底：只给低分，按规则进入待处理队列，绝不臆造商户
        for line in lines {
            let candidate = cleanMerchant(line.text)
            guard isValidMerchant(candidate), candidate.count <= 20 else { continue }
            let words = candidate.reduce(0) { $0 + (labelNoise.contains(String($1)) ? 1 : 0) }
            if words > 0 || candidate.contains("成功") || candidate.contains("金额") { continue }
            let score = min(0.59, 0.45 + 0.12 * Double(line.confidence))
            if best == nil || score > best!.score { best = (candidate, score) }
        }
        return best.map { ($0.merchant, $0.score) } ?? (nil, 0)
    }

    private static func cleanMerchant(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ":：·•-—|"))
        for separator in ["  ", "\t"] {
            text = text.replacingOccurrences(of: separator, with: " ")
        }
        return String(text.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isValidMerchant(_ value: String) -> Bool {
        guard value.count >= 2, value.count <= 40 else { return false }
        let letters = value.range(of: "[\\p{Han}A-Za-z0-9]", options: .regularExpression)
        guard letters != nil else { return false }
        let digitsOnly = value.range(of: "^[0-9.¥￥,\\s]+$", options: .regularExpression) != nil
        if digitsOnly { return false }
        if value.contains("支付成功") || value.contains("付款成功") || value.contains("交易成功") { return false }
        return true
    }

    // MARK: - 平台 / 支付方式 / 单号 / 备注

    private static func detectPlatform(lines: [OCRLine]) -> String? {
        let text = lines.map(\.text).joined(separator: " ")
        if text.contains("微信支付") || text.contains("微信") { return "微信支付" }
        if text.contains("支付宝") || text.contains("蚂蚁集团") { return "支付宝" }
        if text.contains("云闪付") || text.contains("银联") { return "云闪付" }
        if text.contains("Apple Pay") { return "Apple Pay" }
        if text.contains("银行") || text.contains("储蓄卡") || text.contains("信用卡") { return "银行卡" }
        return nil
    }

    private static func detectPaymentMethod(lines: [OCRLine]) -> String? {
        for line in lines {
            for keyword in paymentMethodKeywords where line.text.contains(keyword) {
                return keyword
            }
        }
        return nil
    }

    private static func detectTransactionIdentifier(lines: [OCRLine]) -> String? {
        let pattern = "(?:交易单号|订单号|交易流水号|流水号|交易号|退款单号)\\s*[:：]?\\s*([A-Za-z0-9_-]{12,})"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let nsRange = NSRange(line.text.startIndex..<line.text.endIndex, in: line.text)
            if let match = regex.firstMatch(in: line.text, options: [], range: nsRange),
               let valueRange = Range(match.range(at: 1), in: line.text) {
                return String(line.text[valueRange])
            }
        }
        return nil
    }

    private static func detectRemark(lines: [OCRLine]) -> String? {
        let pattern = "(?:备注|商品说明|商品名称|订单说明|转账说明)\\s*[:：]?\\s*(.+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let nsRange = NSRange(line.text.startIndex..<line.text.endIndex, in: line.text)
            if let match = regex.firstMatch(in: line.text, options: [], range: nsRange),
               let valueRange = Range(match.range(at: 1), in: line.text) {
                let value = String(line.text[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return String(value.prefix(80)) }
            }
        }
        return nil
    }
}
