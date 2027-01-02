import Foundation

/// 微信专用大号主金额提取器（坐标带优先，绝不按「第一个 / 最后一个 / 最大数字」取金额）。
///
/// 支持格式：
/// - ¥520.00、￥520.00、520.00元、520元、520、1,520.00；
/// - 0.01、0.86、9.99、12.00、99.99、100.00、520.00、1000.00、10000.00、100000.00；
/// - Vision 把「¥」误识别成 `*` / `·` / `•` / `∙` / `・` / `Y`（白底收款页实测为 `*520.00`）；
/// - Vision 把金色「元」误识别成 `=`（红包详情页实测为 `0.86 =`）；
/// - 货币符号与数字分离（`¥` 单独一行 + `520.00` 另一行）、数字被拆成相邻文本块（`1,` + `520.00`、`52` + `0.00`）。
enum WeChatAmountExtractor {
    struct MatchResult {
        let value: Decimal?
        let score: Double
        let height: CGFloat
        let text: String
    }

    /// 候选正则：货币符号可选但带边界守卫，整数支持千分位或任意位数，小数 1~2 位可选，结尾兼容「元」及其 OCR 误读「=」。
    static let candidatePattern = "(?<![A-Za-z0-9.,])(?:[¥￥*＊·•∙・]|RMB|CNY)?\\s*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\\.([0-9]{1,2}))?(?!\\.[0-9])(?:\\s*(?:元|圆|=|＝|円))?"

    private static let excludedLineTokens = [
        "余额", "时间", "日期", "账单", "详情", "领取", "提现", "状态", "单号", "编号", "订单号",
        "到账", "备注", "收款人", "付款人", "商户", "门店", "商品"
    ]

    private struct RowCandidate {
        let value: Decimal
        let score: Double
        let height: CGFloat
        let midY: CGFloat
        let midX: CGFloat
        let minX: CGFloat
        let text: String
        let hasDecimal: Bool
        let hasCurrency: Bool
        let hasYuanUnit: Bool
    }

    /// 在 Vision 坐标区间 `(lowerBoundY, upperBoundY)` 内提取大号主金额。
    /// 注意 Vision 坐标原点在左下角：屏幕上越靠上的内容 midY 越大。
    /// - lowerBoundY：下方锚点（如「零钱余额」「已存入零钱」「领取 N/M 个」）的 midY；候选必须在其上方。
    /// - upperBoundY：上方锚点（如「你已收款」「XX发出的红包」标题）的 midY；候选必须在其下方。
    static func extractHeroAmount(
        lines: [OCRLine],
        lowerBoundY: CGFloat?,
        upperBoundY: CGFloat?,
        centerOnly: Bool = false,
        fallbackLowerBoundY: CGFloat? = nil
    ) -> MatchResult {
        let primary = candidates(
            in: lines,
            lowerBoundY: lowerBoundY,
            upperBoundY: upperBoundY,
            centerOnly: centerOnly
        )
        if let best = bestCandidate(from: primary) {
            return MatchResult(value: best.value, score: best.score, height: best.height, text: best.text)
        }

        // 兜底 1：放宽下边界到更下方的表单/列表锚点（仍排除余额、时间、领取人数行，且优先居中大字体）
        if let fallbackLower = fallbackLowerBoundY, fallbackLower != lowerBoundY {
            let relaxed = candidates(
                in: lines,
                lowerBoundY: fallbackLower,
                upperBoundY: upperBoundY,
                centerOnly: centerOnly
            )
            if let best = bestCandidate(from: relaxed) {
                return MatchResult(value: best.value, score: best.score * 0.96, height: best.height, text: best.text)
            }
        }

        // 兜底 2：没有明确下边界时，只取上边界下方且字号足够大（height >= 0.035）的居中主金额，绝不取列表小字
        let largeOnly = candidates(
            in: lines,
            lowerBoundY: fallbackLowerBoundY,
            upperBoundY: upperBoundY,
            centerOnly: true
        ).filter { $0.height >= 0.035 }
        if let best = bestCandidate(from: largeOnly) {
            return MatchResult(value: best.value, score: min(0.88, best.score), height: best.height, text: best.text)
        }

        return MatchResult(value: nil, score: 0, height: 0, text: "")
    }

