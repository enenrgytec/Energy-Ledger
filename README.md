# Energy 记账（Energy Ledger）

> 「让每一笔消费，都自动留下记录。」

iPhone 本地优先智能记账应用。核心链路：**双击 iPhone 背板 → iOS 快捷指令截屏 → App Intent → 本地 Vision OCR → 自动分类 / 去重 → 自动入账**，无需打开 App、无需填写表单、无需确认正常识别结果。

## 交付内容

| 类别 | 路径 | 说明 |
|---|---|---|
| Xcode 工程 | `EnergyLedger.xcodeproj` | 含 App + Unit Test 两个 Target、共享 Scheme |
| 应用源码 | `EnergyLedger/` | SwiftUI + SwiftData + Vision + App Intents + CryptoKit |
| 单元测试 | `Tests/EnergyLedgerTests/` | 解析 / 分类 / 去重 / 置信度 / 退款 / 统计 / OCR 集成 / 方向识别与商户规则 / 统一财务口径与预算 / 手动记账与规则学习 / XLSX 导入 / 咔皮真实账单 / 语音记账 / 照片统一入账 / 左滑删除撤销 / 2.2 商户提取・自动入账・自然周期・单击下钻 / 2.4 七日自然日趋势・单击下钻・日期标题收支（共 128 个用例） |
| 快捷指令方案 | `Shortcuts/ShortcutConfiguration.json` | 动作序列与背板绑定参考 |
| 测试夹具 | `Tests/Fixtures/` | 真实 Vision OCR 可读合成英文图、两张真实截图（美团外卖订单详情 `meituan_order.png`、学校食堂卡账户流水 `school_canteen.jpg`）+ XLSX 夹具（`xlsx/wechat_bill.xlsx`、`bank_simple.xlsx`、`formula_cache.xlsx`、`kapi_bill.xlsx` 咔皮记账真实结构 1112 条） |
| 工程脚本 | `Tools/` | 生成 pbxproj、资源、OCR/XLSX 夹具、极简液态玻璃 ¥ 图标生成器（`make_app_icon.py`），静态验收（59 项）与反面自检（38 项），`build_ipa.sh` macOS 一键打包，`github_ipa_pipeline.py` / `github_run.py` 云端构建与结果拉取 |
| 文档 | `Docs/` | 安装配置、背板教程、IPA 打包说明、架构整改报告、测试报告、iOS 系统限制说明 |
| CI 工作流 | `.github/workflows/` | `ui-verify.yml`（iOS 26 模拟器单测 + 明暗/主屏图标截图）、`build-unsigned-ipa.yml`（Release 真机 SDK 未签名 IPA）、`build-ipa.yml`（签名打包） |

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

## 2.1 升级要点

- **咔皮记账 XLSX 彻底修复**：`ExcelMerchantParser` 优先独立商户列，否则从「备注」提取（转账/收款/红包/银行提醒/扫码位置模式 → 品牌别名 → 去业务后缀 → 原始备注兜底），仅备注/商品/商户/平台全空才记「未知商户」；「类型」列直接决定方向（支出 926 / 收入 186 / 退款 / 转账），不再用金额正负号替代，也不再把收入统一成支出。
- **日期+时间合并与分类/计入字段**：分别映射「日期」「时间」并合并为完整交易时间；映射一级/二级分类（餐饮→餐饮美食、交通→交通出行、购物→购物消费、休闲娱乐→娱乐休闲、资金往来、经营收入等），原始分类写入 `originalCategory` 不丢失；`计入收支`/`计入预算` 写入 `includeInIncomeExpense` / `includeInBudget`，统一财务口径按两个开关分别过滤；「内部转账」工作表独立解析转入/转出账户为 Transfer。
- **预览与去重**：预览展示文件名/工作表/总记录/支出/收入/转账/重复/异常/成功识别商户数；有订单号优先订单号去重，否则「日期+时间+金额+方向+商户+平台」精确组合（同一秒窗口），不再仅凭金额相同误判；二次导入全部判重，首次导入 1112 条全部写入。
- **金额有效直接自动入账**：截图/照片/语音只要识别到有效金额即保存，即使商户或分类不确定也不阻止、不弹确认；分类不确定落「其他支出」、保留原商户并标记待核实；方向不明保存为 unknown/待核实且不计入收支（绝不默认收入）；金额无法识别不伪造账单。
- **账单左滑直接删除 + 撤销**：原生 `.swipeActions(edge: .trailing, allowsFullSwipe: true)` 完整左滑即删、无确认弹窗，首页/统计/预算立即刷新；底部「已删除，撤销」6 秒内可完整恢复原记录（含原始分类/备注与计入标记）。
- **语音记账**：Speech Framework（zh-CN）+ AVAudioEngine 原生识别，`VoiceTransactionParser` 支持中文数字（二十八块五=28.5、一百二十元=120、三千五百元=3500）、元/块/角/分、自然语言日期、收入/支出/转账/退款、多笔拆分、商户/分类语义；金额识别成功直接入账，权限拒绝/设备不支持明确提示不崩溃。
- **拍照 / 相册自动识别**：`PhotosPicker` 多选（最多 10 张，逐张处理并显示进度）+ 系统相机拍照，`ImageTransactionRecognitionService` 走 Vision OCR → 统一解析 → 自动入账；重复图片按「图片哈希 + 金额 + 方向 + 商户」组合判重（同图不同交易不误杀）。
- **统一来源架构**：语音、照片/相册、截图、Excel 统一输出 `TransactionDraft` 或统一入账服务 `TransactionIngestionService`（分类归一化 → 去重 → 同一 SwiftData 数据库 → 预算提醒）；来源标记 screenshot / photo / voice / excel / manual，账单筛选新增照片/语音来源。
- **数据模型扩展**：`Transaction` 新增可选字段 `originalDescription`、`originalCategory`、`includeInIncomeExpense`、`includeInBudget`、`transferInAccount`、`transferOutAccount`，旧库轻量迁移默认计入收支/预算；新增默认分类「资金往来（支出/收入）」「经营收入」。

## 2.2 升级要点（OCR、财务统计与 UI 全面修复）

> 2.2 起规则以本节为准：**识别到有效金额即直接入账，不再有任何核实门槛**；2.1 说明中「待核实 / 方向 unknown 保存不计收支」已被取代（仅「金额未识别」或「待付款」且无金额时保留待补充记录；方向不明默认按「支出」入账，绝不默认收入）。

- **基于坐标与页面结构的商户提取**：新建 `MerchantExtractionService`，读取 Vision 原生 `boundingBox`（归一化、左下原点、y 越大越靠上），把页面划分为订单/状态区、商户信息区、商品费用区、金额区、交易状态区，优先级为：①显式标签（商户/商家名称/收款方/交易对方…）②商家信息区域 ③金额同行（`-2.00-学一食堂二层15`、金额右侧同带文本）④商品费用/商品信息区域 ⑤商户特征词（店/餐厅/食堂/公司/超市…）→ 平台规则库 ⑥平台名兜底 ⑦上下文兜底，识别不到写「未知商户」，绝不用状态词冒充商户。
- **状态词黑名单**：处理中、支付中、支付成功、商家已接单、骑手正在赶往商家、骑手已取货、配送中、预计送达、订单已完成、退款处理中、联系商家、联系骑手、申请售后、订单详情、更多、分享（及待取货/已送达/待评价等扩展词）永不可成为商户；商户名统一清洗（截断 `>`/`›`/「进商家粉丝群」/「合计」/「共 N 件」等后缀、去标签前缀、去首尾标点）。
- **金额识别更稳**：金额候选按标签权重 + 坐标靠上（分差 ≤0.045 视为同分比位置）+ 金额从大到小排序；`-2.00-学一食堂二层15` 只取 `-2.00`，名称中的数字（如 15）不再误当金额；「预计送达 17:19」不再被当交易时间。
- **彻底取消核实门槛**：`autoPostable = 有有效金额 && 非待付款页`——商户未知/分类不确定/OCR 置信度低/金额候选多/无交易时间都不再阻断，识别到金额直接保存并标记已确认（`verificationStatus = .confirmed`），成功入账后发出 `ledgerTransactionsDidChange` 通知，首页/账单/统计/预算实时同步；方向不明默认支出（绝不默认收入）；用户随时可编辑，编辑后状态为「已修改」。
- **账单页当日收支汇总**（2.4 起顶部汇总卡片已彻底移除，改为在每个日期分组标题右侧单行显示当日收入/支出，见 2.4 节；下方历史说明仅作沿革）：顶部卡片显示当日支出 / 当日收入 / 当日净结余 / 有效交易笔数，全部来自真实数据库经统一财务口径 `FinanceCalculationService` 计算；支持前后一天、日期选择、回到今天；退款冲减支出不计收入、转账与排除收支记录不参与；跨日（`NSCalendarDayChanged` / 进入前台 / 正在看今天时自动切到新一天）与交易变动后实时刷新；浏览历史日期时不被新一天强行切换。
- **自然周期统计重构**：`FinanceCalculationService` 统一半开区间 `[start, end)`——日 `[当天 00:00, 次日 00:00)`；周为自然周（周一起始，`weekInterval` 不依赖 `firstWeekday`）；月 `[当月 1 日, 下月 1 日)`；年 `[1 月 1 日, 次年 1 月 1 日)`；全部用 `Calendar` 与本地时区，正确处理跨月/跨年/闰年（2024-02 有 29 天、跨年周 2026-12-28～2027-01-03）；周/月/年分别给出每日趋势（周 7 点、按月天数、年 12 个月）、分类占比、笔数、平均每日支出与月均消费。
- **统计图表单击下钻**：Swift Charts 趋势图通过 `chartOverlay` + `SpatialTapGesture` 按触点横坐标定位数据点，无需长按、不与页面滚动冲突：日/周/月单击某天看当日账单，年单击某月看当月账单，分类环图（Canvas 绘制）单击扇区或分类行看该分类账单；弹出对应期间真实账单列表（`TransactionDrilldownSheet`）。
- **Liquid Glass 新 App 图标**：2.5.1 起使用用户提供的 Xcode 图标资产 `AppIcon.appiconset/EnergyLedger_AppIcon_1024.png`（1024×1024 不透明 RGB，861,237 字节，`Contents.json` 单图引用）；2.5 为裁剪参考图（`Tools/make_app_icon.py`，已停用留档），2.4 为程序化绘制（以下为历史说明）：蓝/冰蓝/青渐变底 + 倾斜磨砂玻璃卡片 + 透明货币圆环 + 玻璃 ¥ + 星芒；无透明背景、不预加圆角与白边，由系统圆角遮罩裁切。模拟器主屏 `ui_home.png` 与未签名 IPA 内 `AppIcon60x60@2x.png` / `AppIcon76x76@2x~ipad.png` / `Assets.car` 均已按新资产核对。

## 2.4 升级要点（App 图标与首页、账单页面专项优化）

