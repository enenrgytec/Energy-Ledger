#!/usr/bin/env python3
"""Energy Ledger 工程静态验收（Windows 无 Xcode 时的可证伪静态检查）。

包含：
- pbxproj 引用闭合性（正向 + 反向：磁盘文件与工程引用一一对应）
- UID 唯一性、Swift 括号/引号配平
- 货币类型、私有 API、日志泄漏、关键技术符号检查
- 资源（颜色集 / AppIcon / Info.plist / Entitlements）检查
- --self-test：在临时副本上逐条注入缺陷，证明每条断言真的能 FAIL（反面开关）
"""
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import plistlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "EnergyLedger"
PROJ = f"{APP}.xcodeproj/project.pbxproj"


def strip_swift_comments_and_strings(src):
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            while i < n and src[i] != '\n':
                i += 1
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            i += 2
            while i + 1 < n and not (src[i] == '*' and src[i + 1] == '/'):
                i += 1
            i += 2
        elif c == '"':
            i += 1
            while i < n:
                if src[i] == '\\':
                    i += 2
                elif src[i] == '"':
                    i += 1
                    break
                else:
                    i += 1
            out.append('""')
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def read_swift_files(root):
    result = {}
    for base in (os.path.join(root, APP), os.path.join(root, "Tests", "EnergyLedgerTests")):
        for dirpath, _, names in os.walk(base):
            for name in sorted(names):
                if name.endswith(".swift"):
                    full = os.path.join(dirpath, name)
                    rel = os.path.relpath(full, root).replace(os.sep, "/")
                    with open(full, "r", encoding="utf-8") as f:
                        result[rel] = f.read()
    return result


def parse_pbxproj(text):
    # 解析 PBXFileReference / PBXGroup 的 path 与 children
    file_refs = {}
    groups = {}
    for block in re.finditer(r'([0-9A-F]{24})(?:\s*/\*.*?\*/)?\s*=\s*\{(.*?)\};', text, re.S):
        ident, body = block.group(1), block.group(2)
        if 'isa = PBXFileReference;' in body:
            m = re.search(r'path\s*=\s*"([^"]+)"', body)
            file_refs[ident] = m.group(1) if m else None
        elif 'isa = PBXGroup;' in body:
            m = re.search(r'path\s*=\s*"([^"]+)"', body)
            ch = re.search(r'children\s*=\s*\((.*?)\);', body, re.S)
            children = re.findall(r'([0-9A-F]{24})', ch.group(1)) if ch else []
            groups[ident] = (m.group(1) if m else "", children)
    root_id = re.search(r'rootObject\s*=\s*([0-9A-F]{24})', text)
    main_group = re.search(r'mainGroup\s*=\s*([0-9A-F]{24})', text)
    object_ids = set(re.findall(r'^\t\t([0-9A-F]{24})(?:\s*/\*.*?\*/)?\s*=\s*\{', text, re.M))
    build_file_refs = re.findall(r'isa = PBXBuildFile; fileRef = ([0-9A-F]{24});', text)
    sources_blocks = re.findall(r'isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);', text, re.S)
    return {
        "file_refs": file_refs,
        "groups": groups,
        "root_id": root_id.group(1) if root_id else None,
        "main_group_id": main_group.group(1) if main_group else None,
        "object_ids": object_ids,
        "build_file_refs": build_file_refs,
        "sources_build_files": set(re.findall(r'([0-9A-F]{24})', " ".join(sources_blocks))),
    }


def resolve_paths(model):
    resolved = {}

    def walk(gid, prefix):
        if gid not in model["groups"]:
            return
        name, children = model["groups"][gid]
        here = os.path.join(prefix, name) if name else prefix
        for child in children:
            if child in model["groups"]:
                walk(child, here)
            elif child in model["file_refs"] and model["file_refs"][child] is not None:
                resolved[child] = os.path.join(here, model["file_refs"][child]).replace(os.sep, "/").lstrip("/")

    walk(model["main_group_id"], "")
    return resolved


