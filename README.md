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
- **Liquid Glass 新 App 图标**（2.4 起已替换为「蓝色渐变背景 + 中央单个玻璃质感 ¥」极简图标，见 2.4 节；下方为 2.2 历史说明）：`Tools/make_app_icon.py` 程序化生成 1024×1024 RGB 不透明 PNG（2× 超采样 + SDF 抗锯齿）：蓝/冰蓝/青渐变底 + 倾斜磨砂玻璃卡片 + 透明货币圆环 + 玻璃 ¥ + 星芒；无透明背景、不预加圆角与白边，由系统圆角遮罩裁切；已替换 `Assets.xcassets/AppIcon.appiconset/AppIcon.png`，模拟器主屏实拍与未签名 IPA 内 `AppIcon60x60@2x.png` / `AppIcon76x76@2x~ipad.png` / `Assets.car` 均已核对。

## 2.4 升级要点（App 图标与首页、账单页面专项优化）

- **极简液态玻璃 ¥ 图标**：`Tools/make_app_icon.py` 重写为只画「蓝色渐变背景 + 居中单个玻璃质感 ¥」：浅蓝→科技蓝斜向渐变 + 左上柔光 / 右下冰蓝反光 + 轻微暗角与细腻颗粒；¥ 由两撇、竖、两横 5 段胶囊 SDF 合成（无圆环、无卡片、无星芒、无金币/钱包/银行卡、无任何文字），带落影、外晕、乳白→冰蓝本体渐变、外缘亮线、内缘高光与冷阴影、两撇细反光、横杠上沿高光和斜向光泽；输出 1024×1024 RGB 不透明 PNG（完整正方形、无预加圆角、无白边），`Assets.xcassets/AppIcon.appiconset/` 只保留 `AppIcon.png`（Contents.json 单图 1024）；模拟器主屏实拍与未签名 IPA 内解码像素均与源图一致。
- **首页近 7 日消费趋势彻底修复**：根因是 `DashboardViewModel.refresh()` 调用了 `StatisticsService.chartPoints(period: .day)` 只返回 1 个点，且全 0 时首页显示占位文字而非图表、无单击与刷新监听。现统一走 `FinanceCalculationService.sevenDayInterval(endingOn:calendar:)`（`Calendar` 取今天 `startOfDay` 向前推 6 天、`end` 为次日 00:00，半开区间，本地时区，不用 168 小时/字符串比较，正确处理跨月/跨年/闰年）→ `StatisticsService.sevenDayPoints(...)` **强制生成完整 7 个自然日数据点**再把真实账单按统一财务口径匹配到对应日期：无消费日期仍显示、金额为 0；只统计有效支出，收入不混入支出曲线，退款冲减支出不重复计算，转账/不计收支/失败/待处理记录排除，金额 `Decimal` 绘图时才转 `Double`；今天与前 6 天每点带 `start/end/drilldownTitle`。
- **趋势卡片保留既有风格并支持单击下钻**：始终渲染 7 个柱 + 7 个日期刻度（`AxisMarks(values: labels)`，不再出现「暂无消费记录」占位，全 0 时仅在图下给提示文案）；`chartOverlay` + `SpatialTapGesture` 单击某天数据点或日期（非长按、不与滚动冲突）→ `DashboardViewModel.select(point:)` → `TransactionDrilldownSheet` 展示该自然日真实账单。
- **全入口实时刷新与跨午夜滚动**：`DashboardViewModel.bind/refresh(now:calendar:)` 可注入时间/日历，`DashboardView` 监听 `.ledgerTransactionsDidChange`（手动新增/编辑/删除/改方向/改金额、双击背板截图 OCR、语音、照片、XLSX 导入、Excel 撤销等统一通知）、`.NSCalendarDayChanged` 与 `scenePhase == .active`，应用持续运行跨午夜后 7 日窗口自动前移。
- **账单页移除顶部大型今日收支卡片**：`TransactionsView.dailySummaryCard` / `dayMetric` 及 `TransactionViewModel.summaryDate/dayExpense/dayIncome/dayNet/dayTransactionCount/stepSummaryDay/goToTodaySummary/handleDayChanged` 与相关跨日监听全部删除（不是隐藏/缩小）；页面结构为顶部导航 → 日期分组标题及当日收支 → 当日账单 → 下一日期分组。
- **每日收支移至日期分组标题右侧**：`TransactionSection` 新增 `expense/income/showsDailyTotals`，`TransactionViewModel.refresh()` 对每个自然日调用 `FinanceCalculationService.dayInterval` → `closedRange` → `summary(transactions:categories:in:calendar:)` 计算（不受筛选影响、空为 ¥0.00、待核实但已入账且方向明确按方向计入、方向未知/转账不计、退款冲减支出、`includeInIncomeExpense` 遵循）；标题行 `HStack` 左「12月25日 星期五」、右「收入 ¥…（绿） 支出 ¥…（红）」，单行、日期 `layoutPriority(1)` 优先完整、金额 `minimumScaleFactor(0.6)` 可缩不换行；「按金额排序」分组 `showsDailyTotals = false`。
- **统一财务计算逻辑**：首页趋势与今日/月统计、账单每日汇总、统计页、预算页全部调用 `FinanceCalculationService` 同一口径；测试断言同一天账单列表支出 = 统计页支出 = 预算口径支出 = 首页趋势数据点。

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