- **极简液态玻璃 ¥ 图标**：`Tools/make_app_icon.py` 重写为只画「蓝色渐变背景 + 居中单个玻璃质感 ¥」：浅蓝→科技蓝斜向渐变 + 左上柔光 / 右下冰蓝反光 + 轻微暗角与细腻颗粒；¥ 由两撇、竖、两横 5 段胶囊 SDF 合成（无圆环、无卡片、无星芒、无金币/钱包/银行卡、无任何文字），带落影、外晕、乳白→冰蓝本体渐变、外缘亮线、内缘高光与冷阴影、两撇细反光、横杠上沿高光和斜向光泽；输出 1024×1024 RGB 不透明 PNG（完整正方形、无预加圆角、无白边），`Assets.xcassets/AppIcon.appiconset/` 只保留 `AppIcon.png`（Contents.json 单图 1024）；模拟器主屏实拍与未签名 IPA 内解码像素均与源图一致。
- **首页近 7 日消费趋势彻底修复**：根因是 `DashboardViewModel.refresh()` 调用了 `StatisticsService.chartPoints(period: .day)` 只返回 1 个点，且全 0 时首页显示占位文字而非图表、无单击与刷新监听。现统一走 `FinanceCalculationService.sevenDayInterval(endingOn:calendar:)`（`Calendar` 取今天 `startOfDay` 向前推 6 天、`end` 为次日 00:00，半开区间，本地时区，不用 168 小时/字符串比较，正确处理跨月/跨年/闰年）→ `StatisticsService.sevenDayPoints(...)` **强制生成完整 7 个自然日数据点**再把真实账单按统一财务口径匹配到对应日期：无消费日期仍显示、金额为 0；只统计有效支出，收入不混入支出曲线，退款冲减支出不重复计算，转账/不计收支/失败/待处理记录排除，金额 `Decimal` 绘图时才转 `Double`；今天与前 6 天每点带 `start/end/drilldownTitle`。
- **趋势卡片保留既有风格并支持单击下钻**：始终渲染 7 个柱 + 7 个日期刻度（`AxisMarks(values: labels)`，不再出现「暂无消费记录」占位，全 0 时仅在图下给提示文案）；`chartOverlay` + `SpatialTapGesture` 单击某天数据点或日期（非长按、不与滚动冲突）→ `DashboardViewModel.select(point:)` → `TransactionDrilldownSheet` 展示该自然日真实账单。
- **全入口实时刷新与跨午夜滚动**：`DashboardViewModel.bind/refresh(now:calendar:)` 可注入时间/日历，`DashboardView` 监听 `.ledgerTransactionsDidChange`（手动新增/编辑/删除/改方向/改金额、双击背板截图 OCR、语音、照片、XLSX 导入、Excel 撤销等统一通知）、`.NSCalendarDayChanged` 与 `scenePhase == .active`，应用持续运行跨午夜后 7 日窗口自动前移。
- **账单页移除顶部大型今日收支卡片**：`TransactionsView.dailySummaryCard` / `dayMetric` 及 `TransactionViewModel.summaryDate/dayExpense/dayIncome/dayNet/dayTransactionCount/stepSummaryDay/goToTodaySummary/handleDayChanged` 与相关跨日监听全部删除（不是隐藏/缩小）；页面结构为顶部导航 → 日期分组标题及当日收支 → 当日账单 → 下一日期分组。
- **每日收支移至日期分组标题右侧**：`TransactionSection` 新增 `expense/income/showsDailyTotals`，`TransactionViewModel.refresh()` 对每个自然日调用 `FinanceCalculationService.dayInterval` → `closedRange` → `summary(transactions:categories:in:calendar:)` 计算（不受筛选影响、空为 ¥0.00、待核实但已入账且方向明确按方向计入、方向未知/转账不计、退款冲减支出、`includeInIncomeExpense` 遵循）；标题行 `HStack` 左「12月25日 星期五」、右「收入 ¥…（绿） 支出 ¥…（红）」，单行、日期 `layoutPriority(1)` 优先完整、金额 `minimumScaleFactor(0.6)` 可缩不换行；「按金额排序」分组 `showsDailyTotals = false`。
- **统一财务计算逻辑**：首页趋势与今日/月统计、账单每日汇总、统计页、预算页全部调用 `FinanceCalculationService` 同一口径；测试断言同一天账单列表支出 = 统计页支出 = 预算口径支出 = 首页趋势数据点。

## 2.5 升级要点（完整备份 `.energybackup` 与数据恢复系统；图标改为裁剪参考图）

### 图标（2.5.1 起改用用户提供的 Xcode 资产包）
- **当前（2.5.1）**：直接采用 `EnergyLedger_AppIcon_Xcode_Asset.zip` 中的 `AppIcon.appiconset/`（`Contents.json` + `EnergyLedger_AppIcon_1024.png`，1024×1024 RGB 不透明、861,237 字节），旧的 `AppIcon.png` 已移除；`Tools/make_assets.py` 不再覆盖 AppIcon，`Tools/make_app_icon.py` 停用留档。
- 2.5 历史（参考图裁剪版，已停用）：`Tools/make_app_icon.py` 读取 `Tools/assets/appicon_reference.png`，按 `CROP_BOX = (75, 65, 1175, 1190)` 裁剪 → LANCZOS 1024×1024 → `_corner_mask` 四角径向镜像填充，产出 `AppIcon.png` 922,164 字节。

### 数据资产清单（实测源码盘点，不只 Transaction）
| 资产 | 位置 / 键 | 是否进入 `.energybackup` |
|---|---|---|
| SwiftData 11 个实体 | `Transaction`（28 个存储字段）、`Category`、`Budget`、`MonthlyBudget`、`CategoryBudget`、`MerchantRule`、`UserClassificationRule`、`ImportRecord`、`Account`、`PendingTransaction`、`CategoryPreference` | ✅ 全部 DTO 完整序列化（含 UUID、关联 ID、全部非 UI 字段） |
| 业务偏好（UserDefaults 11 项） | `auto_book_enabled`、`success_notification_enabled`、`budget_alert_enabled`、`daily_summary_enabled`、`monthly_report_enabled`、`default_currency`、`default_monthly_budget`、`budget_warning_threshold`、`appearance_mode`、`setup_completed`、`setup_guide_shown` | ✅ `BackupSettings`（全可选字段，缺失保留当前值；阈值钳制 0.5~0.95；外观仅接受 system/light/dark） |
| 非业务运行态（UserDefaults 2 项） | `last_manual_test_succeeded`、`last_manual_test_date` | ❌ 不迁移（非用户偏好） |
| Keychain | `pending_screenshot_key`（待处理截图 AES 密钥）、`app_lock_enabled`（Face ID 锁） | ❌ 明确不迁移；恢复后提示需重新配置/授权 |
| 附件 | 仅 `PendingTransaction.screenshotData`（AES-256-GCM 密文）；写入 `attachments/images/pending-<uuid>.bin` | ✅ 字节完整打包；`audio/`、`documents/` 当前不存在引用，恒为空（manifest 如实记 0） |
| 原始截图 / 语音 / OCR 凭证 | 识别成功的原始截图不保留、语音不落盘、OCR 无外部凭证文件 | ❌ 无文件可备份，界面与文档如实说明，不冒充包含 |
| 其他 | 无 `PaymentMethod` 模型、无自定义标签模型；旧 `ExportImportService.exportJSON`（v1 子集）保留源码，旧版无导入入口 | 旧版 JSON 由 `JSONImportService` 兼容导入 |

### 备份格式 `.energybackup`（ZIP；纯手写 STORE 写入器 + SHA-256 全量校验）
- 结构：`manifest.json`（`backupFormatVersion / appName / appVersion / databaseSchemaVersion / backupCreatedAt / currency / dataRecordCounts / attachmentCounts`）、`data.json`（`BackupDataDocument`：11 类 DTO + `settings`，金额用 POSIX Decimal 字符串精确表示，UUID 原样保留）、`attachments/{images,audio,documents}/`、`checksums.json`（`algorithm = SHA-256` + 每个文件 SHA-256）。
- 导入校验顺序（任一步失败即拒绝并给出中文原因，不触库）：ZIP 安全解包（限 4096 条目 / 64MB 单条目 / 256MB 总量，拒绝 `..` 与绝对路径，跳过目录条目）→ 必含 `checksums.json / manifest.json / data.json` → 逐条 SHA-256 比对（篡改 `checksumMismatch(path)`、未登记文件 `unexpectedFile(path)`、缺失 `missingFile(path)`）→ 格式版本必须为 1、数据库结构版本 1（`unsupportedBackupVersion / unsupportedSchemaVersion`）→ 解码 `data.json` → 附件仅允许三类前缀且被引用的附件必须存在 → manifest 记录数与附件计数必须与内容一致（`manifestMismatch`）→ `BackupService.validate`（各实体 ID 唯一、同月预算 / 同月同分类预算唯一、金额 / 类型 / 状态合法、待处理引用附件存在；悬空关联仅警告）。

### 恢复流程与两种模式
- 流程：选择文件 → `fileImporter`（`.energybackup` 或 `.json`）→ 读取（security-scoped）→ 识别格式 → 解压 / 校验 / 解析 → **恢复预览**（备份创建时间、应用版本、账单/收入/支出/转账/退款/分类/预算/商户规则/附件/待处理/账户/导入记录/偏好数量）→ 选择模式与策略 → 用户点「开始恢复」→ 执行 → 10 项自动验证 → 成功报告；`importFile` 仅 `preview = candidate`，绝不选择即覆盖。
- **A 完整覆盖**：校验 → 自动用当前数据创建安全备份（`ApplicationSupport/EnergyLedgerBackups/EnergyLedger-Safety-*.energybackup`，同秒多次恢复自动追加 `-2` 等序号不覆盖旧安全备份）→ 同一 `ModelContext` 内删除 11 类实体并插入备份全部记录（保留 UUID）→ `context.save()` 一次提交，失败 `context.rollback()` 并抛「恢复失败，原始数据库已保留」→ 仅覆盖模式写回可移植设置 → 刷新统计/预算并广播 `.ledgerTransactionsDidChange`。
- **B 合并导入**：分类按 UUID 去重，同名同类型不同 UUID 复用现有 ID 并把账单/预算/规则/偏好中的引用重映射（`remappedCategoryCount`）；账单按 UUID + `transactionIdentifier`（去首尾空白）辅助去重，编号冲突时也可通过 `transactionAlias` 将备份账单映射到现有账单（保留现有 UUID）并修正 `relatedTransactionID`；旧版 Budget 按 UUID；MonthlyBudget 按 UUID / 年月；CategoryBudget 按 UUID / 年月分类；商户规则按 UUID；学习规则按 UUID / 归一化商户；导入记录/账户按 UUID；待处理按 UUID 并恢复加密截图；分类偏好按小写去空白商户。冲突策略：`keepExisting`（保留现有，计 skipped）或 `preferBackup`（用备份字段更新现有，保留现有 ID / 唯一键，计 updated）；不删除无关新账单、不修改当前设置（报告与 warnings 明示）。
- 恢复后自动验证 10 项：账单数量、分类数量、预算数量、商户与分类规则数量、账户/导入记录/偏好数量、收支结构、附件数量、数据关联关系（悬空引用=0）、统计重建（`FinanceCalculationService.summary` 与 `expenseNet/incomeTotal` 一致）、预算重建（`budgetSnapshot.spent == budgetExpenseNet` 且分类预算分类有效，另输出分类预算快照供测试核对）。
- 旧版 JSON 兼容：`JSONImportService` 识别 v1（仅 `transactions/categories/budgets` 子集）与 v2（完整数据 + settings）、兼容顶层 `data` 包裹与前置空白、日期接受 ISO8601（带/不带小数秒）或 Unix 时间戳、金额接受字符串或数字；缺失 `id` 生成新 UUID 并警告、非法 `status/category type/account type` 回退并警告、`isVerified` 缺省 true、`type` 缺省 expense、`source` 缺省 OCR；关键字段非法（金额、交易类型、预算 ID/起止日期、年月、非法 UUID）抛 `invalidRecord` / `duplicateIdentifier` 拒绝；`version > 2` 抛 `unsupportedJSONVersion`。独立导出 `EnergyLedger-JSON-<stamp>.json`（v2）带 `note` 明示不含附件。

