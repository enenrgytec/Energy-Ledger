import Foundation

/// 逐字段评分结果。严禁把 OCR 平均置信度直接当作最终交易正确率。
struct ParsedTransaction: Sendable {
    let amount: Decimal?
    let amountScore: Double
    let merchant: String?
    let merchantScore: Double
    let merchantSource: String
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
    /// 仅保留诊断信息；2.2 起金额有效即入账，不再以这些原因阻断自动保存。
    let blockingReasons: [String]
    let warningReasons: [String]
    let autoPostable: Bool
    let recognizedText: String
    /// 专用解析器给出的精准分类提示（如「红包收入」「转账收入」）；nil 时由统一分类器按关键词归一化。
    var categoryHint: String? = nil
}

/// 基于页面结构、方向证据、金额正则与位置综合解析；方向与分类完全解耦。
enum TransactionParser {
    private static let failureKeywords = ["支付失败", "付款失败", "交易失败", "转账失败", "未支付", "待支付", "支付取消", "交易关闭", "订单已关闭", "已取消", "支付超时", "Payment Failed", "Transaction Failed", "Payment Declined"]
    private static let pendingKeywords = ["待支付", "待付款", "等待付款", "支付超时", "确认付款", "退款处理中", "处理中", "支付中"]
    private static let refundKeywords = ["退款成功", "已退款", "退款到账", "全额退款", "部分退款", "交易撤销", "原路退回", "退款金额", "Refund Successful", "Refunded"]
    private static let successKeywords = ["支付成功", "付款成功", "交易成功", "转账成功", "收款成功", "已支付", "支付完成", "充值成功", "缴费成功", "扣款成功", "交易已完成", "购买成功", "Payment Successful", "Payment Success", "Transaction Successful", "Paid"]
    /// 外卖/订单详情页没有「支付成功」字样，但「商家已接单 / 骑手正在赶往商家」代表已支付订单。
    private static let orderProgressKeywords = ["商家已接单", "骑手正在赶往商家", "骑手已取货", "骑手正在取餐", "配送中", "订单已完成", "交易完成", "待收货", "已发货", "订单提交成功", "下单成功"]
    private static let topAmountLabelKeywords = ["实付金额", "实付", "合计", "总计", "付款金额", "支付金额", "交易金额", "退款金额", "应付金额"]
    private static let weakAmountLabelKeywords = ["金额", "订单金额", "商品金额", "消费金额", "应付", "收款金额", "待支付"]
    private static let amountLabelKeywords = topAmountLabelKeywords + weakAmountLabelKeywords
    private static let excludeAmountKeywords = ["余额", "可用余额", "账户余额", "优惠", "立减", "折扣", "红包抵扣", "积分", "限额", "免密", "找零", "找赎", "原价", "满减", "预计送达", "强风"]
    private static let paymentMethodKeywords = ["零钱通", "零钱", "余额宝", "花呗", "借呗", "信用卡", "储蓄卡", "银行卡", "招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "浦发银行", "中信银行", "Apple Pay", "云闪付"]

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

    /// 2.8 统一入口：先判定截图页面类型，淘宝闪购与微信收款走专用解析器，其余沿用通用结构规则。
    static func parse(lines: [OCRLine], captureDate: Date = Date(), calendar: Calendar = Calendar.current) -> ParsedTransaction {
        ScreenshotRecognitionService.parse(lines: lines, captureDate: captureDate, calendar: calendar)
    }

    /// 通用页面解析核心（微信付款 / 支付宝 / 美团外卖 / 普通消费凭证等）。
    static func parseCore(lines: [OCRLine], captureDate: Date = Date(), calendar: Calendar = Calendar.current) -> ParsedTransaction {
        let recognizedText = lines.map(\.text).joined(separator: "\n")
        var blocking: [String] = []
        var warnings: [String] = []

        // 1. 交易状态：失败/待付款属于未完成交易；订单进行中视为已支付
        let statusResult = detectStatus(lines: lines)
        if statusResult.status == .failed {
            blocking.append("页面显示支付失败，不生成账单")
        }
        if statusResult.status == .pending {
            blocking.append("交易尚未完成（待付款/处理中）")
        }

        // 2. 金额：只接受结构化金额，绝不猜测（学校食堂名称中的 15 不会成为金额）
        let amountResult = detectAmount(lines: lines)
        if amountResult.value == nil {
            blocking.append("未识别到有效金额")
        } else if amountResult.score < 0.45 {
            warnings.append("金额置信度偏低，仍按识别结果入账")
        }
        if amountResult.ambiguous {
            warnings.append("存在多个金额候选，已按标签/位置选择最可信金额")
        }

        // 3. 交易时间：优先完整日期 + 邻近时间；没有可靠时间时由上层使用截图时刻
        let dateResult = detectDate(lines: lines, captureDate: captureDate, calendar: calendar)
        if dateResult.date == nil {
            warnings.append("未识别到交易时间，将使用截图时间")
        }

        let platform = detectPlatform(lines: lines)

        // 4. 商户：基于 OCR 坐标与页面结构识别，黑名单状态词永不作为商户
        let merchantResult: MerchantExtractionResult
        if amountResult.value == nil && statusResult.status == .needsReview && !containsPlatform(text: recognizedText) {
            merchantResult = MerchantExtractionResult(merchant: nil, score: 0, product: MerchantRecognitionService.extractProduct(from: lines), source: "无")
        } else {
            merchantResult = MerchantExtractionService.extract(
                lines: lines,
                platform: platform,
                amountLine: amountResult.line
            )
        }
        if merchantResult.merchant == nil {
            warnings.append("未识别到商户名称，将使用未知商户入账")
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
            warnings.append("无法判断交易方向，将按支出入账并允许随时修改")
        } else if directionResult.isAmbiguous {
            warnings.append("交易方向证据不一致，已按支付场景处理")
        }

        let paymentMethod = detectPaymentMethod(lines: lines)
        let transactionID = detectTransactionIdentifier(lines: lines)
        let remark = detectRemark(lines: lines)

        // 6. 综合置信度仅用于展示/诊断，不再作为入账门槛
        let overall = amountResult.score * 0.35
            + statusResult.score * 0.15
            + merchantResult.score * 0.15
            + dateResult.score * 0.10
            + directionResult.score * 0.25
        if overall < AppConfiguration.minimumOverallConfidence {
            warnings.append("综合识别可信度不足，仍按有效金额入账")
        }

        // 2.2 唯一入账条件：识别到有效金额，且不是失败/待付款页面。
        // 商户未知、分类兜底、置信度低都不能阻止自动保存。
        let autoPostable = amountResult.value != nil
            && statusResult.status != .failed
            && statusResult.status != .pending
            && page != .pendingPayment
            && page != .failure

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: merchantResult.merchant,
            merchantScore: merchantResult.score,
            merchantSource: merchantResult.source,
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
        // 先判断明确的失败；「待支付/未支付」属于未完成而不是失败。
        for keyword in failureKeywords where lowered.contains(keyword.lowercased()) {
            if pendingKeywords.contains(where: { keyword.contains($0) || $0.contains(keyword) }) {
                return (.pending, max(0.8, confidence(for: keyword, in: lines)))
            }
            let conf = confidence(for: keyword, in: lines)
            return (.failed, min(1.0, 0.85 + 0.15 * conf))
        }
        for keyword in pendingKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.pending, min(1.0, 0.82 + 0.15 * conf))
        }
        for keyword in refundKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.refunded, min(1.0, 0.85 + 0.15 * conf))
        }
        for keyword in successKeywords where lowered.contains(keyword.lowercased()) {
            let conf = confidence(for: keyword, in: lines)
            return (.posted, min(1.0, 0.85 + 0.15 * conf))
        }
        for keyword in orderProgressKeywords where lowered.contains(keyword.lowercased()) {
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

    private struct AmountDetection {
        let value: Decimal?
        let score: Double
        let ambiguous: Bool
        let line: OCRLine?
    }

    private struct AmountGroup {
        var score: Double
        var line: OCRLine
    }

    private static let amountPattern = "(?:[¥￥]|RMB|CNY|人民币|\\$|USD)?\\s*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\\.([0-9]{1,2}))?\\s*(?:元)?"

    private static func detectAmount(lines: [OCRLine]) -> AmountDetection {
        var grouped: [Decimal: AmountGroup] = [:]

        for line in lines {
            let raw = line.text
            let compacted = raw.replacingOccurrences(of: " ", with: "")
            if compacted.contains("预计送达") || compacted.contains("预计") && compacted.contains("送达") {
                continue
            }
            let sanitized = stripDateAndIDs(from: raw)
            let hasAnyLabel = amountLabelKeywords.contains { sanitized.contains($0) }
            let hasGlobalExclusion = excludeAmountKeywords.contains { sanitized.contains($0) }
            if hasGlobalExclusion && !hasAnyLabel { continue }

            guard let regex = try? NSRegularExpression(pattern: amountPattern) else { continue }
            let ns = sanitized as NSString
            let sanitizedLength = ns.length
            for match in regex.matches(in: sanitized, options: [], range: NSRange(location: 0, length: sanitizedLength)) {
                let fullRange = match.range(at: 0)
                let intRange = match.range(at: 1)
                guard intRange.location != NSNotFound else { continue }
                var numeric = ns.substring(with: intRange).replacingOccurrences(of: ",", with: "")
                let fracRange = match.range(at: 2)
                let hasFraction = fracRange.location != NSNotFound
                let fractionLength = hasFraction ? fracRange.length : 0
                if hasFraction {
                    numeric += "." + ns.substring(with: fracRange)
                }
                guard let value = Decimal(string: numeric), value > 0, value < 99_999_999 else { continue }

                let fullText = ns.substring(with: fullRange)
                let charBefore: String = fullRange.location > 0
                    ? ns.substring(with: NSRange(location: fullRange.location - 1, length: 1))
                    : ""
                let afterLocation = NSMaxRange(fullRange)
                let charAfter: String = afterLocation < sanitizedLength
                    ? ns.substring(with: NSRange(location: afterLocation, length: 1))
                    : ""
                let prefixStart = max(0, fullRange.location - 10)
                let localPrefix = ns.substring(with: NSRange(location: prefixStart, length: fullRange.location - prefixStart))
                let beforeStart = max(0, intRange.location - 8)
                let localBefore = ns.substring(with: NSRange(location: beforeStart, length: intRange.location - beforeStart))

                let hasCurrency = fullText.contains("¥") || fullText.contains("￥") || fullText.contains("$")
                    || fullText.contains("RMB") || fullText.contains("CNY") || fullText.contains("人民币")
                    || fullText.contains("USD") || fullText.contains("元")
                    || charBefore == "¥" || charBefore == "￥" || charBefore == "$" || charAfter == "元"
                let hasTopLabel = topAmountLabelKeywords.contains { localPrefix.contains($0) }
                let hasWeakLabel = weakAmountLabelKeywords.contains { localPrefix.contains($0) }
                let hasLocalExclusion = excludeAmountKeywords.contains { localBefore.contains($0) } && !hasTopLabel
                if hasLocalExclusion { continue }
                let isSigned = ["-", "−", "–", "—", "+"].contains(charBefore)
                let precededByHanOrDigit = charBefore.range(of: "[\\p{Han}0-9]", options: .regularExpression) != nil
                let followedByHanOrDigit = charAfter.range(of: "[\\p{Han}0-9]", options: .regularExpression) != nil
                let isPlainStandaloneDecimal = hasFraction && !precededByHanOrDigit && !followedByHanOrDigit
                let hasLabel = hasTopLabel || hasWeakLabel

                // 关键：没有货币符号/标签/正负号/独立小数的裸数字（学一食堂二层15、6级、共2件、手机号）不是金额。
                guard hasCurrency || hasLabel || isSigned || isPlainStandaloneDecimal else { continue }
                if !hasFraction && !hasCurrency && !hasLabel && !isSigned { continue }
                if precededByHanOrDigit && !hasCurrency && !hasTopLabel { continue }

                var score: Double = 0
                if hasCurrency { score += 0.35 }
                if hasTopLabel { score += 0.45 } else if hasWeakLabel { score += 0.28 }
                if hasFraction {
                    score += 0.10
                    if fractionLength == 2 { score += 0.04 }
                }
                if isSigned { score += 0.10 }
                score += Double(line.confidence) * 0.15
                if line.boundingBox.height >= 0.022 { score += 0.10 }
                else if line.boundingBox.height >= 0.016 { score += 0.05 }
                // 保留未截断的原始分用于候选排序：否则「实付(1.19)」与普通「金额(1.01)」都会被截成 1.0 而无法区分。
                score = max(0, score)

                // 同一金额出现在多行（列表截图里 2.50 可能出现两次）时：分数接近就保留更靠上的那一行，
                // 列表截图的最上面一行永远是最新一笔交易，绝不能让下方重复金额靠次数把首行挤掉。
                if var existing = grouped[value] {
                    let bestScore = max(existing.score, score)
                    if score > existing.score + 0.045
                        || (abs(score - existing.score) <= 0.045 && line.boundingBox.midY > existing.line.boundingBox.midY + 0.004) {
                        existing.line = line
                    }
                    existing.score = bestScore
                    grouped[value] = existing
                } else {
                    grouped[value] = AmountGroup(score: score, line: line)
                }
            }
        }

        let ranked = grouped.map { value, group -> (value: Decimal, score: Double, line: OCRLine) in
            (value, group.score, group.line)
        }.sorted { lhs, rhs in
            // 分数接近的候选视为同一档，优先选页面更靠上的记录（列表截图最上面是最新一笔）；
            // 只有分数拉开明显差距（例如「实付/合计」带标签金额 vs 普通金额）时才按分数排序。
            if abs(lhs.score - rhs.score) > 0.045 { return lhs.score > rhs.score }
            let dy = lhs.line.boundingBox.midY - rhs.line.boundingBox.midY
            if abs(dy) > 0.004 { return dy > 0 }
            return lhs.value > rhs.value
        }

        guard let top = ranked.first else { return AmountDetection(value: nil, score: 0, ambiguous: false, line: nil) }
        return AmountDetection(value: top.value, score: min(1.0, top.score), ambiguous: ranked.count > 1, line: top.line)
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
        let timePattern = "^\\s*(\\d{1,2}):(\\d{2})(?::(\\d{2}))?\\s*$"

        // 预计送达/配送时效不是交易时间，必须排除；「17:19」这类与「预计送达」同一水平带的大号时间也不能当交易时间。
        let deliveryAnchors: [CGFloat] = lines.compactMap { line in
            let compacted = line.text.replacingOccurrences(of: " ", with: "")
            if compacted.contains("预计送达") || (compacted.contains("预计") && compacted.contains("送达")) || compacted.contains("送达时间") {
                return line.boundingBox.midY
            }
            return nil
        }
        func isDeliveryRelated(_ line: OCRLine) -> Bool {
            let compacted = line.text.replacingOccurrences(of: " ", with: "")
            if compacted.contains("预计送达") || compacted.contains("预计") || compacted.contains("送达") {
                return true
            }
            if compacted.contains("配送时间") || compacted.contains("强风") { return true }
            let pureTime = compacted.range(of: "^\\d{1,2}:\\d{2}(?::\\d{2})?$", options: .regularExpression) != nil
            guard pureTime else { return false }
            return deliveryAnchors.contains { abs($0 - line.boundingBox.midY) <= 0.035 }
        }
        let dateCandidates = lines.filter { !isDeliveryRelated($0) }

        var best: (date: Date, score: Double)?
        var fullDateComponents: (year: Int, month: Int, day: Int, hour: Int?, minute: Int?, second: Int?, score: Double, line: OCRLine)?

        for line in dateCandidates {
            let text = line.text
            let ocr = Double(line.confidence)
            let ns = text as NSString
            let fullRange = NSRange(location: 0, length: ns.length)

            if let regex = try? NSRegularExpression(pattern: fullPattern),
               let match = regex.firstMatch(in: text, options: [], range: fullRange),
               match.numberOfRanges >= 4,
               let y = Int(ns.substring(with: match.range(at: 1))),
               let mo = Int(ns.substring(with: match.range(at: 2))),
               let d = Int(ns.substring(with: match.range(at: 3))) {
                var hour: Int?
                var minute: Int?
                var second: Int?
                if match.numberOfRanges > 5, match.range(at: 4).location != NSNotFound, match.range(at: 5).location != NSNotFound {
                    hour = Int(ns.substring(with: match.range(at: 4)))
                    minute = Int(ns.substring(with: match.range(at: 5)))
                    if match.numberOfRanges > 6, match.range(at: 6).location != NSNotFound {
                        second = Int(ns.substring(with: match.range(at: 6)))
                    }
                }
                let score = min(1.0, 0.82 + 0.18 * ocr)
                if fullDateComponents == nil || score > fullDateComponents!.score {
                    fullDateComponents = (y, mo, d, hour, minute, second, score, line)
                }
                continue
            }

            if let regex = try? NSRegularExpression(pattern: relativePattern),
               let match = regex.firstMatch(in: text, options: [], range: fullRange),
               match.numberOfRanges >= 4 {
                let token = ns.substring(with: match.range(at: 1))
                let offset = (token == "昨天" || token == "昨日") ? -1 : 0
                guard let h = Int(ns.substring(with: match.range(at: 2))),
                      let mi = Int(ns.substring(with: match.range(at: 3))),
                      let baseDay = calendar.date(byAdding: .day, value: offset, to: captureDate),
                      let date = setTime(hour: h, minute: mi, second: nil, on: baseDay, calendar: calendar) else { continue }
                let score = min(1.0, 0.72 + 0.18 * ocr)
                if best == nil || score > best!.score { best = (date, score) }
            }
        }

        if let full = fullDateComponents {
            var hour = full.hour
            var minute = full.minute
            var second = full.second
            // 日期与时间分列（如学校食堂账单）：合并与日期行垂直距离最近的独立时间行。
            if hour == nil {
                let timeLine = nearestTimeLine(to: full.line, in: dateCandidates, regexPattern: timePattern)
                if let timeLine, let parsed = parseTimeLine(timeLine, pattern: timePattern) {
                    hour = parsed.hour
                    minute = parsed.minute
                    second = parsed.second
                }
            }
            var comps = DateComponents()
            comps.calendar = calendar
            comps.timeZone = calendar.timeZone
            comps.year = full.year
            comps.month = full.month
            comps.day = full.day
            comps.hour = hour ?? 12
            comps.minute = minute ?? 0
            comps.second = second ?? 0
            if let date = calendar.date(from: comps) {
                let score = hour == nil ? full.score : min(1.0, full.score + 0.04)
                if best == nil || score > best!.score { best = (date, score) }
            }
        }

        // 只有时间行（支付成功页常见 HH:mm）才作为弱时间证据，且排除状态栏/预计送达。
        if best == nil {
            for line in dateCandidates {
                let box = line.boundingBox
                if box.midY > 0.94 { continue }
                guard let parsed = parseTimeLine(line, pattern: timePattern) else { continue }
                var baseDay = calendar.startOfDay(for: captureDate)
                if let candidate = setTime(hour: parsed.hour, minute: parsed.minute, second: parsed.second, on: baseDay, calendar: calendar),
                   candidate.timeIntervalSince(captureDate) > 7200,
                   let previous = calendar.date(byAdding: .day, value: -1, to: baseDay) {
                    baseDay = previous
                }
                guard let date = setTime(hour: parsed.hour, minute: parsed.minute, second: parsed.second, on: baseDay, calendar: calendar) else { continue }
                let score = min(0.79, 0.55 + 0.20 * Double(line.confidence))
                if best == nil || score > best!.score { best = (date, score) }
            }
        }
        guard let best else { return (nil, 0) }
        return (best.date, best.score)
    }

    private static func nearestTimeLine(to dateLine: OCRLine, in lines: [OCRLine], regexPattern: String) -> OCRLine? {
        guard let regex = try? NSRegularExpression(pattern: regexPattern) else { return nil }
        let anchor = dateLine.boundingBox
        var best: (line: OCRLine, distance: CGFloat)?
        for line in lines {
            if line.text == dateLine.text && abs(line.boundingBox.midY - anchor.midY) < 0.001 { continue }
            let ns = line.text as NSString
            guard regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)) != nil else { continue }
            let box = line.boundingBox
            let vertical = abs(box.midY - anchor.midY)
            // 同一行（时间在日期右侧）或紧邻下一行（垂直差很小）
            guard vertical <= 0.06 else { continue }
            let distance = vertical + (box.midX < anchor.midX ? 0.02 : 0)
            if best == nil || distance < best!.distance {
                best = (line, distance)
            }
        }
        return best?.line
    }

    private static func parseTimeLine(_ line: OCRLine, pattern: String) -> (hour: Int, minute: Int, second: Int?)? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line.text as NSString
        guard let match = regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3,
              let hour = Int(ns.substring(with: match.range(at: 1))),
              let minute = Int(ns.substring(with: match.range(at: 2))),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var second: Int?
        if match.numberOfRanges > 3, match.range(at: 3).location != NSNotFound {
            second = Int(ns.substring(with: match.range(at: 3)))
        }
        return (hour, minute, second)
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
        // 美团外卖订单详情页通常不出现“美团外卖”文字，但「预计送达 + 商家已接单 + 骑手」是明确页面结构特征。
        let compacted = text.replacingOccurrences(of: " ", with: "")
        let hasRider = compacted.contains("骑手") || compacted.contains("配送站") || compacted.contains("商家已接单")
        let hasDelivery = compacted.contains("预计送达") || compacted.contains("配送时间") || compacted.contains("申请售后") || compacted.contains("联系商家")
        if hasRider && hasDelivery { return "美团外卖" }

        if text.contains("微信支付") || text.contains("微信") { return "微信支付" }
        if text.contains("支付宝") || text.contains("蚂蚁集团") { return "支付宝" }
        if text.contains("云闪付") || text.contains("银联") { return "云闪付" }
        if text.contains("Apple Pay") { return "Apple Pay" }
        if text.contains("银行") || text.contains("储蓄卡") || text.contains("信用卡") { return "银行卡" }
        return nil
    }

    private static func detectPaymentMethod(lines: [OCRLine]) -> String? {
        let compactedLines = lines.map { $0.text.replacingOccurrences(of: " ", with: "") }
        for text in compactedLines {
            if text.contains("卡账户") && text.contains("扫码支付") { return "卡账户 · 扫码支付" }
        }
        for text in compactedLines {
            if text.contains("扫码支付") { return "扫码支付" }
        }
        for text in compactedLines {
            if text.contains("卡账户") { return "卡账户" }
        }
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
            let ns = line.text as NSString
            if let match = regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 2 {
                return ns.substring(with: match.range(at: 1))
            }
        }
        return nil
    }

    private static func detectRemark(lines: [OCRLine]) -> String? {
        let pattern = "(?:备注|商品说明|商品名称|订单说明|转账说明)\\s*[:：]\\s*(.+)"
        if let regex = try? NSRegularExpression(pattern: pattern) {
            for line in lines {
                let ns = line.text as NSString
                if let match = regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)),
                   match.numberOfRanges >= 2 {
                    let value = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { return String(value.prefix(80)) }
                }
            }
        }
        let compacted = lines.map { $0.text.replacingOccurrences(of: " ", with: "") }.joined()
        let takeoutContext = compacted.contains("预计送达") || compacted.contains("骑手") || compacted.contains("商家已接单")
            || compacted.contains("外卖")
        if takeoutContext { return "外卖订单" }
        return nil
    }
}
