import Foundation

/// 逐字段评分结果。严禁把 OCR 平均置信度直接当作最终交易正确率。
struct ParsedTransaction: Sendable {
    let amount: Decimal?
    let amountScore: Double
    let merchant: String?
    let merchantScore: Double
    let transactionDate: Date?
    let dateScore: Double
    /// 交易方向（与消费类别无关）
    let direction: TransactionDirection
    let directionScore: Double
    let pageType: TransactionPageType
    let type: TransactionType
    let status: TransactionStatus
    let statusScore: Double
    let platform: String?
    let paymentMethod: String?
    let transactionIdentifier: String?
    let remark: String?
    let product: String?
    let overallConfidence: Double
    let blockingReasons: [String]
    let warningReasons: [String]
    let autoPostable: Bool
    let recognizedText: String
}

/// 基于页面类型、方向证据、金额正则与位置综合解析；方向与分类完全解耦。
enum TransactionParser {
    private static let failureKeywords = ["支付失败", "付款失败", "交易失败", "转账失败", "未支付", "待支付", "支付取消", "交易关闭", "订单已关闭", "已取消", "支付超时", "Payment Failed", "Transaction Failed", "Payment Declined"]
    private static let pendingKeywords = ["待支付", "待付款", "等待付款", "支付超时", "确认付款"]
    private static let refundKeywords = ["退款成功", "已退款", "退款到账", "全额退款", "部分退款", "交易撤销", "原路退回", "退款金额", "Refund Successful", "Refunded"]
    private static let successKeywords = ["支付成功", "付款成功", "交易成功", "转账成功", "收款成功", "已支付", "支付完成", "充值成功", "缴费成功", "扣款成功", "交易已完成", "购买成功", "Payment Successful", "Payment Success", "Transaction Successful", "Paid"]
    private static let amountLabelKeywords = ["金额", "实付", "合计", "总计", "支付金额", "付款金额", "交易金额", "退款金额", "订单金额", "应付", "Amount", "Total", "Paid"]
    private static let excludeAmountKeywords = ["余额", "可用余额", "账户余额", "优惠", "立减", "折扣", "红包抵扣", "积分", "限额", "免密", "找零", "找赎"]
    private static let paymentMethodKeywords = ["零钱通", "零钱", "余额宝", "花呗", "借呗", "信用卡", "储蓄卡", "银行卡", "招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "浦发银行", "中信银行", "Apple Pay", "云闪付"]
    private static let labelNoise = Set(["商户", "商家", "付款", "支付", "成功", "失败", "退款", "金额", "时间", "日期", "订单", "单号", "备注", "合计", "实付", "交易", "微信支付", "支付宝", "服务器", "返回", "完成", "详情", "查看", "账单", "零钱", "余额"])

    /// 会被视为交易平台的消费场景（商户品牌不算平台，避免把“星巴克”当支付平台）。
    private static let commercePlatforms: [(name: String, keywords: [String])] = [
        ("美团外卖", ["美团外卖", "美团配送"]),
        ("淘宝闪购", ["淘宝闪购", "小时达"]),
        ("饿了么", ["饿了么"]),
        ("大众点评", ["大众点评"]),
        ("淘宝", ["淘宝"]),
        ("天猫", ["天猫"]),
        ("京东", ["京东", "JD.com"]),
        ("拼多多", ["拼多多"]),
        ("唯品会", ["唯品会"]),
        ("得物", ["得物"]),
        ("滴滴出行", ["滴滴出行", "滴滴快车", "滴滴专车", "滴滴打车"]),
        ("高德打车", ["高德打车"]),
        ("铁路12306", ["铁路12306", "12306"]),
        ("哈啰出行", ["哈啰出行", "哈啰单车"]),
        ("腾讯视频", ["腾讯视频"]),
        ("爱奇艺", ["爱奇艺"]),
        ("网易云音乐", ["网易云音乐"]),
        ("Steam", ["Steam"])
    ]

    static func parse(lines: [OCRLine], captureDate: Date = Date(), calendar: Calendar = Calendar.current) -> ParsedTransaction {
        let recognizedText = lines.map(\.text).joined(separator: "\n")
        var blocking: [String] = []
        var warnings: [String] = []

        // 1. 交易状态（硬门槛：没有明确成功状态不自动入账，但交易仍可保存为待核实）
        let statusResult = detectStatus(lines: lines)
        if statusResult.score < AppConfiguration.minimumStatusScore {
            blocking.append("未明确识别到支付成功状态")
        }

        // 2. 金额（严格验证，绝不猜测；识别不到保持 nil）
        let amountResult = detectAmount(lines: lines)
        if amountResult.value == nil || amountResult.score < AppConfiguration.minimumAmountScore {
            blocking.append("金额缺失或置信度不足")
        }
        if amountResult.ambiguous {
            blocking.append("存在多个候选金额，无法唯一确定")
        }

        // 3. 交易时间
        let dateResult = detectDate(lines: lines, captureDate: captureDate, calendar: calendar)
        if dateResult.date == nil || dateResult.score < AppConfiguration.minimumDateScore {
            blocking.append("未识别到可信交易时间")
        } else if dateResult.score < 0.8 {
            warnings.append("交易时间由截图时刻补全，建议核对")
        }

        let platform = detectPlatform(lines: lines)

        // 4. 商户：非交易页面（无金额且无明确状态）不臆造商户
        let merchantResult: (merchant: String?, score: Double, product: String?)
        if amountResult.value == nil && statusResult.status == .needsReview && !containsPlatform(text: recognizedText) {
            merchantResult = (nil, 0, MerchantRecognitionService.extractProduct(from: lines))
        } else {
            let match = detectMerchant(lines: lines, platform: platform)
            merchantResult = (match.merchant, match.score, match.product)
        }
        if merchantResult.merchant == nil || merchantResult.score < AppConfiguration.minimumMerchantScore {
            blocking.append("商户信息不足")
        }

        // 5. 页面类型 + 交易方向（完全独立于分类）
        let page = TransactionDirectionClassifier.pageType(lines: lines, status: statusResult.status)
        let directionResult = TransactionDirectionClassifier.classify(
            lines: lines,
            status: statusResult.status,
            platform: platform,
            hasCommerceIdentity: merchantResult.merchant != nil || platform != nil
        )
        if directionResult.direction == .unknown {
            blocking.append("无法判断交易方向（收入 / 支出）")
        } else if directionResult.isAmbiguous {
            blocking.append("交易方向存在冲突证据")
        }

        let paymentMethod = detectPaymentMethod(lines: lines)
        let transactionID = detectTransactionIdentifier(lines: lines)
        let remark = detectRemark(lines: lines)

        // 6. 综合置信度（方向权重 25%，不再使用 OCR 平均置信度）
        let overall = amountResult.score * 0.35
            + statusResult.score * 0.15
            + merchantResult.score * 0.15
            + dateResult.score * 0.10
            + directionResult.score * 0.25

        if overall < AppConfiguration.minimumOverallConfidence {
            blocking.append("综合识别可信度不足")
        }
        if statusResult.status == .failed {
            blocking.append("页面显示支付失败，不自动记账")
        }
        if statusResult.status == .refunded || directionResult.direction == .refund {
            blocking.append("退款交易需人工确认关联原账单")
        }
        if statusResult.status == .pending || page == .pendingPayment {
            blocking.append("交易尚未完成（待付款）")
        }

        let autoPostable = blocking.isEmpty
            && statusResult.status == .posted
            && amountResult.value != nil
            && directionResult.direction != .unknown
            && !directionResult.isAmbiguous

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: merchantResult.merchant,
            merchantScore: merchantResult.score,
            transactionDate: dateResult.date,
            dateScore: dateResult.score,
            direction: directionResult.direction,
            directionScore: directionResult.score,
            pageType: page,
            type: directionResult.direction.transactionType,
            status: statusResult.status,
            statusScore: statusResult.score,
            platform: platform,
            paymentMethod: paymentMethod,
            transactionIdentifier: transactionID,
            remark: remark,
            product: merchantResult.product,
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
            // 「待支付 / 未支付」属于未完成，不是失败；仍不自动入账
            if pendingKeywords.contains(where: { keyword.contains($0) || $0.contains(keyword) }) {
                return (.pending, max(0.8, confidence(for: keyword, in: lines)))
            }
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
        for line in lines where line.text.lowercased().contains(keyword.lowercased()) {
            best = max(best, line.confidence)
        }
        return Double(best)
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
            let sanitized = stripDateAndIDs(from: line.text)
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
                    if hasCurrency { score += 0.05 }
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
        let relativePattern = "(今天|今日|昨天|昨日)\\s*(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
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

    private static func detectMerchant(lines: [OCRLine], platform: String?) -> (merchant: String?, score: Double, product: String?) {
        var extracted: (merchant: String, score: Double)?
        for line in lines {
            guard let regex = try? NSRegularExpression(pattern: merchantPattern, options: [.caseInsensitive]) else { continue }
            let nsRange = NSRange(line.text.startIndex..<line.text.endIndex, in: line.text)
            guard let match = regex.firstMatch(in: line.text, options: [], range: nsRange),
                  let valueRange = Range(match.range(at: 1), in: line.text) else { continue }
            let raw = cleanMerchant(String(line.text[valueRange]))
            guard isValidMerchant(raw) else { continue }
            let score = min(1.0, 0.75 + 0.20 * Double(line.confidence))
            if extracted == nil || score > extracted!.score { extracted = (raw, score) }
        }

        let match = MerchantRecognitionService.match(
            lines: lines,
            extractedMerchant: extracted?.merchant,
            platform: platform,
            customRules: []
        )

        if !match.canonicalName.isEmpty, isValidMerchant(match.canonicalName) {
            let score = extracted != nil ? max(match.score, extracted!.score) : match.score
            return (match.canonicalName, score, match.productText)
        }

        // 无标签兜底：只给低分，按规则进入待核实，绝不臆造商户
        var fallback: (merchant: String, score: Double)?
        for line in lines {
            let candidate = cleanMerchant(line.text)
            guard isValidMerchant(candidate), candidate.count <= 20 else { continue }
            if candidate.contains("成功") || candidate.contains("金额") || candidate.contains("支付") || candidate.contains("退款") { continue }
            let noiseHits = candidate.filter { labelNoise.contains(String($0)) }.count
            if noiseHits > 0 { continue }
            let score = min(0.59, 0.45 + 0.12 * Double(line.confidence))
            if fallback == nil || score > fallback!.score { fallback = (candidate, score) }
        }
        return (fallback?.merchant, fallback?.score ?? 0, match.productText)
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

    private static func containsPlatform(text: String) -> Bool {
        commercePlatforms.contains { entry in entry.keywords.contains { text.localizedCaseInsensitiveContains($0) } }
    }

    private static func detectPlatform(lines: [OCRLine]) -> String? {
        let text = lines.map(\.text).joined(separator: " ")
        for entry in commercePlatforms {
            if entry.keywords.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
                return entry.name
            }
        }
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
        let pattern = "(?:交易单号|订单号|订单编号|交易流水号|流水号|交易号|退款单号)\\s*[:：]?\\s*([A-Za-z0-9_-]{12,})"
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
        let pattern = "(?:备注|商品说明|商品名称|订单说明|转账说明|商品)\\s*[:：]?\\s*(.+)"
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
