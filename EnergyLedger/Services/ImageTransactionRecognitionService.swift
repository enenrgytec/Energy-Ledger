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
    /// 2.8：统一走 ScreenshotRecognitionService 页面分流，淘宝闪购与微信收款使用专用解析器输出 TransactionDraft。
    static func recognize(lines: [OCRLine], imageData: Data, now: Date = Date()) -> TransactionDraft {
        let result = ScreenshotRecognitionService.recognize(
            lines: lines,
            imageData: imageData,
            captureDate: now,
            calendar: .current
        )
        var draft = result.draft
        // 照片/相册入口沿用照片记账来源，专用解析得到的商户、金额、方向、分类提示与来源标签完整保留
        draft.sourceKind = .photo
        return draft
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
