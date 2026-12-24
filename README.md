# Energy 记账（Energy Ledger）

> 「让每一笔消费，都自动留下记录。」

iPhone 本地优先智能记账应用。核心链路：**双击 iPhone 背板 → iOS 快捷指令截屏 → App Intent → 本地 Vision OCR → 自动分类 / 去重 → 自动入账**，无需打开 App、无需填写表单、无需确认正常识别结果。

## 交付内容

| 类别 | 路径 | 说明 |
|---|---|---|
| Xcode 工程 | `EnergyLedger.xcodeproj` | 含 App + Unit Test 两个 Target、共享 Scheme |
| 应用源码 | `EnergyLedger/` | SwiftUI + SwiftData + Vision + App Intents + CryptoKit |
| 单元测试 | `Tests/EnergyLedgerTests/` | 解析 / 分类 / 去重 / 置信度 / 退款 / 统计 / OCR 集成 / 方向识别与商户规则 / 统一财务口径与预算 / 手动记账与规则学习 / XLSX 导入（共 88 个用例） |
| 快捷指令方案 | `Shortcuts/ShortcutConfiguration.json` | 动作序列与背板绑定参考 |
| 测试夹具 | `Tests/Fixtures/` | 真实 Vision OCR 可读合成英文图 + XLSX 夹具（`xlsx/wechat_bill.xlsx`、`bank_simple.xlsx`、`formula_cache.xlsx`） |
| 工程脚本 | `Tools/` | 生成 pbxproj、资源、OCR/XLSX 夹具，静态验收（43 项）与反面自检（15 项），`build_ipa.sh` macOS 一键打包，`github_ipa_pipeline.py` / `github_run.py` 云端构建与结果拉取 |
| 文档 | `Docs/` | 安装配置、背板教程、IPA 打包说明、架构整改报告、测试报告、iOS 系统限制说明 |
| CI 工作流 | `.github/workflows/` | `ui-verify.yml`（iOS 26 模拟器单测 + 明暗截图）、`build-unsigned-ipa.yml`（Release 真机 SDK 未签名 IPA）、`build-ipa.yml`（签名打包） |

## 2.0 升级要点

- **交易方向独立识别**：`TransactionDirectionClassifier` 区分支出/收入/退款/转账/待核实，先剥离「收款方/收款商户」等标签噪音；无明确收入证据绝不判收入，方向未知统一进入「待核实」，并保留 OCR 摘要与原因。
- **商户与平台规则库**：`MerchantRecognitionService` 内置美团外卖、淘宝闪购、饿了么、大众点评、连锁餐饮、综合电商、出行、会员订阅、生活缴费等规则；综合电商优先看具体商品名。
- **分类优先级**：用户规则 > 用户历史修正 > 自定义商户规则 > 明确商品 > 商户/关键词 > 平台场景 > 「其他支出」兜底 > 待确认；退款固定走「退款收入」，支出绝不落「其他收入」。
- **统一财务口径**：首页、账单、统计、预算全部通过 `FinanceCalculationService` 计算；金额全程 `Decimal`；退款冲减支出、不计收入；转账与待核实不计入收支。
- **月度预算 2.0**：任意月份独立预算、历史预算、分类预算、可调预警阈值；每日基础预算 = 月预算 ÷ 当月天数，剩余每日建议 = 剩余月预算 ÷ 剩余天数（含今天，最后一天按 1 天）；超支不阻止记账。
- **手动记账与学习**：支持新增/编辑/删除，可改金额、类型、分类、商户、日期时间、支付方式、平台、备注；单笔修正可应用到同商户后续账单，也可仅对本笔生效或删除学习规则。
- **账单中心**：类型（含待核实/转账/退款）、月份、日期区间、分类、来源筛选，商户搜索，金额/时间排序与重置。
- **XLSX 导入**：系统文件选择 `.xlsx`，解析工作表与共享字符串，自动识别表头并支持手动字段映射、预览、重复检测、批量写入、来源标记与导入记录；写入失败 `ModelContext.rollback()` 回滚。纯系统 `Compression` + `XMLParser` 实现，不执行宏/公式/外部链接，只读缓存值；限制 30MB 文件、20,000 行、20 个工作表、512 个 ZIP 条目、40MB 单条目与 120MB 总解压体积，拒绝 ZIP64 与加密条目。
- **统计升级**：日/周/月/年/自定义区间，总收支、净结余、分类占比、趋势、对比、最大单笔、高频分类/商户、平均每日、每日消费日历，点击图表可查看真实账单。
- **首页仪表盘**：本月支出/收入/结余、预算卡片与状态、近 7 日趋势、最近 5 笔、待核实入口；底部保留首页/账单/统计/预算四个原生 Tab，设置作为独立入口。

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

本次开发在 **Windows 沙箱** 完成，本机没有 Xcode / Swift 编译器 / iPhone 真机，因此编译与测试均在 **GitHub Actions `macos-15` + Xcode 26.3** 上执行：

- ✅ 工程与全部 Swift 源码已交付；本地静态验收 `43/43 PASS`，反面开关 `15/15` 可证伪（`python Tools/validate_project.py`、`python Tools/validate_project.py --self-test`）。
- ✅ 云端 **iOS 26 模拟器单元测试 88 个用例 / 0 失败**（run `51636695191`，`** TEST SUCCEEDED **`），模拟器 Debug 构建 `** BUILD SUCCEEDED **`。
- ✅ 云端在 iPhone 17 Pro Max 模拟器上完成启动与明/暗双外观截图（`build/ui_screenshots/ui_dark.png`、`ui_light.png`），全部步骤 success。
- ✅ 云端 Release `iphoneos` 编译通过（run `51637449805`），产出未签名 `build/EnergyLedger-unsigned.ipa`（1.23 MB）：二进制 5,298,472 字节、含 `Metadata.appintents` 7 项、21 个条目、可完整解压、仅 `zh-Hans.lproj`、二进制内无 App Groups 依赖。
- ⏳ **真机背板双击端到端测试尚未执行**，需在真实 iPhone 上完成（见 `Docs/测试报告.md` 的待执行清单）；未签名 IPA 无法安装到未越狱真机，真机安装需用自己的 Development Team 重新签名或用 `build-ipa.yml` 配置证书。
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
