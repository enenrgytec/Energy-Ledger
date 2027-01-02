import XCTest
import SwiftData
@testable import EnergyLedger

/// 真实 Vision OCR 集成测试。
/// 从 Tests/Fixtures/manifest.json 读取脱敏截图清单；若未提供真实截图则跳过（不用模拟结果冒充通过）。
/// 清单格式（除 file 外均可选）：
/// [
///   {
///     "file": "wechat_success.png",
///     "expectedStatus": "posted",
///     "expectedAmount": "18.50",
///     "expectedType": "expense",
///     "expectedMerchantContains": "便利店",
///     "expectedAutoPostable": true,
///     "expectedCategory": "餐饮美食"
///   }
/// ]
/// 每张截图都会真实走完「Vision OCR → TransactionParser → TransactionService.process → SwiftData」整条链路，
/// 并直接断言数据库里的最终账单，而不是只断言解析器的中间结果。
final class OCRIntegrationTests: XCTestCase {
    private struct Fixture: Decodable {
        let file: String
        let expectedStatus: String?
        let expectedAmount: String?
        let expectedType: String?
        let expectedDirection: String?
        let expectedMerchantContains: String?
        let expectedMerchantContainsAll: [String]?
        let expectedMerchantExcludes: [String]?
        let expectedAutoPostable: Bool?
        let expectedCategory: String?
        let expectedRemark: String?
        let expectedPaymentMethodContains: [String]?
        /// "yyyy-MM-dd HH:mm"（按运行环境本地日历断言）
        let expectedDateComponents: String?
        let expectedNilDate: Bool?
        let expectedSource: String?
        let expectedIncludeInBudget: Bool?
        let note: String?
    }

