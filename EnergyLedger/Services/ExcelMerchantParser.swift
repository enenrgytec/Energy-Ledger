import Foundation

/// Excel 备注 → 商户提取。
/// 咔皮记账等导出表没有独立商户列，真实商户信息藏在「备注」中：
/// 1) 有独立商户列直接用；
/// 2) 否则从备注提取：已知模式（转账/收款/红包/银行提醒/扫码位置）→ 品牌别名 → 去业务后缀 → 去首尾噪声；
/// 3) 无法准确提取时保留原始备注作为商户，只有备注/商品/商户/平台全部为空才返回「未知商户」。
enum ExcelMerchantParser {
    struct ParseResult {
        let merchant: String
        /// field / product / remark-pattern / remark-alias / remark-suffix / remark-fallback / platform / unknown
        let source: String
    }

    /// 品牌 / 平台别名（按长度降序匹配，先长后短避免「美团外卖」被「美团」抢先）。
    private static let aliases: [(key: String, value: String)] = [
        ("哈啰骑行卡券", "哈啰"), ("哈啰单车", "哈啰"), ("哈啰出行", "哈啰"), ("哈啰", "哈啰"),
        ("美团外卖", "美团外卖"), ("美团", "美团"),
        ("沪上阿姨", "沪上阿姨"), ("瑞幸咖啡", "瑞幸咖啡"), ("瑞幸", "瑞幸咖啡"), ("星巴克", "星巴克"),
        ("肯德基", "肯德基"), ("麦当劳", "麦当劳"), ("哔哩哔哩", "哔哩哔哩"), ("bilibili", "哔哩哔哩"),
        ("腾讯视频", "腾讯视频"), ("网易云音乐", "网易云音乐"), ("爱奇艺", "爱奇艺"),
        ("滴滴出行", "滴滴出行"), ("滴滴", "滴滴出行"), ("高德打车", "高德打车"), ("高德", "高德打车"),
        ("淘宝闪购", "淘宝闪购"), ("淘宝", "淘宝"), ("天猫", "天猫"), ("京东", "京东"), ("拼多多", "拼多多"),
        ("盒马鲜生", "盒马"), ("盒马", "盒马"), ("山姆", "山姆会员店"), ("永辉", "永辉超市"),
        ("大润发", "大润发"), ("沃尔玛", "沃尔玛"), ("屈臣氏", "屈臣氏"), ("名创优品", "名创优品"),
        ("优衣库", "优衣库"), ("无印良品", "无印良品"), ("宜家", "宜家"),
        ("朴大叔拌饭", "朴大叔拌饭"), ("蜜雪冰城", "蜜雪冰城"), ("喜茶", "喜茶"), ("霸王茶姬", "霸王茶姬"),
        ("老乡鸡", "老乡鸡"), ("华莱士", "华莱士"), ("塔斯汀", "塔斯汀"), ("绝味", "绝味鸭脖"),
        ("周黑鸭", "周黑鸭"), ("三只松鼠", "三只松鼠"), ("罗森", "罗森"), ("全家", "全家"),
        ("中国移动", "中国移动"), ("中国联通", "中国联通"), ("中国电信", "中国电信"), ("国家电网", "国家电网"),
        ("苏州轨道交通", "苏州轨道交通"), ("天津地铁", "天津地铁"), ("天津公交", "天津公交"),
        ("闲鱼", "闲鱼"), ("抖音", "抖音"), ("apple", "Apple"), ("支付宝", "支付宝"),
        ("微信支付", "微信支付"), ("云闪付", "云闪付"), ("小米", "小米"), ("华为", "华为"),
        ("海底捞", "海底捞"), ("杨国福", "杨国福"), ("呷哺呷哺", "呷哺呷哺"), ("汉堡王", "汉堡王"),
        ("夸父炸串", "夸父炸串"), ("刘文祥", "刘文祥麻辣烫"), ("花小小", "花小小")
    ]

    private static let suffixes: [String] = [
        "自动扣款", "先用后付支出", "先用后付付款", "外卖订单", "存入零钱",
        "消费", "付款", "支付", "购买", "用餐", "团购", "收款", "到账", "扣款", "支出", "收入",
        "充值", "提现", "退款", "续费", "缴费", "乘车", "骑行", "转账", "结算", "订单", "费用"
    ]

    private static let prefixes: [String] = ["购买", "收到", "支付"]

    private static let genericWords: Set<String> = ["支付", "支付消费", "消费", "付款", "线下消费"]

    static func parse(
        merchantField: String,
        productField: String = "",
        remark: String,
        platform: String? = nil
    ) -> ParseResult {
        let field = merchantField.trimmingCharacters(in: .whitespacesAndNewlines)
        if isMeaningful(field) {
            return ParseResult(merchant: field, source: "field")
        }
        let rawRemark = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawRemark.isEmpty {
            let product = productField.trimmingCharacters(in: .whitespacesAndNewlines)
            if isMeaningful(product) { return ParseResult(merchant: product, source: "product") }
            if let platform, isMeaningful(platform) { return ParseResult(merchant: platform, source: "platform") }
            return ParseResult(merchant: "未知商户", source: "unknown")
        }
        if let extracted = parseRemark(rawRemark) {
            return extracted
        }
        let fallback = String(rawRemark.prefix(24))
        return ParseResult(merchant: fallback, source: "remark-fallback")
    }

