import Foundation

enum TransactionDirection: String, Sendable, CaseIterable {
    case expense
    case income
    case refund
    case transfer
    case unknown

    var displayName: String {
        switch self {
        case .expense: return "支出"
        case .income: return "收入"
        case .refund: return "退款"
        case .transfer: return "转账"
        case .unknown: return "待核实"
        }
    }

    var transactionType: TransactionType {
        switch self {
        case .expense: return .expense
        case .income: return .income
        case .refund: return .refund
        case .transfer: return .transfer
        case .unknown: return .unknown
        }
    }
}

enum TransactionPageType: String, Sendable {
    case paymentSuccess
    case orderDetail
    case refund
    case failure
    case pendingPayment
    case transfer
    case nonTransaction
    case unknown

    var displayName: String {
        switch self {
        case .paymentSuccess: return "支付结果页"
        case .orderDetail: return "订单详情页"
        case .refund: return "退款页"
        case .failure: return "交易失败页"
        case .pendingPayment: return "待付款页"
        case .transfer: return "转账页"
        case .nonTransaction: return "非交易页面"
        case .unknown: return "未知页面"
        }
    }
}

struct DirectionClassification: Sendable {
    let direction: TransactionDirection
    let score: Double
    let evidence: [String]
    let isAmbiguous: Bool
    let pageType: TransactionPageType
}

/// 独立的交易方向识别器：只判断钱的方向，不关心消费类别。
/// 核心原则：没有明确收入证据绝不判为收入；无法判断时返回 unknown，由上层保存为「待核实」。
enum TransactionDirectionClassifier {
    private static let refundKeywords = ["退款成功", "已退款", "退款到账", "原路退回", "全额退款", "部分退款", "退款金额", "交易撤销", "Refund Successful", "Refunded"]
    /// 明确收入语义优先于「转账时间」「零钱」等普通关键词。
    private static let strongIncomeKeywords = ["你已收款", "已收款", "资金已存入零钱", "你收到了", "已收到款项",
                                               "收款成功", "收入到账", "工资入账", "收到转账",
                                               "收到红包", "领取红包", "红包已到账", "你领取了红包", "你已领取", "红包收入", "收款到账",
                                               "已收到转账", "入账成功", "到账成功", "工资到账", "薪资到账", "奖金到账", "报销到账"]
    private static let mediumIncomeKeywords = ["工资", "薪资", "奖金", "稿费", "兼职收入", "生活费", "奖学金", "利息收入", "分红"]
    private static let strongExpenseKeywords = ["付款成功", "支付成功", "已支付", "实付金额", "扣款成功", "消费成功", "购买成功", "付款金额", "支付金额", "已付款", "订单已支付", "交易成功", "缴费成功", "充值成功",
                                                "你发出的红包", "已发送红包"]
    private static let expenseLabelKeywords = ["实付", "应付", "合计", "订单金额", "商品金额", "消费金额", "付款给", "支付给", "转账给", "扫码支付", "卡账户"]
    private static let transferKeywords = ["转账成功", "账户间转账", "内部转账", "提现成功", "转出成功", "转入成功", "零钱提现", "转到银行卡"]
    private static let pendingKeywords = ["待支付", "待付款", "等待付款", "未支付", "支付超时", "确认付款"]
    private static let failureKeywords = ["支付失败", "付款失败", "交易失败", "转账失败", "支付取消", "交易关闭", "订单已关闭", "已取消", "Payment Failed", "Transaction Failed", "Payment Declined"]