### 界面
- 设置新增「数据管理」分区：「备份与恢复」（`BackupRestoreView`）与「导入 Excel / CSV 与导入记录」；`PrivacySettingsView` 与 `DataTransferView` 也提供「备份与恢复」入口；「账单管理」保留分类/商户规则/导入 Excel/默认货币。
- `BackupRestoreView`：备份区（创建完整备份、导出 JSON、进度、上次备份时间/文件名/大小/记录数/保存状态——持久化在 `energyledger.backup.meta.*` 独立元数据键，不随备份迁移）、当前待备份数量、恢复区（导入完整备份 `.energybackup`、导入旧版 JSON、进度与流程说明）、恢复方式说明、安全提示（「备份文件请保存在「文件」App、iCloud Drive 或其他 App 沙盒之外的位置。卸载应用前…」）；导出走系统 `.fileExporter`（用户可选 iCloud Drive / 文件 App，不只写沙盒），取消保存（`NSUserCancelledError` / 3072）不报错并如实更新状态。
- 预览/恢复单页 sheet：备份信息 + 12 项预览统计 + notes/warnings + 模式分段控件（完整覆盖 / 合并）+ 合并冲突策略（保留现有数据（推荐）/ 以备份为准）+ 覆盖高风险提示 + 进度 + 失败原因与「重试恢复」+ 恢复报告（写入统计、附件与设置、10 项验证逐项、本月支出/收入/预算已用、warnings、需重新配置的事项）；恢复中禁止下滑关闭。
- `Info.plist` 新增 `UTExportedTypeDeclarations`（`com.energyledger.energybackup`，conformsTo `public.zip-archive` / `public.data`，扩展名 `energybackup`，MIME `application/x-energybackup`）与 `CFBundleDocumentTypes`。

### 2.5 验收证据（云端实际运行）
- 静态验收：`python Tools/validate_project.py` **72/72 PASS**；`--self-test` 反面探针 **47/47 可证伪**（新增 2.5 探针：UTType 删除、扩展名退回 json、禁用 SHA-256 校验、删除 rollback、禁用安全备份、导入即覆盖绕过预览、删除设置入口、删除 2.5 测试套件，及图标裁剪参考/裁剪框/旧装饰探针）。
- 云端单测（run `51797856000`，提交 `e18d4433a7`）：**141 tests / 0 failures**、`** TEST SUCCEEDED **`；`BookkeepingV25Tests` 13 个用例全部通过（完整备份打包、JSON v2 导出、旧版 JSON v1 兼容与非法样本、模拟卸载重装外部文件恢复、完整覆盖 + 安全备份 + 二次覆盖、合并 UUID/唯一编号去重与两策略、同名分类别名重映射 + 规则/预算引用、重复导入幂等、损坏/缺文件/多余文件/附件缺失/manifest 不一致拒绝、不兼容版本拒绝、恢复失败保护原库不变、设置捕获写回）。测试修复过程中发现并修复真实缺陷：`BackupArchive.unpack` 误把 `checksums.json` 自身当多余条目（原单测全部因此报 `unexpectedFile("checksums.json")`）；`BackupLocalStore.saveSafetyBackup` 同秒多次恢复会覆盖旧安全备份（现自动追加序号）。
- 云端 UI/模拟器（run `51797856000`）：单元测试后模拟器构建通过，启动截图 `ui_dark.png 420,763 B`、`ui_light.png 560,602 B`、`ui_home.png 3,753,425 B`；主屏截图中 Energy 记账图标为裁剪后的玻璃 ¥（无白角）。
- 云端未签名 IPA（run `51798603050`，提交 `e18d4433a7`）：`** BUILD SUCCEEDED **`，`build/EnergyLedger-unsigned.ipa` **3,573,636 字节**；21 条目，`AppIcon60x60@2x.png` 36,049 B、`AppIcon76x76@2x~ipad.png` 53,899 B、`Assets.car` 1,694,584 B；`Info.plist` 含 `com.energyledger.energybackup` 导出类型与文档类型；IPA 不含测试代码。

### 2.5 诚实边界（未验证项）
- **模拟卸载重装**为单元测试级模拟：容器 A 生成备份写入临时“外部文件”目录 → 销毁旧上下文 → 新建空内存容器与全新 UserDefaults（等价于清空数据库的新安装）→ 从文件读取恢复并核对全部实体/UUID/附件/设置/统计/预算。**未在模拟器/真机上实际卸载 App 再点击系统文件选择器选文件**，iCloud Drive 保存与系统 `.fileExporter/.fileImporter` 弹窗交互未做 UI 自动化点击验证（仅通过 `fileExporter/fileImporter` 静态接线与单元级 `BackupService` 路径验证）。
- 恢复后设置写回使用 UserDefaults 测试套件验证；App 实际运行使用 `.standard`，`BackupService` 代码路径相同。
- 真机 Face ID/钥匙串、系统权限与快捷指令重新配置仅做文案提示，按设计不迁移。
- 未签名 IPA 无法安装到未越狱真机；真机自签安装后的卸载重装未执行。

### 2.5.1 修复（旧版 JSON 无法选中 / 真实旧版导出金额解析）
- **旧版 JSON 选不中**：根因是备份与恢复页的 `.fileImporter` 用共享状态 `importerAcceptsJSON ? [.json] : [.energyBackup]` 动态切换类型——点击「导入旧版 JSON 备份」时 `importerAcceptsJSON = true` 与 `showImporter = true` 同帧提交，选择器可能读取旧类型 `[.energyBackup]`（自定义 UTType），导致 `.json` 文件显示可选却无法完成选择；另一个入口「导入完整备份」也未允许 `.json`。修复：移除动态类型状态，两个入口统一使用固定 `allowedContentTypes = [.energyBackup, .json, .zip, .data]`，由文件内容自动识别格式（`BackupService.parse` 校验并给出中文失败原因）；按钮文案与说明同步标注 `.energybackup / .json`。
- **旧版导出的千分位金额**：`ExportImportService.exportJSON` 的金额来自 `MoneyFormatter.string(..., showSymbol: false)`，≥1000 时可能带千分位逗号（如 `"1,234.56"`）。`JSONImportService.decimalFromBackupText` 现在会先严格校验并剥离合法分组的逗号/货币符号，`BackupDecimalCodec.decimal` 改为严格十进制校验（拒绝 `12abc`、`1,234.56`，不再前缀截断）。新增 `testRealLegacyExportJSONV1WithGroupedAmountsImportsCorrectly` 直接用真实 `ExportImportService.exportJSON` 产物导入并断言金额精确一致。
- 验证：静态验收 **72/72 PASS**、反面探针 **48/48 可证伪**；`ui-verify.yml` run `51802545342`（提交 `0c86925626`）**142 tests / 0 failures**；`build-unsigned-ipa.yml` run `51803278891` `** BUILD SUCCEEDED **`，IPA **3,464,735 字节**（21 条目，`AppIcon60x60@2x.png` 34,741 B、`AppIcon76x76@2x~ipad.png` 51,496 B、`Assets.car` 1,592,456 B，解码像素与 `EnergyLedger_AppIcon_1024.png` 对应）。

### 2.5.2 专项修复（旧版 JSON 在系统文件选择器中选不中 / 旧版导出无法导入）

**原来的问题（三层）**

1. **选择器实现**：2.5.1 用的 SwiftUI `.fileImporter` 底层以 `asCopy: false` 打开文件，依赖 File Provider 的“原地开放”能力；对 iCloud Drive 未下载文件、微信/QQ/第三方文件提供商，以及只支持导入副本的来源，文件在列表里**不置灰却点不中**（或选完读不到 URL）。
2. **旧版 JSON 字段不兼容**：此前把用户实际旧版导出（v1，436,965 字节、1116 笔账单、23 个分类）直接按当前模型/字段解码；旧导出没有新模型的 `categoryName/direction` 等派生字段、金额带千分位/货币符号、日期格式与方向字段更简单，解析会在字段层失败或数值错位。
3. **失败反馈笼统**：选完文件后的读取/解析失败只显示「导入失败」，无法区分文件读取、格式、版本、模型转换、数据库写入。

**修改后的文件类型配置（统一、固定、以内容为准）**

- `BackupRestoreView.importAllowedTypes = [UTType.energyBackup, .json, .zip, .data]`；`BackupDocumentPickerHost.defaultAllowedContentTypes` 与之完全一致。`.json` 为 `UTType.json`，`.data`（`public.data`）兜底扩展名被改名、由其它 App 转存或 UTI 未注册的旧备份，`.zip` 覆盖完整备份容器。
- 选择器改为 UIKit `UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: true)`：`asCopy: true` 由系统把所选文件复制到 App 可访问位置，选择与读取不再依赖外部文件提供商原地开放；两个入口（「导入完整备份」「导入旧版 JSON 备份」）共用同一选择器。
- `Info.plist` 增加 `LSSupportsOpeningDocumentsInPlace = true` 与 `UIFileSharingEnabled = true`；`com.energyledger.energybackup` 导出类型与文档类型保持。
- 文件真实类型**不靠扩展名判断**，由 `BackupService.parse` 检查内容：ZIP 魔数 `PK` → `.energybackup` 完整备份恢复；`{`/`[` 文本 → JSON 解析；空文件 → `emptyFile`；纯文本 → `invalidFormat`。

**修改后的文件读取逻辑**

1. `BackupDocumentPickerHost`（`UIViewControllerRepresentable` + `UIDocumentPickerDelegate`，挂在备份页 `.background`）：`isPresenting` 去重、`host.view.window != nil` 才呈现（否则 80 ms 重试一次后复位并回调 `onDismiss`）；`didPickDocumentsAt` 取首个 URL 异步复位状态并同时回调 `onDismiss`（关闭导入态）与 `onPick(.success(url))`；`documentPickerWasCancelled` 复位状态；空 URL 返回明确错误。选择器不再被 SwiftUI Sheet 状态直接持有。
2. `BackupImportFileStaging.stage(url:)`：`startAccessingSecurityScopedResource()` + `defer stop...` → 存在性/非目录/文件大小预检（> 128 MB 拒绝）→ `NSFileCoordinator().coordinate(readingItemAt:)` 内读取 Data → 写入 `tmp/EnergyLedgerImport/<UUID>-<原文件名>` 沙盒副本（`atomic`）→ 读取完立即释放权限；自动清理 24 小时前的旧暂存副本。原外部文件只读不改。
3. `BackupRestoreViewModel.importFile(url:context:)`：进度阶段「读取并复制到临时目录 0.12 → 识别格式与版本 0.4 → 解析校验 0.8 → 校验通过 1.0」，结果先展示恢复预览（不写入数据库）；解析后至少等待到 0.65 s，保证系统选择器退场动画结束后再弹恢复预览 Sheet。
4. 失败分级：`BackupError.categoryTitle` 输出六类明确中文标题——**文件无法读取**（`fileReadFailed/fileTooLarge/emptyFile/unreadableFile`）、**文件格式错误**、**JSON 解析失败**、**备份版本不兼容**、**数据模型转换失败**、**数据库写入失败**；选后失败用页面 `.alert(vm.failureTitle ?? "导入失败")` 展示具体原因，恢复阶段失败保留在流程 Sheet 内并可重试。

**旧版 JSON 兼容情况（独立 `LegacyJSONMigrationService`）**

- 先以纯字典方式解析旧 JSON、逐字段归一化，再构建 `BackupSnapshot` 交给现有校验与恢复服务；不复用当前数据库模型的强解码。`JSONImportService` 成为其薄门面。
- 兼容：UTF-8 BOM、UTF-16 LE/BE BOM（自动转 UTF-8）；顶层对象、`data` 嵌套对象、顶层对象数组；缺 `version` 按 v1；`version < 1` 或 > 2、声明的 schema 版本越界 → 版本不兼容。
- 字段别名：`id/uuid/transactionID`、`amount/money/price`、`type/transactionType/direction`、`status/state`、`transactionDate/date/time`、`categoryID/categoryId`、`category/categoryName`（按名称映射到分类 UUID，找不到仅警告并置空）、`merchant/title/shop/counterparty`、`remark/note/memo` 等；分类同时支持 `keywords` 数组或分隔字符串（`,，、;；`）。
- 方向/状态：`expense/支出/消费/debit/pay` → expense；`income/收入/入账/credit` → income；`transfer/转账`、`refund/退款`；状态 `posted/success/已入账`、`pending/待付款`、`failed`、`refunded`、`needsReview/待核实`，其余无效值仅警告回退；缺 `type` 默认 expense 并给出警告；非法值（如 `"loan"`）明确拒绝。
- 日期：ISO8601（含/不含小数秒）、秒/毫秒时间戳、`yyyy-MM-dd HH:mm[:ss]`、`yyyy/MM/dd HH:mm[:ss]`、`yyyy-MM-dd`、`yyyy年M月d日[ HH:mm[:ss]]`；金额：千分位逗号与 `¥ ￥ $ € HK$` 前缀剥离后严格 `Decimal` 解析（拒绝 `12abc`、非法分组）。
- 保留原 UUID 与分类/账单关联；预算、商户规则、分类学习规则、导入记录、账户、待处理队列、分类偏好均按快照结构迁移；缺失的新字段用默认值，不因缺字段直接失败；每条账单仍走 `BackupService.validate` 严格校验（负金额、非法 UUID/金额、重复 ID 等直接报对应分类错误）。
- 用户提供的真实旧版导出已作为 `Tests/Fixtures/legacy_real_export.json`（436,965 B，SHA-256 `baf5260e…05dd6`）纳入自动测试。

