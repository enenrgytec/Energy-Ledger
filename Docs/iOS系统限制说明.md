# iOS 系统限制与不可声称能力说明

本文件逐条列出依赖系统能力但无法由第三方 App 单方面保证的部分。工程内**没有用假按钮或模拟效果冒充**这些能力。

| # | 系统能力 | 真实限制 | 本工程处理方式 |
|---|---|---|---|
| 1 | 背板双击触发 | App 不能监听 iPhone 背板动作；必须由用户在「设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下」绑定快捷指令 | 仅通过 `EnergyAppShortcuts` 暴露动作，由系统桥接；App 内提供一步步引导 |
| 2 | 快捷指令文件分发 | iOS 15+ 不接受未签名 `.shortcut` 导入；签名需 macOS `shortcuts sign -m people` | 不提供未签名 `.shortcut`；提供精确动作清单与真机搭建教程 |
| 3 | 快捷指令安装状态查询 | 系统未向第三方 App 开放「某快捷指令是否已安装」的查询 API | 设置页仅依据用户确认 + 真实 OCR 测试结果显示「已连接」，不伪造成功状态 |
| 4 | 「截屏」动作到 App Intent 的图片传递 | 需在真实 iPhone + 目标 iOS 版本实测；部分系统版本可能对后台运行、屏幕录制保护页或锁屏状态施加确认/限制 | `EnergyScreenshotImportIntent` 用 `IntentFile` 接收；`openAppWhenRun = false`；无法无交互完成时如实记录并给出兼容方案 |
| 5 | 后台执行 | App Intents 运行在宿主 App 进程中；系统可能因后台预算、低电量、设备锁屏而延迟或终止，不保证所有场景无条件后台运行 | 使用 App Group 共享容器、轻量同步处理；不做「无条件后台」承诺 |
| 6 | 微信 / 支付宝支付页保护 | 部分支付页面可能禁止截屏，或截图内容被系统遮挡 / 模糊 | 本地 OCR 识别不到金额与状态时自动进入待处理队列，不猜测金额 |
| 7 | iOS 26 原生 Liquid Glass | `.glassEffect` 仅在 Xcode 26 / iOS 26 SDK 可用 | `GlassSurface` 用 `#if compiler(>=6.2)` + `#available(iOS 26.0, *)` 启用原生能力；iOS 17–25 用 SwiftUI Material + 细描边兼容，无第三方依赖 |
| 8 | `VNRecognizeTextRequest.automaticallyDetectsLanguage` | 仅 iOS 18.0+ | 用 `#available(iOS 18.0, *)` 门控；iOS 17 固定按 `["zh-Hans", "en-US"]` 本地识别 |
| 9 | `AppIntent.supportedModes` | 仅 iOS 26.0+ | 为保证 iOS 17 编译兼容，采用 `openAppWhenRun = false`（在 iOS 26 SDK 中有废弃警告但功能有效） |
| 10 | Face ID | 需在 Info.plist 提供 `NSFaceIDUsageDescription`；用户拒绝或生物识别不可用时回退设备密码 | 使用 `LAContext.evaluatePolicy(.deviceOwnerAuthentication)`；应用锁开关存于 Keychain |
| 11 | iCloud 同步 | 默认完全本地，不自动启用 CloudKit | `ModelConfiguration.cloudKitDatabase = .none`；未来若加入同步须显式征得用户同意 |
| 12 | App Groups 与免费 Apple ID 签名 | `group.com.energyledger.app` 属付费 Apple Developer Program 专属能力；爱思「Apple ID 签名」等 7 天免费签不含该 entitlement，且 `GetAppToken err:hsc=400 ec=-80046` 还可能来自旧版爱思客户端 | `PersistenceController` 在 App Group 不可用时降级到本地容器以免启动闪退，并在设置页明示自动记账不可用；要跑通核心链路必须升级爱思 v9+ 并使用含 App Groups 的付费开发者 `.p12` + `.mobileprovision` |

## 兼容方案（若实测发现系统要求确认）

1. **将快捷指令放到主屏幕 / 锁屏小组件**：虽然双击背板仍可能弹系统确认，但一步点击可完成。
2. **使用「操作按钮」（iPhone 15 Pro+）或「辅助功能快捷键」**触发同一条快捷指令，绕开背板双击的系统确认。
3. **自动化触发**：在「快捷指令 → 自动化」中配置特定 App 打开时运行（仍受系统后台与确认策略约束）。
4. **手动测试入口**：App「设置 → 自动记账设置 → 测试自动记账」可选择截图真实执行一次完整识别链路，用于定位是截图传递、OCR 还是数据库环节的问题。

所有实测结论请填入 `Docs/测试报告.md` 的真机测试表，不得用模拟器结果替代。
