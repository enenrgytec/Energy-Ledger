import Foundation

/// 普通微信支付 / 付款页专用入口（第 5 优先级）。
/// 红包详情页、红包领取页、转账收款页与收款结果页已在更高优先级分流，绝不进入本解析器。
/// 付款解析沿用通用结构核心 parseCore，保持原有商户、单号、金额、状态、支付方式识别行为完全不变。
enum WeChatPaymentParser {
    static func matchesPage(lines: [OCRLine]) -> Bool {
        let text = MerchantExtractionService.compact(lines.map(\.text).joined(separator: " "))
        guard text.contains("微信") else { return false }
        // 明确收款或红包语义不归付款页（即使优先级被直接调用也自我约束）
        if text.contains("你已收款") || text.contains("已存入零钱") || text.contains("发出的红包") { return false }
        if text.contains("收款成功") || text.contains("收到转账") || text.contains("已收款") { return false }
        let paymentSignals = ["支付成功", "付款成功", "微信支付", "扣款成功", "付款金额", "收款方", "付款给", "交易单号"]
        return paymentSignals.contains { text.contains($0) }
    }

    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        TransactionParser.parseCore(lines: lines, captureDate: captureDate, calendar: calendar)
    }
}
