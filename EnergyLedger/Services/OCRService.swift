import Foundation
import Vision
import UIKit

struct OCRLine: Sendable {
    let text: String
    let confidence: Float
    /// Vision 归一化坐标（左下角为原点）
    let boundingBox: CGRect

    var fontSizeProxy: CGFloat { boundingBox.height }
}

/// 本地 Vision OCR。不使用网络服务，不上传截图。
enum OCRService {
    static func recognize(imageData: Data) async throws -> [OCRLine] {
        guard let cgImage = ScreenshotProcessor.normalizedCGImage(from: imageData) else {
            throw LedgerError.invalidImage
        }
        return try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest { request, error in
                if let error {
                    continuation.resume(throwing: LedgerError.ocrFailed(error.localizedDescription))
                    return
                }
                let observations = (request.results ?? []).compactMap { $0 as? VNRecognizedTextObservation }
                let lines: [OCRLine] = observations.compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return OCRLine(text: text, confidence: candidate.confidence, boundingBox: observation.boundingBox)
                }
                continuation.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.minimumTextHeight = 0.014
            request.recognitionLanguages = preferredLanguages()
            if #available(iOS 18.0, *) {
                request.automaticallyDetectsLanguage = true
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: LedgerError.ocrFailed(error.localizedDescription))
                }
            }
        }
    }

    /// 优先使用系统支持的中英文；自动检测语言在 iOS 18+ 打开。
    private static func preferredLanguages() -> [String] {
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = (try? probe.supportedRecognitionLanguages()) ?? ["zh-Hans", "en-US"]
        let desired = ["zh-Hans", "en-US", "zh-Hant"]
        let matched = desired.filter { supported.contains($0) }
        return matched.isEmpty ? supported : matched
    }
}
