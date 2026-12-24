import Foundation
import AppIntents

/// 向「快捷指令」App 暴露 Energy 记账动作。
/// 背板双击需要用户在「设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下」中选择
/// 名为「Energy 记账 - 双击背板自动记账」的快捷指令（App 不监听背板手势）。
struct EnergyAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: EnergyScreenshotImportIntent(),
            phrases: [
                "用 \(.applicationName) 识别截图",
                "用 \(.applicationName) 自动记账"
            ],
            shortTitle: "识别付款截图",
            systemImageName: "doc.text.viewfinder"
        )
    }
}
