import Foundation

/// 微信截图统一识别调度入口（WeChatScreenshotParser）：
/// ├── WeChatRedPacketDetailParser   1. 微信红包详情页（含成员领取列表）
/// ├── WeChatRedPacketParser         2. 微信红包领取成功页 / 普通红包页
/// ├── WeChatTransferReceiptParser   3. 微信转账收款页（含转账时间/收款时间，支持三位数及以上大额）
/// ├── WeChatReceiptParser           4. 普通微信收款页（非转账时间结构的其他收款结果）
/// └── WeChatPaymentParser           5. 普通微信付款页
/// 6. 均不匹配时返回 nil，由 ScreenshotRecognitionService 交给校园卡/支付宝/通用解析器。
enum WeChatScreenshotParser {
    static func detectKind(lines: [OCRLine]) -> ScreenshotPageKind? {
        if WeChatRedPacketDetailParser.matchesPage(lines: lines) { return .weChatRedPacketDetail }
        if WeChatRedPacketParser.matchesPage(lines: lines) { return .weChatRedPacket }
        if WeChatTransferReceiptParser.matchesPage(lines: lines) { return .weChatTransferReceipt }
        if WeChatReceiptParser.matchesPage(lines: lines) { return .weChatReceipt }
        if WeChatPaymentParser.matchesPage(lines: lines) { return .weChatPayment }
        return nil
    }

    static func parse(
        for kind: ScreenshotPageKind,
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction? {
        switch kind {
        case .weChatRedPacketDetail:
            return WeChatRedPacketDetailParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatRedPacket:
            return WeChatRedPacketParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatTransferReceipt:
            return WeChatTransferReceiptParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatReceipt:
            return WeChatReceiptParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatPayment:
            return WeChatPaymentParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        default:
            return nil
        }
    }
}
