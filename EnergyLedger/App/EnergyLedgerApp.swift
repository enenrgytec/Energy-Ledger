import SwiftUI
import SwiftData

@main
struct EnergyLedgerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: ModelContainer

    init() {
        container = PersistenceController.shared
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        let env = ProcessInfo.processInfo.environment
        if env["ENERGYLEDGER_UITEST_SEED_CAMPUS"] == "1" || env["ENERGYLEDGER_UITEST_SEED_V28"] == "1"
            || env["ENERGYLEDGER_UITEST_SEED_V29"] == "1" {
            Self.seedUITest(
                container: container,
                reset: env["ENERGYLEDGER_UITEST_SEED_RESET"] == "1",
                campus: env["ENERGYLEDGER_UITEST_SEED_CAMPUS"] == "1",
                v28: env["ENERGYLEDGER_UITEST_SEED_V28"] == "1",
                v29: env["ENERGYLEDGER_UITEST_SEED_V29"] == "1"
            )
        }
    }

    /// 仅 UI 自动化测试（模拟器）使用：从 Documents 读取真实截图并走与相册/快捷指令完全相同的
    /// 「Apple Vision OCR → 专用解析器 → 统一入账」链路写入数据库，用于真实界面验证。正常启动不会执行。
    /// - ENERGYLEDGER_UITEST_SEED_RESET=1：先清空已有账单（保持分类）。
    /// - ENERGYLEDGER_UITEST_SEED_CAMPUS=1：校园卡流水真实截图 campus_card_7.png（7 笔支出）。
    /// - ENERGYLEDGER_UITEST_SEED_V28=1：淘宝闪购真实截图 taobao_flash_order.png + 微信收款真实截图 wechat_receipt.png。
    /// - ENERGYLEDGER_UITEST_SEED_V29=1：Documents/v29_fixtures 下微信红包详情与 ¥520 转账收款两张真实截图。
    private static func seedUITest(
        container: ModelContainer,
        reset: Bool,
        campus: Bool,
        v28: Bool,
        v29: Bool
    ) {
        Task { @MainActor in
            let context = container.mainContext
            if reset {
                try? context.delete(model: Transaction.self)
                try? context.save()
                NotificationCenter.postLedgerDidChange()
            }
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }

            if campus {
                let url = docs.appendingPathComponent("campus_card_7.png")
                guard let data = try? Data(contentsOf: url),
                      let lines = try? await OCRService.recognize(imageData: data),
                      let result = try? CampusCardOCRService.recognize(lines: lines, now: Date(), calendar: .current) else { return }
                let hash = ScreenshotProcessor.sha256Hex(of: data) ?? "uitest-campus-card"
                _ = try? TransactionIngestionService.ingest(result.drafts(imageHash: hash), now: Date(), checkBudgetAlerts: false, context: context)
            }

            if v28 {
                let now = Date()
                for file in ["taobao_flash_order.png", "wechat_receipt.png"] {
                    let url = docs.appendingPathComponent(file)
                    guard let data = try? Data(contentsOf: url),
                          let lines = try? await OCRService.recognize(imageData: data) else { continue }
                    let result = ScreenshotRecognitionService.recognize(
                        lines: lines, imageData: data, captureDate: now, calendar: .current
                    )
                    _ = try? TransactionIngestionService.ingest([result.draft], now: now, checkBudgetAlerts: false, context: context)
                }
            }

            if v29 {
                let folder = docs.appendingPathComponent("v29_fixtures", isDirectory: true)
                for file in ["wechat_red_packet.png", "wechat_transfer_520.png"] {
                    let url = folder.appendingPathComponent(file)
                    guard let data = try? Data(contentsOf: url),
                          let lines = try? await OCRService.recognize(imageData: data) else { continue }
                    let result = ScreenshotRecognitionService.recognize(
                        lines: lines, imageData: data, captureDate: Date(), calendar: .current
                    )
                    _ = try? TransactionIngestionService.ingest([result.draft], now: Date(), checkBudgetAlerts: false, context: context)
                }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