**2.5.2 验证数据（云端实际运行）**

| 项目 | 运行 | 结果 |
|---|---|---|
| 静态验收 / 反面探针 | `python Tools/validate_project.py --self-test` | **76/76 PASS**，反面探针 **58/58 可证伪**（新增：选择器 `asCopy` 关闭、JSON 类型移除、Picker 宿主移除、读取后不释放 security scope、暂存复制关闭、迁移服务被绕过、旧版 JSON 测试套件移除、真实夹具移除、模拟器 UI 测试移除等） |
| 单元测试（含真实旧版文件） | `ui-verify.yml` run `51809115311`（提交 `257b35cbba`） | **151 tests / 0 failures**（`BookkeepingV251Tests` 9 个 + 既有 142 个）；真实 1116 笔/23 分类逐字段、金额、UUID、关联、统计核对通过；空/损坏/纯文本/未来版本/`[1,2,3]`/BOM/UTF-16、合并去重幂等、外部文件暂存字节一致、错误六分类映射全部通过 |
| 模拟器真实系统选择器 UI 测试 | 同上（`EnergyLedgerUITests`，iPhone 17 Pro Max / iOS 26） | **TEST SUCCEEDED**（54.5 s）：设置 → 备份与恢复 → 导入旧版 JSON → 系统文档选择器显示 `legacy_real_export.json`（437 KB）并点击选中 → 恢复预览显示 **1116 笔 / 收入 187 / 支出 929 / 分类 23 个** → 完整覆盖恢复 → 「恢复完成 / 全部通过 / 新增 1,116 · 分类 23」；4 张截图存于运行产物附件 |
| 未签名 IPA | `build-unsigned-ipa.yml` run `51810064476`（提交 `257b35cbba`） | `** BUILD SUCCEEDED **`；`build/EnergyLedger-unsigned.ipa` **3,501,948 字节**、21 条目；主二进制 7,897,616 B；`AppIcon60x60@2x.png` 34,741 B、`AppIcon76x76@2x~ipad.png` 51,496 B、`Assets.car` 1,592,456 B；`Info.plist` 确认含 `UIFileSharingEnabled=true`、`LSSupportsOpeningDocumentsInPlace=true`、`com.energyledger.energybackup` 导出类型与文档类型；不含测试代码 |

**2.5.2 诚实边界**：UI 自动化为 **iOS 26 模拟器**上的真实系统文档选择器（文件放在 App 的 Documents 目录内由选择器真实点击），**未在真机上实测 iCloud Drive 未下载文件、微信/QQ/钉钉等第三方文件提供商、以及跨 App 转存场景**，也未做真机卸载重装后的点击选择；这些需在真实 iPhone 上复测。未签名 IPA 无法直接安装到未越狱真机。

## 2.7 升级要点（性能、校园卡流水 OCR、柱顶金额、统计详情汇总、统一财务计算）

> 图标：**未改动**。`Assets.xcassets/AppIcon.appiconset/` 仍是 2.5.1 恢复的用户原始 Xcode 资产（`EnergyLedger_AppIcon_1024.png`，861,237 B，SHA-256 `ccd8e93e…`），`Tools/make_app_icon.py` 只做资产包原样解包；`ui_home.png` 主屏实拍与源图一致。

### 一、账单 Tab 每次切换卡顿 2~3 秒：根因诊断与优化

**根因（先诊断后优化，全部在源码中逐条坐实）**

| 层 | 原因 | 后果 |
|---|---|---|
| Tab 生命周期 | 原生 `TabView` 首次切到账单才创建 `TransactionsView`/`TransactionViewModel` | 首次切换承担全部初始化 |
| 重复查询 | `onAppear { vm.bind(context) }` 每次切回都 `refresh()` → `TransactionRepository.fetchAll`（上限 20 000、倒序全量）+ `CategoryRepository.fetchAll` + `CategoryPreference` 全量 | 每次切 Tab 重读整库 |
| O(天数 × N) | 每个日期分组调用 `FinanceCalculationService.summary(transactions: all)` 扫全部账单（内部再 filter / expenseNet / incomeTotal / refundTotal / Dictionary） | 5000 条 × 上百天 = 数十万次遍历 |
| 列表 | 一次性把全部账单塞进 `List` 并每次重建分组、排序 | 主线程排序分组 + 全列表重建 |
| 格式化 | 每次 refresh 新建 `DateFormatter`、每个日期分组再建 `ISO8601DateFormatter`；`MoneyFormatter.string` 每次新建 `NumberFormatter` | 滚动手势期间高频分配对象 |
| 查找 | 行内 `category(for:)` 线性查找分类 | O(N×分类数) |
| 通知 | 每次写入/删除/导入都 `.ledgerTransactionsDidChange` 触发全量刷新；批量导入逐条 post | 批量导入时反复全量重算 |
| 统计页 | `buildCalendarCells` 每天调用 `dailyExpense` 扫全量账单 | 统计页同款 O(天数 × N) |

**优化实现**

- 查询下推数据库：`TransactionRepository.fetchRange(_:limit:sortedDescending:in:)`（`#Predicate` 日期区间 + `SortDescriptor` + `fetchLimit`）、`fetchPage(before:limit:in:)`（`transactionDate < cursor` + 倒序 + limit）、`fetchDay(_:in:)`、`hasAny(before:in:)`、`count(in:)`。
- 当前月优先 + 历史分页：`TransactionViewModel.pageSize = 60`；首屏只取「当前月 + 最近 60 条」（当前月不足时按 `fetchPage(before:)` 补齐，最旧一天被截断用 `fetchDay` 补全整天保证日期分组不残缺）；列表末尾哨兵 `onAppear { vm.loadNextPage() }` 滚到历史边界再加载下一批 60 条；月份筛选与历史查询（`fetchAll` 全量模式）完整保留。
- 统一缓存：`LedgerDataCache.shared`（NSLock 保护，`LedgerDataVersion.current/.bump()` 数据版本 + 模型上下文身份 `cachedContext === context` 双重命中条件）一次加载同时产出：全量账单、分类 + `categoryByID` 字典、分类偏好、`dailyTotals`（每日支出/收入/笔数，供账单日期标题 O(1) 取用）、当月总支出/收入与 `FinanceRangeSummary`；命中时不再查库。
- 精准失效：所有写入/删除/导入/恢复入口统一 `NotificationCenter.postLedgerDidChange()`（bump 版本 + 通知）；`bind(context)` 在「同一上下文 + 已首加载 + 版本未变」时直接 return（切回账单 Tab 只做一次 O(1) 判断）。
- 渲染与格式化：`LedgerFormatters` 共享全部 `DateFormatter`（含 `dayID`）；`MoneyFormatter` 共享 `NumberFormatter`；`TransactionSection` 用 `LedgerFormatters.dayID(day)` 作稳定 ID；行内分类改查 `categoryByID` 字典；几乎无动画。
- 统一计算：首页近 7 日趋势、统计页（含日历热力 `dailyTotals`）、统计下钻、账单每日汇总全部走 `FinanceCalculationService`（`calculateDailySummary / calculateWeeklySummary / calculateMonthlySummary / calculateYearlySummary / calculateRollingSevenDayExpenses / calculateStatisticsRangeSummary / calculateRangeSummary / dailyTotals`）。
- `LedgerPerformance`（`OSSignposter`，subsystem `com.energyledger.app`，category `Performance`）给 `transactionRefresh / transactionPage / cacheReload / campusOCR / campusIngest` 打点。

**优化前后实测耗时**（iOS 26 模拟器 `BookkeepingV27Tests.testTransactionListPerformanceBeforeAfterFor1000And5000Records`，run `51833593787` 日志 `V27_PERF` 行；历次同用例数字见 `Docs/测试报告.md` §14.2）

| 数据量 | 旧刷新路径（同环境复现） | 新冷启动首屏（缓存重建 + 当前月分页） | 缓存命中刷新 | 切回账单 Tab（bind 短路） | 加载下一批 | 首屏加载条数 |
|---|---|---|---|---|---|---|
| 1000 条 | **2.7544 s** | **0.0835 s** | 0.0072 s | 0.00492 s | 0.0094 s | 120 |
| 5000 条 | **13.6223 s** | **0.4349 s** | 0.0058 s | 0.00127 s | 0.0065 s | 140 |

三次运行（run `51820434024` / `51821677233` / `51833593787`）的实测区间：1000 条旧路径 1.79–2.75 s → 新冷启动 0.058–0.084 s；5000 条旧路径 8.99–13.62 s → 新冷启动 0.27–0.43 s，缓存命中与切 Tab 稳定在毫秒级（< 0.01 s）。

测量口径（不夸大）：① 「旧」是同一测试进程内按旧实现逐步复现的路径（全量 `fetchAll` → 按日期分组 → 每个日期分组再对全部账单调 `summary` → 每组新建 formatter），**不是**旧版本二进制的真机 Instruments 采样；② 新「冷启动首屏」含 `LedgerDataCache` 全量重建 + 当前月 60 条分页查询；③ `loaded = 120/140` 是因为 365 天均匀分布下当前月只有约 85 条，为凑满 60 条并按天补全跨过月边界多补一批，`loadedCount < total`；④ 数据为模拟器单元测试环境，不是真机；⑤ 三次运行间数字波动来自 runner CPU 负载，量级一致。

### 二、校园卡流水截图批量识别（`CampusCardOCRService`）

- 相册导入页新增「识别类型」胶囊：**自动识别 / 校园卡流水识别 / 普通支付截图 / 外卖订单 / 普通消费小票**（`PhotoRecognitionTarget`，选中项带 `.isSelected` 辅助功能特征；`PhotoImportKindDetector` 依「余额行 / 卡账户」特征自动判为校园卡，也可手动指定）。
- 独立 `CampusCardOCRService`：Vision `VNRecognizeTextRequest` → 按 `boundingBox.midY` 降序 → 以日期行（或余额行）为锚点、相邻锚点中点为分带边界，一图多笔按坐标切分（同一带出现多条余额行时按余额行 y 再切分）→ 每带独立解析日期、时间、金额、商户、余额、账户、支付方式。
- 金额与余额严格分离：`余额` 行只进 `balance` 并加入排除集合；金额候选要求带小数点两位且 > 0，按「有符号 +2 / 有非空商户余文 +4 / 非余额行 +1 / 位于中部 +1」评分取最高，绝不把 `余额 180.66` 或商户末尾窗口号（15/10/5/3/26/13）当金额；正数 + 充值/圈存/补助/奖学金/转入/存入 → 收入，含退款/退货 → 退款收入，负号 → 支出；`卡账户` 记入 `account`、扫码支付/代扣代缴记入 `paymentMethod`，黑名单词（卡账户/扫码支付/代扣代缴/账户余额/余额/交易日期/交易状态/已入账/支付成功/校园卡…）不作商户。
- 分类：食堂/餐厅/美食/饭/面馆/小吃/奶茶/咖啡/水果 → 餐饮美食；浴室/公寓/淋浴/水房/洗衣/澡堂 → 生活服务；超市/便利店/商店 → 购物消费；收入 → 其他收入；退款 → 退款收入。
- 批量入账：识别到有效金额 **一张图 7 笔 → 7 个草稿一次 `TransactionIngestionService.ingest` 批量写入 SwiftData**，不逐笔确认；`TransactionSourceKind.campusCard`（来源显示「校园卡识别」），账单筛选可按「校园卡识别」筛选；去重按 `identifier = CAMPUS-<yyyyMMdd>-<HHmmss>-<type>-<amount>-<merchant>`，同日同商户同金额但时间不同（如 08:29:25 与 08:29:10 两笔 `学一食堂一层5/3` 各 -2.50）**保留两笔**；保存后立即通知刷新账单/首页/统计/预算。
- 真实样本 `Tests/Fixtures/campus_card_7.png`（用户提供的校园卡截图，实际是 JPEG 数据、186,574 B、SHA-256 `4e8b2382…`）在单元测试中经真实 Vision OCR 识别：

