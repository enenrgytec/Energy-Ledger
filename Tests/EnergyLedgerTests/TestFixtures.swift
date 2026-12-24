import SwiftData
import Foundation
@testable import EnergyLedger

/// 脱敏后的 OCR 文本行夹具（含位置与逐行置信度），用于纯逻辑单元测试。
/// 不含任何真实用户交易信息；真实截图 OCR 验证见 OCRIntegrationTests。
enum TestFixtures {
    static func line(_ text: String, confidence: Float = 0.95, y: CGFloat = 0.5, height: CGFloat = 0.02) -> OCRLine {
        OCRLine(text: text, confidence: confidence, boundingBox: CGRect(x: 0.1, y: y, width: 0.8, height: height))
    }

    static let fixedCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    static let captureDate: Date = {
        var comps = DateComponents()
        comps.calendar = fixedCalendar
        comps.timeZone = fixedCalendar.timeZone
        comps.year = 2026
        comps.month = 12
        comps.day = 24
        comps.hour = 18
        comps.minute = 25
        return fixedCalendar.date(from: comps)!
    }()

    static let wechatSuccess: [OCRLine] = [
        line("支付成功", confidence: 0.99, y: 0.80, height: 0.030),
        line("¥18.50", confidence: 0.98, y: 0.62, height: 0.045),
        line("商户：某便利店", confidence: 0.96, y: 0.50, height: 0.020),
        line("支付方式：零钱", confidence: 0.94, y: 0.42, height: 0.018),
        line("交易时间：2026-12-24 18:20", confidence: 0.97, y: 0.34, height: 0.018),
        line("交易单号：42000012345678901234567890", confidence: 0.93, y: 0.24, height: 0.015),
        line("微信支付", confidence: 0.99, y: 0.90, height: 0.020)
    ]

    static let alipaySuccess: [OCRLine] = [
        line("付款成功", confidence: 0.98, y: 0.82, height: 0.030),
        line("付款金额", confidence: 0.95, y: 0.65, height: 0.018),
        line("¥128.00", confidence: 0.99, y: 0.58, height: 0.048),
        line("收款方：星巴克咖啡", confidence: 0.97, y: 0.47, height: 0.020),
        line("余额宝", confidence: 0.94, y: 0.39, height: 0.018),
        line("2026-12-24 12:36:10", confidence: 0.96, y: 0.30, height: 0.018),
        line("支付宝", confidence: 0.99, y: 0.90, height: 0.020)
    ]

    static let englishMerchant: [OCRLine] = [
        line("Payment Successful", confidence: 0.97, y: 0.80, height: 0.028),
        line("$24.99", confidence: 0.98, y: 0.60, height: 0.045),
        line("Merchant: Blue Bottle Coffee", confidence: 0.93, y: 0.48, height: 0.020),
        line("2026-12-23 09:15", confidence: 0.95, y: 0.35, height: 0.018)
    ]

    static let multipleAmounts: [OCRLine] = [
        line("支付成功", confidence: 0.97, y: 0.82, height: 0.028),
        line("金额：¥50.00", confidence: 0.96, y: 0.62, height: 0.040),
        line("优惠：¥5.00", confidence: 0.95, y: 0.53, height: 0.020),
        line("实付：¥45.00", confidence: 0.98, y: 0.45, height: 0.040),
        line("商户：某超市", confidence: 0.96, y: 0.36, height: 0.020),
        line("2026-12-24 18:20", confidence: 0.96, y: 0.28, height: 0.018)
    ]

    static let failedPayment: [OCRLine] = [
        line("支付失败", confidence: 0.99, y: 0.80, height: 0.030),
        line("¥88.00", confidence: 0.97, y: 0.60, height: 0.045),
        line("商户：某餐厅", confidence: 0.95, y: 0.48, height: 0.020),
        line("2026-12-24 18:20", confidence: 0.96, y: 0.34, height: 0.018)
    ]

    static let refundPage: [OCRLine] = [
        line("退款成功", confidence: 0.99, y: 0.80, height: 0.030),
        line("退款金额：¥36.50", confidence: 0.97, y: 0.60, height: 0.045),
        line("商户：某便利店", confidence: 0.95, y: 0.48, height: 0.020),
        line("2026-12-24 18:22", confidence: 0.96, y: 0.34, height: 0.018),
        line("支付宝", confidence: 0.99, y: 0.90, height: 0.020)
    ]

    static let unrecognized: [OCRLine] = [
        line("欢迎使用", confidence: 0.60, y: 0.7),
        line("请扫码", confidence: 0.55, y: 0.5)
    ]

    static func makeContainer() throws -> ModelContainer {
        try PersistenceController.makeContainer(inMemory: true)
    }
}
