# Energy 记账（Energy Ledger）

> 「让每一笔消费，都自动留下记录。」

iPhone 本地优先智能记账应用。核心链路：**双击 iPhone 背板 → iOS 快捷指令截屏 → App Intent → 本地 Vision OCR → 自动分类 / 去重 → 自动入账**，无需打开 App、无需填写表单、无需确认正常识别结果。

## 交付内容

| 类别 | 路径 | 说明 |
|---|---|---|
| Xcode 工程 | `EnergyLedger.xcodeproj` | 含 App + Unit Test 两个 Target、共享 Scheme |
| 应用源码 | `EnergyLedger/` | SwiftUI + SwiftData + Vision + App Intents + CryptoKit |
| 单元测试 | `Tests/EnergyLedgerTests/` | 解析 / 分类 / 去重 / 置信度 / 退款 / 统计 / OCR 集成 |
| 快捷指令方案 | `Shortcuts/ShortcutConfiguration.json` | 动作序列与背板绑定参考 |
| 测试夹具 | `Tests/Fixtures/` | 真实 Vision OCR 可读取的合成英文图 + 清单模板 |
| 工程脚本 | `Tools/` | 生成 pbxproj、资源、OCR 夹具，静态验收与反面开关自检，`build_ipa.sh` macOS 一键打包 |
| 文档 | `Docs/` | 安装配置、背板教程、IPA 打包说明、架构整改报告、测试报告、iOS 系统限制说明 |
| CI 打包 | `.github/workflows/build-ipa.yml` | macOS runner 云端签名构建并产出 IPA 制品 |

## 编译与运行

1. 在 **macOS + Xcode 15.0+**（推荐 Xcode 16+ / iOS 26 SDK 以获得 Liquid Glass）打开 `EnergyLedger.xcodeproj`。
2. 选择 Target `EnergyLedger` → Signing & Capabilities → 选择你的 Development Team；**无需启用 App Groups**（`EnergyLedger.entitlements` 为空，支持免费 Apple ID 签名）。
3. 连接真实 iPhone（iOS 17.0+），选择设备后 `⌘R` 运行；如需分发，选择 `Any iOS Device` 后 Archive。
4. 首次启动会自动写入 19 个默认分类。
5. 按 `Docs/快捷指令与背板双击配置教程.md` 创建快捷指令并绑定「轻点背面 → 轻点两下」。

### 命令行打包 IPA（仅 macOS）

```bash
TEAM_ID=你的10位TeamID bash Tools/build_ipa.sh
```

产出 `build/ipa/EnergyLedger.ipa` 与 `build/ipa_build_report.txt`（11 项产物级 PASS/FAIL 校验）。完整前置条件、Ad Hoc / Development / App Store / 手动签名与真机安装见 `Docs/IPA打包说明.md`。**Windows 无法本地生成真实可安装 IPA**，不会用伪装 zip 冒充；但**没有 Mac 也能打包**——用 GitHub Actions 云端 macOS runner + `Tools/make_signing_cert.sh` 在 Windows 生成签名证书，全链路见 `Docs/GitHub自动打包操作清单.md` 与 `Tools/github_ipa_pipeline.py`。

## 当前交付状态（诚实说明）

本次开发在 **Windows 沙箱** 完成，本机没有 Xcode / Swift 编译器 / iPhone 真机。因此：

- ✅ 完整 Xcode 工程与全部 Swift 源码已交付；静态验收 `22/22 PASS`，反面开关 `9/9` 可证伪；GitHub Actions 云端真编译 **BUILD SUCCEEDED**，产出 `build/EnergyLedger-unsigned.ipa`（未签名）。
- ⏳ **Xcode 编译、XCTest 运行、真机背板双击端到端测试尚未执行**，必须在 macOS + 真机上完成（见 `Docs/测试报告.md` 的待执行清单）。
- ⚠️ 未签名 `.shortcut` 无法在 iOS 15+ 导入，故不提供伪造的快捷指令文件；提供精确搭建步骤与动作清单。

## 核心设计约束

- 仅使用公开 API；**不监听背板手势**，背板双击完全由系统「辅助功能 → 触控 → 轻点背面」触发快捷指令。
- `openAppWhenRun = false`；App Intent 编入主 App Target，与主 App 共用 `PersistenceController.shared` 单例及默认沙盒数据库，**不依赖 App Groups**。详见 `Docs/架构整改报告.md`。
- 金额全程 `Decimal`，禁止 `Double` 参与货币计算。
- 本地 Vision OCR（`.accurate`，中英文），逐字段评分与硬门槛；**禁止把 OCR 平均置信度当最终正确率**。
- 绝不猜测金额；异常 / 退款 / 失败页进入加密待处理队列，绝不创建错误账单。
- 组合去重：交易单号 > 截图 SHA-256 > 短时窗口内同金额同商户同平台同类型。
- 退款从支出中扣减、不计入收入，避免重复计算。
- 默认不联网、不上传截图；成功入账后不保留原图；待处理截图 AES-256-GCM 加密；支持 Face ID 应用锁。
