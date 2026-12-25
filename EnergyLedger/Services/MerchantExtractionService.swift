import Foundation
import CoreGraphics

struct MerchantExtractionResult: Sendable {
    let merchant: String?
    let score: Double
    let product: String?
    let source: String
}

/// 基于 Vision OCR 坐标与页面结构的商户提取。
/// 优先级：明确商户标签 > 商家信息区域 > 金额同行商户 > 商品费用/商品信息区域 > 已知平台规则 > 上下文兜底。
/// 订单状态与按钮文案（商家已接单、骑手正在赶往商家、预计送达等）永远不能成为商户名称。
enum MerchantExtractionService {
    /// 需求指定的状态/操作黑名单，另补充外卖与支付页常见状态词。
    static let statusBlacklist: [String] = [
        "处理中", "支付中", "支付成功", "商家已接单", "骑手正在赶往商家", "骑手正在赶往",
        "骑手已取货", "骑手正在取餐", "配送中", "预计送达", "订单已完成", "退款处理中",
        "联系商家", "联系骑手", "申请售后", "订单详情", "更多", "分享",
        "等待商家接单", "等待骑手", "待取货", "待配送", "已送达", "订单已送达", "待评价", "再来一单",
        "交易成功", "付款成功", "下单成功", "订单提交成功", "已支付"
    ]

    static let sectionHeaders: [String] = [
        "订单信息", "商品费用", "费用明细", "商品信息", "商品明细", "商品清单", "订单商品",
        "订单详情", "配送信息", "配送地址", "支付信息", "支付方式", "订单备注", "备注",
        "商家信息", "商户信息", "商家详情", "收款方信息", "优惠信息", "其他信息"
    ]

    static let uiNoisePhrases: [String] = [
        "订单信息", "商品费用", "费用明细", "商品信息", "商品明细", "订单详情", "配送信息",
        "配送地址", "支付信息", "支付方式", "支付方式/期望时间", "订单备注", "备注", "更多",
        "分享", "催一下", "致电配送站", "申请售后", "联系商家", "联系骑手", "校园专送",
        "今天强风", "今天有风", "食品安全", "问题保障中", "有问题请联系商家或配送站",
        "进商家粉丝群", "立即支付", "确认支付", "提交订单", "返回", "完成", "取消", "确定",
        "保存", "删除", "编辑", "查看账单", "账单详情", "交易详情", "全部", "筛选", "搜索",
        "共2件", "共1件", "费用明细", "满减", "配送费", "包装费", "合计", "实付", "总计",
        "应付", "优惠", "已优惠", "原价", "小计", "订单号", "订单编号", "交易时间", "支付时间",
        "下单时间", "余额", "可用余额", "卡账户", "扫码支付", "今天强风", "强风"
    ]

    private static let platformNames: Set<String> = [
        "微信支付", "支付宝", "云闪付", "Apple Pay", "银行卡", "美团外卖", "美团", "淘宝闪购",
        "饿了么", "大众点评", "淘宝", "天猫", "京东", "拼多多", "唯品会", "得物"
    ]

    // MARK: - 基础清洗与校验

