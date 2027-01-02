import Foundation

/// 微信转账收款页专用解析器（含「转账时间 / 收款时间」的「你已收款，资金已存入零钱」页）。
///
/// 解决：三位数及以上大额转账（如 ¥520.00）显示「金额待补充」、货币符号被 OCR 误读为 `*` / `·`、
/// 货币与数字拆块、零钱余额混淆、转账时间与收款时间优先级错误、因「转账时间」「零钱」误判支出。
/// 交易方向固定为收入（页面主体明确「你已收款」），金额有效即自动入账，分类「转账收入」，不计入消费预算。
enum WeChatTransferReceiptParser {
    static let explicitIncomePhrases: [String] = [
        "你已收款", "资金已存入零钱", "已收款", "收款成功", "收到转账", "收入到账", "收款到账"
    ]
    private static let explicitExpensePhrases: [String] = [
        "你已付款", "支付成功", "付款成功", "扣款成功", "你已付钱", "支出成功"
    ]

    /// 是否微信转账收款页：有明确收款收入语义 + 转账时间或收款时间标签，且无明确付款语义。
    static func matchesPage(lines: [OCRLine]) -> Bool {
        let text = lines.map(\.text).joined(separator: " ")
        let compacted = MerchantExtractionService.compact(text)
        let hasIncome = explicitIncomePhrases.contains { compacted.contains($0) }
        let hasExpense = explicitExpensePhrases.contains { compacted.contains($0) }
        let hasTransferFields = compacted.contains("转账时间") || compacted.contains("收款时间")
        return hasIncome && !hasExpense && hasTransferFields
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        let recognizedText = sorted.map(\.text).joined(separator: "\n")
        let amountResult = detectHeroAmount(lines: sorted)
        let dateResult = detectReceiptTime(lines: sorted, calendar: calendar)
        let direction: TransactionDirection = .income

        var warnings: [String] = []
        if amountResult.value == nil { warnings.append("未识别到微信转账收款主金额") }
        if dateResult.date == nil { warnings.append("未识别到收款时间，将使用截图时刻") }

        let overall = 0.40 * amountResult.score
            + 0.30 * 0.99
            + 0.15 * 0.96
            + 0.15 * dateResult.score

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: "微信收款",
            merchantScore: 0.95,
            merchantSource: "微信转账收款主体语义（对方未显示不编造）",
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
            recognizedText: recognizedText,
            categoryHint: "转账收入"
        )
    }

    // MARK: - 主金额（坐标带在「你已收款」下方、「零钱余额」上方）

    private static func detectHeroAmount(lines: [OCRLine]) -> WeChatAmountExtractor.MatchResult {
        let headline = lines.first { line in
            let c = MerchantExtractionService.compact(line.text)
            return c.contains("你已收款") || c.contains("资金已存入零钱") || c.contains("已收款")
        }
        let headlineY = headline?.boundingBox.midY
        let balanceLabelY = lines.first {
            MerchantExtractionService.compact($0.text).contains("零钱余额")
        }?.boundingBox.midY
        let transferLabelY = lines.first {
            let c = MerchantExtractionService.compact($0.text)
            return c.contains("转账时间") || c.contains("收款时间")
        }?.boundingBox.midY

        // 优先：标题下方、零钱余额上方；没有零钱余额标签时退到转账/收款时间标签上方
        let lowerBound = balanceLabelY ?? transferLabelY
        let result = WeChatAmountExtractor.extractHeroAmount(
            lines: lines,
            lowerBoundY: lowerBound,
            upperBoundY: headlineY,
            centerOnly: true,
            fallbackLowerBoundY: transferLabelY
        )
        if result.value != nil { return result }

        // 标题识别异常时，仍只取表单区上方的大号主金额（绝不把零钱余额/时间数字当金额）
        return WeChatAmountExtractor.extractHeroAmount(
            lines: lines,
            lowerBoundY: transferLabelY,
            upperBoundY: nil,
            centerOnly: true
        )
    }

    // MARK: - 收款完成时间（优先「收款时间」，再退回「转账时间」）

    static func detectReceiptTime(lines: [OCRLine], calendar: Calendar) -> (date: Date?, score: Double) {
        let pattern = "(\\d{4})\\s*[-/年.]\\s*(\\d{1,2})\\s*[-/月.]\\s*(\\d{1,2})\\s*日?\\s+([0-9]{1,2})\\s*[:：]\\s*([0-9]{2})(?:\\s*[:：]\\s*([0-9]{2}))?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (nil, 0) }
        for label in ["收款时间", "转账时间"] {
            for line in lines where MerchantExtractionService.compact(line.text).contains(label) {
                let rowNeighbors = lines
                    .filter { abs($0.boundingBox.midY - line.boundingBox.midY) <= 0.018 && $0.text != line.text }
                    .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                var texts = [line.text]
                texts.append(contentsOf: rowNeighbors.map(\.text))
                // 标签与日期分块同行时，按从左到右拼接整行再匹配一次
                let mergedRow = ([line] + rowNeighbors).sorted { $0.boundingBox.minX < $1.boundingBox.minX }.map(\.text).joined(separator: " ")
                texts.append(mergedRow)

                for text in texts {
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
