import XCTest
import SwiftData
@testable import EnergyLedger

/// 真实 Vision OCR 集成测试。
/// 从 Tests/Fixtures/manifest.json 读取脱敏截图清单；若未提供真实截图则跳过（不用模拟结果冒充通过）。
/// 清单格式：
/// [
///   {
///     "file": "wechat_success.png",
///     "expectedStatus": "posted",
///     "expectedAmount": "18.50",
///     "expectedType": "expense",
///     "expectedMerchantContains": "便利店",
///     "expectedAutoPostable": true
///   }
/// ]
final class OCRIntegrationTests: XCTestCase {
    private struct Fixture: Decodable {
        let file: String
        let expectedStatus: String?
        let expectedAmount: String?
        let expectedType: String?
        let expectedMerchantContains: String?
        let expectedAutoPostable: Bool?
    }

    private func fixtures() throws -> [(Fixture, Data)] {
        let bundleURL = Bundle(for: OCRIntegrationTests.self).resourceURL?
            .appendingPathComponent("Fixtures/manifest.json")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/manifest.json")
        let manifestURL = [bundleURL, sourceURL].first { url in
            guard let url else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
        guard let manifestURL else {
            throw XCTSkip("未提供 Tests/Fixtures/manifest.json：请将脱敏真实截图与期望值放入 Fixtures/ 后再运行 OCR 集成测试")
        }
        let list = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: manifestURL))
        let dir = manifestURL.deletingLastPathComponent()
        return try list.map { fixture in
            let url = dir.appendingPathComponent(fixture.file)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw XCTSkip("缺少测试截图 \(fixture.file)")
            }
            return (fixture, try Data(contentsOf: url))
        }
    }

    func testRealVisionOCRAgainstManifest() async throws {
        let cases = try fixtures()
        XCTAssertFalse(cases.isEmpty, "清单为空")
        for (fixture, data) in cases {
            let lines = try await OCRService.recognize(imageData: data)
            XCTAssertFalse(lines.isEmpty, "\(fixture.file) OCR 无输出")
            let parsed = TransactionParser.parse(lines: lines)
            if let expectedStatus = fixture.expectedStatus {
                XCTAssertEqual(parsed.status.rawValue, expectedStatus, "\(fixture.file) 状态不符；OCR: \(parsed.recognizedText)")
            }
            if let expectedAmount = fixture.expectedAmount {
                XCTAssertEqual(parsed.amount, Decimal(string: expectedAmount), "\(fixture.file) 金额不符；OCR: \(parsed.recognizedText)")
            }
            if let expectedType = fixture.expectedType {
                XCTAssertEqual(parsed.type.rawValue, expectedType, "\(fixture.file) 类型不符")
            }
            if let keyword = fixture.expectedMerchantContains {
                XCTAssertTrue((parsed.merchant ?? "").contains(keyword), "\(fixture.file) 商户不含 \(keyword)；实际 \(parsed.merchant ?? "nil")")
            }
            if let expectedAutoPostable = fixture.expectedAutoPostable {
                XCTAssertEqual(parsed.autoPostable, expectedAutoPostable, "\(fixture.file) 自动入账判定不符；阻断: \(parsed.blockingReasons)")
            }
        }
    }

    func testScreenshotNormalizationAndHash() throws {
        let cases = try fixtures()
        guard let (_, data) = cases.first else { return }
        XCTAssertNotNil(ScreenshotProcessor.normalizedCGImage(from: data))
        XCTAssertNotNil(ScreenshotProcessor.sha256Hex(of: data))
        XCTAssertNotNil(ScreenshotProcessor.normalizedPNGData(from: data))
    }
}
