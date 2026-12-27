import Foundation

/// 微信收款结果页专用解析器。
/// 页面主体语义「你已收款，资金已存入零钱」明确为收入，即使同时出现「转账时间」「零钱」也不得判为支出；
/// 交易金额取主体提示下方的大号金额，与「零钱余额」标签严格区分；
/// 交易时间优先采用明确的「收款时间」（完成时间），而不是「转账时间」（发起时间）。
enum WeChatReceiptParser {
    /// 明确的收入语义（优先级最高）
    static let explicitIncomePhrases: [String] = [
        "你已收款", "已收款", "资金已存入零钱", "收款成功", "收到转账",
        "已收到款项", "你收到了", "收入到账", "收款到账"
    ]

    /// 明确的支出语义
    static let explicitExpensePhrases: [String] = [
        "你已付款", "支付成功", "付款成功", "扣款成功", "支出成功",
        "已向某人转账", "已支付", "付款金额", "已付款"
    ]

    private static let amountPattern = "[¥￥]\\s*([0-9]{1,3}(?:,[0-9]{3})*|[0-9]+)(?:\\.([0-9]{1,2}))?"
    private static let dateTimePattern = "(\\d{4})\\s*[-/年.]\\s*(\\d{1,2})\\s*[-/月.]\\s*(\\d{1,2})\\s*日?\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"

