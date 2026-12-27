import Foundation
import SwiftData

/// 2.8 截图页面类型：先识别页面，再交给对应专用解析器，禁止所有图片共用一套通用关键词规则。
enum ScreenshotPageKind: String, Sendable {
    case taobaoFlashOrder = "淘宝闪购订单页"
    case weChatReceipt = "微信收款结果页"
    case weChatPayment = "微信付款页"
    case alipayPayment = "支付宝付款页"
    case campusCard = "校园卡流水页"
    case generic = "通用交易页"
    case nonTransaction = "非交易页面"
}

struct ScreenshotRecognitionResult: Sendable {
    let pageKind: ScreenshotPageKind
    let parsed: ParsedTransaction
    let draft: TransactionDraft
}

/// ScreenshotRecognitionService
/// ├── TaobaoFlashOrderParser（淘宝闪购订单详情）
/// ├── WeChatReceiptParser（微信收款结果）
/// ├── CampusCardOCRService（校园卡批量流水）
/// ├── WeChatPaymentParser / AlipayPaymentParser（由 TransactionParser.parseCore 按平台结构处理）
/// └── GenericTransactionParser（TransactionParser.parseCore 通用结构规则）
///
/// 所有解析器统一输出 TransactionDraft，由 TransactionIngestionService 写入同一 SwiftData 数据库；
/// 同时保留 ParsedTransaction 适配既有 OCR 集成测试与 TransactionService.process 链路。
enum ScreenshotRecognitionService {
    static func detectPageKind(lines: [OCRLine]) -> ScreenshotPageKind {
        if TaobaoFlashOrderParser.matchesPage(lines: lines) { return .taobaoFlashOrder }
        if WeChatReceiptParser.matchesPage(lines: lines) { return .weChatReceipt }
        if CampusCardOCRService.looksLikeCampusCard(lines: lines) { return .campusCard }
        let text = lines.map(\.text).joined(separator: " ")
        if text.contains("支付宝") || text.contains("蚂蚁集团") { return .alipayPayment }
        if text.contains("微信支付") || text.contains("微信") { return .weChatPayment }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .nonTransaction }
        return .generic
    }

    /// 统一解析入口：TransactionParser.parse 与所有 OCR 入口共用。
    static func parse(
        lines: [OCRLine],
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ParsedTransaction {
        switch detectPageKind(lines: lines) {
        case .taobaoFlashOrder:
            return TaobaoFlashOrderParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatReceipt:
            return WeChatReceiptParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        default:
            return TransactionParser.parseCore(lines: lines, captureDate: captureDate, calendar: calendar)
        }
    }

    /// 识别为统一 TransactionDraft（金额有效即直接入账，无需用户逐笔确认）。
    static func recognize(
        lines: [OCRLine],
        imageData: Data? = nil,
        captureDate: Date = Date(),
        calendar: Calendar = Calendar.current
    ) -> ScreenshotRecognitionResult {
        let kind = detectPageKind(lines: lines)
        let parsed: ParsedTransaction
        switch kind {
        case .taobaoFlashOrder:
            parsed = TaobaoFlashOrderParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        case .weChatReceipt:
            parsed = WeChatReceiptParser.parse(lines: lines, captureDate: captureDate, calendar: calendar)
        default:
            parsed = TransactionParser.parseCore(lines: lines, captureDate: captureDate, calendar: calendar)
        }
        let draft = draft(from: parsed, pageKind: kind, imageHash: imageData.flatMap { ScreenshotProcessor.sha256Hex(of: $0) })
        return ScreenshotRecognitionResult(pageKind: kind, parsed: parsed, draft: draft)
    }

    /// 真实图片 → 识别 → 统一持久化服务。
    @discardableResult
    static func recognizeAndSave(
        imageData: Data,
        now: Date = Date(),
        context: ModelContext
    ) async throws -> (result: ScreenshotRecognitionResult, outcome: ImportOutcome) {
        let lines = try await OCRService.recognize(imageData: imageData)
        let result = recognize(lines: lines, imageData: imageData, captureDate: now)
        let outcomes = try TransactionIngestionService.ingest([result.draft], now: now, context: context)
        return (result, outcomes.first ?? .ignored("未生成账单"))
    }

    /// ParsedTransaction → 统一 TransactionDraft：方向识别与商户/分类判断完全解耦。
    static func draft(
        from parsed: ParsedTransaction,
        pageKind: ScreenshotPageKind,
        imageHash: String? = nil
    ) -> TransactionDraft {
        let amount: Decimal? = {
            guard let value = parsed.amount, parsed.amountScore >= 0.45, value > 0 else { return nil }
            return FinanceCalculationService.roundCurrency(value)
        }()
        let type: TransactionType = parsed.direction == .unknown ? .unknown : parsed.type
        let merchant: String
        let categoryHint: String?
        let sourceLabel: String?
        switch pageKind {
        case .taobaoFlashOrder:
            merchant = parsed.merchant ?? "未知商户"
            categoryHint = "餐饮美食"
            sourceLabel = "淘宝闪购截图"
        case .weChatReceipt:
            // 对方未知时不编造姓名，仅显示「微信收款」；分类为资金往来（收入）
            merchant = parsed.merchant ?? "微信收款"
            categoryHint = "资金往来"
            sourceLabel = "微信收款截图"
        default:
            merchant = parsed.merchant ?? parsed.platform ?? "未知商户"
            categoryHint = nil
            sourceLabel = nil
        }
        return TransactionDraft(
            amount: amount,
            type: type,
            merchant: merchant,
            categoryHint: categoryHint,
            transactionDate: parsed.transactionDate ?? Date(),
            paymentMethod: parsed.paymentMethod,
            platform: parsed.platform,
            remark: parsed.remark,
            originalDescription: parsed.remark ?? parsed.product,
            transactionIdentifier: parsed.transactionIdentifier,
            imageHash: imageHash,
            sourceKind: .screenshot,
            recognitionConfidence: parsed.overallConfidence,
            ocrSummary: String(parsed.recognizedText.prefix(600)),
            includeInIncomeExpense: true,
            includeInBudget: type == .income ? false : true,
            sourceLabel: sourceLabel
        )
    }
}