def run_checks(root):
    checks = []

    def check(name, ok, detail=""):
        checks.append((name, bool(ok), detail))

    proj_path = os.path.join(root, PROJ)
    if not os.path.exists(proj_path):
        check("xcodeproj exists", False, PROJ)
        return checks
    with open(proj_path, "r", encoding="utf-8") as f:
        pbx = f.read()
    model = parse_pbxproj(pbx)
    resolved = resolve_paths(model)

    check("pbxproj rootObject exists", model["root_id"] in model["object_ids"])
    check("pbxproj mainGroup is a group", model["main_group_id"] in model["groups"])
    check("pbxproj resolved fileRefs non-empty", len(resolved) >= 50, f"resolved={len(resolved)}")
    # 所有 PBXFileReference 对应磁盘文件存在
    missing = [p for p in resolved.values() if not os.path.exists(os.path.join(root, p)) and not p.endswith(".app") and not p.endswith(".xctest")]
    check("pbxproj fileRefs all exist on disk", not missing, str(missing[:5]))
    # PBXBuildFile 全部指向已定义的 fileRef
    dangling = [i for i in model["build_file_refs"] if i not in model["file_refs"]]
    check("PBXBuildFile no dangling fileRef", not dangling, str(dangling[:5]))
    # 磁盘 .swift 全部被 Sources phase 引用（反向检查）
    disk_swift = set(read_swift_files(root).keys())
    bf_by_id = {}
    for m in re.finditer(r'([0-9A-F]{24})\s*/\*.*?\*/\s*=\s*\{isa = PBXBuildFile; fileRef = ([0-9A-F]{24});', pbx):
        bf_by_id[m.group(1)] = m.group(2)
    compiled = {resolved[bf_by_id[bid]] for bid in model["sources_build_files"]
                if bid in bf_by_id and bf_by_id[bid] in resolved}
    orphan = sorted(disk_swift - compiled)
    check("all Swift files compiled (reverse)", not orphan, str(orphan[:5]))
    check("no compiled file missing from disk", not sorted(compiled - disk_swift))
    # UID 唯一性
    defs = re.findall(r'^\t\t([0-9A-F]{24})\s*/\*', pbx, re.M)
    check("pbxproj object UIDs unique", len(defs) == len(set(defs)), f"defs={len(defs)} unique={len(set(defs))}")

    swift = read_swift_files(root)
    all_code = "\n".join(swift.values())
    stripped = {k: strip_swift_comments_and_strings(v) for k, v in swift.items()}

    # 括号配平 + 无中文弯引号
    unbalanced = []
    smart_quotes = []
    for rel, code in stripped.items():
        for op, cl in [("{", "}"), ("(", ")"), ("[", "]")]:
            if code.count(op) != code.count(cl):
                unbalanced.append(f"{rel}:{op}{cl}={code.count(op)}/{code.count(cl)}")
        if any(ch in code for ch in "“”‘’"):
            smart_quotes.append(rel)
    check("Swift brackets balanced", not unbalanced, str(unbalanced[:5]))
    check("Swift no smart quotes", not smart_quotes, str(smart_quotes[:5]))

    # 金额必须 Decimal
    money_double = re.findall(r'\bvar\s+(amount|balance|used|remaining|totalExpense|totalIncome)\s*:\s*Double', all_code)
    check("money fields use Decimal (not Double)", not money_double, str(money_double[:5]))
    # 禁止私有 API 与直接监听背板
    forbidden = re.findall(r'IOHIDEvent|_UIBackTap|SpringBoard|SBBackTap|performSelector\(NSSelectorFromString', all_code)
    check("no private API / back-tap listener", not forbidden, str(forbidden[:5]))
    # 不打印完整交易信息
    prints = [rel for rel, code in swift.items() if re.search(r'\bprint\s*\(', code)]
    check("no print() leaking transactions", not prints, str(prints[:5]))
    # 关键能力符号
    required = [
        "VNRecognizeTextRequest", "IntentFile", "openAppWhenRun = false", "AppShortcutsProvider",
        "PersistenceController.shared", "AES.GCM.seal", "SHA256.hash", "minimumTextHeight",
        "automaticallyDetectsLanguage = true", "LAContext", "Decimal(string:", "Chart(",
        "glassEffect", "PendingTransaction", "duplicateTimeWindow", "findRelatedOriginalExpense"
    ]
    absent = [s for s in required if s not in all_code]
    check("required capability symbols present", not absent, str(absent))
    # iOS 18 门控
    check("automaticallyDetectsLanguage gated by iOS 18", "#available(iOS 18.0, *)" in all_code)
    # 资源完整性
    colors_dir = os.path.join(root, APP, "Resources", "Assets.xcassets", "Colors")
    used_colors = set(re.findall(r'Color\("([^"]+)"\)', all_code))
    missing_colors = [c for c in used_colors if not os.path.isdir(os.path.join(colors_dir, f"{c}.colorset"))]
    check("all named colors defined", not missing_colors, str(missing_colors))
    # 回归守卫：Colors 目录缺少 Contents.json 会导致 actool 跳过全部颜色资源，
    # 使 Color("...") 解析为透明，进而造成文字/图标/图表不可见。
    check("Colors folder has Contents.json",
          os.path.isfile(os.path.join(colors_dir, "Contents.json")), "Assets.xcassets/Colors/Contents.json")
    ordered = []
    for name in ("EnergyBlue", "EnergyBlueSoft", "ExpenseRed", "IncomeGreen",
                 "AppBackground", "CardBackground", "PrimaryText", "SecondaryText", "Separator"):
        cp = os.path.join(colors_dir, f"{name}.colorset", "Contents.json")
        if not os.path.isfile(cp):
            ordered.append(name + ":missing")
            continue
        try:
            entries = json.load(open(cp, encoding="utf-8"))["colors"]
            if "appearances" in entries[0]:
                ordered.append(name + ":dark-first")
        except Exception:
            ordered.append(name + ":invalid")
    check("colorsets Any-first Dark-second", not ordered, ",".join(ordered))
    check("AppTheme uses dynamic UIColor provider",
          "UIColor { traits in" in swift.get(f"{APP}/App/AppTheme.swift", ""), "dynamic light/dark colors")
    check("RootView uses native TabView",
          "TabView(selection:" in swift.get(f"{APP}/Views/RootView.swift", ""), "native tab bar hit-testing")
    icon = os.path.join(root, APP, "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
    icon_ok = False
    icon_opaque = False
    if os.path.exists(icon):
        with open(icon, "rb") as f:
            head = f.read(26)
        if head[:8] == b"\x89PNG\r\n\x1a\n":
            w, h = struct.unpack(">II", head[16:24])
            icon_ok = (w, h) == (1024, 1024)
            # PNG IHDR color type: 2 = truecolor RGB（无 alpha，整张不透明）→ 无透明背景、无预加圆角白边
            icon_opaque = icon_ok and head[25] == 2
    check("AppIcon is 1024x1024 PNG", icon_ok)
    check("AppIcon is opaque RGB without alpha (full-bleed square, no pre-rounded corners)", icon_opaque,
          "PNG color type must be 2 (RGB); RGBA/transparent corners are rejected")
    icon_script = os.path.join(root, "Tools", "make_app_icon.py")
    icon_script_text = open(icon_script, encoding="utf-8").read() if os.path.isfile(icon_script) else ""
    check("AppIcon drawn by Liquid Glass generator (no legacy E glyph)",
          "Liquid Glass" in icon_script_text and "render_icon" in icon_script_text
          and "sd_round_rect" in icon_script_text and os.path.getsize(icon) > 200_000,
          "Tools/make_app_icon.py + opaque icon > 200KB")
    plists_ok = True
    for rel in [f"{APP}/Info.plist", f"{APP}/EnergyLedger.entitlements", f"{APP}/Resources/PrivacyInfo.xcprivacy"]:
        try:
            with open(os.path.join(root, rel), "rb") as f:
                plistlib.load(f)
        except Exception:
            plists_ok = False
    check("plist XML valid", plists_ok)
    ent_path = os.path.join(root, APP, "EnergyLedger.entitlements")
    with open(ent_path, "rb") as f:
        ent = plistlib.load(f)
    # 免费签名兼容：不得存在任何 App Groups entitlement 或容器 URL 依赖
    app_group_hits = []
    if "com.apple.security.application-groups" in ent:
        app_group_hits.append("entitlements")
    group_tokens = ("group.com.energyledger.app", "forSecurityApplicationGroupIdentifier", "groupContainer:")
    for rel, code in stripped.items():
        if any(token in code for token in group_tokens):
            app_group_hits.append(rel)
    check("no App Groups dependency (free-signing compatible)", not app_group_hits, str(app_group_hits))
    check("no standalone App Intents extension target", "app-intents-extension" not in pbx)
    check("App Intent uses shared ModelContainer",
          "PersistenceController.shared" in swift.get(f"{APP}/Intents/EnergyScreenshotImportIntent.swift", ""))
    # 测试夹具清单
    manifest = os.path.join(root, "Tests", "Fixtures", "manifest.json")
    check("OCR fixture manifest present", os.path.exists(manifest))

    # ===== 2.0 能力静态断言 =====
    def src(rel):
        return swift.get(f"{APP}/{rel}", "")

    planning = src("Models/PlanningModels.swift")
    direction = src("Services/TransactionDirectionClassifier.swift")
    merchant = src("Services/MerchantRecognitionService.swift")
    finance = src("Services/FinanceCalculationService.swift")
    category = src("Services/CategoryClassifier.swift")
    tx_service = src("Services/TransactionService.swift")
    tx_model = src("Models/Transaction.swift")
    excel = src("Services/ExcelImportService.swift")
    zip_reader = src("Services/XLSX/ZipArchiveReader.swift")
    xlsx_reader = src("Services/XLSX/XLSXWorkbookReader.swift")

    check("2.0 core service files present",
          all(len(text) > 200 for text in [planning, direction, merchant, finance, excel, zip_reader, xlsx_reader]),
          "planning/direction/merchant/finance/excel/xlsx")
    check("2.0 direction separates from category with unknown lane",
          all(token in direction for token in ["enum TransactionDirection", "case expense", "case income",
                                               "case refund", "case transfer", "case unknown"])
          and "case unknown" in tx_model,
          "direction enum + TransactionType.unknown")
    check("2.0 direction strips income label noise",
          "incomeEvidenceText" in direction and "收款(?:方|商户" in direction,
          "收款方/收款商户 must not be income evidence")
    check("2.2 valid amount auto-posts without verification gate",
          "let autoPosted = hasValidAmount && !isPendingPayment" in tx_service
          and "verificationStatus: autoPosted ? .confirmed : .needsReview" in tx_service
          and "let resolvedType: TransactionType = rawType == .unknown && effectiveAmount != nil ? .expense : rawType" in tx_service
          and 'let resolvedMerchant = parsed.merchant ?? "未知商户"' in tx_service
          and "NotificationCenter.default.post(name: .ledgerTransactionsDidChange, object: nil)" in tx_service
          and "enum ImportOutcome" in tx_service and "case needsReview(Transaction)" in tx_service,
          "amount-valid auto post; unknown direction defaults to expense; needsReview only for missing amount / pending")
    parser_src = src("Services/TransactionParser.swift")
    check("2.2 parser autoPostable only requires a valid amount (no confidence/merchant gate)",
          "let autoPostable = amountResult.value != nil" in parser_src
          and "&& statusResult.status != .failed" in parser_src
          and "&& statusResult.status != .pending" in parser_src
          and "&& page != .pendingPayment" in parser_src
          and "&& page != .failure" in parser_src
          and 'warnings.append("综合识别可信度不足，仍按有效金额入账")' in parser_src
          and "blocking.append(\"未识别到有效金额\")" in parser_src,
          "only valid amount + not failed/pending page gates auto post")
    merchant_extract = src("Services/MerchantExtractionService.swift")
    check("2.2 merchant extraction uses OCR coordinates and page structure",
          all(token in merchant_extract for token in [
              "boundingBox", "static func sortedTopToBottom", "sectionLines", "sameRowMerchant",
              "inlineMerchant", "static let statusBlacklist", "explicitLabeledMerchant",
              "static func extract(", "MerchantExtractionResult"])
          and "MerchantExtractionService.extract(" in parser_src,
          "coordinate-aware merchant extraction with priority ladder")
    required_blacklist = ["处理中", "支付中", "支付成功", "商家已接单", "骑手正在赶往商家", "骑手已取货",
                          "配送中", "预计送达", "订单已完成", "退款处理中", "联系商家", "联系骑手",
                          "申请售后", "订单详情", "更多", "分享"]
    check("2.2 status blacklist words can never become merchants",
          all(f'"{w}"' in merchant_extract for w in required_blacklist)
          and "static let statusBlacklist: [String] = [" in merchant_extract,
          "specified status/action words blacklisted")
    check("2.2 natural day/week/month/year intervals use Calendar half-open ranges",
          all(token in finance for token in [
              "static func dayInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval",
              "static func weekInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval",
              "let daysFromMonday = (weekday + 5) % 7",
              "static func monthInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval",
              "static func yearInterval(for date: Date = Date(), calendar: Calendar = .current) -> DateInterval",
              "static func closedRange(_ interval: DateInterval) -> ClosedRange<Date>",
              "averageMonthlyExpense: roundCurrency(totalExpense / Decimal(months))"])
          and "static func weekRange(for date: Date = Date(), calendar: Calendar = .current) -> ClosedRange<Date>" in finance,
          "natural period intervals in FinanceCalculationService")
    stats_src = src("Services/StatisticsService.swift")
    check("2.2 statistics chart buckets follow natural periods (1 / 7 / monthDays / 12)",
          all(token in stats_src for token in [
              "drilldownTitle", "return (0..<7).map { offset in",
              "let dayCount = calendar.range(of: .day, in: .month, for: interval.start)?.count ?? 30",
              "return (0..<12).map { offset in",
              "let interval = FinanceCalculationService.dayInterval(for: anchor, calendar: calendar)"])
          and "range(for period: StatisticsPeriod" in stats_src,
          "day=1, week=7, month=real days, year=12")
    stats_view = src("Views/Statistics/StatisticsView.swift")
    check("2.2 chart single-tap drilldown (SpatialTapGesture) with no long-press/chartXSelection",
          all(token in stats_view for token in ["chartOverlay", "SpatialTapGesture()", ".gesture(", "handleTrendTap", "CategoryDonutChart"])
          and "chartXSelection" not in stats_view and "onLongPressGesture" not in stats_view,
          "single tap selects date point / category")
    tx_vm = src("ViewModels/TransactionViewModel.swift")
    tx_view = src("Views/Transactions/TransactionsView.swift")
    check("2.2 transactions page daily summary reads real database with unified rules",
          all(token in tx_vm for token in [
              "FinanceCalculationService.dayRange(for: summaryDate, calendar: calendar)",
              "dayExpense = daySummary.totalExpense", "dayIncome = daySummary.totalIncome",
              "dayNet = daySummary.net", "func handleDayChanged()", "func stepSummaryDay(by delta: Int)"])
          and all(token in tx_view for token in ["dailySummaryCard", ".ledgerTransactionsDidChange", "NSCalendarDayChanged"]),
          "daily summary follows selected day and midnight changes")
    manifest_path = os.path.join(root, "Tests", "Fixtures", "manifest.json")
    try:
        fixture_list = json.load(open(manifest_path, encoding="utf-8"))
    except Exception:
        fixture_list = []
    fixture_files = {item.get("file"): item for item in fixture_list if isinstance(item, dict)}
    real_ok = True
    for name, magic, merchant_kw in [("meituan_order.png", b"\x89PNG\r\n\x1a\n", "花小小新疆炒米粉"),
                                     ("school_canteen.jpg", b"\xff\xd8\xff", "学一食堂二层15")]:
        item = fixture_files.get(name, {})
        image_path = os.path.join(root, "Tests", "Fixtures", name)
        if not (os.path.isfile(image_path) and open(image_path, "rb").read(len(magic)) == magic
                and merchant_kw in item.get("expectedMerchantContains", "")
                and item.get("expectedAutoPostable") is True
                and item.get("expectedCategory") == "餐饮美食"):
            real_ok = False
    check("2.2 real screenshot fixtures wired into OCR manifest", real_ok,
          "meituan_order.png / school_canteen.jpg with expected merchant, category and auto post")
    v22_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV22Tests.swift")
    required_tests = ["testMeituanOrderDetailPicksStoreNameAndNeverStatusWords",
                      "testSchoolCanteenListPicksTopRecordAndNeverTreatsNameDigitsAsAmount",
                      "testSpecifiedStatusBlacklistWordsAreNeverValidMerchants",
                      "testValidAmountAutoPostsWithoutVerificationGateAndPersistsToDatabase",
                      "testNaturalPeriodIntervalsRespectCalendarBoundaries",
                      "testStatisticsServiceUsesNaturalPeriodsForSummaryAndChartPoints",
                      "testTransactionDailySummaryUsesRealDatabaseAndUnifiedFinanceRules",
                      "testStatisticsViewModelSingleTapDrilldownAndClassification"]
    v22_text = open(v22_tests, encoding="utf-8").read() if os.path.isfile(v22_tests) else ""
    ocr_test_path = os.path.join(root, "Tests", "EnergyLedgerTests", "OCRIntegrationTests.swift")
    ocr_test_text = open(ocr_test_path, encoding="utf-8").read() if os.path.isfile(ocr_test_path) else ""
    check("2.2 new test suite covers merchant/auto-post/periods/tap/daily-summary",
          all(f"func {name}" in v22_text for name in required_tests)
          and all(token in ocr_test_text for token in ["expectedMerchantExcludes", "expectedAutoPostable", "TransactionService.process(lines: lines"]),
          "BookkeepingV22Tests + OCRIntegrationTests end-to-end assertions")
    check("2.0 expense fallback never falls into income category",
          'default: fallbackName = "其他支出"' in category and 'case .income: fallbackName = "其他收入"' in category
          and 'name == "退款收入"' in category,
          "expense -> 其他支出 only; refund -> 退款收入")
    check("2.0 merchant rule library covers required platforms",
          all(token in merchant for token in ["美团外卖", "淘宝闪购", "饿了么", "大众点评", "12306", "滴滴", "网易云音乐", "生活缴费"]),
          "merchant/platform rules")
    check("2.0 unified finance service drives dashboard/budget/statistics",
          all("FinanceCalculationService" in src(rel) for rel in [
              "ViewModels/DashboardViewModel.swift",
              "ViewModels/BudgetViewModel.swift",
              "Services/StatisticsService.swift",
              "Services/TransactionService.swift",
          ]),
          "single source of truth")
    check("2.0 budget snapshot has daily base, dynamic remaining, last-day guard",
          all(token in finance for token in ["dailyBaseBudget", "remainingDailySuggested", "max(1, totalDays - dayOfMonth + 1)",
                                             "let dailyBase = hasBudget ? roundCurrency(totalBudget / Decimal(totalDays))"]),
          "dynamic daily budget")
    check("2.0 monthly/category budgets, history, merchant & user rules, import record models",
          all(token in planning for token in ["final class MonthlyBudget", "final class CategoryBudget", "final class MerchantRule",
                                              "final class UserClassificationRule", "final class ImportRecord"])
          and "static func budgetHistory" in finance,
          "PlanningModels")
    check("2.0 xlsx zip reader enforces safety limits and rejects zip64/encrypted",
          all(token in zip_reader for token in ["maxEntries: Int = 512", "maxEntrySize: Int = 40 * 1024 * 1024",
                                                 "maxTotalSize: Int = 120 * 1024 * 1024", "ZIP64", "加密压缩包"]),
          "zip limits")
    check("2.0 xlsx workbook reader enforces file/row limits and external entity off",
          all(token in xlsx_reader for token in ["static let maxFileSize = 30 * 1024 * 1024",
                                                  "static let maxRowsPerWorkbook = 20_000",
                                                  "shouldResolveExternalEntities = false"]),
          "xlsx limits")
    check("2.0 xlsx reader never executes code/formulas or network",
          not any(token in (excel + zip_reader + xlsx_reader) for token in ["Process(", "URLSession", "WKWebView", "NSAppleScript", "UIWebView"])
          and 'case "v":' in xlsx_reader,
          "cached value only")
    check("2.0 xlsx import is transactional with rollback and import record",
          "context.rollback()" in excel and "ImportRecord" in excel and "func importXLSX" in excel,
          "rollback + history")
    check("2.0 manual create/edit/delete + rule learning entry points",
          "static func saveManual(" in tx_service and "static func delete(" in tx_service
          and "applyToFutureTransactions" in tx_service and "hitCount" in tx_service,
          "manual CRUD + learning")
    check("2.0 xlsx fixtures present",
          all(os.path.isfile(os.path.join(root, "Tests", "Fixtures", "xlsx", name))
              and open(os.path.join(root, "Tests", "Fixtures", "xlsx", name), "rb").read(2) == b"PK"
              for name in ["wechat_bill.xlsx", "bank_simple.xlsx", "formula_cache.xlsx"]),
          "xlsx fixtures")
    new_tests = ["DirectionAndMerchantTests.swift", "FinanceCalculationTests.swift",
                 "ManualTransactionTests.swift", "XLSXImportTests.swift"]
    check("2.0 new test suites compiled and non-empty",
          all(os.path.isfile(os.path.join(root, "Tests", "EnergyLedgerTests", name))
              and "func test" in open(os.path.join(root, "Tests", "EnergyLedgerTests", name), encoding="utf-8").read()
              for name in new_tests),
          "2.0 test suites")
    return checks


def self_test():
    """逐项注入缺陷，验证每条断言并非恒真（反面开关）。"""
    probes = [
        ("missing pbxproj", lambda r: os.remove(os.path.join(r, PROJ)), "xcodeproj exists"),
        ("orphan swift file", lambda r: open(os.path.join(r, APP, "Services", "Orphan.swift"), "w").write("import Foundation\n"), "all Swift files compiled (reverse)"),
        ("Double money field", lambda r: _append(r, f"{APP}/Models/Transaction.swift", "\nstruct MoneyProbe {\n    var amount: Double = 0\n}\n"), "money fields use Decimal (not Double)"),
        ("private API token", lambda r: _append(r, f"{APP}/App/AppConfiguration.swift", "\n// _UIBackTap probe\n"), None),
        ("unbalanced brace", lambda r: _append(r, f"{APP}/App/AppTheme.swift", "\nstruct Probe {"), "Swift brackets balanced"),
        ("missing color", lambda r: _append(r, f"{APP}/App/AppTheme.swift", "\nlet probe = Color(\"NotDefinedColor\")\n"), "all named colors defined"),
        ("App Group entitlement injected", lambda r: _write_entitlements(r, "group.wrong"), "no App Groups dependency (free-signing compatible)"),
        ("App Group container URL in code", lambda r: _append(r, f"{APP}/Data/PersistenceController.swift",
            '\nfunc probeGroup() -> URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.energyledger.app") }\n'),
         "no App Groups dependency (free-signing compatible)"),
        ("print statement", lambda r: _append(r, f"{APP}/App/AppConfiguration.swift", "\nfunc probeLog() { print(\"x\") }\n"), "no print() leaking transactions"),
        ("direction unknown removed", lambda r: _replace(r, f"{APP}/Services/TransactionDirectionClassifier.swift", "case unknown", "case placeholder"),
         "2.0 direction separates from category with unknown lane"),
        ("expense fallback leaks into income", lambda r: _replace(r, f"{APP}/Services/CategoryClassifier.swift",
            'default: fallbackName = "其他支出"', 'default: fallbackName = "其他收入"'),
         "2.0 expense fallback never falls into income category"),
        ("zip entry limit removed", lambda r: _replace(r, f"{APP}/Services/XLSX/ZipArchiveReader.swift",
            "maxEntries: Int = 512", "maxEntries: Int = 99999"),
         "2.0 xlsx zip reader enforces safety limits and rejects zip64/encrypted"),
        ("xlsx rollback removed", lambda r: _replace(r, f"{APP}/Services/ExcelImportService.swift",
            "context.rollback()", "// rollback removed"),
         "2.0 xlsx import is transactional with rollback and import record"),
        ("dashboard bypasses finance service", lambda r: _replace(r, f"{APP}/ViewModels/DashboardViewModel.swift",
            "FinanceCalculationService", "LegacyFinanceCalculator"),
         "2.0 unified finance service drives dashboard/budget/statistics"),
        ("xlsx fixture deleted", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "xlsx", "wechat_bill.xlsx")),
         "2.0 xlsx fixtures present"),
        ("AppIcon regains alpha channel", lambda r: _patch_byte(r, f"{APP}/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png", 25, 6),
         "AppIcon is opaque RGB without alpha (full-bleed square, no pre-rounded corners)"),
        ("legacy icon generator restored", lambda r: _replace(r, "Tools/make_app_icon.py", "Liquid Glass", "Legacy Flat"),
         "AppIcon drawn by Liquid Glass generator (no legacy E glyph)"),
        # ===== 2.2 反面探针 =====
        ("verification gate restored", lambda r: _replace(r, f"{APP}/Services/TransactionService.swift",
            "verificationStatus: autoPosted ? .confirmed : .needsReview", "verificationStatus: .needsReview"),
         "2.2 valid amount auto-posts without verification gate"),
        ("parser confidence gate restored", lambda r: _replace(r, f"{APP}/Services/TransactionParser.swift",
            "let autoPostable = amountResult.value != nil", "let autoPostable = false && amountResult.value != nil"),
         "2.2 parser autoPostable only requires a valid amount (no confidence/merchant gate)"),
        ("coordinate sorting removed", lambda r: _replace(r, f"{APP}/Services/MerchantExtractionService.swift",
            "static func sortedTopToBottom", "static func sortedLinearScan"),
         "2.2 merchant extraction uses OCR coordinates and page structure"),
        ("status blacklist word dropped", lambda r: _replace(r, f"{APP}/Services/MerchantExtractionService.swift",
            '"商家已接单"', '"商家已接单X"'),
         "2.2 status blacklist words can never become merchants"),
        ("week start drifts off Monday", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "let daysFromMonday = (weekday + 5) % 7", "let daysFromMonday = weekday % 7"),
         "2.2 natural day/week/month/year intervals use Calendar half-open ranges"),
        ("week buckets back to 8 points", lambda r: _replace(r, f"{APP}/Services/StatisticsService.swift",
            "return (0..<7).map { offset in", "return (0..<8).map { offset in"),
         "2.2 statistics chart buckets follow natural periods (1 / 7 / monthDays / 12)"),
        ("long press selection brought back", lambda r: _append(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            "\nprivate let v22ProbeSelection = chartXSelection\n"),
         "2.2 chart single-tap drilldown (SpatialTapGesture) with no long-press/chartXSelection"),
        ("daily summary falls back to month range", lambda r: _replace(r, f"{APP}/ViewModels/TransactionViewModel.swift",
            "FinanceCalculationService.dayRange(for: summaryDate, calendar: calendar)",
            "FinanceCalculationService.monthRange(for: summaryDate, calendar: calendar)"),
         "2.2 transactions page daily summary reads real database with unified rules"),
        ("real screenshot fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "meituan_order.png")),
         "2.2 real screenshot fixtures wired into OCR manifest"),
        ("2.2 test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV22Tests.swift")),
         "2.2 new test suite covers merchant/auto-post/periods/tap/daily-summary"),
    ]
    failed_probes = []
    for label, mutate, expected_check in probes:
        with tempfile.TemporaryDirectory() as tmp:
            copy = os.path.join(tmp, "proj")
            shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns(".git", ".workbuddy", "build", ".secrets"))
            mutate(copy)
            checks = dict((n, ok) for n, ok, _ in run_checks(copy))
            any_fail = not all(checks.values())
            specific_ok = (expected_check is None) or (not checks.get(expected_check, True))
            if not (any_fail and specific_ok):
                failed_probes.append(label)
    print(f"Self-test negative controls: {len(probes) - len(failed_probes)}/{len(probes)} proven falsifiable")
    if failed_probes:
        print("NON-FALSIFIABLE PROBES:", failed_probes)
        return 1
    return 0


def _patch_byte(root, rel, offset, value):
    path = os.path.join(root, rel)
    with open(path, "r+b") as f:
        f.seek(offset)
        f.write(bytes([value]))


def _append(root, rel, text):
    with open(os.path.join(root, rel), "a", encoding="utf-8") as f:
        f.write(text)


def _replace(root, rel, old, new):
    path = os.path.join(root, rel)
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    if old not in text:
        raise RuntimeError(f"probe target missing: {rel} :: {old}")
    with open(path, "w", encoding="utf-8") as f:
        f.write(text.replace(old, new))


def _write_entitlements(root, group):
    with open(os.path.join(root, APP, "EnergyLedger.entitlements"), "w", encoding="utf-8") as f:
        f.write(f'''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>{group}</string></array></dict></plist>
''')


def main():
    if "--self-test" in sys.argv:
        sys.exit(self_test())
    checks = run_checks(ROOT)
    passed = sum(1 for _, ok, _ in checks if ok)
    for name, ok, detail in checks:
        print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -> {detail}" if detail and not ok else ""))
    print(f"\nSTATIC VALIDATION: {passed}/{len(checks)} PASS")
    sys.exit(0 if passed == len(checks) else 1)


if __name__ == "__main__":
    main()
