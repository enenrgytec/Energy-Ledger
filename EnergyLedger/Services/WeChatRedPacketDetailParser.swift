import Foundation

/// 微信红包详情页专用解析器（带「XX发出的红包」标题、祝福语、顶部主金额与「领取 N/M 个」成员列表的页面）。
///
/// 核心保证：
/// 1. 归属按标题主体判断：「计1王振发出的红包」→ 收入（对方 = 计1王振）；「你发出的红包」→ 支出。
/// 2. 金额只取顶部居中大号主金额（如 0.86），严格排除下方成员领取列表的金额（0.86 / 2.44 / 3.33 等），不相加、不取最大值。
/// 3. 发送者只从标题「发出的红包」之前提取，绝不取祝福语「新年快乐」或领取列表中的昵称；识别不到发送者为「未知发送者」但不丢失金额。
enum WeChatRedPacketDetailParser {
    /// 页面特征：标题含「发出的红包 / 发来的红包」，并带领取人数、已存入零钱或领取回复按钮等详情页结构特征。
    static func matchesPage(lines: [OCRLine]) -> Bool {
        let compactedLines = lines.map { MerchantExtractionService.compact($0.text) }
        let joined = compactedLines.joined(separator: " ")
        let hasHeader = compactedLines.contains {
            ($0.contains("发出的红包") || $0.contains("发来的红包")) && $0.count <= 64
        }
        guard hasHeader else { return false }
        let hasDetailStructure = joined.contains("领取") && joined.contains("个")
            || joined.contains("已存入零钱")
            || joined.contains("用此表情回复")
            || joined.contains("可直接提现")
        return hasDetailStructure
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        let header = WeChatRedPacketSupport.analyzeHeader(lines: lines)
        let amountResult = WeChatRedPacketSupport.extractRedPacketHeroAmount(lines: lines, header: header)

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

        // 红包详情页只有列表里其他成员的「01-01 08:55」领取时间，不能冒充本笔交易时间 → 交给上层用截图时间
        let remark: String? = {
            if let blessing = header.blessing { return blessing }
            return direction == .income ? "微信红包收入" : "发出红包"
        }()

        return WeChatRedPacketSupport.buildParsed(
            lines: lines,
            direction: direction,
            merchant: merchant,
            remark: remark,
            amountResult: amountResult,
            dateResult: (nil, 0),
            categoryHint: categoryHint
        )
    }
}
