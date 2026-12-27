import Foundation
import CoreGraphics

/// 淘宝闪购订单详情页专用解析器。
/// 与通用支付页不同，该页面同时包含配送进度、多单挑战活动、优惠金额与「实付」金额：
/// - 商户必须从「商品/店铺信息」水平带按 OCR 坐标识别，且保留括号中的门店位置；
/// - 金额只取价格汇总区域「实付」后的金额，不取总优惠、活动进度或满减门槛；
/// - 「复制」「再买一单」「联系商家」「订单已送达」等按钮/状态词永不作为商户。
enum TaobaoFlashOrderParser {
    static let platform = "淘宝闪购"

    /// 明确的无效商户文案（含需求列出的全部按钮与状态词）。
    private static let forbiddenMerchantTokens: [String] = [
        "复制", "联系商家", "联系骑士", "申请售后", "再买一单", "再来一单", "订单已送达",
        "商家已接单", "骑手", "预计送达", "配送中", "多单挑战", "可抽奖", "再下单",
        "订单信息", "价格明细", "更多", "评价", "发票", "订单号", "校园送", "共1件",
        "总优惠", "实付", "安心权益", "客服", "去下单", "实付满", "任务进度", "已送达"
    ]

    private static let storeHints: [String] = [
        "店", "餐厅", "食堂", "饭店", "菜馆", "小吃", "咖啡", "茶饮", "奶茶", "超市",
        "便利", "药房", "馆", "坊", "铺", "公司", "市场", "商城", "酒店", "医院"
    ]

    private static let currencyPattern = "[¥￥]\\s*([0-9]{1,3}(?:,[0-9]{3})*|[0-9]+)(?:\\.([0-9]{1,2}))?"

