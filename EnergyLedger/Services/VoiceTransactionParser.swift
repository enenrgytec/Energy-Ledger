import Foundation

/// 语音记账解析：中文普通话口语 → 统一 TransactionDraft。
/// 支持中文数字（二十八块五、一百二十元、三千五百元）、元/块/角/分、自然语言日期、收入/支出/转账/退款方向、
/// 多笔交易拆分与商户/分类语义提取。
enum VoiceTransactionParser {
    // MARK: - 入口

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> [TransactionDraft] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let segments = splitSegments(trimmed)
        let priced = segments.filter { extractAmount(from: $0) != nil }
        let targets = priced.isEmpty ? [trimmed] : priced
        return targets.map { draft(for: $0, now: now, calendar: calendar) }
    }

    // MARK: - 多笔拆分

    static func splitSegments(_ text: String) -> [String] {
        // 强分隔符直接拆
        let strongPattern = #"[。；;\n]|然后|另外|还有|接着|以及"#
        let strongParts = split(text, pattern: strongPattern)
        var result: [String] = []
        for part in strongParts {
            let commaParts = split(part, pattern: #"[，,]"#).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let pricedCommas = commaParts.filter { extractAmount(from: $0) != nil }
            if commaParts.count >= 2 && pricedCommas.count >= 2 {
                result.append(contentsOf: pricedCommas)
            } else if !part.trimmingCharacters(in: .whitespaces).isEmpty {
                result.append(part.trimmingCharacters(in: .whitespaces))
            }
        }
        return result
    }

    private static func split(_ text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [text] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var result: [String] = []
        var last = text.startIndex
        for match in regex.matches(in: text, options: [], range: range) {
            if let r = Range(match.range, in: text) {
                result.append(String(text[last..<r.lowerBound]))
                last = r.upperBound
            }
        }
        result.append(String(text[last...]))
        return result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    // MARK: - 金额

    static func extractAmount(from text: String) -> Decimal? {
        // 1) 阿拉伯数字 + 货币单位：28块、28块5、16元、1000元、12.5元
        if let match = firstMatch(pattern: #"([0-9]+(?:\.[0-9]+)?)\s*(?:块钱|块|元|圆)"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text),
           let base = Decimal(string: String(text[numberRange])) {
            return base + jiaoTail(after: match, in: text, allowArabic: true)
        }
        // 2) 中文数字 + 货币单位：二十八块五、一百二十元、三千五百元
        if let match = firstMatch(pattern: #"([零〇一二两三四五六七八九十百千万亿]+)\s*(?:块钱|块|元|圆)"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text),
           let base = parseChineseInteger(String(text[numberRange])) {
            return base + jiaoTail(after: match, in: text, allowArabic: false)
        }
        // 3) 符号金额：¥28.5 / ￥16
        if let match = firstMatch(pattern: #"[¥￥]\s*([0-9]+(?:\.[0-9]+)?)"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text),
           let base = Decimal(string: String(text[numberRange])) {
            return base
        }
        // 4) 角 / 毛：5毛、五毛、3角
        if let match = firstMatch(pattern: #"([0-9]+(?:\.[0-9]+)?|[一二两三四五六七八九])\s*(?:毛|角)"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text) {
            let token = String(text[numberRange])
            if let value = Decimal(string: token) { return value / 10 }
            if let value = chineseDigit(token) { return Decimal(value) / 10 }
        }
        // 5) 分：5分、五分
        if let match = firstMatch(pattern: #"([0-9]+|[一二两三四五六七八九])\s*分"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text) {
            let token = String(text[numberRange])
            if let value = Decimal(string: token) { return value / 100 }
            if let value = chineseDigit(token) { return Decimal(value) / 100 }
        }
        // 6) 无单位口语：花了16、用了 20
        if let match = firstMatch(pattern: #"(?:花了|用了|付了|消费了?|支付了?|收到|转了?|还给?了?)\s*([0-9]+(?:\.[0-9]+)?)"#, in: text),
           let numberRange = Range(match.range(at: 1), in: text),
           let base = Decimal(string: String(text[numberRange])) {
            return base
        }
        return nil
    }

    /// 「28块5」「二十八块五」中的角位；仅当紧跟一位数字/中文数字且后面是边界、毛/角时采纳。
    private static func jiaoTail(after match: NSTextCheckingResult, in text: String, allowArabic: Bool) -> Decimal {
        guard let tailRange = Range(match.range, in: text) else { return 0 }
        let tail = String(text[tailRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard let first = tail.first else { return 0 }
        let digit: Int?
        if allowArabic, let d = first.wholeNumberValue, d >= 1, d <= 9 {
            digit = d
        } else if let d = chineseDigit(String(first)), d >= 1, d <= 9 {
            digit = d
        } else {
            digit = nil
        }
        guard let digit else { return 0 }
        let rest = String(tail.dropFirst())
        if rest.hasPrefix("毛") || rest.hasPrefix("角") || rest.isEmpty || rest.hasPrefix("钱")
            || rest.hasPrefix("，") || rest.hasPrefix(",") || rest.hasPrefix("。") || rest.hasPrefix("；")
            || rest.hasPrefix(" ") || rest.hasPrefix("然后") || rest.hasPrefix("另外") {
            return Decimal(digit) / 10
        }
        return 0
    }

    static func parseChineseInteger(_ raw: String) -> Decimal? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "万": 10000, "亿": 100_000_000]
        var total = 0
        var section = 0
        var number = 0
        var sawAny = false
        for ch in raw {
            if let d = digits[ch] {
                number = d
                sawAny = true
            } else if let u = units[ch] {
                sawAny = true
                if u >= 10000 {
                    section = (section + number) * u
                    total += section
                    section = 0
                    number = 0
                } else {
                    if number == 0 && section == 0 && total == 0 && u == 10 { number = 1 }
                    if number == 0 { number = 1 }
                    section += number * u
                    number = 0
                }
            } else {
                return nil
            }
        }
        let value = total + section + number
        guard sawAny, value > 0 else { return nil }
        return Decimal(value)
    }

    private static func chineseDigit(_ token: String) -> Int? {
        let map: [String: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        return map[token]
    }

    // MARK: - 草稿构建

    static func draft(for segment: String, now: Date, calendar: Calendar) -> TransactionDraft {
        let amount = extractAmount(from: segment)
        let type = detectDirection(segment)
        let merchant = detectMerchant(segment, type: type)
        let categoryHint = detectCategory(segment, type: type)
        let date = detectDate(segment, now: now, calendar: calendar)
        let remark = cleanedRemark(segment)
        let source = prefixForDate(segment)
        let finalRemark = remark.isEmpty ? segment : remark
        return TransactionDraft(
            amount: amount,
            type: type,
            merchant: merchant,
            categoryHint: categoryHint,
            transactionDate: date,
            paymentMethod: nil,
            platform: source,
            remark: finalRemark,
            originalDescription: segment,
            transactionIdentifier: nil,
            imageHash: nil,
            sourceKind: .voice,
            recognitionConfidence: amount == nil ? 0 : 0.92,
            ocrSummary: segment
        )
    }

    static func detectDirection(_ text: String) -> TransactionType {
        if text.contains("退款") || text.contains("退货") || text.contains("退回") || text.contains("退我") {
            return .refund
        }
        if text.contains("还了我") || text.contains("还我") || text.contains("还款给我") {
            return .income
        }
        if text.contains("转账") || text.contains("转给") || text.contains("转入") || text.contains("转出")
            || text.contains("提现") || text.contains("还信用卡") {
            return .transfer
        }
        let incomeWords = ["收到", "收入", "入账", "到账", "进账", "赚了", "工资", "生活费", "奖金", "报销", "红包", "利息", "分红", "兼职", "稿费"]
        if incomeWords.contains(where: { text.contains($0) }) { return .income }
        return .expense
    }

    static func detectMerchant(_ text: String, type: TransactionType) -> String {
        let brands: [(key: String, name: String)] = [
            ("瑞幸咖啡", "瑞幸咖啡"), ("瑞幸", "瑞幸咖啡"), ("星巴克", "星巴克"), ("肯德基", "肯德基"),
            ("麦当劳", "麦当劳"), ("蜜雪冰城", "蜜雪冰城"), ("喜茶", "喜茶"), ("霸王茶姬", "霸王茶姬"),
            ("美团外卖", "美团外卖"), ("美团", "美团"), ("饿了么", "饿了么"), ("滴滴出行", "滴滴出行"),
            ("滴滴", "滴滴出行"), ("哈啰", "哈啰"), ("盒马", "盒马"), ("淘宝闪购", "淘宝闪购"),
            ("淘宝", "淘宝"), ("天猫", "天猫"), ("京东", "京东"), ("拼多多", "拼多多"),
            ("哔哩哔哩", "哔哩哔哩"), ("腾讯视频", "腾讯视频"), ("网易云音乐", "网易云音乐"),
            ("老乡鸡", "老乡鸡"), ("海底捞", "海底捞"), ("杨国福", "杨国福"), ("朴大叔拌饭", "朴大叔拌饭"),
            ("中国移动", "中国移动"), ("中国联通", "中国联通"), ("中国电信", "中国电信")
        ]
        for brand in brands where text.contains(brand.key) {
            return brand.name
        }
        if let captured = firstCapture(pattern: #"给([^，。；,\s]{1,10}?)(?:转账|转|还)"#, in: text) {
            return captured
        }
        if let captured = firstCapture(pattern: #"([^，。；,\s]{1,8}?)还了我"#, in: text) {
            return captured
        }
        if let captured = firstCapture(pattern: #"收到([^，。；,\s0-9零〇一二两三四五六七八九十百千万]{2,8})"#, in: text) {
            return captured
        }
        if let captured = firstCapture(pattern: #"(?:在|去)([^，。；,\s]{1,10}?)(?:买|吃|消费|花|打车)"#, in: text) {
            return captured
        }
        return "未知商户"
    }

    static func detectCategory(_ text: String, type: TransactionType) -> String? {
        if type == .transfer { return "资金往来" }
        if type == .refund { return "退款收入" }
        if type == .income {
            if text.contains("工资") || text.contains("奖金") || text.contains("绩效") { return "工资收入" }
            if text.contains("生活费") || text.contains("家用") { return "生活费" }
            if text.contains("奖学金") { return "奖学金" }
            if text.contains("红包") { return "红包收入" }
            if text.contains("兼职") || text.contains("稿费") { return "兼职收入" }
            if text.contains("还了我") || text.contains("还我") || text.contains("转账") { return "资金往来" }
            return "其他收入"
        }
        let rules: [(category: String, keywords: [String])] = [
            ("餐饮美食", ["吃", "饭", "餐", "咖啡", "奶茶", "外卖", "火锅", "烧烤", "瑞幸", "星巴克", "肯德基", "麦当劳", "蜜雪", "喜茶", "饮品", "水果", "菜", "夜宵", "早餐", "午餐", "晚餐"]),
            ("交通出行", ["打车", "地铁", "公交", "滴滴", "高铁", "火车", "机票", "加油", "停车", "骑行", "单车", "出行"]),
            ("娱乐休闲", ["电影", "游戏", "会员", "视频", "KTV", "健身", "演出", "剧本杀"]),
            ("学习教育", ["书", "课程", "培训", "学费", "考试", "文具"]),
            ("医疗健康", ["医院", "药", "看病", "体检", "挂号", "疫苗"]),
            ("住房生活", ["房租", "水电", "物业", "燃气", "宽带", "房贷", "维修", "家政"]),
            ("通讯网络", ["话费", "流量", "手机充值", "话费充值"]),
            ("购物消费", ["买", "购物", "超市", "淘宝", "京东", "拼多多", "衣服", "鞋", "数码", "手机", "电脑"]),
            ("日常用品", ["日用", "纸巾", "洗衣液", "超市"]),
            ("生活服务", ["理发", "洗衣", "快递", "跑腿"])
        ]
        for rule in rules where rule.keywords.contains(where: { text.contains($0) }) {
            return rule.category
        }
        return "其他支出"
    }

    static func detectDate(_ text: String, now: Date, calendar: Calendar) -> Date {
        if text.contains("昨天") || text.contains("昨日") {
            return calendar.date(byAdding: .day, value: -1, to: now) ?? now
        }
        if text.contains("前天") {
            return calendar.date(byAdding: .day, value: -2, to: now) ?? now
        }
        if text.contains("上周") || text.contains("上星期") {
            return calendar.date(byAdding: .day, value: -7, to: now) ?? now
        }
        if text.contains("明天") {
            return calendar.date(byAdding: .day, value: 1, to: now) ?? now
        }
        // 具体日期：2026-12-24 / 12月24日 / 12月24号
        if let match = firstMatch(pattern: #"(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})[日号]?"#, in: text) {
            let y = intGroup(match, 1, in: text)
            let m = intGroup(match, 2, in: text)
            let d = intGroup(match, 3, in: text)
            if let y, let m, let d, let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) {
                return date
            }
        }
        if let match = firstMatch(pattern: #"(\d{1,2})月(\d{1,2})[日号]"#, in: text) {
            let m = intGroup(match, 1, in: text)
            let d = intGroup(match, 2, in: text)
            let year = calendar.component(.year, from: now)
            if let m, let d, let date = calendar.date(from: DateComponents(year: year, month: m, day: d, hour: 12)) {
                return date
            }
        }
        return now
    }

    static func cleanedRemark(_ text: String) -> String {
        var result = text
        let dateWords = ["今天", "今日", "昨天", "昨日", "前天", "刚刚", "刚才", "上周", "上星期", "早上", "上午", "中午", "下午", "晚上", "今晚", "昨晚"]
        for word in dateWords {
            result = result.replacingOccurrences(of: word, with: "")
        }
        // 去掉金额短语（阿拉伯 / 中文 / 符号）
        let patterns = [
            #"(?:花了|用了|付了|消费了?|支付了?|一共|总共|花|共)?\s*[¥￥]?\s*[0-9]+(?:\.[0-9]+)?\s*(?:块钱|块|元|圆|毛|角|分)?(?:[0-9]毛?)?(?:钱)?"#,
            #"(?:花了|用了|付了|消费了?|支付了?|一共|总共|花|共)?\s*[零〇一二两三四五六七八九十百千万亿]+\s*(?:块钱|块|元|圆|毛|角|分)?(?:[一二两三四五六七八九]毛?)?"#
        ]
        for pattern in patterns {
            result = replacing(pattern: pattern, in: result, with: "")
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: " ，,。；;！!？?、"))
        return result
    }

    private static func prefixForDate(_ text: String) -> String? {
        if text.contains("微信") { return "微信" }
        if text.contains("支付宝") { return "支付宝" }
        if text.contains("现金") { return "现金" }
        return nil
    }

    // MARK: - 正则工具

    private static func firstMatch(pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let match = firstMatch(pattern: pattern, in: text),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func intGroup(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> Int? {
        guard match.numberOfRanges > index, let range = Range(match.range(at: index), in: text) else { return nil }
        return Int(text[range])
    }

    private static func replacing(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(
            in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: replacement
        )
    }
}