    // MARK: - 候选构建

    private static func bestCandidate(from candidates: [RowCandidate]) -> RowCandidate? {
        candidates.max { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.02 { return lhs.score < rhs.score }
            if abs(lhs.height - rhs.height) > 0.004 { return lhs.height < rhs.height }
            return lhs.midY < rhs.midY
        }
    }

    private static func candidates(
        in lines: [OCRLine],
        lowerBoundY: CGFloat?,
        upperBoundY: CGFloat?,
        centerOnly: Bool
    ) -> [RowCandidate] {
        // 单元文本 + 同行相邻块合并文本（处理「¥」与「520.00」分离、「0.86」与「=」分离等）
        var sources: [(text: String, box: CGRect, confidence: Float)] = lines.map {
            ($0.text, $0.boundingBox, $0.confidence)
        }
        for row in horizontalRows(lines) where row.count > 1 {
            let union = row.dropFirst().reduce(row[0].boundingBox) { $0.union($1.boundingBox) }
            let avgConf = row.map(\.confidence).reduce(0, +) / Float(row.count)
            sources.append((joinedRowText(row), union, avgConf))
        }

        var byValue: [Decimal: RowCandidate] = [:]
        for source in sources {
            let box = source.box
            let midY = box.midY
            if let lower = lowerBoundY, midY <= lower + 0.003 { continue }
            if let upper = upperBoundY, midY >= upper - 0.003 { continue }
            if centerOnly {
                // 排除右侧领取列表金额（实测列表金额 minX≈0.85）与左侧头像/昵称列
                guard box.midX >= 0.20, box.midX <= 0.80, box.minX < 0.65 else { continue }
            }
            let compacted = MerchantExtractionService.compact(source.text)
            if excludedLineTokens.contains(where: { compacted.contains($0) }) { continue }
            if compacted.contains("/") || compacted.contains("／") || compacted.contains("%") { continue }
            if compacted.contains(":") || compacted.contains("：") { continue }

            let cleaned = stripDateAndTime(from: source.text)
            guard let regex = try? NSRegularExpression(pattern: candidatePattern) else { continue }
            let ns = cleaned as NSString
            let matches = regex.matches(in: cleaned, options: [], range: NSRange(location: 0, length: ns.length))
            for match in matches where match.numberOfRanges >= 3 {
                let intStr = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
                let hasFraction = match.range(at: 2).location != NSNotFound
                let fracStr = hasFraction ? ns.substring(with: match.range(at: 2)) : ""
                let numeric = hasFraction ? "\(intStr).\(fracStr)" : intStr
                guard let value = Decimal(string: numeric), value > 0, value < 99_999_999 else { continue }

                let fullText = ns.substring(with: match.range(at: 0))
                let prefix = fullText.replacingOccurrences(of: " ", with: "")
                let hasCurrency = prefix.range(of: "^[¥￥*＊·•∙・]", options: .regularExpression) != nil
                    || prefix.uppercased().hasPrefix("RMB") || prefix.uppercased().hasPrefix("CNY")
                let hasYuanUnit = fullText.range(of: "(元|圆|=|＝|円)\\s*$", options: .regularExpression) != nil
                    || lineHasTrailingYuan(cleaned: cleaned, matchRange: match.range(at: 0))
                let height = box.height

                // 裸整数（无货币符号、无小数、无「元」）只有在超大号字体区才接受，避免把昵称/计数里的数字当金额
                if !hasFraction && !hasCurrency && !hasYuanUnit {
                    guard height >= 0.030 else { continue }
                }

                var score: Double = 0.40
                    + min(0.20, Double(height) * 3.0)
                    + (hasCurrency ? 0.12 : 0)
                    + (hasFraction ? (fracStr.count == 2 ? 0.12 : 0.09) : 0)
                    + (hasYuanUnit ? 0.10 : 0)
                    + Double(source.confidence) * 0.06
                // 裸整数碎片（如拆分金额里的半截整数）降权，避免压过带小数/货币符号/元的完整金额
                if !hasFraction && !hasCurrency && !hasYuanUnit { score -= 0.12 }
                // 非居中大号主金额（偏左或偏右的表单数字）小幅降权
                if abs(box.midX - 0.5) > 0.28 { score -= 0.06 }
                score = min(0.99, max(0, score))

                let candidate = RowCandidate(
                    value: FinanceCalculationService.roundCurrency(value),
                    score: score,
                    height: height,
                    midY: midY,
                    midX: box.midX,
                    minX: box.minX,
                    text: fullText.trimmingCharacters(in: .whitespacesAndNewlines),
                    hasDecimal: hasFraction,
                    hasCurrency: hasCurrency,
                    hasYuanUnit: hasYuanUnit
                )
                if let existing = byValue[candidate.value] {
                    if candidate.score > existing.score { byValue[candidate.value] = candidate }
                } else {
                    byValue[candidate.value] = candidate
                }
            }
        }
        return Array(byValue.values)
    }

