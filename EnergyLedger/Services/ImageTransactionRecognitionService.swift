import Foundation
import SwiftData

/// 照片 / 相册 / 拍照截图识别：Apple Vision OCR → 统一解析 → TransactionDraft → 统一入账。
/// 所有识别与图片哈希都在本机完成，不上传服务器，也不长期保存原图。
enum ImageTransactionRecognitionService {
    /// 识别单张图片为统一草稿；有效金额才写入 amount，否则保持 nil 不伪造。
    static func recognize(imageData: Data, now: Date = Date()) async throws -> TransactionDraft {
        let lines = try await OCRService.recognize(imageData: imageData)
        return recognize(lines: lines, imageData: imageData, now: now)
    }

    /// 复用已完成的 OCR 文本行（照片导入流程先做一次 OCR 用于自动识别图片类型，避免重复识别）。
    static func recognize(lines: [OCRLine], imageData: Data, now: Date = Date()) -> TransactionDraft {
        let parsed = TransactionParser.parse(lines: lines, captureDate: now, calendar: .current)
        let hash = ScreenshotProcessor.sha256Hex(of: imageData)
        let amount: Decimal? = {
            guard let value = parsed.amount, parsed.amountScore >= 0.45, value > 0 else { return nil }
            return value
        }()
        let type: TransactionType = parsed.direction == .unknown ? .unknown : parsed.type
        let merchant = parsed.merchant ?? parsed.platform ?? "未知商户"
        return TransactionDraft(
            amount: amount,
            type: type,
            merchant: merchant,
            categoryHint: nil,
            transactionDate: parsed.transactionDate ?? now,
            paymentMethod: parsed.paymentMethod,
            platform: parsed.platform,
            remark: parsed.remark,
            originalDescription: parsed.remark ?? parsed.product,
            transactionIdentifier: parsed.transactionIdentifier,
            imageHash: hash,
            sourceKind: .photo,
            recognitionConfidence: parsed.overallConfidence,
            ocrSummary: String(parsed.recognizedText.prefix(600))
        )
    }

    /// 识别并直接入账：只要识别到有效金额即保存（重复图片按「图片哈希 + 交易信息」跳过）。
    static func recognizeAndSave(imageData: Data, now: Date = Date(), context: ModelContext) async throws -> (draft: TransactionDraft, outcome: ImportOutcome) {
        let lines = try await OCRService.recognize(imageData: imageData)
        return try recognizeAndSave(lines: lines, imageData: imageData, now: now, context: context)
    }

    static func recognizeAndSave(
        lines: [OCRLine],
        imageData: Data,
        now: Date = Date(),
        context: ModelContext
    ) throws -> (draft: TransactionDraft, outcome: ImportOutcome) {
        let draft = recognize(lines: lines, imageData: imageData, now: now)
        let outcomes = try TransactionIngestionService.ingest([draft], now: now, context: context)
        let outcome = outcomes.first ?? .ignored("未生成账单")
        return (draft, outcome)
    }
}
