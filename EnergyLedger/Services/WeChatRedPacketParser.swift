import Foundation

/// 红包页面解析共用支持：归属方向（别人发的 vs 你发出的）、发送者提取、祝福语、主金额坐标带。
enum WeChatRedPacketSupport {
    struct RedPacketResult {
        let sender: String?
        let isSelfSent: Bool
        let headerY: CGFloat?
        let blessing: String?
        let claimListAnchorY: CGFloat?
    }

    static let selfPrefixes: Set<String> = ["你", "我", "您", "本人"]

    /// 从「XXX发出的红包」标题提取发送者与归属。
    /// - 标题前缀为「你/我/您/本人」或空 → 当前用户发出的红包 → 支出（绝不记收入）；
    /// - 标题前缀为具体昵称（如「计1王振」） → 对方发出的红包 → 收入，对方 = 完整前缀原文（不凭空拆分姓名/群名）；
    /// - 找不到标题时：若页面有明确「你发出的红包 / 已发送红包」判支出，否则视为收到的红包（收入），发送者 nil → 上层显示「未知发送者」。
    static func analyzeHeader(lines: [OCRLine]) -> RedPacketResult {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        let headerCandidates = sorted.filter { line in
            let y = line.boundingBox.midY
            guard y < 0.92, y > 0.35 else { return false }
            let c = MerchantExtractionService.compact(line.text)
            return c.contains("发出的红包") || c.contains("发来的红包")
        }

        var headerLine: OCRLine?
        var headerText: String?
        // 优先选择带非空前缀的标题行（避免把纯「发出的红包」占位块当标题而丢掉同行左侧姓名）
        for candidate in headerCandidates {
            let c = MerchantExtractionService.compact(candidate.text)
            let prefix = capturePrefixBeforeRedPacket(in: c)
            if prefix != nil || headerLine == nil {
                headerLine = candidate
                headerText = c
                if prefix != nil { break }
            }
        }

        // 若标题本身只有「发出的红包」，尝试合并同一水平带紧邻左侧的姓名文本块
        if let hl = headerLine {
            let compactTitle = MerchantExtractionService.compact(hl.text)
            if capturePrefixBeforeRedPacket(in: compactTitle) == nil {
                let leftNeighbors = lines
                    .filter { abs($0.boundingBox.midY - hl.boundingBox.midY) <= 0.018 && $0.boundingBox.minX < hl.boundingBox.minX }
                    .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                    .map { MerchantExtractionService.compact($0.text) }
                    .joined()
                if !leftNeighbors.isEmpty {
                    headerText = leftNeighbors + compactTitle
                }
            }
        }

        var sender: String?
        var isSelfSent = false
        if let text = headerText, let prefix = capturePrefixBeforeRedPacket(in: text) {
            if selfPrefixes.contains(prefix) {
                isSelfSent = true
            } else {
                sender = prefix
            }
        } else if headerText != nil {
            // 标题形如「发出的红包」（无前缀） → 归属当前用户发出的红包
            isSelfSent = true
        } else {
            // 无标题兜底：看显式支出词
            let full = sorted.map { MerchantExtractionService.compact($0.text) }.joined(separator: " ")
            if full.contains("你发出的红包") || full.contains("已发送红包") { isSelfSent = true }
            // 「XXX领取了你的红包」出现在别人领取我发出的红包场景，但若无标题只有该词按页面结构另行处理
        }

        let headerY = headerLine?.boundingBox.midY

        // 领取人数 / 领取明细列表锚点：所有位于此锚点下方的金额都是他人领取记录，绝不使用
        let claimAnchor = sorted.first { line in
            let c = MerchantExtractionService.compact(line.text)
            let isClaimCount = c.contains("领取") && (c.contains("个") || c.range(of: "\\d+\\s*/\\s*\\d+", options: .regularExpression) != nil)
            let isSectionTitle = c == "领取详情" || c == "红包领取记录" || c == "领取记录"
            return isClaimCount || isSectionTitle
        }?.boundingBox.midY

        // 祝福语：位于标题下方、主体金额上方的短祝福文字（如「新年快乐」「恭喜发财」），绝不能当发送者
        let blessingKeywords = ["新年快乐", "恭喜发财", "大吉大利", "身体健康", "万事如意", "生日快乐", "节日快乐"]
        var blessing: String?
        for line in sorted {
            let y = line.boundingBox.midY
            if let headerY, y >= headerY - 0.008 { continue }
            // 祝福语必须在列表上方（高于领取列表或主体提示）
            if let claimAnchor, y < claimAnchor { continue }
            let c = MerchantExtractionService.compact(line.text)
            if blessingKeywords.contains(where: { c.contains($0) }) {
                blessing = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        if blessing == nil {
            let lowerHintY = sorted.first {
                let c = MerchantExtractionService.compact($0.text)
                return c.contains("已存入零钱") || c.contains("可直接提现")
            }?.boundingBox.midY
            for line in sorted {
                let y = line.boundingBox.midY
                if let headerY, y >= headerY - 0.008 { continue }
                if let lowerHintY, y <= lowerHintY + 0.004 { continue }
                let c = MerchantExtractionService.compact(line.text)
                guard c.count >= 2, c.count <= 12 else { continue }
                if c.range(of: "\\d", options: .regularExpression) != nil { continue }
                if isBlacklistedBlessing(c) { continue }
                blessing = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        return RedPacketResult(
            sender: sender,
            isSelfSent: isSelfSent,
            headerY: headerY,
            blessing: blessing,
            claimListAnchorY: claimAnchor
        )
    }

    static func capturePrefixBeforeRedPacket(in compactText: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "^(.+?)(?:发出的红包|发来的红包)") else { return nil }
        let ns = compactText as NSString
        guard let match = regex.firstMatch(in: compactText, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        var value = ns.substring(with: match.range(at: 1))
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[@「『\\[]+", with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "：:，,"))
        guard !value.isEmpty, value.count <= 60 else { return nil }
        // 排除整句状态或按钮文本被误当昵称
        let forbidden = ["领取红包", "收到红包", "用此表情", "查看红包"]
        if forbidden.contains(where: { value.contains($0) }) { return nil }
        return value
    }

    static func isBlacklistedBlessing(_ c: String) -> Bool {
        let bad = ["红包", "零钱", "提现", "领取", "回复", "详情", "更多", "客服", "复制", "继续", "返回", "收起"]
        return bad.contains { c.contains($0) }
    }

    /// 红包主金额：标题下方、已存入零钱/领取列表上方的居中大号金额。
    static func extractRedPacketHeroAmount(lines: [OCRLine], header: RedPacketResult) -> WeChatAmountExtractor.MatchResult {
        let sorted = MerchantExtractionService.sortedTopToBottom(lines)
        let lowerHintY = sorted.first { line in
            let c = MerchantExtractionService.compact(line.text)
            return c.contains("已存入零钱") || c.contains("可直接提现") || c.contains("红包已到账")
        }?.boundingBox.midY
        let upperBoundY = header.headerY ?? 0.95
        // 下边界优先级：已存入零钱行 > 领取列表锚点 > 兜底大字体居中区
        let lowerBoundY = lowerHintY ?? header.claimListAnchorY
        return WeChatAmountExtractor.extractHeroAmount(
            lines: lines,
            lowerBoundY: lowerBoundY,
            upperBoundY: upperBoundY,
            centerOnly: true,
            fallbackLowerBoundY: header.claimListAnchorY
        )
    }

    static func buildParsed(
        lines: [OCRLine],
        direction: TransactionDirection,
        merchant: String,
        remark: String?,
        amountResult: WeChatAmountExtractor.MatchResult,
        dateResult: (date: Date?, score: Double),
        categoryHint: String
    ) -> ParsedTransaction {
        let type: TransactionType = direction == .income ? .income : .expense
        let recognizedText = lines.map(\.text).joined(separator: "\n")
        var warnings: [String] = []
        if amountResult.value == nil { warnings.append("未识别到红包主金额") }
        if merchant == "未知发送者" { warnings.append("未识别到发送者，已按未知发送者记录") }
        let overall = 0.45 * amountResult.score + 0.30 * 0.97 + 0.15 * 0.95 + 0.10 * max(dateResult.score, 0.6)
        return ParsedTransaction(
            amount: amountResult.value,
            amountScore: amountResult.score,
            merchant: merchant,
            merchantScore: merchant == "未知发送者" ? 0.4 : 0.96,
            merchantSource: merchant == "未知发送者" ? "兜底" : "红包标题主体提取",
            transactionDate: dateResult.date,
            dateScore: dateResult.score,
            direction: direction,
            directionScore: 0.97,
            pageType: .paymentSuccess,
            type: type,
            status: .posted,
            statusScore: 0.97,
            platform: "微信",
            paymentMethod: "微信零钱",
            transactionIdentifier: nil,
            remark: remark,
            product: nil,
            overallConfidence: min(1, max(0, overall)),
            blockingReasons: [],
            warningReasons: warnings,
            autoPostable: amountResult.value != nil,
            recognizedText: recognizedText,
            categoryHint: categoryHint
        )
    }
}

/// 微信红包领取成功页 / 普通红包页解析器（无成员领取列表的单红包结果页，以及红包方向兜底解析）。
enum WeChatRedPacketParser {
    static func matchesPage(lines: [OCRLine]) -> Bool {
        let text = MerchantExtractionService.compact(lines.map(\.text).joined(separator: " "))
        let iconRedPacketReceipt = text.contains("恭喜发财") && text.contains("已存入零钱")
        guard text.contains("红包") || iconRedPacketReceipt else { return false }
        // 普通微信付款页若只写了「红包抵扣」或「商户…支付成功」不应被当作红包收入
        let isPaymentCheckout = text.contains("支付成功") && (text.contains("付款金额") || text.contains("商户") || text.contains("实付"))
        if isPaymentCheckout && !text.contains("发出的红包") { return false }
        let signals = [
            "发出的红包", "发来的红包", "收到红包", "领取红包", "你领取了", "红包已到账",
            "已存入零钱", "恭喜发财", "新年快乐", "领取了你的红包", "红包收入"
        ]
        return signals.contains { text.contains($0) }
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        let header = WeChatRedPacketSupport.analyzeHeader(lines: lines)
        let amountResult = WeChatRedPacketSupport.extractRedPacketHeroAmount(lines: lines, header: header)

        // 方向：别人发的红包（X发出的红包，X≠你）或领取红包语义 → 收入；你发出的红包 → 支出
        let direction: TransactionDirection = header.isSelfSent ? .expense : .income
        let merchant: String
        let categoryHint: String
        if direction == .income {
            merchant = header.sender ?? "未知发送者"
            categoryHint = "红包收入"
        } else {
            merchant = "微信红包"
            categoryHint = "资金往来"
        }

        // 红包页只有列表成员时间时不取列表时间；明确「领取时间/收款时间」带完整日期时才采用
        let dateResult = detectExplicitDateTime(lines: lines, calendar: calendar)
        let remark = header.blessing ?? (direction == .income ? "微信红包收入" : "发出红包")
        return WeChatRedPacketSupport.buildParsed(
            lines: lines,
            direction: direction,
            merchant: merchant,
            remark: remark,
            amountResult: amountResult,
            dateResult: dateResult,
            categoryHint: categoryHint
        )
    }

    private static func detectExplicitDateTime(lines: [OCRLine], calendar: Calendar) -> (date: Date?, score: Double) {
        let pattern = "(\\d{4})\\s*[-/年.]\\s*(\\d{1,2})\\s*[-/月.]\\s*(\\d{1,2})\\s*日?\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (nil, 0) }
        for line in lines {
            let c = MerchantExtractionService.compact(line.text)
            guard c.contains("时间") || c.contains("领取于") || c.contains("到账时间") else { continue }
            let rowText = [line.text] + lines.filter { abs($0.boundingBox.midY - line.boundingBox.midY) <= 0.018 }.map(\.text)
            for text in rowText {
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
                comps.year = y; comps.month = mo; comps.day = d; comps.hour = h; comps.minute = mi
                comps.second = match.range(at: 6).location != NSNotFound ? Int(ns.substring(with: match.range(at: 6))) : 0
                if let date = calendar.date(from: comps) { return (date, 0.95) }
            }
        }
        return (nil, 0)
    }
}