| 日期 时间 | 商户 | 金额 | 分类 | 账户 / 支付方式 |
|---|---|---|---|---|
| 12-25 11:57:50 | 学一食堂二层15 | -2.00 | 餐饮美食 | 卡账户 / 扫码支付 |
| 12-25 09:32:51 | 学一食堂一层10 | -12.00 | 餐饮美食 | 卡账户 / 扫码支付 |
| 12-24 23:32:00 | 德士能公寓浴室 | -0.75 | 生活服务 | 卡账户 / 代扣代缴 |
| 12-24 08:29:25 | 学一食堂一层5 | -2.50 | 餐饮美食 | 卡账户 / 扫码支付 |
| 12-24 08:29:10 | 学一食堂一层3 | -2.50 | 餐饮美食 | 卡账户 / 扫码支付 |
| 12-24 08:28:25 | 学一食堂一层26 | -0.80 | 餐饮美食 | 卡账户 / 扫码支付 |
| 12-24 08:27:51 | 学一食堂一层13 | -5.00 | 餐饮美食 | 卡账户 / 扫码支付 |

合计 **¥25.55**（12-25 ¥14.00 / 12-24 ¥11.55），余额 180.66 仅记入备注「卡账户 · 扫码支付 · 余额 ¥180.66」不当金额；重复导入 7 笔全部按 identifier 跳过。

### 三、首页近 7 日柱状图柱顶金额

- `BarMark` 增加 `.annotation(position: .top, alignment: .center, spacing: 2) { Text(point.expenseLabel) }`：**每根柱子上方直接显示当天总支出**，格式 `¥0.00`（零消费日显示 `¥0.00` 灰色，有消费日主文字色），`expenseLabel = MoneyFormatter.string(expenseDecimal)` 与统一财务服务同源 Decimal；`.chartYScale(domain: 0...max(1.0, maxExpense * 1.32))` 预留顶部空间，标签 `lineLimit(1) / minimumScaleFactor(0.45) / frame(maxWidth: 46)` 长金额缩放不裁切；柱顶标签与柱标记同带 `.accessibilityLabel("\(label) 支出 \(expenseLabel)")`（Swift Charts 默认不把 annotation 文本放入辅助功能树），VoiceOver 与 UI 测试均可读到精确金额。
- 仍为完整 7 个自然日（`Calendar` 本地时区，`sevenDayPoints`，非 168 小时滚动）；所有入账/编辑/删除/导入入口经 `.ledgerTransactionsDidChange` 即时刷新；只统计有效支出（收入/转账/方向未知不计，退款冲减支出）。
- 截图证据：`build/v27_screenshots/v27_03_home_bar_amount_labels.png`（浅色有数据：12/19–12/23 `¥0.00`、12/24 `¥11.55`、12/25 `¥14.00`，无重叠无裁切）、`build/v27_ui_shots/ui_dark.png`（深色空库：7 根柱均显示 `¥0.00`）。

### 四、统计图表轻点 → 该时间范围完整汇总

- 统一 `TransactionDrilldownSheet(title:transactions:categories:summary:)`：顶部「`<范围标题> · 收支详情`」+ 三张指标卡 **总支出（红）/ 总收入（绿）/ 净结余（正绿负红）**（`summaryMetric` 带 `accessibilityLabel("总支出 ¥…")`），下注「共 N 笔账单 · 汇总按有效收支计算（转账与方向未知不计入，退款冲减支出）」，下方为该范围全部账单（商户 + 分类 + 时间 + 金额），保持 Liquid Glass 与 `.glassSurface` 风格。
- 范围语义（`StatisticsViewModel.select(point:)`，轻点 `SpatialTapGesture`，非长按）：日 = 当天；周 = 整个自然周周一~周日（如 `2026年12月21日 - 12月27日`）；月 = 整个自然月（`2026年12月`）；年 = 全年点某月 → 该月全部账单（`2026年12月`）；自定义 = 区间；分类点击 → 该分类当前周期账单。列表与顶部汇总使用**完全相同**的 `ClosedRange<Date>`，汇总由 `FinanceCalculationService.calculateStatisticsRangeSummary` 计算；首页 7 日柱形下钻同样带 `summary`。

### 五、账单日期标题收支汇总

- 继续保留日期分组标题「左侧 `M月d日 EEEE` + 右侧 `收入 ¥…`（绿）`支出 ¥…`（红）」，无顶部大卡片；改为从 `LedgerDataCache.dailyTotals` O(1) 查表（数值仍由 `FinanceCalculationService` 统一口径计算）；左滑删除/编辑/导入后随版本失效即时刷新；按金额排序分组不显示每日汇总。

### 六、2.7 验证数据（最终，云端实际运行）

> 仓库已按用户要求于 2026-12-26 改为 **public**（公共仓库标准 runner 不再计分钟），绕开 macOS 支出限额；以下全部为最终一次绿色运行的原始结果。

| 项目 | 命令 / 运行 | 结果 |
|---|---|---|
| 静态验收 | `python Tools/validate_project.py` | **82/82 PASS**（新增 6 条 2.7 断言：统一财务 API、当前月首屏 + 60 条分页 + 批量缓存、校园卡按坐标切分 + 真实夹具 SHA-256、柱顶 annotation + `¥0.00`、下钻三指标汇总、2.7 测试套件关键断言） |
| 反面探针 | `python Tools/validate_project.py --self-test` | **69/69 proven falsifiable**（新增 11 条 2.7 探针） |
| 单元测试 | `ui-verify.yml` run `51833593787`（提交 `126992dd87`） | **163 tests / 0 failures**、`** TEST SUCCEEDED **`（90.6 s）；`BookkeepingV27Tests` 12 用例全绿：真实截图 OCR 7 笔逐笔 + 合计、7 笔真正写入 SwiftData 并出现在账单列表（2 个日期分组 14.00 / 11.55、总计 25.55、统计/预算一致、重复导入 7 笔跳过）、余额与窗口号不当金额、收入/黑名单、同商户同金额不同时间保留两笔、四类截图自动识别、七日 7 点含零消费、柱顶金额标签与统一财务一致、统计日/周/月/年 + 分类下钻汇总与列表同范围、60 条分页与缓存命中不重读库、入账/删除缓存失效、1000/5000 条前后耗时 |
| 模拟器 UI 测试 | 同上 run `51833593787` | **3 tests / 0 failures**、`** TEST SUCCEEDED **`：① `testCampusCardSeededBillsShowInLedgerHomeTrendLabelsAndStatisticsSummary`（80.7 s）——种子钩子在 App 内读 `Documents/campus_card_7.png` 走真实 `OCRService → CampusCardOCRService → TransactionIngestionService.ingest`，真实界面断言账单页 7 笔与「12月25日 星期五 / 收入 ¥0.00 支出 ¥14.00」「12月24日 星期四 / 收入 ¥0.00 支出 ¥11.55」、首页 7 根柱顶无障碍标签 `12/19 支出 ¥0.00 … 12/24 支出 ¥11.55 12/25 支出 ¥14.00`、轻点柱形打开「2026年12月25日 账单 · 收支详情」三指标（总支出 ¥14.00 / 总收入 ¥0.00 / 净结余 ¥-14.00）与 2 笔账单、统计分类下钻「餐饮美食 · 2026年12月 · 收支详情」（总支出 ¥24.80 / 总收入 ¥0.00 / 净结余 ¥-24.80 / 共 6 笔账单）；② `testPhotoImportOffersCampusCardRecognitionTarget`（35.2 s）——五种识别入口全部在屏幕内可点击（断言 frame 不越界 + `isHittable`）与手动指定提示；③ `DocumentPickerImportUITests`（86.0 s）——真实系统文档选择器选中旧版 JSON → 恢复预览 1116 笔 / 23 分类 → 完整覆盖恢复 → 「恢复完成 / 全部通过」 |
| 模拟器界面截图 | run `51833593787` 的 `UI-Screenshots` 与 `ui-test-diagnostics` | `build/v27_screenshots/v27_ui_01_ledger_top.png`（账单页两日分组 + 右侧绿收入红支出 + 7 笔商户）、`v27_ui_02_ledger_7rows.png`、`v27_ui_03_home_bar_labels.png`（浅色有数据柱顶金额）、`v27_ui_04_home_drilldown.png`、`v27_ui_05_statistics_drilldown.png`、`v27_ui_06_photo_import_target.png`（五个识别胶囊两行全部可见）、`v27_ui_00_home_screen_final.png`（主屏用户原始 ¥ 图标未变）、`build/v27_ui_shots_final/ui_dark.png`（深色空库 7 根柱 `¥0.00`）与 `ui_light.png` |
| 未签名 IPA | `build-unsigned-ipa.yml` run `51836017627`（提交 `126992dd87`） | `** BUILD SUCCEEDED **`；`build/EnergyLedger-unsigned.ipa` **3,626,752 字节**（3.46 MB）、21 条目、主二进制 8,367,296 B（含 `CampusCardOCRService` / `LedgerDataCache` / `FlowChipsLayout` / `campusCard` 符号，不含测试代码）；`AppIcon60x60@2x.png` 34,741 B 解码与用户原始 `EnergyLedger_AppIcon_1024.png` 缩放对比平均差 1.29/255（17/14,400 像素 >24，缩放边缘），`Assets.car` 1,592,456 B；`Info.plist` 版本 1.0.0(1)、`CFBundleIconName=AppIcon`、`UIFileSharingEnabled=true`、`LSSupportsOpeningDocumentsInPlace=true` |

**验证期间顺带修复的 4 个真实问题**（均非"调测试"）：① `ui-verify.yml` 模拟器截图步骤把无效的 `launchctl print gui/501` 探测换成 `simctl bootstatus -b` + `simctl launch` 5 次重试（云端 SpringBoard 未就绪导致 90 s 超时）；② 新 runner 首次 `simctl list` 偶发无设备，前置「等待 iPhone 17 Pro Max 可见」预热步骤；③ 相册导入「识别类型」的横向 `ScrollView` 把第 5 个入口「普通消费小票」藏在屏幕外——改为 `FlowChipsLayout` 两行换行并在 UI 测试中加「不越界 + 可点击」断言；④ 文档选择器测试在 Documents 多出校园卡截图（网格两项）后点 StaticText 不选中——改为按 label 找 `Cell` 直接点。

### 七、2.7 诚实边界（不冒充通过）

- **真机**：全部验证在 iOS 26 模拟器（Xcode 26.3，iPhone 17 Pro Max）完成，未做 iPhone 真机安装、交互与 Instruments 采样；未签名 IPA 不能装到未越狱真机。
- **性能数据口径**：为模拟器单元测试进程内实测；「旧路径」为同环境按旧实现复现，不是旧版本二进制采样。
- **相册导入真实 PhotosPicker 点选**：UI 自动化未在系统相册选择器里点选照片；同一链路已由单测（真实截图字节）与 UI 种子钩子（App 内读 `Documents/campus_card_7.png` → 真实入库 → 真实账单/首页/统计界面断言 + 截图）双重验证。
- **公共仓库**：代码现为公开可见（用户明确要求改 public 以解除计费限制）。


