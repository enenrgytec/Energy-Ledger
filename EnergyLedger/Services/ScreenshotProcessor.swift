import Foundation
import CoreGraphics
import CoreImage
import CryptoKit
import UIKit

enum LedgerError: LocalizedError {
    case invalidImage
    case ocrFailed(String)
    case noAmount
    case duplicateDetected
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage: return "无法读取图片数据"
        case .ocrFailed(let message): return "本地 OCR 失败: \(message)"
        case .noAmount: return "未识别到可信金额"
        case .duplicateDetected: return "该交易已入账"
        case .storageFailed(let message): return "保存失败: \(message)"
        }
    }
}

/// 图片归一化、方向校正与截图哈希。仅使用系统公开框架。
enum ScreenshotProcessor {
    /// 将任意方向 / Retina 截图归一化为朝上的 CGImage，供 Vision 使用。
    static func normalizedCGImage(from data: Data) -> CGImage? {
        guard let uiImage = UIImage(data: data) else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: uiImage.size, format: format)
        let normalized = renderer.image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: uiImage.size))
        }
        return normalized.cgImage
    }

    static func normalizedPNGData(from data: Data) -> Data? {
        guard let uiImage = UIImage(data: data) else { return nil }
        return uiImage.pngData()
    }

    /// 归一化后截图的 SHA-256，用于重复截图检测；不保存原图。
    static func sha256Hex(of data: Data) -> String? {
        guard let image = normalizedCGImage(from: data) else { return nil }
        let ciImage = CIImage(cgImage: image)
        let context = CIContext()
        guard let png = context.pngRepresentation(of: ciImage, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) else {
            return nil
        }
        return SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
    }

    /// 将解密后的截图转为 UIImage，仅用于待处理队列的人工核对展示。
    static func previewImage(from data: Data) -> UIImage? {
        UIImage(data: data)
    }
}