    /// 页面类型命中：必须同时具备「闪购」身份与订单详情/费用汇总结构，避免误判普通外卖或支付页。
    static func matchesPage(lines: [OCRLine]) -> Bool {
        let compacted = lines.map { MerchantExtractionService.compact($0.text) }.joined(separator: " ")
        let hasFlashIdentity = compacted.contains("闪购") || compacted.contains("小时达")
        let hasOrderStructure = compacted.contains("订单已送达") || compacted.contains("商家已接单")
            || compacted.contains("价格明细") || compacted.contains("订单号") || compacted.contains("申请售后")
        let hasPriceSummary = compacted.contains("实付") || compacted.contains("总优惠") || compacted.contains("价格明细")
        return hasFlashIdentity && hasOrderStructure && hasPriceSummary
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        let recognizedText = sorted.map(\.text).joined(separator: "\n")
        let statusResult = detectStatus(lines: sorted)
        let amountResult = detectActualPayment(lines: sorted)
        let merchantResult = detectMerchant(lines: sorted)
        let dateResult = detectTransactionDate(lines: sorted, captureDate: captureDate, calendar: calendar)
        let transactionID = detectOrderIdentifier(lines: sorted)

        var warnings: [String] = []
        if amountResult.value == nil { warnings.append("未识别到淘宝闪购「实付」金额") }
        if merchantResult.merchant == nil { warnings.append("未识别到淘宝闪购店铺名称") }
        if dateResult.date == nil { warnings.append("订单页无交易时间，使用截图时刻") }

        let direction: TransactionDirection = .expense
        let statusScore = statusResult.score
        let overall = 0.35 * amountResult.score
            + 0.25 * 0.98
            + 0.20 * merchantResult.score
            + 0.10 * statusScore
            + 0.10 * dateResult.score

        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: merchantResult.merchant,
            merchantScore: merchantResult.score,
            merchantSource: merchantResult.source,
            transactionDate: dateResult.date,
            dateScore: dateResult.score,
            direction: direction,
            directionScore: 0.98,
            pageType: .orderDetail,
            type: .expense,
            status: statusResult.status,
            statusScore: statusScore,
            platform: platform,
            paymentMethod: nil,
            transactionIdentifier: transactionID,
            remark: "淘宝闪购订单",
            product: nil,
            overallConfidence: min(1, max(0, overall)),
            blockingReasons: [],
            warningReasons: warnings,
            autoPostable: amountResult.value != nil && statusResult.status != .failed && statusResult.status != .pending,
            recognizedText: recognizedText
        )
    }

    // MARK: - 状态

    private static func detectStatus(lines: [OCRLine]) -> (status: TransactionStatus, score: Double) {
        let text = lines.map(\.text).joined(separator: " ")
        if text.contains("支付失败") || text.contains("交易失败") || text.contains("订单已关闭") || text.contains("已取消") {
            return (.failed, 0.92)
        }
        if text.contains("待支付") || text.contains("待付款") || text.contains("等待付款") {
            return (.pending, 0.90)
        }
        // 「订单已送达 / 商家已接单 / 配送中 / 已完成」都是已付款的消费订单。
        let paidHints = ["订单已送达", "商家已接单", "配送中", "已完成", "已送达", "实付"]
        let score = paidHints.contains { text.contains($0) } ? 0.96 : 0.82
        return (.posted, score)
    }

    // MARK: - 实付金额

    private struct AmountResult {
        let value: Decimal?
        let score: Double
    }

    /// 仅识别价格汇总区域「实付」后的金额；活动数字与总优惠一律排除。
    private static func detectActualPayment(lines: [OCRLine]) -> AmountResult {
        let priceAnchorY = lines.first { MerchantExtractionService.compact($0.text).contains("价格明细") }?.boundingBox.midY
        let candidates = lines.compactMap { line -> (value: Decimal, score: Double, line: OCRLine)? in
            let compacted = MerchantExtractionService.compact(line.text)
            // 排除「实付满15即可计入任务进度」「15.3/100元」等营销文案
            if compacted.contains("实付满") || compacted.contains("任务进度") || compacted.contains("/100")
                || compacted.contains("总优惠") || compacted.contains("抽奖") { return nil }
            guard compacted.contains("实付") else { return nil }
            if let parsed = parseCurrency(in: line.text, line: line) {
                return (parsed.value, 0.94 + 0.04 * Double(line.confidence), line)
            }
            // OCR 可能把「实付」和「¥15.3」拆成同一水平带的两个文本块
            if let nearby = sameRowAmountLine(for: line, in: lines),
               let parsed = parseCurrency(in: nearby.text, line: nearby) {
                return (parsed.value, 0.90 + 0.04 * Double(nearby.confidence), nearby)
            }
            return nil
        }
        let ranked = candidates.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.02 { return lhs.score > rhs.score }
            if let anchor = priceAnchorY {
                return abs(lhs.line.boundingBox.midY - anchor) < abs(rhs.line.boundingBox.midY - anchor)
            }
            return lhs.line.boundingBox.midY > rhs.line.boundingBox.midY
        }
        guard let best = ranked.first else { return AmountResult(value: nil, score: 0) }
        return AmountResult(value: FinanceCalculationService.roundCurrency(best.value), score: min(1, best.score))
    }

    private static func parseCurrency(in text: String, line: OCRLine) -> (value: Decimal, score: Double)? {
        guard let regex = try? NSRegularExpression(pattern: currencyPattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let intPart = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
        var numeric = intPart
        var fractionLength = 0
        if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
            let frac = ns.substring(with: match.range(at: 2))
            numeric += "." + frac
            fractionLength = frac.count
        }
        guard let value = Decimal(string: numeric), value > 0, value < 99_999_999 else { return nil }
        var score = 0.88 + 0.08 * Double(line.confidence)
        if fractionLength == 2 { score += 0.04 }
        return (value, min(1, score))
    }

    private static func sameRowAmountLine(for labelLine: OCRLine, in lines: [OCRLine]) -> OCRLine? {
        let anchor = labelLine.boundingBox
        return lines
            .filter { line in
                guard line.text != labelLine.text else { return false }
                return abs(line.boundingBox.midY - anchor.midY) <= 0.018
                    && parseCurrency(in: line.text, line: line) != nil
            }
            .sorted { abs($0.boundingBox.midY - anchor.midY) < abs($1.boundingBox.midY - anchor.midY) }
            .first
    }

    // MARK: - 商户（坐标 + 页面结构）

    private struct MerchantResult {
        let merchant: String?
        let score: Double
        let source: String
    }

    private static func detectMerchant(lines: [OCRLine]) -> MerchantResult {
        let priceAnchor = lines.first { line in
            let c = MerchantExtractionService.compact(line.text)
            return c.contains("价格明细") || (c.contains("实付") && !c.contains("实付满") && parseCurrency(in: line.text, line: line) != nil)
                || c.contains("总优惠")
        }?.boundingBox.midY
        let promoAnchor = lines
            .filter { line in
                let c = MerchantExtractionService.compact(line.text)
                return c.contains("多单挑战") || c.contains("再下单") || c.contains("可抽奖") || c.contains("实付满")
            }
            .map(\.boundingBox.midY)
            .min()

        let band: [OCRLine]
        if let priceAnchor {
            band = lines.filter { line in
                let y = line.boundingBox.midY
                guard y > priceAnchor + 0.012, y < 0.93, y > 0.05 else { return false }
                if let promoAnchor, y >= promoAnchor - 0.006 { return false }
                return true
            }
        } else {
            band = lines
        }

        // 按水平带合并 OCR 文本块：「闪购」徽标与店铺名可能被拆成同一行的两段
        for row in mergeHorizontalRows(band) {
            if let merchant = merchantFromRow(row) {
                return MerchantResult(merchant: merchant, score: 0.97, source: "淘宝闪购店铺信息带")
            }
        }
        // 兜底：扫描整页中带括号门店名 + 店铺特征的文本行
        for row in mergeHorizontalRows(lines) {
            if let merchant = merchantFromRow(row, allowOutsideBand: true) {
                return MerchantResult(merchant: merchant, score: 0.90, source: "淘宝闪购店铺特征")
            }
        }
        return MerchantResult(merchant: nil, score: 0, source: "无")
    }

    private static func mergeHorizontalRows(_ lines: [OCRLine]) -> [String] {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        var rows: [(y: CGFloat, items: [(x: CGFloat, text: String)])] = []
        for line in sorted {
            let y = line.boundingBox.midY
            let x = line.boundingBox.minX
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if var last = rows.last, abs(last.y - y) <= 0.014 {
                last.items.append((x, text))
                rows[rows.count - 1] = last
            } else {
                rows.append((y, [(x, text)]))
            }
        }
        return rows.map { row in
            row.items.sorted { $0.x < $1.x }.map(\.text).joined(separator: " ")
        }
    }

    private static func merchantFromRow(_ rawRow: String, allowOutsideBand: Bool = false) -> String? {
        var text = MerchantExtractionService.compact(rawRow)
        guard !text.isEmpty else { return nil }
        // 去掉「闪购/淘宝闪购/小时达」徽标（可能带空格或紧跟店名）
        text = text.replacingOccurrences(of: "^(?:淘宝闪购|小时达|闪购)", with: "", options: .regularExpression)
        // 截断箭头与页内按钮/标签
        for marker in [">", "＞", "›", "》", "校园送", "共1件", "进商家粉丝群"] {
            if let range = text.range(of: marker) {
                text = String(text[..<range.lowerBound])
            }
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t:：·•-—–|,，。；;>＞›"))
        // 保留括号中的门店位置，并统一为全角括号以便与任务书期望一致
        text = text.replacingOccurrences(of: "(", with: "（")
            .replacingOccurrences(of: ")", with: "）")
        guard !text.isEmpty, text.count >= 3, text.count <= 40 else { return nil }
        for forbidden in forbiddenMerchantTokens where text.contains(forbidden) { return nil }
        guard MerchantExtractionService.isValidMerchant(text) else { return nil }
        let hasBranch = text.range(of: "（[^）]*店[^）]*）", options: .regularExpression) != nil
        let hasStoreHint = storeHints.contains { text.contains($0) }
        guard hasStoreHint || hasBranch else { return nil }
        if !allowOutsideBand && !text.contains("闪购") && !hasBranch && !hasStoreHint { return nil }
        return text
    }

    // MARK: - 时间与单号

    private static func detectTransactionDate(
        lines: [OCRLine],
        captureDate: Date,
        calendar: Calendar
    ) -> (date: Date?, score: Double) {
        // 淘宝闪购订单详情页一般不含交易时间戳；配送倒计时与状态栏时间不是交易时间。
        // 仅当出现完整「yyyy年M月d日 HH:mm:ss」时才采用，否则回退截图时刻。
        let pattern = "(\\d{4})\\s*[-/年.]\\s*(\\d{1,2})\\s*[-/月.]\\s*(\\d{1,2})\\s*日?\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (nil, 0) }
        for line in lines {
            let ns = line.text as NSString
            guard let match = regex.firstMatch(in: line.text, options: [], range: NSRange(location: 0, length: ns.length)),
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
                return (date, min(1, 0.86 + 0.14 * Double(line.confidence)))
            }
        }
        return (nil, 0.55)
    }

    private static func detectOrderIdentifier(lines: [OCRLine]) -> String? {
        let pattern = "(?:订单号|订单编号)\\s*[:：|]?\\s*([0-9]{12,})"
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
}