    private static func lineHasTrailingYuan(cleaned: String, matchRange: NSRange) -> Bool {
        let full = cleaned as NSString
        let end = NSMaxRange(matchRange)
        guard end < full.length else { return false }
        let tail = full.substring(from: end).replacingOccurrences(of: " ", with: "")
        return tail.hasPrefix("元") || tail.hasPrefix("圆")
    }

    private static func horizontalRows(_ lines: [OCRLine]) -> [[OCRLine]] {
        let sorted = lines.sorted { $0.boundingBox.midX < $1.boundingBox.midX }
        var rows: [[OCRLine]] = []
        for line in sorted {
            let h = line.boundingBox.height
            if let lastIdx = rows.indices.last {
                let rowMidY = rows[lastIdx].map(\.boundingBox.midY).reduce(0, +) / CGFloat(rows[lastIdx].count)
                let rowMaxH = rows[lastIdx].map(\.boundingBox.height).max() ?? h
                let lastMaxX = rows[lastIdx].map(\.boundingBox.maxX).max() ?? 0
                let gap = line.boundingBox.minX - lastMaxX
                if abs(line.boundingBox.midY - rowMidY) <= max(0.018, rowMaxH * 0.45),
                   gap <= max(0.06, max(rowMaxH, h) * 2.2), gap >= -0.01 {
                    rows[lastIdx].append(line)
                    continue
                }
            }
            rows.append([line])
        }
        return rows.map { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
    }

    /// 合并同一水平带的相邻碎片：纯金额符号/数字碎片直接无空格拼接（如 `¥`+`520.00`、`52`+`0.00`、`0.86`+`=`），
    /// 含汉字的块之间保留空格，避免把昵称与金额拼成一串。
    private static func joinedRowText(_ row: [OCRLine]) -> String {
        var parts: [String] = []
        for line in row {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.isEmpty {
                parts.append(t)
                continue
            }
            let prevIsAmount = parts.last?.range(of: "^[¥￥*＊·•∙・0-9.,=＝]+$", options: .regularExpression) != nil
            let currIsAmount = t.range(of: "^[¥￥*＊·•∙・0-9.,=＝元圆]+$", options: .regularExpression) != nil
                || t.uppercased().hasPrefix("RMB") || t.uppercased().hasPrefix("CNY")
            parts.append((prevIsAmount && currIsAmount ? "" : " ") + t)
        }
        return parts.joined()
    }

    private static func stripDateAndTime(from text: String) -> String {
        var result = text
        let patterns = [
            "\\d{4}\\s*[-/年.]\\s*\\d{1,2}\\s*[-/月.]\\s*\\d{1,2}\\s*日?",
            "\\d{1,2}\\s*[:：]\\s*\\d{2}(?:\\s*[:：]\\s*\\d{2})?",
            "\\d{1,2}\\s*[-/]\\s*\\d{1,2}"
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return result
    }
}