    /// 供测试与批量导入复用：只从备注提取商户。
    static func merchant(fromRemark remark: String) -> String {
        parse(merchantField: "", remark: remark).merchant
    }

    // MARK: - 备注规则

    private static func parseRemark(_ raw: String) -> ParseResult? {
        var text = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉开头日期时间
        text = replace(pattern: #"^\d{4}[-/]\d{1,2}[-/]\d{1,2}(?: \d{1,2}:\d{2}(?::\d{2})?)?\s*"#, in: text, with: "")

        if text.contains("提现") {
            return ParseResult(merchant: "提现", source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"转账[-－]?来自([^\s+，,。；;]+)"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"(?:转给|支付给|转账给)([^\s，,。；;]+)"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"待([^\s，,。；;]+?)(?:确认)?收款"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"收到([^\s，,。；;]+?)红包"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"([^\s，,。；;]+?)发出的红包"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"(?:发红包给|微信红包发给|发给)([^\s，,。；;]+)"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if let captured = firstCapture(pattern: #"^([^\s，,。；;]+?)发红包"#, in: text) {
            return ParseResult(merchant: captured, source: "remark-pattern")
        }
        if text.contains("收到转账") || text.contains("收到款项") {
            return ParseResult(merchant: "转账", source: "remark-pattern")
        }
        if text == "收款" || text == "已收款" || text.contains("存入零钱")
            || firstCapture(pattern: #"^已?收款[\d.]+元?$"#, in: text) != nil {
            return ParseResult(merchant: "收款", source: "remark-pattern")
        }
        if text.contains("余额结算") {
            return ParseResult(merchant: "余额结算", source: "remark-pattern")
        }
        if text.contains("先用后付") {
            return ParseResult(merchant: text.contains("拼多多") ? "拼多多" : "先用后付", source: "remark-pattern")
        }
        // 银行 / 支付机构交易提醒
        if text.contains("交易提醒") || text.contains("借记卡尾号") || text.contains("代扣代缴") {
            if text.contains("代扣代缴") {
                return ParseResult(merchant: "代扣代缴", source: "remark-pattern")
            }
            if let captured = firstCapture(pattern: #"交易类型[:：]?\s*([^\s，,。；;]+)"#, in: text) {
                if captured.contains("支付宝") { return ParseResult(merchant: "支付宝", source: "remark-pattern") }
                if captured.contains("微信") { return ParseResult(merchant: "微信支付", source: "remark-pattern") }
                if captured.contains("抖音") { return ParseResult(merchant: "抖音", source: "remark-pattern") }
                if captured.contains("银联") { return ParseResult(merchant: "银行入账", source: "remark-pattern") }
                if captured.contains("转存") { return ParseResult(merchant: "银行转存", source: "remark-pattern") }
                return ParseResult(merchant: captured, source: "remark-pattern")
            }
            return ParseResult(merchant: "银行交易", source: "remark-pattern")
        }
        // 「扫码支付-12.00 学一食堂一层10 卡账户」/「… -13.50 学一食堂二层方厅2 卡账户」
        if let captured = firstCapture(
            pattern: #"(?:^|\s)[-－]?\d+(?:\.\d+)?元?[，,\s]+([^\s，,]+?)\s*卡账户"#,
            in: text
        ), isMeaningful(captured), !captured.contains("余额") {
            return ParseResult(merchant: trimToken(captured), source: "remark-pattern")
        }
        if text.contains("扫码支付") {
            return ParseResult(merchant: "线下消费", source: "remark-pattern")
        }
        if text.contains("乘车消费") || text.contains("先乘车后付款") {
            return ParseResult(merchant: "乘车", source: "remark-pattern")
        }
        // 品牌别名
        let lower = text.lowercased()
        for alias in aliases where lower.contains(alias.key.lowercased()) {
            return ParseResult(merchant: alias.value, source: "remark-alias")
        }

        // 去业务后缀
        var candidate = text
        var changed = true
        while changed && candidate.count > 2 {
            changed = false
            for suffix in suffixes where candidate.hasSuffix(suffix) && candidate.count > suffix.count {
                let trimmed = String(candidate.dropLast(suffix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " -_·，,。"))
                if trimmed.count >= 2 {
                    candidate = trimmed
                    changed = true
                    break
                }
            }
        }
        for prefix in prefixes where candidate.hasPrefix(prefix) && candidate.count - prefix.count >= 2 {
            let stripped = String(candidate.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if stripped.count >= 2 { candidate = stripped }
        }
        candidate = replace(pattern: #"[\s\-]*\d+(?:\.\d+)?元?$"#, in: candidate, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ，,。；;：:"))
        if candidate.count >= 2 {
            if genericWords.contains(candidate) {
                return ParseResult(merchant: "线下消费", source: "remark-pattern")
            }
            let merchant = String(candidate.prefix(24))
            return ParseResult(merchant: merchant, source: candidate == text ? "remark-fallback" : "remark-suffix")
        }
        if genericWords.contains(text) {
            return ParseResult(merchant: "线下消费", source: "remark-pattern")
        }
        return ParseResult(merchant: String(text.prefix(24)), source: "remark-fallback")
    }

    // MARK: - 工具

    private static func isMeaningful(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !["-", "—", "--", "无", "未知", "未知商户", "null", "nil"].contains(trimmed.lowercased())
    }

    private static func trimToken(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: " ，,。；;：:-－"))
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[capture])
    }

    private static func replace(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}