## 2.7.1 升级要点（统计时间粒度、柱状图金额标签、点击时间范围全面修复）

> 图标：**未改动**。`AppIcon.appiconset` 仍为用户原始 Xcode 资产；本版未签名 IPA 内 `AppIcon60x60@2x.png` 34,741 B、`AppIcon76x76@2x~ipad.png` 51,496 B，与 2.7 完全一致。

### 一、根因诊断（先诊断后修复）

| 层 | 原实现（2.7） | 造成的问题 |
|---|---|---|
| 统计桶 `StatisticsService.chartPoints` | 日 = 1 个点（`12月24日`）；月 = 按天 `1…31`；周 7 天但点击按周期；年 12 月 | 日统计只有一根全天柱；月统计按天而不是按自然周 |
| 点击 `StatisticsViewModel.select(point:)` | 按 `period` 决定范围：`.day` 整天、`.week` 整周、`.month` 整月、`.year` 该月 | 周统计点周五弹出整周账单；日无法定位某小时；月无法定位某周 |
| 绘图 `StatisticsView.trendCard` | `BarMark`(支出) + `LineMark`(收入) + `PointMark`，无金额标签；`AxisMarks(values:.automatic(desiredCount: xAxisDesiredCount))` | 每根柱不显示金额；柱密时横轴标签被自动省略/挤压截断 |
| 数据模型 `ChartPoint` | 仅 label/expense/income/start/end；缺桶类型、统一时间范围与笔数 | 顶部汇总、柱顶金额、点击列表各用各的口径 |

### 二、统一图表数据模型与时间桶（底层）

- `FinanceCalculationService` 新增 **`BucketSummary`**（`startDate/endDate/totalExpense/totalIncome/transactionCount/net/range`）与单次遍历 `accumulateBuckets`，与 `calculateRangeSummary` 完全同口径（仅 `isCounted`；支出减退款、单桶不小于 0；收入仅 `.income`；转账/方向未知/不计收支/失败/待付款按统一规则；金额全程 `Decimal`），并新增四个时间桶 API：
  - `hourlySummaries`（日：24 个小时桶 `[H:00, H+1:00)`）
  - `dailySummaries`（周：区间内每个自然日 `[00:00, 次日00:00)`）
  - `weeklySummariesInMonth`（月：当月自然周，周一开头，首尾跨月周裁切到 `[当月1日, 下月1日)`）
  - `monthlySummaries`（年：12 个自然月）
- `ChartPoint`（所有柱状图共用：首页 7 日 + 统计日/周/月/年/自定义）统一携带：`id / periodType(.hour/.day/.week/.month/.custom) / label(displayLabel) / expense·income（Double 仅绘图）/ expenseDecimal·incomeDecimal（精确 Decimal）/ startDate / endDate / transactionCount / drilldownTitle / netBalance / expenseLabel / incomeLabel / range`。
- `StatisticsViewModel.select(point:)` 只使用柱子自身 `[startDate, endDate)`：列表过滤 `transactionDate >= startDate && < endDate`（且 `hasAmount`、非 failed/pending）；顶部汇总 `calculateStatisticsRangeSummary(transactions:in: start...(end-0.001))`；标题 `point.drilldownTitle`。删除了按 `period` 取整周/整月的旧分支。

### 三、四种统计粒度与点击时间范围（实测对应关系）

| 统计 | 柱数 / 横轴 | 每个桶的时间范围 `[start, end)` | 顶部统计（不随点击改变） | 点击某柱打开 |
|---|---|---|---|---|
| 日 | **24** / `00时`…`23时` | 每小时 `[H:00, H+1:00)`；无交易小时保留且为 0 | 当天全天总支出 / 总收入 / 净结余 | 仅该小时账单；标题 `2026年12月25日 09:00–09:59`；顶部该小时三指标 |
| 周 | **7** / `周一`…`周日` | 每个自然日 `[00:00, 次日00:00)` | 整周汇总 | 仅被点当天（周五 → `2026年12月25日（星期五）`，2 笔 ¥14.00；**绝不弹整周**） |
| 月 | 当月自然周 **4~6**（示例 5） / `第1周`…`第5周` | 自然周裁切到当月：第4周 `12/21–12/27`、第5周 `12/28–12/31`（右边界 2027-01-01 00:00，不含 1/1） | 整月汇总 | 该周在当月内的账单（第4周 7 笔 ¥25.55） |
| 年 | **12** / `1月`…`12月` | 每个自然月 `[1日, 下月1日)`；无交易月份为 0 | 全年汇总 | 该月账单（12 月 7 笔 ¥25.55） |
| 自定义 | 按日分桶（≤24 点） | 区间内每桶自然日 | 区间汇总 | 该桶区间 |

### 四、柱状图金额标签与自适应布局

- **「支出 / 收入」选项卡切换单柱**（按用户反馈改为不并列双柱）：趋势卡右上角 `Picker("柱状图指标", selection: $trendMetric)` 分段切换，一次只画一组 `BarMark`（支出红 `AppTheme.expenseRed` / 收入绿 `AppTheme.incomeGreen`），每个时间桶独占整格宽度，柱顶标签空间翻倍、不拥挤。
- **每根柱直接显示金额**：当前指标 `.annotation(position: .top, alignment: .center, spacing: 2)`（`amountTag`）：`MoneyFormatter.string(Decimal)` 固定两位小数带 `¥`；零金额显示 `¥0.00`（灰色，>0 用该柱颜色）；`lineLimit(1)` + `minimumScaleFactor(0.45)` + `frame(width: labelWidth)`，不因拥挤取消标签。
- **不裁切**：`yMax = max(1.0, peak * 1.30)`（峰值按当前选项卡指标计算）预留顶部约 30% 空间，`chartPlotStyle { $0.padding(.top, 2) }`。
- **按密度分行（`TrendGrid`）**：日 3 行 × 8 时（行高 92、金额字号 9、轴字号 9.5、行距 8）；周 1 行 × 7（184 / 10 / 10.5）；月 1 行 × 最多 6（180 / 10.5 / 11）；年 2 行 × 6（100 / 9.5 / 10）；自定义 2 行 × 6（160 / 9.5 / 10）。
- **不同屏宽自适应**：`GeometryReader` 取实际宽度，`slot = plotWidth / rowCount`，`labelWidth = max(12, slot * 0.90)`（单柱居中，相邻标签留 10% 间隙不重叠）。
- **横轴完整短标签**：`chartXScale(domain: labels)` + `AxisMarks(values: labels)` + `fixedSize(horizontal: true, vertical: false)` + `lineLimit(1)`；删除 `.automatic(desiredCount:)`，24 个小时点全部存在且标签不被稀疏/截断。
- **点击定位**：每行 Chart 的 `.chartOverlay` 用 `SpatialTapGesture` → `handleTrendTap(at:in:points:)` 按该行横向位置 `slot` 计算桶下标 → `vm.select(point:)`（`ChartPoint.startDate/endDate` 决定范围）；切换支出/收入选项卡不改变点击时间范围，详情仍显示总支出/总收入/净结余。
- **无障碍**：透明辅助功能层按时间桶宽度逐桶暴露「时间 当前指标 金额」（如 `09时 支出 ¥12.00`、`09时 收入 ¥0.00`），`allowsHitTesting(false)` 不拦截点击，VoiceOver 与 UI 测试均可逐桶读取。

### 五、2.7.1 验证数据（最终，云端实际运行）

| 项目 | 命令 / 运行 | 结果 |
|---|---|---|
| 静态验收 | `python Tools/validate_project.py` | **89/89 PASS**（含 2.7.1 的 8 条断言：时间桶 API、四期粒度与短标签、点击统一范围、单指标柱金额标签、密度分行、选项卡切换、单测/UI 套件等；并断言 `.position(by:` 不在源码中，防止回退并列双柱） |
| 反面探针 | `python Tools/validate_project.py --self-test` | **79/79 proven falsifiable**（2.7.1 共 10 条探针：小时桶缺失/周裁切删除/月退回按天/点击回退整周/删除选项卡/回退并列双柱/收入标签删除/点击错行/单测删除/UI 测试删除） |
| 单元测试 | `ui-verify.yml` run `51906361536`（提交 `edc30c9aa9`） | **169 tests / 0 failures**、`** TEST SUCCEEDED **`（90.6 s）；其中 `StatisticsV271Tests` **6/6 通过**：日 24 小时桶+顶部全天、周 7 天点周五只含周五、月自然周裁切（2026-12 为 5 桶、2021-02 为 4 桶、2026-03 为 6 桶、闰年 2/29 右边界为 3/1）、年 12 月点某月只含该月、四期桶合计=顶部=统一财务 API、横轴短标签与金额两位小数含 `¥0.00` 正则 |
| 模拟器 UI 测试 | 同上 run `51906361536` | **4 tests / 0 failures**、`** TEST SUCCEEDED **`（319.8 s）：`StatisticsV271UITests`（**145.4 s**）在 iPhone 17 Pro Max（iOS 26）真实界面用种子校园卡 7 笔逐项断言：日 24 小时支出柱金额（`00时 支出 ¥0.00`、`09时 支出 ¥12.00`、`11时 支出 ¥2.00`、`23时 支出 ¥0.00`）→ 切「收入」选项卡断言逐桶 `¥0.00` 且支出标签消失 → 切回「支出」点 09 时只显示 1 笔 ¥12.00/¥0.00/¥-12.00、点 11 时只显示 1 笔 ¥2.00 → 周 `周五 支出 ¥14.00`/`周四 支出 ¥11.55`、切收入验证后点周五仅 2 笔（¥14.00/¥0.00/¥-14.00，不是整周）、点周四仅 5 笔 → 月 `第4周 支出 ¥25.55` 等 5 周柱、切收入验证后点第4周 7 笔 → 年 `12月 支出 ¥25.55` 等 12 月柱、切收入验证后点 12 月 7 笔；同时回归 `BookkeepingV27UITests`（80.8 s + 33.7 s）与 `DocumentPickerImportUITests`（59.9 s，1116 笔 / 23 分类恢复全部通过） |
| 模拟器界面截图 | run `51906361536` 的 `UI-Screenshots` 与 `ui-test-diagnostics` | `build/v271_screenshots/` 共 9 张：`v271-01-day-24hour-expense-tab.png`（支出选项卡 3 行 × 8 时，`00时…23时` 完整，每柱独占一格、金额无重叠）、`v271-01b-day-income-tab.png`（收入选项卡逐桶 `¥0.00`）、`v271-02-day-09hour-drilldown.png`、`v271-03-week-7days-bar-amount-labels.png`（`周一…周日`，`¥11.55`/`¥14.00` 柱顶）、`v271-04-week-friday-drilldown.png`、`v271-05-month-weekly-bar-amount-labels.png`（`第1周…第5周`）、`v271-06-month-week4-drilldown.png`、`v271-07-year-12months-bar-amount-labels.png`（2 行 × 6 月）、`v271-08-year-december-drilldown.png`；`build/v271_tab_shots/{ui_dark,ui_light,ui_home}.png` |
| 未签名 IPA | `build-unsigned-ipa.yml` run `51909024848`（提交 `edc30c9aa9`） | `** BUILD SUCCEEDED **`；`build/EnergyLedger-unsigned.ipa` **3,665,985 字节**（3.50 MB）、21 条目、主二进制 8,551,744 B（含 `hourlySummaries`/`weeklySummariesInMonth`/`trendMetric` 符号，不含 `XCTest` 测试代码）、`Assets.car` 1,592,456 B、`AppIcon60x60@2x.png` 34,741 B / iPad 51,496 B（图标未改） |