    /// 先清理「收款方 / 收款商户」这类支付页标签，防止把收款方误当成收入证据。
    static func incomeEvidenceText(_ text: String) -> String {
        var cleaned = text
        let patterns = [
            "收款(?:方|商户|商家|人|账户|账号|银行|码)",
            "(?:预计|待到账|到账)(?:时间|方式|说明)",
            "到账(?:时间|方式|说明)",
            "收入(?:证明|情况|水平)"
        ]
        for pattern in patterns {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return cleaned
    }

    static func pageType(lines: [OCRLine], status: TransactionStatus) -> TransactionPageType {
        let text = lines.map(\.text).joined(separator: " ").lowercased()
        if status == .failed || containsAny(text, failureKeywords) { return .failure }
        if status == .refunded || containsAny(text, refundKeywords) { return .refund }
        if containsAny(text, pendingKeywords) { return .pendingPayment }
        let hasMoney = text.range(of: "(?:[¥￥$]|RMB|CNY|USD)\\s*[0-9]+(?:\\.[0-9]{1,2})?|[0-9]+\\.[0-9]{2}\\s*元?", options: .regularExpression) != nil
        let hasOrderLabel = containsAny(text, ["订单", "商户", "收款方", "付款方", "商品", "账单", "交易单号", "付款方式", "支付方式", "实付", "合计"])
        if !hasMoney && !hasOrderLabel && status == .needsReview { return .nonTransaction }
        if containsAny(text, transferKeywords) && !containsAny(text, ["付款给", "支付给", "转账给"]) { return .transfer }
        if status == .posted || containsAny(text, strongExpenseKeywords) {
            if containsAny(text, ["订单详情", "订单信息", "商品信息", "交易详情"]) && !containsAny(text, ["支付成功", "付款成功"]) {
                return .orderDetail
            }
            return .paymentSuccess
        }
        if hasMoney && hasOrderLabel { return .orderDetail }
        return status == .needsReview ? .nonTransaction : .unknown
    }

    static func classify(
        lines: [OCRLine],
        status: TransactionStatus,
        platform: String? = nil,
        hasCommerceIdentity: Bool = false
    ) -> DirectionClassification {
        let text = lines.map(\.text).joined(separator: " ").lowercased()
        let incomeText = incomeEvidenceText(text)
        let page = pageType(lines: lines, status: status)

        // 1. 退款：只进入退款处理逻辑，绝不作为普通收入
        if page == .refund || status == .refunded || containsAny(text, refundKeywords) {
            let score = max(keywordConfidence(refundKeywords, in: lines), 0.9)
            return DirectionClassification(direction: .refund, score: min(1, score), evidence: ["退款关键词"], isAmbiguous: false, pageType: .refund)
        }

        // 主体语义优先：「你发出的红包 / 已发送红包」是明确支出，压过页面底部「XX领取了你的红包」等提示
        if text.contains("你发出的红包") || text.contains("已发送红包") {
            return DirectionClassification(direction: .expense, score: 0.97, evidence: ["当前用户发出的红包"], isAmbiguous: false, pageType: page)
        }

        let incomeStrong = keywordsFound(strongIncomeKeywords, in: incomeText)
        let incomeMedium = keywordsFound(mediumIncomeKeywords, in: incomeText)
        let expenseStrong = keywordsFound(strongExpenseKeywords, in: text)
        let expenseLabel = keywordsFound(expenseLabelKeywords, in: text)
        let transferHits = keywordsFound(transferKeywords, in: text)

        // 2. 明确的强方向证据
        if !incomeStrong.isEmpty && expenseStrong.isEmpty {
            return DirectionClassification(direction: .income, score: 0.95, evidence: incomeStrong, isAmbiguous: false, pageType: page)
        }
        if !incomeStrong.isEmpty && !expenseStrong.isEmpty {
            return DirectionClassification(direction: .unknown, score: 0.35, evidence: ["同时出现收入与支出证据"], isAmbiguous: true, pageType: page)
        }
        if !expenseStrong.isEmpty {
            return DirectionClassification(direction: .expense, score: 0.94, evidence: expenseStrong, isAmbiguous: false, pageType: page)
        }
        // 账单列表/卡账户流水的负金额（如 -2.00-学一食堂二层15）是明确的支出记录
        let signedExpense = lines.contains { line in
            let compacted = line.text.replacingOccurrences(of: " ", with: "")
            return compacted.range(of: "^[−\\-–—][¥￥$]?\\d+(?:\\.\\d{1,2})?", options: .regularExpression) != nil
        }
        if signedExpense {
            return DirectionClassification(direction: .expense, score: 0.90, evidence: ["负金额记录"], isAmbiguous: false, pageType: page)
        }
        if !incomeMedium.isEmpty && expenseLabel.isEmpty && !containsAny(text, ["收款方", "付款方", "商户", "订单"]) {
            return DirectionClassification(direction: .income, score: 0.82, evidence: incomeMedium, isAmbiguous: false, pageType: page)
        }
        if !transferHits.isEmpty {
            return DirectionClassification(direction: .transfer, score: 0.88, evidence: transferHits, isAmbiguous: false, pageType: .transfer)
        }

        // 3. 支付/消费页面弱证据：有金额、商户/订单/平台线索时保守判为支出（绝不是收入）
        if !expenseLabel.isEmpty {
            return DirectionClassification(direction: .expense, score: 0.84, evidence: expenseLabel, isAmbiguous: false, pageType: page)
        }
        if page == .paymentSuccess || page == .orderDetail || page == .pendingPayment {
            return DirectionClassification(direction: .expense, score: 0.78, evidence: ["支付/订单页面特征"], isAmbiguous: false, pageType: page)
        }
        if hasCommerceIdentity || platform != nil {
            return DirectionClassification(direction: .expense, score: 0.72, evidence: ["消费平台/商户场景"], isAmbiguous: false, pageType: page == .nonTransaction ? .orderDetail : page)
        }

        // 4. 无任何方向证据：绝不默认收入，也不强行支出
        return DirectionClassification(direction: .unknown, score: 0.2, evidence: ["缺少明确交易方向证据"], isAmbiguous: true, pageType: page)
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0.lowercased()) }
    }

    private static func keywordsFound(_ keywords: [String], in text: String) -> [String] {
        keywords.filter { text.contains($0.lowercased()) }
    }

    private static func keywordConfidence(_ keywords: [String], in lines: [OCRLine]) -> Double {
        var best: Float = 0
        for line in lines {
            let lower = line.text.lowercased()
            if keywords.contains(where: { lower.contains($0.lowercased()) }) {
                best = max(best, line.confidence)
            }
        }
        return Double(best)
    }
}
