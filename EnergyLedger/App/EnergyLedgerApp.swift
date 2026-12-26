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
        if ProcessInfo.processInfo.environment["ENERGYLEDGER_UITEST_SEED_CAMPUS"] == "1" {
            Self.seedCampusCardForUITest(container: container)
        }
    }

    /// 仅 UI 自动化测试（模拟器）使用：把 Documents/campus_card_7.png（真实校园卡流水截图）走与相册导入
    /// 完全相同的「Vision OCR → 校园卡逐笔解析 → 批量入账」链路写入数据库，用于在真实界面上验证
    /// 账单页显示、首页柱顶金额与统计详情汇总。正常启动不会执行。
    /// 环境变量 ENERGYLEDGER_UITEST_SEED_RESET=1 会先清空已有账单（保持分类），让统计界面只包含这 7 笔真实校园卡账单。
    private static func seedCampusCardForUITest(container: ModelContainer) {
        Task { @MainActor in
            let context = container.mainContext
            if ProcessInfo.processInfo.environment["ENERGYLEDGER_UITEST_SEED_RESET"] == "1" {
                try? context.delete(model: Transaction.self)
                try? context.save()
                NotificationCenter.postLedgerDidChange()
            }
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let url = docs.appendingPathComponent("campus_card_7.png")
            guard let data = try? Data(contentsOf: url),
                  let lines = try? await OCRService.recognize(imageData: data),
                  let result = try? CampusCardOCRService.recognize(lines: lines, now: Date(), calendar: .current) else { return }
            let hash = ScreenshotProcessor.sha256Hex(of: data) ?? "uitest-campus-card"
            _ = try? TransactionIngestionService.ingest(result.drafts(imageHash: hash), now: Date(), checkBudgetAlerts: false, context: context)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(container)
    }
}