**验证期间修复的真实问题**（均非“改测试凑绿”）：① 初版误把支出/收入做成并列双柱，用户指出「很挤，可以按选项卡切换」→ 改为右上角「支出 / 收入」分段选项卡单柱，日布局放宽到 3 行 × 8 时、标签宽度 `max(12, slot*0.90)`，并加静态断言禁止 `.position(by:` 回退；② 线框旧断言 11 处与新 2.7.1 语义不一致（如 V22 第4周应为 12-21 的 50 + 12-23 的 20 + 12-24 的 30 = 100；V27 测试助手默认 12 点导致日范围偏移、全年合计应为 1209；`StatisticsTests` 需用 `startOfDay`）；③ Swift Charts 辅助功能树需要透明逐桶元素暴露金额；④ `DocumentPickerImportUITests` 偶发首击被系统选择器过渡吞掉 → 稳定等待 + 每轮重新查询元素点击（最多 5 次）；⑤ 统计 UI 测试的单向滚动在切换周期后内容高度收缩时把页面推到底部 → 改双向小幅拖动 + 先等待元素出现；⑥ 云端模拟器 `bootstatus -b` 超时后设备已 Booted 使 `boot` 返回 405 → `.github/workflows/ui-verify.yml` 改为强制 `shutdown <udid>` 再冷启动（最多 3 轮 × 180 s），修复连续两次基础设施卡死。

### 六、2.7.1 诚实边界

- **真机**：全部验证在 iOS 26 模拟器（Xcode 26.3，iPhone 17 Pro Max，440×956 pt）完成；**未在真实 iPhone 上安装/运行**，未签名 IPA 不能直接装未越狱真机。
- **不同屏宽**：仅验证了 iPhone 17 Pro Max 模拟器宽度（布局由 `GeometryReader` 动态计算 `slot` 与 `labelWidth`），未实测其它机型/横屏/最大动态字体档位。
- **视觉检查**：基于模拟器真实截图目检与 UI 自动化元素坐标/文案断言，不含人工主观评分。
- **数据**：UI 测试使用真实校园卡截图经 Vision OCR 入库的 7 笔（12-24 ¥11.55 / 12-25 ¥14.00，合计 ¥25.55）；单测另覆盖 4 周/5 周/6 周月份与闰年边界。

## 2.8 升级要点（淘宝闪购与微信收款 OCR 专项适配、每日消费日历轻点详情）

### 一、统一 OCR 页面感知分流（不再所有截图共用通用关键词）

新增 `ScreenshotRecognitionService`，由 `TransactionParser.parse`、`TransactionService.process`、`ImageTransactionRecognitionService.recognize` 统一调用。`detectPageKind(lines:)` 先按页面结构判定类型，再分流到专用解析器，统一产出 `TransactionDraft`，由 `TransactionIngestionService.ingest` 写入 SwiftData：

| 页面类型 | 解析器 | 关键行为 |
|---|---|---|
| 淘宝闪购订单页 | `TaobaoFlashOrderParser` | 按 OCR `boundingBox.midY` 与水平带合并文本，完整保留括号门店名；金额只取「实付」 |
| 微信收款结果页 | `WeChatReceiptParser` | 强收入语义优先，金额取主体大号金额、排除零钱余额，时间优先「收款时间」 |
| 校园卡流水页 | `CampusCardOCRService` | 保持原有坐标切分多笔逻辑 |
| 微信付款 / 支付宝 / 通用页 | `TransactionParser.parseCore` | 保持原有规则与方向优先级 |
| 非交易页面 | — | 拒绝入账 |

交易方向优先级统一为：**页面明确交易方向 > 主体提示文字 > 交易状态 > 普通关键词**；`TransactionDirectionClassifier.strongIncomeKeywords` 增加 `你已收款`、`已收款`、`资金已存入零钱`、`你收到了`、`已收到款项`，确保明确收入语义压过「转账时间」「零钱」。

### 二、两张真实截图 OCR 实测结果

均使用用户提供的原始 PNG（`Tests/Fixtures/taobao_flash_order.png` 1320×2868、`wechat_receipt.png` 1320×2868），经 Apple Vision `.accurate` 真实识别后直接自动入账，不弹核实页、不要求手动确认：

| 截图 | 平台 | 商户/对方 | 类型 | 金额 | 分类 | 账户 | 时间 / 状态 | 来源 |
|---|---|---|---|---|---|---|---|---|
| 淘宝闪购订单详情（`IMG_9879.PNG`） | 淘宝闪购 | **张正发茶餐厅（西青大学城店）** | 支出 | **¥15.30**（实付） | 餐饮美食 | — | 截图时间 / 已完成 | 淘宝闪购截图 |
| 微信收款结果（`IMG_9883.PNG`） | 微信 | 微信收款（不编造对方） | 收入 | **¥14.70** | 资金往来 | 微信零钱 | **2026-12-26 18:15:27**（收款时间，优先于转账时间 18:15:21）/ 已收款 | 微信收款截图 |

- 淘宝闪购金额严格取「实付」，排除「总优惠 ¥46.2」「再下单 34.7 元」「15.3/100 元」「实付满 15 元」；商户黑名单覆盖「复制」「联系商家」「再买一单」「订单已送达」「订单信息」「价格明细」「评价」等按钮与状态词。
- 微信收款真实 Vision OCR 在深色页将 `¥` 误读为 `·14.70`，`WeChatReceiptParser.amountPattern` 允许货币符号被 OCR 误读为 `[¥￥·•∙・]`，但严格要求两位小数并用坐标带排除「零钱余额」、状态栏时间与日期。
- `TransactionDraft.sourceLabel` 新增精准来源标签；收入统一设 `includeInBudget = false`（微信收款不进入预算支出，但进入收入统计）。

### 三、每日消费日历交互与详情

- `StatisticsView` 日历单元格改为 SwiftUI `Button` + `.contentShape(Rectangle())` + `accessibilityIdentifier("calendar-day-\(cell.day)")`，**零消费日期同样可轻点**（无需长按、无需二次「查看」按钮），点后立即 `.sheet` 打开当天明细。
- `StatisticsViewModel.select(day:)` 使用本地时区自然日半开区间 `[startOfDay, 次日 startOfDay)` 查询交易，汇总调用 `FinanceCalculationService.calculateStatisticsRangeSummary`，标题由 `StatisticsService.dayDetailTitle(for:)` 生成（如 `2026年12月25日 星期五`）。
- 详情顶部四项指标：**当日总支出 / 当日总收入 / 当日净结余 / 当日交易笔数**；下方列出当天全部交易；空白日期显示 `¥0.00` 与「这一天还没有记账记录」。
- 金额全程 `Decimal`，退款冲减支出，转账与方向未知记录不参与收支预算；日历随真实账单实时刷新。

### 四、2.8 验证数据

| 项目 | 运行 | 结果 |
|---|---|---|
| 静态验收 / 反面探针 | `python Tools/validate_project.py` / `--self-test` | **96/96 PASS**，**89/89 proven falsifiable**（新增 7 条 2.8 断言与 9 条 2.8 反面探针） |
| 单元测试 | 最终 `ui-verify.yml` run `52116554573`（提交 `79c8018e58`） | **174 tests / 0 failures**、`** TEST SUCCEEDED **`（93.847 s / 99.581 s）；`ScreenshotRecognitionV28Tests` 5/5、`OCRIntegrationTests` 真实截图清单全部通过；`testBothRealScreenshotsFeedUnifiedFinanceAndDailyCalendar` 实测首页本月支出 ¥15.30、本月收入 ¥14.70、净结余 ¥-0.60 |
| 模拟器 UI 测试 | 最终 run `52116554573`（提交 `79c8018e58`） | **5 tests / 0 failures**、`** TEST SUCCEEDED **`（356.228 s）：`DailyCalendarV28UITests` **43.418 s 通过**（轻点淘宝支出日断言 `总支出 ¥15.30 / 总收入 ¥0.00 / 净结余 ¥-15.30 / 交易笔数 1 笔` 与完整店名；轻点 12-26 微信收款日断言 `总支出 ¥0.00 / 总收入 ¥14.70 / 净结余 ¥14.70 / 1 笔`；轻点空白日断言 `¥0.00` 与「这一天还没有记账记录」）、`DocumentPickerImportUITests` **65.829 s 通过**（1116 笔 / 23 分类恢复）、`StatisticsV271UITests` **142.772 s**、`BookkeepingV27UITests` 2/2（70.745 s + 33.463 s） |
| 未签名 IPA | `build-unsigned-ipa.yml` run `52126541864` | `** BUILD SUCCEEDED **`；`build/EnergyLedger-unsigned.ipa` **3,697,004 B**（3.54 MB）、21 条目、主二进制 8,684,088 B（含 `TaobaoFlashOrderParser`/`WeChatReceiptParser`/`ScreenshotRecognitionService`/`dayDetailTitle`/`淘宝闪购截图`/`微信收款截图`/`这一天还没有记账记录`，不含 `XCTest`）、`Assets.car` 1,592,456 B、`AppIcon60x60@2x.png` 34,741 B / `AppIcon76x76@2x~ipad.png` 51,496 B（图标与 2.7.1 完全一致） |
| 截图 | 最终 run `52116554573` → `build/v28_screenshots/` | `v28-01-taobao-expense-day.png`、`v28-02-wechat-income-day.png`、`v28-03-empty-calendar-day.png` 与 `ui_dark.png` / `ui_light.png` / `ui_home.png` |

**验证期间修复的真实问题**：① `WeChatReceiptParser` `zone.max` 返回可选导致编译错误 → `guard let best = ... else`；② 真实 Vision OCR 把 `¥14.70` 读成 `·14.70` → 扩展货币符号容错并补结构化单测；③ `DailyCalendarV28UITests` 未滚动到 `LazyVGrid` 日历单元格导致元素不存在 → 先滚动到日历格；④ `DocumentPickerImportUITests` 在 2.8 把两张截图放入 Documents 后图标网格变 2×2，iOS 26 系统选择器间歇性吞点击（失败合成事件证实 5 次点击均无回调）→ 先尝试搜索框过滤（run `52110419921` 证明搜索态默认 Recents 作用域 + QuickType 教学层导致失效，已回退），最终改为「取消关闭 → 重新打开选择器」重置系统选择器内部状态，最多 3 轮 × 4 次轮换点击缩略图中心 / 整格中心并保留确认按钮兜底，run `52116554573` 真实选择恢复全部通过。

### 五、2.8 诚实边界

- **真机**：全部验证在 iOS 26 模拟器（Xcode 26.3，iPhone 17 Pro Max，440×956 pt）完成；**未在真实 iPhone 上安装/运行**，未签名 IPA 不能直接装未越狱真机。
- **不同屏宽 / 字体**：仅验证该模拟器宽度，未实测其它机型、横屏、最大动态字体；App 图标保持用户原始资产，未做任何修改。
- **OCR 依赖**：识别依赖 Apple Vision 真实文本、boundingBox 与页面结构；截图风格/系统语言变化可能仍需新增专用解析器。

## 2.9 升级要点（微信红包与三位数及以上转账收款 OCR 专项修复）

### 一、三个真实根因（基于两张原图原生 Vision OCR 探针实锤，非猜测）