    static func compact(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isBlacklistedStatus(_ text: String) -> Bool {
        let value = compact(text).lowercased()
        guard !value.isEmpty else { return false }
        return statusBlacklist.contains { value.contains($0.lowercased()) }
    }

    /// 订单状态/页面按钮/字段标题等非商户文案。
    static func looksLikeNoise(_ text: String) -> Bool {
        let value = compact(text)
        guard !value.isEmpty else { return true }
        if isBlacklistedStatus(value) { return true }
        if sectionHeaders.contains(where: { value == $0 || value.hasPrefix($0) || value.contains($0) }) { return true }
        if uiNoisePhrases.contains(where: { value == $0 || value.hasPrefix($0) || value.contains($0) }) { return true }
        if value.range(of: "^共\\s*\\d+\\s*件?$", options: .regularExpression) != nil { return true }
        if value.range(of: "^\\d+\\s*件$", options: .regularExpression) != nil { return true }
        if value.range(of: "^(合计|实付|总计|应付|优惠|小计|原价|满减|配送费|包装费)", options: .regularExpression) != nil { return true }
        if value.range(of: "^[-+]?[¥￥$]?\\s*\\d+(?:[.,]\\d+)?\\s*元?$", options: .regularExpression) != nil { return true }
        if value.range(of: "^\\d{1,2}:\\d{2}(:\\d{2})?$", options: .regularExpression) != nil { return true }
        if value.range(of: "^\\d{4}[-/年.]\\d{1,2}[-/月.]\\d{1,2}.*$", options: .regularExpression) != nil { return true }
        return false
    }

    static func cleanMerchantName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 商品费用区域常把「进商家粉丝群」等按钮拼在商户后面，先截断。
        for marker in [">", "＞", "›", "》"] {
            if let range = text.range(of: marker), range.lowerBound != text.startIndex {
                text = String(text[..<range.lowerBound])
            }
        }
        let trailingTokens = ["卡账户", "扫码支付", "余额", "可用余额", "支付方式", "交易时间", "订单号", "订单编号", "进商家粉丝群", "商家粉丝群"]
        for token in trailingTokens {
            guard let range = text.range(of: token), range.lowerBound != text.startIndex else { continue }
            // 用未裁剪的前缀判断是否有分隔符：「花小小新疆炒米粉（西青大学城店） 进商家粉丝群」中间有空格，
            // 但「进商家粉丝群」本身不是商户名的一部分，必须截断。
            let rawPrefix = String(text[..<range.lowerBound])
            guard rawPrefix.count >= 2, let last = rawPrefix.last else { continue }
            if last.isWhitespace || [" ", "\t", "-", "—", "–", "·", "•", ":", "：", "|"].contains(String(last)) {
                text = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        // OCR 有时把商户名与相邻的费用/件数文案合并成一行，按「空白 + 已知非商户文案」截断。
        if let noiseRange = text.range(of: "\\s+(?:合计|共\\s*\\d+\\s*件|费用明细|进商家粉丝群|满减|配送费|包装费|优惠)", options: .regularExpression),
           noiseRange.lowerBound != text.startIndex {
            text = String(text[..<noiseRange.lowerBound])
        }
        // 去掉误拼在文本里的字段标签前缀（标签提取已经单独处理，这里用于兜底）。
        text = text.replacingOccurrences(
            of: "^(?:商户名称|商户|商家名称|商家|收款商户|收款方|收款人|交易对方|付款对象)\\s*[:：]\\s*",
            with: "",
            options: .regularExpression
        )
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n:：·•-—–|,，。；;"))
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return String(text.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isValidMerchant(_ value: String) -> Bool {
        let candidate = cleanMerchantName(value)
        guard candidate.count >= 2, candidate.count <= 40 else { return false }
        guard candidate.range(of: "[\\p{Han}A-Za-z]", options: .regularExpression) != nil else { return false }
        if isBlacklistedStatus(candidate) || looksLikeNoise(candidate) { return false }
        if candidate.range(of: "^[¥￥$+\\-−–—\\d.,，\\s元角分]+$", options: .regularExpression) != nil { return false }
        if candidate.range(of: "^\\d{5,}$", options: .regularExpression) != nil { return false }
        let generic: Set<String> = ["商家", "商户", "订单", "支付", "付款", "收款", "成功", "合计", "实付", "余额", "零钱", "当前状态", "交易"]
        if generic.contains(candidate) { return false }
        return true
    }

    static func isKnownPlatformName(_ value: String) -> Bool {
        platformNames.contains(cleanMerchantName(value))
    }

    // MARK: - 金额同行商户（学校食堂、卡账户流水）

    /// 识别「-2.00-学一食堂二层15」「-12.00 学一食堂一层10」这类金额与商户同一行的记录。
    static func inlineMerchant(in raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let pattern = "^\\s*[−\\-–—]?\\s*[¥￥$]?\\s*\\d+(?:\\.\\d{1,2})?\\s*(?:元)?\\s*(?:[−\\-–—·•|]\\s*|[ \\t]+)([\\p{Han}A-Za-z（(].*)$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let candidate = cleanMerchantName(ns.substring(with: match.range(at: 1)))
        guard isValidMerchant(candidate) else { return nil }
        return candidate
    }

    private static func sameRowMerchant(to amountLine: OCRLine, in lines: [OCRLine]) -> String? {
        let anchor = amountLine.boundingBox
        var best: (name: String, distance: CGFloat)?
        for line in lines {
            let box = line.boundingBox
            if line.text == amountLine.text && abs(box.minX - anchor.minX) < 0.001 { continue }
            let overlap = min(anchor.maxY, box.maxY) - max(anchor.minY, box.minY)
            let minHeight = min(anchor.height, box.height)
            guard minHeight > 0, overlap > minHeight * 0.45 else { continue }
            // 只取金额右侧的文字（学校食堂名称就位于负金额右侧）。
            guard box.minX >= anchor.minX + anchor.width * 0.35 else { continue }
            let raw = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            // 先清洗（截断「进商家粉丝群」等尾缀），再判断噪声，避免把「商户名 > 进商家粉丝群」整行丢掉。
            let candidate = cleanMerchantName(raw)
            if looksLikeNoise(candidate) { continue }
            guard isValidMerchant(candidate), !isKnownPlatformName(candidate) else { continue }
            let distance = abs(box.minX - anchor.maxX)
            if best == nil || distance < best!.distance {
                best = (candidate, distance)
            }
        }
        return best?.name
    }

    // MARK: - 主入口

    static func extract(
        lines: [OCRLine],
        platform: String?,
        amountLine: OCRLine?,
        customRules: [MerchantRule] = []
    ) -> MerchantExtractionResult {
        let sorted = sortedTopToBottom(lines)
        let product = MerchantRecognitionService.extractProduct(from: lines)

        // 1. 页面明确标记的商户名称（最高优先级）
        if let labeled = explicitLabeledMerchant(in: sorted) {
            return finalize(candidate: labeled.name, score: labeled.score, source: "商户标签", product: product, lines: lines, platform: platform, customRules: customRules)
        }

        // 2. 商家信息 / 商户信息区域
        if let section = sectionLines(in: sorted, matching: ["商家信息", "商户信息", "商家详情", "收款方信息"]),
           let hit = bestCandidate(in: section, baseScore: 0.90) {
            return finalize(candidate: hit.name, score: hit.score, source: "商家信息区域", product: product, lines: lines, platform: platform, customRules: customRules)
        }

        // 3. 金额同行商户：-2.00-学一食堂二层15（先看同一行内联文本，再看右侧独立文本块）
        if let amountLine {
            if let inline = inlineMerchant(in: amountLine.text) {
                return finalize(candidate: inline, score: 0.93, source: "金额同行", product: product, lines: lines, platform: platform, customRules: customRules)
            }
            if let sameRow = sameRowMerchant(to: amountLine, in: sorted) {
                return finalize(candidate: sameRow, score: 0.91, source: "金额同行", product: product, lines: lines, platform: platform, customRules: customRules)
            }
        }
        // 金额行可能因为 OCR 合并了日期/时间而没有被选中，但文本里仍能找到内联商户。
        for line in sorted {
            if let inline = inlineMerchant(in: line.text) {
                return finalize(candidate: inline, score: 0.90, source: "金额同行", product: product, lines: lines, platform: platform, customRules: customRules)
            }
        }

        // 4. 商品费用 / 商品信息区域中的商家名称（美团外卖订单页）
        if let section = sectionLines(in: sorted, matching: ["商品费用", "商品信息", "商品明细", "订单商品", "商品清单"]),
           let hit = bestCandidate(in: section, baseScore: 0.88) {
            return finalize(candidate: hit.name, score: hit.score, source: "商品费用区域", product: product, lines: lines, platform: platform, customRules: customRules)
        }

        // 4.5 商户特征兜底：即使「商品费用」表头被 OCR 漏识别，页面上明显像门店名的文本（店/餐厅/食堂/公司…）
        // 也优先于平台名兜底，避免把「美团外卖」这种平台名当成商户。
        if let hit = storeLikeCandidate(in: sorted) {
            return finalize(candidate: hit.name, score: hit.score, source: "商户特征", product: product, lines: lines, platform: platform, customRules: customRules)
        }

        // 5. 已知平台与商户规则（仅在没有具体商户时兜底，平台名不覆盖具体门店）
        let match = MerchantRecognitionService.match(
            lines: lines,
            extractedMerchant: nil,
            platform: platform,
            customRules: customRules
        )
        if !match.canonicalName.isEmpty, isValidMerchant(match.canonicalName) {
            return MerchantExtractionResult(
                merchant: match.canonicalName,
                score: max(0.76, match.score),
                product: match.productText ?? product,
                source: "平台规则"
            )
        }
        if let platform, isValidMerchant(platform), isKnownPlatformName(platform) || platform == "银行卡" {
            return MerchantExtractionResult(merchant: platform, score: 0.68, product: product, source: "平台兜底")
        }

        // 6. 上下文兜底：仅接受非状态、非按钮、非金额、非字段标题的候选；找不到就返回 nil，由上层使用「未知商户」
        if let hit = fallbackCandidate(in: sorted) {
            return finalize(candidate: hit.name, score: hit.score, source: "上下文", product: product, lines: lines, platform: platform, customRules: customRules)
        }
        return MerchantExtractionResult(merchant: nil, score: 0, product: product, source: "无")
    }

    private static func finalize(
        candidate: String,
        score: Double,
        source: String,
        product: String?,
        lines: [OCRLine],
        platform: String?,
        customRules: [MerchantRule]
    ) -> MerchantExtractionResult {
        let match = MerchantRecognitionService.match(
            lines: lines,
            extractedMerchant: candidate,
            platform: platform,
            customRules: customRules
        )
        let finalName = isValidMerchant(match.canonicalName) ? cleanMerchantName(match.canonicalName) : candidate
        return MerchantExtractionResult(
            merchant: finalName,
            score: max(score, min(0.96, match.score)),
            product: match.productText ?? product,
            source: source
        )
    }

    // MARK: - 显式标签

    private static func explicitLabeledMerchant(in sorted: [OCRLine]) -> (name: String, score: Double)? {
        let pattern = "^(?:商户名称|商家名称|收款商户|商户|商家|收款方|收款人|交易对方|付款对象|对方户名|Merchant|Payee)\\s*[:：]\\s*(.+)$|^(?:Merchant|Payee)\\s+(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        var best: (name: String, score: Double)?
        for line in sorted {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 3 else { continue }
            let valueRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard valueRange.location != NSNotFound else { continue }
            let candidate = cleanMerchantName(ns.substring(with: valueRange))
            guard isValidMerchant(candidate) else { continue }
            // 跳过「商家已接单」这类状态文本被误当作标签值的情况
            if isBlacklistedStatus(candidate) || looksLikeNoise(candidate) { continue }
            let score = min(0.98, 0.94 + 0.04 * Double(line.confidence))
            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }
        return best
    }

    // MARK: - 区域切分

    static func sortedTopToBottom(_ lines: [OCRLine]) -> [OCRLine] {
        lines.sorted { lhs, rhs in
            let dy = lhs.boundingBox.midY - rhs.boundingBox.midY
            if abs(dy) > 0.006 { return dy > 0 }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
    }

    private static func isSectionHeader(_ text: String) -> Bool {
        let value = compact(text)
        return sectionHeaders.contains { value == $0 || value.hasPrefix($0) }
    }

    private static func sectionLines(in sorted: [OCRLine], matching headers: [String]) -> [OCRLine]? {
        guard let headerIndex = sorted.firstIndex(where: { line in
            let value = compact(line.text)
            return headers.contains { value == $0 || value.hasPrefix($0) }
        }) else { return nil }
        let headerY = sorted[headerIndex].boundingBox.midY
        var result: [OCRLine] = []
        // 表头本身可能就是页面最底部的内容，必须防止 (headerIndex + 1) 越界。
        guard headerIndex + 1 < sorted.count else { return [] }
        for line in sorted[(headerIndex + 1)...] {
            let y = line.boundingBox.midY
            if y >= headerY - 0.004 { continue }
            if isSectionHeader(line.text) { break }
            result.append(line)
        }
        return result
    }

    private static func bestCandidate(in section: [OCRLine], baseScore: Double) -> (name: String, score: Double)? {
        var best: (name: String, score: Double)?
        for line in section {
            let raw = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            // 屏幕最顶部一行多为状态栏（时间/电量/运营商），不当作商户。
            if line.boundingBox.midY > 0.93 { continue }
            let candidate = cleanMerchantName(raw)
            if looksLikeNoise(candidate) { continue }
            guard isValidMerchant(candidate) else { continue }
            guard !isKnownPlatformName(candidate) else { continue }
            var score = baseScore + 0.03 * Double(line.confidence)
            if merchantLooksLikeStore(candidate) { score += 0.04 }
            if best == nil || score > best!.score {
                best = (candidate, min(0.97, score))
            }
        }
        return best
    }

    private static func storeLikeCandidate(in sorted: [OCRLine]) -> (name: String, score: Double)? {
        var best: (name: String, score: Double)?
        for line in sorted {
            if line.boundingBox.midY > 0.93 || line.boundingBox.midY < 0.05 { continue }
            let raw = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let candidate = cleanMerchantName(raw)
            guard candidate.count >= 2, candidate.count <= 24 else { continue }
            guard !looksLikeNoise(candidate), isValidMerchant(candidate), !isKnownPlatformName(candidate) else { continue }
            guard merchantLooksLikeStore(candidate) else { continue }
            let compacted = compact(raw)
            if compacted.contains("地址") || compacted.contains("电话") || compacted.contains("校区")
                || compacted.contains("配送") || compacted.contains("预计") || compacted.contains("宿舍") {
                continue
            }
            let score = min(0.86, 0.80 + 0.03 * Double(line.confidence) + Double(line.boundingBox.height) * 2)
            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }
        return best
    }

    private static func fallbackCandidate(in sorted: [OCRLine]) -> (name: String, score: Double)? {
        var best: (name: String, score: Double)?
        for line in sorted {
            let raw = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            // 状态栏/底部导航区域不参与上下文兜底。
            if line.boundingBox.midY > 0.93 || line.boundingBox.midY < 0.05 { continue }
            let candidate = cleanMerchantName(raw)
            guard !candidate.isEmpty, !looksLikeNoise(candidate) else { continue }
            guard isValidMerchant(candidate), !isKnownPlatformName(candidate) else { continue }
            // 过于像句子/地址/说明的文本不当作商户
            if candidate.count > 24 { continue }
            let compacted = compact(raw)
            if compacted.contains("地址") || compacted.contains("电话") || compacted.contains("宿舍")
                || compacted.contains("校区") || compacted.contains("配送") || compacted.contains("预计") {
                continue
            }
            // 描述性长句与含多个标点的文本直接跳过
            let punctuationCount = compacted.filter { "，,。；;！!？?".contains($0) }.count
            if punctuationCount >= 1 && raw.count > 12 { continue }
            var score = 0.48 + Double(line.boundingBox.height) * 6 + Double(line.confidence) * 0.06
            if merchantLooksLikeStore(candidate) { score += 0.08 }
            if best == nil || score > best!.score {
                best = (candidate, min(0.69, score))
            }
        }
        return best
    }

    private static func merchantLooksLikeStore(_ name: String) -> Bool {
        let hints = ["店", "餐厅", "食堂", "饭店", "菜馆", "小吃", "咖啡", "茶", "饮", "烘焙", "超市", "便利",
                     "药房", "药业", "馆", "坊", "铺", "公司", "商行", "中心", "广场", "市场", "商城", "百货",
                     "酒店", "宾馆", "诊所", "医院", "银行", "食堂", "窗口", "楼", "层"]
        return hints.contains { name.contains($0) }
    }
}