    static func matchesPage(lines: [OCRLine]) -> Bool {
        let text = lines.map(\.text).joined(separator: " ")
        let hasIncome = explicitIncomePhrases.contains { text.contains($0) }
        let hasExpense = explicitExpensePhrases.contains { text.contains($0) }
        let hasWeChatReceiptContext = text.contains("零钱") || text.contains("收款时间")
            || text.contains("转账时间") || text.contains("账单详情")
        return hasIncome && !hasExpense && hasWeChatReceiptContext
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        let recognizedText = sorted.map(\.text).joined(separator: "\n")
        let amountResult = detectAmount(lines: sorted)
        let dateResult = detectReceiptTime(lines: sorted, calendar: calendar)
        let direction: TransactionDirection = .income

        var warnings: [String] = []
        if amountResult.value == nil { warnings.append("未识别到微信收款交易金额") }
        if dateResult.date == nil { warnings.append("未识别到收款时间，将使用截图时刻") }

        let overall = 0.40 * amountResult.score
            + 0.30 * 0.99
            + 0.15 * 0.95
            + 0.15 * dateResult.score

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: "微信收款",
            merchantScore: 0.95,
            merchantSource: "微信收款页主体语义",
            transactionDate: dateResult.date,
            dateScore: dateResult.score,
            direction: direction,
            directionScore: 0.99,
            pageType: .paymentSuccess,
            type: .income,
            status: .posted,
            statusScore: 0.98,
            platform: "微信",
            paymentMethod: "微信零钱",
            transactionIdentifier: nil,
            remark: "微信收款",
            product: nil,
            overallConfidence: min(1, max(0, overall)),
            blockingReasons: [],
            warningReasons: warnings,
            autoPostable: amountResult.value != nil,
            recognizedText: recognizedText
        )
    }

    // MARK: - 金额（排除零钱余额与时间戳）

    private struct AmountResult {
        let value: Decimal?
        let score: Double
    }

    private static func detectAmount(lines: [OCRLine]) -> AmountResult {
        let headline = lines.first { line in
            let c = MerchantExtractionService.compact(line.text)
            return c.contains("你已收款") || c.contains("资金已存入零钱")
        }
        let headlineY = headline?.boundingBox.midY
        let balanceLabelY = lines.first { MerchantExtractionService.compact($0.text).contains("零钱余额") }?.boundingBox.midY

        let candidates = lines.compactMap { line -> (value: Decimal, score: Double, height: CGFloat, line: OCRLine)? in
            let compacted = MerchantExtractionService.compact(line.text)
            if compacted.contains("余额") || compacted.contains("转账时间") || compacted.contains("收款时间")
                || compacted.contains("账单详情") || compacted.contains("你已收款") || compacted.contains("资金已存入零钱") {
                return nil
            }
            guard let regex = try? NSRegularExpression(pattern: amountPattern) else { return nil }
            let ns = line.text as NSString
            guard let match = regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 2 else { return nil }
            let intPart = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
            var numeric = intPart
            var hasTwoFractions = false
            if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
                let frac = ns.substring(with: match.range(at: 2))
                numeric += "." + frac
                hasTwoFractions = frac.count == 2
            }
            guard let value = Decimal(string: numeric), value > 0, value < 99_999_999 else { return nil }
            // 主体大号金额字体明显大于表单文字；以字体代理高度为主要排序依据
            var score = 0.62 + Double(line.confidence) * 0.12
                + min(0.18, Double(line.boundingBox.height) * 3.0)
            if hasTwoFractions { score += 0.05 }
            return (value, min(1, score), line.boundingBox.height, line)
        }
        guard !candidates.isEmpty else { return AmountResult(value: nil, score: 0) }

        // 按坐标筛选：位于「你已收款」标题下方、且在「零钱余额」标签上方
        let positioned = candidates.filter { candidate in
            let y = candidate.line.boundingBox.midY
            if let headlineY, y >= headlineY - 0.005 { return false }
            if let balanceLabelY, y <= balanceLabelY + 0.005 { return false }
            return true
        }
        let zone = positioned.isEmpty ? candidates : positioned
        guard let best = zone.max(by: { lhs, rhs in
            if abs(lhs.height - rhs.height) > 0.004 { return lhs.height < rhs.height }
            return lhs.score < rhs.score
        }) else { return AmountResult(value: nil, score: 0) }
        return AmountResult(value: FinanceCalculationService.roundCurrency(best.value), score: best.score)
    }

    // MARK: - 收款完成时间

    private static func detectReceiptTime(lines: [OCRLine], calendar: Calendar) -> (date: Date?, score: Double) {
        guard let regex = try? NSRegularExpression(pattern: dateTimePattern) else { return (nil, 0) }
        // 明确优先「收款时间」，不存在时才退回「转账时间」
        for label in ["收款时间", "转账时间"] {
            for line in lines where MerchantExtractionService.compact(line.text).contains(label) {
                // Vision 可能把「收款时间」与右侧日期拆成两个同排文本块，先查同行再按坐标取最近日期行
                let rowLines = [line.text]
                    + lines
                        .filter { abs($0.boundingBox.midY - line.boundingBox.midY) <= 0.018 && $0.text != line.text }
                        .sorted { abs($0.boundingBox.midY - line.boundingBox.midY) < abs($1.boundingBox.midY - line.boundingBox.midY) }
                        .map(\.text)
                for text in rowLines {
                    let ns = text as NSString
                    guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
                          match.numberOfRanges >= 6,
                          let y = Int(ns.substring(with: match.range(at: 1))),
                          let mo = Int(ns.substring(with: match.range(at: 2))),
                          let d = Int(ns.substring(with: match.range(at: 3))),
                          let h = Int(ns.substring(with: match.range(at: 4))),
                          let mi = Int(ns.substring(with: match.range(at: 5))) else { continue }
                    var comps = DateComponents()
                    comps.calendar = calendar
                    comps.timeZone = calendar.timeZone
                    comps.year = y
                    comps.month = mo
                    comps.day = d
                    comps.hour = h
                    comps.minute = mi
                    comps.second = match.range(at: 6).location != NSNotFound ? Int(ns.substring(with: match.range(at: 6))) : 0
                    if let date = calendar.date(from: comps) {
                        let score = label == "收款时间" ? 0.98 : 0.86
                        return (date, score)
                    }
                }
            }
        }
        return (nil, 0)
    }
}