| 用户反馈问题 | 真实 Vision OCR 输出 | 原代码失败根因 |
|---|---|---|
| 红包判为支出 | `计1王振发出的红包`、`新年快乐`、`0.86 =`、`已存入零钱，可直接提现＞`、`领取22/28个`，**全文不含「微信」二字** | `detectPageKind` 无红包分支而返回 `.generic` → `parseCore` 方向 `.unknown` → `TransactionService.process` 将 `.unknown` 默认改写为 `.expense`；商户落入祝福语或列表昵称 |
| 红包金额取错（列表他人金额） | 顶部主金额为 **`0.86 =`**（金色「元」被 OCR 成 `=`，h=0.0594，居中 x=0.37）；列表右侧金额为 `0.86元` / `2.44元` / `3.33元`（minX=0.85） | 通用 `detectAmount` 不给 `=` 金额单位分，`0.86` 得分仅 `0.315`，反被列表中带「元」的 `2.44元` / `3.67元`（约 0.69）压过 |
| ¥520.00 显示「金额待补充」 | 白底 ¥ 被 Vision 识别为 **`***`**：主金额行是 **`*520.00`**（h=0.0559，位于 `你已收款` y=0.7395 与 `零钱余额` y=0.6303 之间） | `WeChatReceiptParser` 货币前缀白名单不含 `*`（2.8 深色页恰好读成 `·` 才通过）；若走通用 `parseCore`，`*520.00` 缺 `¥`/`元` 得分仅 `0.39 < 0.45`，被 `ScreenshotRecognitionService.draft` 的 `amountScore >= 0.45` 门槛清空为 nil |

### 二、微信专用统一识别架构（WeChatScreenshotParser，严格按 6 级优先级）

1. `WeChatRedPacketDetailParser`（红包详情页：含 `发出的红包` 标题 + 领取人数/列表结构）：
   - **方向与发送者**：标题 `(.+?)发出的红包` 前缀为 `你/我/您/本人` 或空 → 当前用户发出，**支出**；前缀为其他昵称（如 `计1王振`）→ 对方发出，**收入**，商户 = 完整前缀原文（不凭空拆分姓名与群名）；无法识别发送者时记 `未知发送者` 但不丢金额。
   - **金额坐标带**：只取标题下方、「已存入零钱 / 可直接提现」上方、领取列表锚点之上的**居中大号主金额**（`midX` 0.20–0.80 且 `minX < 0.65`），列表右侧金额与列表时间（如 `01-01 08:55`）一律排除；祝福语存 `remark`。
2. `WeChatRedPacketParser`（红包领取成功页 / 普通红包页，含 `恭喜发财 + 已存入零钱` 无「红包」字样兜底）：收入分类 `红包收入`，对方识别不到记 `未知发送者`。
3. `WeChatTransferReceiptParser`（微信转账收款页：`你已收款` + `转账时间` / `收款时间`）：方向固定收入、账户 `微信零钱`、平台 `微信`、分类 `转账收入`、`includeInBudget = false`（不进预算支出）；时间严格优先 `收款时间` 再退 `转账时间`。
4. `WeChatReceiptParser`（普通微信收款页，保留 2.8 原有实现）。
5. `WeChatPaymentParser`（普通微信付款页，封装 `parseCore`，确保原商户/单号/平台 `微信支付` 断言完全不变）。
6. 均不匹配 → 校园卡 / 支付宝 / 通用 `parseCore`。

**共享金额引擎 `WeChatAmountExtractor`**：
- 正则支持千分位与任意位数（`0.01`–`100000.00`、`1,520.00`）、裸整数大字体金额（`520`，仅 `height >= 0.030` 允许）、`元` 的 OCR 误读 `=` / `＝`，以及货币符号误读 `[¥￥*＊·•∙・]`；
- 同行相邻碎片合并（`¥` + `520.00`、`1,` + `520.00`、`52` + `0.00`），日期/时间字符串先剥离，排除含 `余额` / `时间` / `领取` / `提现` 等标签行。

### 三、交易方向统一规则与金额口径

- `TransactionDirectionClassifier` 新增强收入词（`收到红包`、`领取红包`、`红包已到账`、`你领取了红包`、`你已领取`），强支出词补充 `你发出的红包`、`已发送红包`；并对 `你发出的红包` 做主体优先判定（压过列表里 `XX领取了你的红包`）。
- `ParsedTransaction` 新增 `categoryHint`，`TransactionIngestionService` 与 `TransactionService.process` **两条入库链路共用同一分类提示解析**，红包收入稳定落 `红包收入`、转账收款稳定落 `转账收入`（新增默认收入分类种子，`ensureDefaults` 增量补齐不影响用户已有分类）。
- 收入统一 `includeInBudget = false`（不进预算消费），计入收入统计与日历收入。2.8 的 `wechat_receipt.png`（¥14.70，同样含转账/收款时间）按新优先级归入 `.weChatTransferReceipt`，分类由 2.8 允许的「资金往来 / 转账收入」统一为 `转账收入`。
- **金额存储审计（§六）**：全链路持久化字段 `Transaction.amount` 为 `Decimal`（非 Double）；备份/恢复模型 `BackupModels` 以十进制字符串 `String` 序列化金额，无损往返；首页、账单、统计、每日日历、预算、备份与恢复均走 `FinanceCalculationService` 同一口径，无需破坏性迁移库表。

### 四、2.9 测试矩阵

| 测试 | 内容 |
|---|---|
| 测试 A（真实图） | `wechat_red_packet.png`（IMG_0048）Vision OCR → 收入 ¥0.86、对方 `计1王振`、分类 `红包收入`、账户 `微信零钱`、来源 `微信红包截图`、自动入账，且两条入库链路均验证 |
| 测试 B（真实图） | `wechat_transfer_520.png`（IMG_0049）Vision OCR → 收入 ¥520.00、分类 `转账收入`、账户 `微信零钱`、收款时间 `2027-01-02 09:24:10`、自动入账、无 `金额待补充`（`hasAmount == true`） |
| 测试 C（边界金额） | `0.01`、`0.86`、`9.99`、`12.00`、`99.99`、`100.00`、`520.00`、`1000.00`、`10000.00`、`100000.00`；`¥`/`￥`/`元`/裸整数/千分位/`1,520.00`；`¥` 与数字分离、`1,` 与 `520.00` 拆块；右侧 `零钱余额 88888.88` 干扰 |
| 测试 D（反向归属） | 用户发出的红包（`你发出的红包`）记支出、收到红包记收入、用户支付转账（`转账给 李四` / `支付成功`）记支出、收到转账记收入 |
| 模拟器 UI 测试 | `RedPacketTransferV29UITests`：`ENERGYLEDGER_UITEST_SEED_V29=1` 从 `Documents/v29_fixtures/` 读取两张真实截图走 Vision OCR 入库，账单列表断言 `计1王振`（红包收入 · 收入）与 `微信收款`（转账收入 · 09:24 · 收入），页面无 `金额待补充` / `待核实` |

### 五、2.9 云端实测验证（run `53284391853`，提交 `3eabd32bc6`）

- **单元测试 179/179 通过（0 失败）**，耗时 108.369s，`TEST SUCCEEDED`；其中 `ScreenshotRecognitionV29Tests` **5/5 通过**（含测试 A 红包真实图、测试 B ¥520 真实图、测试 C 边界金额、测试 D 方向矩阵、统一财务与预算口径）。
- **UI 测试 `TEST SUCCEEDED`**：2.9 新增 `RedPacketTransferV29UITests` 真实 Vision OCR 自动入库并在账单页实拍通过（`+¥0.86 红包收入 计1王振`、`+¥520.00 转账收入 · 09:24 微信收款`、收入汇总 `¥520.86`、支出 `¥0.00`、无「金额待补充」）；`DocumentPickerImportUITests` 与校园卡照片导入回归通过；3 个固定 2026 年 12 月窗口的旧 UI 用例在非 12 月按设计 `XCTSkip`。
- 本地静态验收 `102/102 PASS`、反面探针 `97/97 proven falsifiable`；App 图标未修改。

## 编译与运行

1. 在 **macOS + Xcode 15.0+**（推荐 Xcode 16+ / iOS 26 SDK 以获得 Liquid Glass）打开 `EnergyLedger.xcodeproj`。
2. 选择 Target `EnergyLedger` → Signing & Capabilities → 选择你的 Development Team；**无需启用 App Groups**（`EnergyLedger.entitlements` 为空，支持免费 Apple ID 签名）。
3. 连接真实 iPhone（iOS 17.0+），选择设备后 `⌘R` 运行；如需分发，选择 `Any iOS Device` 后 Archive。
4. 首次启动会自动写入默认分类（2.1 起含「资金往来」支出/收入与「经营收入」共 22 项）。
5. 按 `Docs/快捷指令与背板双击配置教程.md` 创建快捷指令并绑定「轻点背面 → 轻点两下」。

### 命令行打包 IPA（仅 macOS）

```bash
TEAM_ID=你的10位TeamID bash Tools/build_ipa.sh
```

产出 `build/ipa/EnergyLedger.ipa` 与 `build/ipa_build_report.txt`（11 项产物级 PASS/FAIL 校验）。完整前置条件、Ad Hoc / Development / App Store / 手动签名与真机安装见 `Docs/IPA打包说明.md`。**Windows 无法本地生成真实可安装 IPA**，不会用伪装 zip 冒充；但**没有 Mac 也能打包**——用 GitHub Actions 云端 macOS runner + `Tools/make_signing_cert.sh` 在 Windows 生成签名证书，全链路见 `Docs/GitHub自动打包操作清单.md` 与 `Tools/github_ipa_pipeline.py`。

## 当前交付状态（诚实说明）

本次开发在 **Windows 沙箱** 完成，本机没有 Xcode / Swift 编译器 / iPhone 真机，因此编译与测试均在 **GitHub Actions `macos-15` + Xcode 26.3** 上执行：

- ✅ 工程与全部 Swift 源码已交付；本地静态验收 `59/59 PASS`，反面开关 `38/38` 可证伪（`python Tools/validate_project.py`、`python Tools/validate_project.py --self-test`）；含 2.4 图标像素断言（纯标准库解码 PNG：四角蓝色渐变、中心/¥ 采样点亮、亮像素占比）与「单图标装饰/旧卡片/单日桶」等负样本探针。
- ✅ 云端 **iOS 26 模拟器单元测试 128 个用例 / 0 失败**（run `51773547370`，提交 `2b76b73d71`，`** TEST SUCCEEDED **`），模拟器 Debug 构建 `** BUILD SUCCEEDED **`；含两张真实截图（美团外卖、学校食堂）的 Vision OCR 全链路测试、2.2 的 16 个用例，以及 2.4 新增的 `BookkeepingV24Tests` 12 个用例（七日区间/七点全在/仅今天/仅前三日/跨月跨年/闰年/统一口径/删空某天归零/XLSX 导入/跨午夜/单击下钻/全入口通知刷新）与改写后的账单日期标题收支用例。
- ✅ 云端在 iPhone 17 Pro Max 模拟器上完成启动与截图（run `51773547370`）：`ui_dark.png` 422K、`ui_light.png` 562K（首页「近 7 日消费趋势」在无数据时仍完整显示 12/19–12/25 七个日期刻度）、`ui_home.png` 3.7M（退出 App 后主屏实拍，新极简 ¥ 图标在系统圆角遮罩下的安装效果：纯蓝渐变 + 单个玻璃 ¥，无圆环/卡片/星芒/文字）。
- ✅ 云端 Release `iphoneos` 编译通过（run `51773547626`，提交 `2b76b73d71`），产出未签名 `build/EnergyLedger-unsigned.ipa`（2.49 MB / 2,612,716 字节）：21 个条目、主二进制 6,590,888 字节、`AppIcon60x60@2x.png`（120×120，19,111 字节）与 `AppIcon76x76@2x~ipad.png`（152×152，27,376 字节）、`Assets.car` 1,085,576 字节；解码 CgBI 后 120px/152px 图标像素与源 `AppIcon.png` 一致（四角蓝渐变、左撇高光 239,248,253、竖干 153,208,248）；Info.plist 含 `CFBundleIcons → CFBundlePrimaryIcon → CFBundleIconName = AppIcon` 及麦克风/语音/相机权限说明。
- ⏳ **真机背板双击端到端测试尚未执行**，需在真实 iPhone 上完成（见 `Docs/测试报告.md` 的待执行清单）；真机安装新图标与真机 Vision/相机/语音/背板链路未测（模拟器主屏已实拍）；未签名 IPA 无法安装到未越狱真机，需用自己的 Development Team 重新签名或用 `build-ipa.yml` 配置证书。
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