    private func fixtures() throws -> [(Fixture, Data)] {
        let bundleURL = Bundle(for: OCRIntegrationTests.self).resourceURL?
            .appendingPathComponent("Fixtures/manifest.json")
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/manifest.json")
        let manifestURL = [bundleURL, sourceURL].compactMap { $0 }.first { url in
            FileManager.default.fileExists(atPath: url.path)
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
            let dump = "OCR: \(parsed.recognizedText.replacingOccurrences(of: "\n", with: " | "))"

            if let expectedStatus = fixture.expectedStatus {
                XCTAssertEqual(parsed.status.rawValue, expectedStatus, "\(fixture.file) 状态不符；\(dump)")
            }
            if let expectedAmount = fixture.expectedAmount {
                XCTAssertEqual(parsed.amount, Decimal(string: expectedAmount), "\(fixture.file) 金额不符；\(dump)")
            }
            if let expectedType = fixture.expectedType {
                XCTAssertEqual(parsed.type.rawValue, expectedType, "\(fixture.file) 类型不符；\(dump)")
            }
            if let expectedDirection = fixture.expectedDirection {
                XCTAssertEqual(parsed.direction.rawValue, expectedDirection, "\(fixture.file) 方向不符；\(dump)")
            }
            if let keyword = fixture.expectedMerchantContains {
                XCTAssertTrue(
                    (parsed.merchant ?? "").uppercased().contains(keyword.uppercased()),
                    "\(fixture.file) 商户不含 \(keyword)；实际 \(parsed.merchant ?? "nil")；\(dump)"
                )
            }
            for keyword in fixture.expectedMerchantContainsAll ?? [] {
                XCTAssertTrue(
                    (parsed.merchant ?? "").contains(keyword),
                    "\(fixture.file) 商户缺少 \(keyword)；实际 \(parsed.merchant ?? "nil")；\(dump)"
                )
            }
            for forbidden in fixture.expectedMerchantExcludes ?? [] {
                XCTAssertFalse(
                    (parsed.merchant ?? "").contains(forbidden),
                    "\(fixture.file) 商户误包含状态/噪声词 \(forbidden)；实际 \(parsed.merchant ?? "nil")；\(dump)"
                )
            }
            if let expectedAutoPostable = fixture.expectedAutoPostable {
                XCTAssertEqual(parsed.autoPostable, expectedAutoPostable, "\(fixture.file) 自动入账判定不符；阻断: \(parsed.blockingReasons)；\(dump)")
            }
            if let expectedRemark = fixture.expectedRemark {
                XCTAssertEqual(parsed.remark ?? "", expectedRemark, "\(fixture.file) 备注不符；\(dump)")
            }
            for keyword in fixture.expectedPaymentMethodContains ?? [] {
                XCTAssertTrue(
                    (parsed.paymentMethod ?? "").contains(keyword),
                    "\(fixture.file) 支付方式不含 \(keyword)；实际 \(parsed.paymentMethod ?? "nil")；\(dump)"
                )
            }
            if let expectedDate = fixture.expectedDateComponents {
                guard let date = parsed.transactionDate else {
                    XCTFail("\(fixture.file) 未识别到交易时间；期望 \(expectedDate)；\(dump)")
                    continue
                }
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let actual = String(format: "%04d-%02d-%02d %02d:%02d",
                                    comps.year ?? 0, comps.month ?? 0, comps.day ?? 0, comps.hour ?? 0, comps.minute ?? 0)
                XCTAssertEqual(actual, expectedDate, "\(fixture.file) 交易时间不符；\(dump)")
            }
            if fixture.expectedNilDate == true {
                XCTAssertNil(parsed.transactionDate, "\(fixture.file) 不应把预计送达/状态栏时间当作交易时间；\(dump)")
            }

            // 整链路：解析结果直接进入同一套自动入账逻辑（金额有效 → 立即保存，无核实门槛）
            let container = try TestFixtures.makeContainer()
            let context = ModelContext(container)
            CategoryRepository.ensureDefaults(in: context)
            let outcome = try TransactionService.process(lines: lines, now: Date(), context: context)
            if fixture.expectedAutoPostable == true {
                guard case .posted(let tx) = outcome else {
                    XCTFail("\(fixture.file) 识别到有效金额必须直接入账，实际：\(outcome.summary)；\(dump)")
                    continue
                }
                XCTAssertEqual(tx.verificationStatus, .confirmed, "\(fixture.file) 自动入账不得进入待核实；\(dump)")
                XCTAssertEqual(tx.status, tx.type == .refund ? .refunded : .posted, "\(fixture.file) 账单状态异常")
                XCTAssertTrue(tx.hasAmount, "\(fixture.file) 有效金额账单 hasAmount 必须为 true")
                if let amount = fixture.expectedAmount {
                    XCTAssertEqual(tx.amount, Decimal(string: amount), "\(fixture.file) 入库金额不符；\(dump)")
                }
                if let keyword = fixture.expectedMerchantContains {
                    XCTAssertTrue(tx.merchant.uppercased().contains(keyword.uppercased()),
                                  "\(fixture.file) 入库商户 \(tx.merchant) 不含 \(keyword)；\(dump)")
                }
                for forbidden in fixture.expectedMerchantExcludes ?? [] {
                    XCTAssertFalse(tx.merchant.contains(forbidden), "\(fixture.file) 入库商户误含 \(forbidden)：\(tx.merchant)")
                }
                if let expectedCategory = fixture.expectedCategory {
                    let categories = CategoryRepository.fetchAll(in: context)
                    XCTAssertEqual(categories.first { $0.id == tx.categoryID }?.name, expectedCategory,
                                   "\(fixture.file) 入库分类不符；实际 \(categories.first { $0.id == tx.categoryID }?.name ?? "nil")；\(dump)")
                }
                if let expectedSource = fixture.expectedSource {
                    XCTAssertEqual(tx.source, expectedSource, "\(fixture.file) 入库来源不符；\(dump)")
                }
                if let expectedIncludeInBudget = fixture.expectedIncludeInBudget {
                    XCTAssertEqual(tx.includeInBudget, expectedIncludeInBudget, "\(fixture.file) includeInBudget 不符；\(dump)")
                }
                let stored = TransactionRepository.fetchAll(in: context)
                XCTAssertEqual(stored.count, 1, "\(fixture.file) 数据库应恰好保存 1 笔账单")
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

    func testAllFixtureScreenshotsAreNormalizable() throws {
        let cases = try fixtures()
        for (fixture, data) in cases {
            XCTAssertNotNil(ScreenshotProcessor.normalizedCGImage(from: data), "\(fixture.file) 无法解码为 CGImage")
            XCTAssertNotNil(ScreenshotProcessor.sha256Hex(of: data), "\(fixture.file) 无法计算哈希")
        }
    }
}
