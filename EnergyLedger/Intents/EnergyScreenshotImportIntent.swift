import Foundation
import AppIntents
import SwiftData

/// 由 iOS 快捷指令「截屏」动作传入图片，在后台执行本地 OCR 并自动入账；
/// 正常情况下不打开 App 界面、不弹确认窗口。
struct EnergyScreenshotImportIntent: AppIntent {
    static let title: LocalizedStringResource = "Energy 记账 · 识别付款截图"
    static let description = IntentDescription("接收快捷指令截取的付款截图，本地 OCR 识别后自动记账。异常截图进入待处理队列。")
    /// iOS 17+ 后台运行方式；在 iOS 26 SDK 中该属性被标记为废弃，但仍是支持 iOS 17 的兼容写法。
    static let openAppWhenRun = false
    static let isDiscoverable = true

    @Parameter(title: "付款截图", description: "由快捷指令的“截屏”动作输出传入")
    var screenshot: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("用 \(.applicationName) 识别 \(\.$screenshot)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let file = screenshot else {
            return .result(dialog: IntentDialog("未收到截图，请在快捷指令中将“截屏”输出传入本操作。"))
        }
        let data = file.data
        guard !data.isEmpty else {
            return .result(dialog: IntentDialog("截图数据为空，未记账。"))
        }

        let container: ModelContainer
        do {
            container = try PersistenceController.makeContainer()
        } catch {
            return .result(dialog: IntentDialog("数据库不可用，截图已放弃，未产生错误账单。"))
        }

        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)

        do {
            let outcome = try await TransactionService.process(imageData: data, context: context)
            return .result(dialog: IntentDialog(outcome.summary))
        } catch {
            return .result(dialog: IntentDialog("识别失败，未自动入账：\(error.localizedDescription)"))
        }
    }
}
