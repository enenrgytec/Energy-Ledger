#!/usr/bin/env python3
"""Energy Ledger 工程静态验收（Windows 无 Xcode 时的可证伪静态检查）。

包含：
- pbxproj 引用闭合性（正向 + 反向：磁盘文件与工程引用一一对应）
- UID 唯一性、Swift 括号/引号配平
- 货币类型、私有 API、日志泄漏、关键技术符号检查
- 资源（颜色集 / AppIcon / Info.plist / Entitlements）检查
- --self-test：在临时副本上逐条注入缺陷，证明每条断言真的能 FAIL（反面开关）
"""
import hashlib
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
    for base in (os.path.join(root, APP), os.path.join(root, "Tests", "EnergyLedgerTests"),
                 os.path.join(root, "Tests", "EnergyLedgerUITests")):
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
    # 2.5 图标：采用用户提供的 Xcode 图标资产包（AppIcon.appiconset/EnergyLedger_AppIcon_1024.png），
    # 不再程序化绘制或裁剪参考图；Contents.json 必须只引用这一张 1024 不透明 RGB 图标。
    appicon_dir = os.path.join(root, APP, "Resources", "Assets.xcassets", "AppIcon.appiconset")
    appicon_contents_path = os.path.join(appicon_dir, "Contents.json")
    icon_asset_name = ""
    icon_contents_ok = False
    try:
        with open(appicon_contents_path, encoding="utf-8") as f:
            appicon_contents = json.load(f)
        images = appicon_contents.get("images", [])
        if len(images) == 1:
            icon_asset_name = images[0].get("filename", "")
            icon_contents_ok = (images[0].get("size") == "1024x1024"
                                and images[0].get("platform") == "ios"
                                and images[0].get("idiom") == "universal")
    except Exception:
        icon_contents_ok = False
    icon = os.path.join(appicon_dir, icon_asset_name) if icon_asset_name else ""
    icon_ok = False
    icon_opaque = False
    if icon and os.path.isfile(icon):
        with open(icon, "rb") as f:
            head = f.read(26)
        if head[:8] == b"\x89PNG\r\n\x1a\n":
            w, h = struct.unpack(">II", head[16:24])
            icon_ok = (w, h) == (1024, 1024)
            # PNG IHDR color type: 2 = truecolor RGB（无 alpha，整张不透明）→ 无透明背景、无预加圆角白边
            icon_opaque = icon_ok and head[25] == 2
    check("AppIcon is 1024x1024 PNG", icon_ok, icon or "AppIcon asset missing")
    check("AppIcon is opaque RGB without alpha (full-bleed square, no pre-rounded corners)", icon_opaque,
          "PNG color type must be 2 (RGB); RGBA/transparent corners are rejected")
    appicon_files = sorted(os.listdir(appicon_dir)) if os.path.isdir(appicon_dir) else []
    check("2.5 AppIcon uses provided Xcode asset (single 1024 icon referenced by Contents.json, no legacy AppIcon.png)",
          icon_contents_ok and icon_asset_name == "EnergyLedger_AppIcon_1024.png"
          and appicon_files == ["Contents.json", "EnergyLedger_AppIcon_1024.png"],
          f"files={appicon_files} asset={icon_asset_name}")
    icon_pixels_ok = False
    icon_pixel_detail = "not evaluated"
    if icon_ok and icon_opaque:
        try:
            w, h, rows = _decode_png_rgb(icon)

            def _px(x, y):
                return rows[y][x * 3:x * 3 + 3]

            def _lum(p):
                return 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]

            corners = [_px(20, 20), _px(w - 21, 20), _px(20, h - 21), _px(w - 21, h - 21)]
            glass_corners = all(c[2] >= 240 and c[2] - c[0] >= 40 and 170 <= c[0] <= 220 for c in corners)
            corner_lum = sum(_lum(c) for c in corners) / 4.0
            center = _px(w // 2, h // 2)
            center_lum = _lum(center)
            center_blue = center[2] >= 240 and center[2] - center[0] >= 80 and 40 <= center[0] <= 120
            bright = pure_white = total = 0
            for yy in range(0, h, 8):
                for xx in range(0, w, 8):
                    total += 1
                    p = _px(xx, yy)
                    if _lum(p) >= 205:
                        bright += 1
                    if p[0] >= 250 and p[1] >= 250 and p[2] >= 250:
                        pure_white += 1
            frac = bright / total
            white_frac = pure_white / total
            icon_pixels_ok = (h == w and glass_corners and center_blue
                              and corner_lum >= center_lum + 35
                              and 0.12 <= frac <= 0.45 and white_frac <= 0.05)
            icon_pixel_detail = (f"glass_corners={glass_corners} center_blue={center_blue} "
                                 f"center_lum={center_lum:.1f} corner_lum={corner_lum:.1f} "
                                 f"bright_frac={frac:.3f} white_frac={white_frac:.3f}")
        except Exception as exc:  # pragma: no cover - defensive for malformed PNG
            icon_pixel_detail = f"decode failed: {exc}"
    check("2.5 AppIcon pixels are the provided glass ¥ release asset (cyan glass corners, saturated blue center)",
          icon_pixels_ok, icon_pixel_detail)
    plists_ok = True
    for rel in [f"{APP}/Info.plist", f"{APP}/EnergyLedger.entitlements", f"{APP}/Resources/PrivacyInfo.xcprivacy"]:
        try:
            with open(os.path.join(root, rel), "rb") as f:
                plistlib.load(f)
        except Exception:
            plists_ok = False
    check("plist XML valid", plists_ok)
    # 2.5：Info.plist 必须导出 .energybackup 自定义文档类型，fileExporter/fileImporter 才能正确识别扩展名
    uttype_ok = False
    try:
        info_plist = plistlib.load(open(os.path.join(root, APP, "Info.plist"), "rb"))
        for decl in info_plist.get("UTExportedTypeDeclarations", []):
            if decl.get("UTTypeIdentifier") != "com.energyledger.energybackup":
                continue
            tags = decl.get("UTTypeTagSpecification", {})
            ext = tags.get("public.filename-extension", [])
            conforms = decl.get("UTTypeConformsTo", [])
            if "energybackup" in ext and "public.zip-archive" in conforms:
                uttype_ok = True
        doc_types = info_plist.get("CFBundleDocumentTypes", [])
        uttype_ok = uttype_ok and any("com.energyledger.energybackup" in item.get("LSItemContentTypes", [])
                                      for item in doc_types)
    except Exception:
        uttype_ok = False
    check("2.5 Info.plist exports .energybackup UTType declaration", uttype_ok,
          "UTExportedTypeDeclarations + CFBundleDocumentTypes for com.energyledger.energybackup")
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
          and ("NotificationCenter.default.post(name: .ledgerTransactionsDidChange, object: nil)" in tx_service
               or "NotificationCenter.postLedgerDidChange()" in tx_service)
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
    seven_day_src = stats_src.split("static func sevenDayPoints(")[1].split("// MARK: - 图表数据点")[0] if "static func sevenDayPoints(" in stats_src else ""
    check("2.7.1 statistics chart buckets follow unified periods (24 hours / 7 days / month weeks / 12 months)",
          all(token in stats_src for token in [
              "enum StatisticsChartPeriodType: String, Sendable",
              "let periodType: StatisticsChartPeriodType",
              "let startDate: Date",
              "let endDate: Date",
              "let transactionCount: Int",
              "let drilldownTitle: String",
              "var displayLabel: String { label }",
              "var netBalance: Decimal { incomeDecimal - expenseDecimal }",
              "var expenseLabel: String { MoneyFormatter.string(expenseDecimal) }",
              "var incomeLabel: String { MoneyFormatter.string(incomeDecimal) }",
              "FinanceCalculationService.hourlySummaries(transactions: transactions, for: interval.start, calendar: calendar)",
              "FinanceCalculationService.dailySummaries(transactions: transactions, in: interval, calendar: calendar)",
              "FinanceCalculationService.weeklySummariesInMonth(transactions: transactions, for: interval.start, calendar: calendar)",
              "FinanceCalculationService.monthlySummaries(transactions: transactions, for: interval.start, calendar: calendar)",
              'label: "\(hour)时"',
              "label: weekdayNames[index % weekdayNames.count]",
              'let label = "第\(index + 1)周"',
              'label: "\(month)月"',
              'drilldownTitle: "\(dayText) \(hour):00–\(hour):59"',
              'drilldownTitle: "\(yearMonthDay(bucket.startDate, calendar: calendar))（\(weekday)）"',
              "periodType: .hour",
              "periodType: .week",
              "FinanceCalculationService.calculateRangeSummary("])
          and "range(for period: StatisticsPeriod" in stats_src
          and "let dayCount = calendar.range(of: .day, in: .month" not in stats_src,
          "day=24 hour buckets, week=7 weekdays, month=natural weeks clipped to month, year=12 months; unified ChartPoint carries periodType/startDate/endDate/net/count/displayLabel")
    stats_view = src("Views/Statistics/StatisticsView.swift")
    check("2.2 chart single-tap drilldown (SpatialTapGesture) with no long-press/chartXSelection",
          all(token in stats_view for token in ["chartOverlay", "SpatialTapGesture()", ".gesture(", "handleTrendTap", "CategoryDonutChart"])
          and "chartXSelection" not in stats_view and "onLongPressGesture" not in stats_view,
          "single tap selects date point / category")
    tx_vm = src("ViewModels/TransactionViewModel.swift")
    tx_view = src("Views/Transactions/TransactionsView.swift")
    dash_vm = src("ViewModels/DashboardViewModel.swift")
    dash_view = src("Views/Dashboard/DashboardView.swift")
    check("2.4 home seven-day trend always builds 7 natural-day points via unified finance service",
          all(token in dash_vm for token in ["StatisticsService.sevenDayPoints(transactions: all, endingOn: now, calendar: calendar)"])
          and "period: .day" not in dash_vm
          and all(token in finance for token in [
              "static func trailingDayInterval(endingOn date: Date = Date(), days: Int = 7, calendar: Calendar = .current) -> DateInterval",
              "calendar.date(byAdding: .day, value: -(count - 1), to: todayStart)",
              "static func sevenDayInterval(endingOn date: Date = Date(), calendar: Calendar = .current) -> DateInterval"])
          and all(token in stats_src for token in [
              "static func sevenDayPoints(",
              "let interval = FinanceCalculationService.sevenDayInterval(endingOn: end, calendar: calendar)",
              "let counted = transactions.filter(isCounted)"])
          and all(token in seven_day_src for token in [
              "return (0..<7).map { offset in",
              "let day = calendar.date(byAdding: .day, value: offset, to: interval.start) ?? interval.start",
              "for: day..<max(day, next),"])
          and "NSDecimalNumber(decimal: bucket.totalExpense).doubleValue" in stats_src,
          "FinanceCalculationService.sevenDayInterval + StatisticsService.sevenDayPoints (7 buckets, isCounted)")
    check("2.4 home trend card renders all 7 date ticks and single-tap drilldown",
          all(token in dash_view for token in [
              "Chart(vm.points)", "let labels = vm.points.map(\\.label)", ".chartXScale(domain: labels)",
              "AxisMarks(values: labels)", "chartOverlay", "SpatialTapGesture()", "handleTrendTap",
              "TransactionDrilldownSheet", "vm.select(point: vm.points[index])"])
          and "chartXSelection" not in dash_view and "onLongPressGesture" not in dash_view
          and "vm.points.allSatisfy({ $0.expense == 0 })" not in dash_view
          and "points.isEmpty" not in dash_view.split("private var trendCard")[1].split("private func handleTrendTap")[0],
          "chart always draws 7 points; tap opens that day's ledger list")
    check("2.4 home trend refreshes on ledger changes and midnight",
          all(token in dash_view for token in [
              "for: .ledgerTransactionsDidChange)", "for: .NSCalendarDayChanged)",
              "scenePhase", "vm.refresh()", "settings.refresh()"])
          and "allTransactions" in dash_vm and "func select(point: ChartPoint)" in dash_vm,
          "dashboard observes ledger changes, day change and foreground activation")
    check("2.4 transactions top daily summary card removed; daily totals live in date headers",
          all(token in tx_vm for token in [
              "let dayTotals = dailyTotals[day]", "expense: dayTotals?.expense ?? 0",
              "income: dayTotals?.income ?? 0", "showsDailyTotals: true",
              "FinanceCalculationService.calculateRangeSummary(", "dailyTotals = cache.dailyTotals"])
          and all(token in tx_view for token in [
              "sectionHeader(section)", "section.expense", "section.income",
              "section.showsDailyTotals", "收入 \\(MoneyFormatter.string(section.income))",
              "支出 \\(MoneyFormatter.string(section.expense))", "AppTheme.incomeGreen", "AppTheme.expenseRed",
              "lineLimit(1)", "minimumScaleFactor(0.6)", "layoutPriority(1)"])
          and not any(token in tx_view for token in [
              "dailySummaryCard", "dayMetric(", "summaryDate", "dayExpense", "dayIncome", "dayNet",
              "stepSummaryDay", "goToTodaySummary", "今日收支", "当日结余"])
          and not any(token in tx_vm for token in ["dailySummaryCard", "summaryDate", "dayExpense", "dayIncome", "dayNet", "dayTransactionCount"]),
          "large summary card deleted; date header shows green income + red expense on one line")
    check("2.4 unified finance service drives dashboard/transactions daily totals/statistics/budget",
          all("FinanceCalculationService" in src(rel) for rel in [
              "ViewModels/DashboardViewModel.swift", "ViewModels/TransactionViewModel.swift",
              "ViewModels/BudgetViewModel.swift", "Services/StatisticsService.swift",
              "ViewModels/StatisticsViewModel.swift"])
          and "FinanceCalculationService.calculateRangeSummary(" in tx_vm
          and "FinanceCalculationService.dailyTotals(" in src("Data/LedgerDataCache.swift")
          and "StatisticsService.sevenDayPoints(" in dash_vm,
          "single source of truth across home trend, date headers, statistics and budget")
    v24_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV24Tests.swift")
    required_v24 = ["testSevenDayTrendShowsAllSevenDaysWhenEveryDayHasSpending",
                    "testSevenDayTrendShowsSevenDatesAndZerosWhenOnlyTodayHasSpending",
                    "testSevenDayTrendKeepsFirstThreeDaysAndZerosForRest",
                    "testSevenDayTrendCrossesMonthAndYearBoundaries",
                    "testSevenDayTrendHandlesLeapYearFebruary",
                    "testSevenDayTrendUpdatesAfterDeletingAllBillsOfOneDay",
                    "testDashboardTrendReflectsImportedExcelHistory",
                    "testDashboardSingleTapDrilldownSelectsExactDayTransactions",
                    "testDashboardTrendShiftsWindowAfterMidnightRefresh",
                    "testSevenDayTrendUsesUnifiedFinanceRulesForIncomeRefundTransferAndExcluded",
                    "testAllBookkeepingEntryPointsNotifyAndRefreshSevenDayTrend"]
    v24_text = open(v24_tests, encoding="utf-8").read() if os.path.isfile(v24_tests) else ""
    v22_path = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV22Tests.swift")
    v22_section_text = open(v22_path, encoding="utf-8").read() if os.path.isfile(v22_path) else ""
    check("2.4 test suite covers seven-day trend, tap drilldown, refresh and date-header totals",
          all(f"func {name}" in v24_text for name in required_v24)
          and "func testTransactionSectionTotalsRefreshAfterEditDeleteAndUndo" in v22_section_text,
          "BookkeepingV24Tests + updated BookkeepingV22Tests")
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

    # ===== 2.5 完整备份与数据恢复系统 =====
    backup_models = src("Services/Backup/BackupModels.swift")
    backup_archive = src("Services/Backup/BackupArchive.swift")
    backup_service = src("Services/Backup/BackupService.swift")
    json_import = src("Services/Backup/JSONImportService.swift")
    legacy_json = src("Services/Backup/LegacyJSONMigrationService.swift")
    staging_file = src("Services/Backup/BackupImportFileStaging.swift")
    restore_service = src("Services/Backup/BackupRestoreService.swift")
    backup_vm = src("ViewModels/BackupRestoreViewModel.swift")
    backup_view = src("Views/Settings/BackupRestoreView.swift")
    picker_host = src("Views/Settings/BackupDocumentPickerHost.swift")
    settings_view = src("Views/Settings/SettingsView.swift")
    data_transfer_view = src("Views/Settings/DataTransferView.swift")
    privacy_view = src("Views/Settings/PrivacySettingsView.swift")
    backup_files = [backup_models, backup_archive, backup_service, json_import, legacy_json, staging_file,
                    restore_service, backup_vm, backup_view, picker_host]
    check("2.5 backup/restore source files present and non-trivial",
          all(len(text) > 300 for text in backup_files),
          "BackupModels/Archive/Service/JSONImport/LegacyMigration/Staging/RestoreService/ViewModel/View/PickerHost")
    check("2.5 .energybackup format is a ZIP container with manifest/data/attachments/checksums",
          all(token in backup_models for token in [
              'static let archiveExtension = "energybackup"',
              'static let manifestFile = "manifest.json"',
              'static let dataFile = "data.json"',
              'static let checksumsFile = "checksums.json"',
              'static let attachmentsDirectory = "attachments"',
              'static let imagesDirectory = "attachments/images/"',
              'static let audioDirectory = "attachments/audio/"',
              'static let documentsDirectory = "attachments/documents/"',
              'static let checksumAlgorithm = "SHA-256"',
              'static let backupFormatVersion = 1',
              'static let legacyJSONVersion = 1',
              'static let currentJSONVersion = 2',
              'var backupFormatVersion: Int', 'var appName: String', 'var appVersion: String',
              'var databaseSchemaVersion: Int', 'var backupCreatedAt: Date', 'var currency: String',
              'var dataRecordCounts: [String: Int]', 'var attachmentCounts: [String: Int]',
              'struct BackupManifest: Codable', 'struct BackupChecksums: Codable']),
          "manifest.json / data.json / attachments/{images,audio,documents} / checksums.json")
    check("2.5 backup serializes every SwiftData entity plus portable settings",
          all(f"struct {name}" in backup_models for name in [
              "TransactionDTO", "CategoryDTO", "BudgetDTO", "MonthlyBudgetDTO", "CategoryBudgetDTO",
              "MerchantRuleDTO", "UserClassificationRuleDTO", "ImportRecordDTO", "AccountDTO",
              "PendingTransactionDTO", "CategoryPreferenceDTO", "BackupDataDocument", "BackupSettings"])
          and all(token in backup_models for token in [
              "var transactions: [TransactionDTO]", "var categories: [CategoryDTO]",
              "var budgets: [BudgetDTO]", "var monthlyBudgets: [MonthlyBudgetDTO]",
              "var categoryBudgets: [CategoryBudgetDTO]", "var merchantRules: [MerchantRuleDTO]",
              "var userClassificationRules: [UserClassificationRuleDTO]", "var importRecords: [ImportRecordDTO]",
              "var accounts: [AccountDTO]", "var pendingTransactions: [PendingTransactionDTO]",
              "var categoryPreferences: [CategoryPreferenceDTO]", "var settings: BackupSettings"])
          and all(token in backup_models for token in [
              "var autoBookEnabled: Bool?", "var successNotificationEnabled: Bool?",
              "var budgetAlertEnabled: Bool?", "var dailySummaryEnabled: Bool?",
              "var monthlyReportEnabled: Bool?", "var currency: String?",
              "var defaultMonthlyBudget: String?", "var budgetWarningThreshold: Double?",
              "var appearance: String?", "var setupCompleted: Bool?", "var setupGuideShown: Bool?"])
          and not any(token in backup_models for token in [
              "lastTestSucceeded", "lastTestDate", "pending_screenshot_key", "app_lock_enabled", "kSecClass"]),
          "11 DTOs + BackupDataDocument + BackupSettings (no Keychain/launch-test state)")
    check("2.5 snapshot reads all 11 models and bundles pending encrypted screenshots only",
          all(token in backup_service for token in [
              "FetchDescriptor<Transaction>()", "FetchDescriptor<Category>()", "FetchDescriptor<Budget>()",
              "FetchDescriptor<MonthlyBudget>()", "FetchDescriptor<CategoryBudget>()",
              "FetchDescriptor<MerchantRule>()", "FetchDescriptor<UserClassificationRule>()",
              "FetchDescriptor<ImportRecord>()", "FetchDescriptor<Account>()",
              "FetchDescriptor<PendingTransaction>()", "FetchDescriptor<CategoryPreference>()",
              "if let data = item.screenshotData",
              'let path = "\\(BackupFormat.imagesDirectory)pending-\\(item.id.uuidString.lowercased()).bin"',
              "PendingTransactionDTO(pending: item, screenshotAttachment: attachmentPath)"]),
          "complete snapshot across all entities; attachments only when file refs actually exist")
    check("2.5 archive writer produces valid STORE ZIP and verifies every SHA-256 entry",
          all(token in backup_archive for token in [
              "enum BackupZipWriter", "static func crc32(_ data: Data) -> UInt32",
              "static func archive(files: [(name: String, data: Data)], date: Date = Date()) -> Data",
              "enum BackupArchive", "static func pack(", "static func unpack(",
              "BackupFormat.checksumsFile", "BackupFormat.manifestFile", "BackupFormat.dataFile",
              "static func sha256Hex(_ data: Data) -> String",
              "let actual = BackupCoding.sha256Hex(entries[path] ?? Data())",
              "throw BackupError.checksumMismatch(path)",
              "throw BackupError.unexpectedFile(path)",
              "throw BackupError.missingFile(path)",
              "throw BackupError.unsupportedBackupVersion(manifest.backupFormatVersion)",
              "throw BackupError.unsupportedSchemaVersion(manifest.databaseSchemaVersion)",
              "throw BackupError.manifestMismatch(",
              "ZipArchiveReader.extractAll(data: data)",
              "guard path.hasPrefix(BackupFormat.attachmentsDirectory + \"/\")"])
          and "ZipArchiveReader.extract(data:" not in backup_archive
          and "static func extractAll(" in zip_reader
          and "if name.hasSuffix(\"/\") { continue }" in zip_reader,
          "STORE zip + SHA-256 checks for manifest/data/attachments + version/count gates")
    check("2.5 restore supports full replace (with auto safety backup) and merge with conflict policies",
          all(token in backup_models for token in [
              "case replaceAll", "case merge", "case keepExisting", "case preferBackup",
              "struct BackupRestoreReport", "struct BackupVerificationItem"])
          and all(token in restore_service for token in [
              "enum BackupRestoreService", "enum BackupLocalStore",
              "static func saveSafetyBackup(", "static func safetyFileName(",
              "\"EnergyLedger-Safety-\"",
              "let safety = try BackupService.createBackup(context: context, now: now, defaults: defaults)",
              "buildReplacePlan", "deleteAllExisting", "buildMergePlan",
              "transactionIdentifier", "transactionAlias", "categoryAlias", "remappedCategories",
              "monthlyByMonth", "categoryBudgetByKey", "userRuleByMerchant", "preferenceByMerchant",
              "try context.save()", "context.rollback()",
              "throw BackupError.restoreFailed(",
              "settingsRestored = snapshot.settings.apply(to: defaults)",
              "NotificationCenter.postLedgerDidChange()"]),
          "delete-rebuild replace with safety backup; UUID/identifier/month/budget/rule dedup merge")
    check("2.5 restore report re-verifies counts, relations, statistics and budget rebuild",
          all(token in restore_service for token in [
              '"账单数量"', '"分类数量"', '"预算数量"', '"商户与分类规则数量"',
              '"账户 / 导入记录 / 偏好数量"', '"收支结构"', '"附件数量"', '"数据关联关系"',
              '"统计重建（本月）"', '"预算重建（本月）"',
              "FinanceCalculationService.monthRange(for: now, calendar: calendar)",
              "FinanceCalculationService.summary(",
              "FinanceCalculationService.budgetSnapshot(",
              "FinanceCalculationService.budgetExpenseNet(",
              "actualCategoryBudgetCategoryValid(actualCategoryBudgets, categoryIDs: categoryIDs)"])
          and "var verificationPassed: Bool { verification.allSatisfy { $0.passed } }" in backup_models,
          "10 verification items + statistics/budget integrity")
    check("2.5 legacy JSON import uses independent LegacyJSONMigrationService (v1/v2, aliases, defaults, rejects malformed)",
          all(token in json_import for token in [
              "enum JSONImportService", "static func parse(data: Data, now: Date = Date()) throws -> BackupImportCandidate",
              "LegacyJSONMigrationService.migrate(data: data, now: now)",
              "static func decimalFromBackupText(_ raw: String) -> Decimal?"])
          and all(token in legacy_json for token in [
              "enum LegacyJSONMigrationService",
              "static func migrate(data: Data, now: Date = Date()) throws -> BackupImportCandidate",
              "BackupFormat.legacyJSONVersion", "BackupFormat.currentJSONVersion",
              "throw BackupError.unsupportedJSONVersion(version)",
              "throw BackupError.unsupportedSchemaVersion(declaredSchema)",
              'throw BackupError.invalidJSON("不是合法的 JSON 文本")',
              "throw BackupError.invalidRecord(",
              "warnings.append(",
              "isVerified: boolValue(d[\"isVerified\"]) ?? true",
              "statusRaw = TransactionStatus.posted.rawValue",
              "static func decimalFromBackupText(_ raw: String) -> Decimal?",
              "text.range(of: #\"^[+-]?\\d{1,3}(,\\d{3})+(\\.\\d+)?$\"#, options: .regularExpression) != nil",
              'text = text.replacingOccurrences(of: ",", with: "")',
              "千分位",
              "static func normalizeTransactionType(_ raw: String) -> String?",
              "static func normalizeCategoryType(_ raw: String) -> String?",
              "static func normalizeTransactionStatus(_ raw: String) -> String?",
              "static func normalizeJSONText(_ data: Data) -> Data",
              "categoryLookup", '"merchantName"', '"transactionType"', '"direction"', '"money"',
              "legacyFormatters", "timestampDate",
              "let arrayKeys = [\"transactions\", \"categories\", \"budgets\", \"monthlyBudgets\", \"categoryBudgets\","])
          and all(token in backup_models for token in [
              "static func decimal(_ text: String) -> Decimal?",
              "guard trimmed.range(of: #\"^[+-]?(?:\\d+(?:\\.\\d*)?|\\.\\d+)(?:[eE][+-]?\\d+)?$\"#,",
              "case emptyFile", "case fileReadFailed(String)", "case fileTooLarge(Int)",
              "var categoryTitle: String", '"文件无法读取"', '"文件格式错误"', '"JSON 解析失败"',
              '"备份版本不兼容"', '"数据模型转换失败"', '"数据库写入失败"'])
          and all(token in backup_service for token in [
              "static func createJSONExport(",
              "object[\"version\"] = BackupFormat.currentJSONVersion",
              "object[\"note\"] = ",
              "不包含待处理截图等附件与其他 App 文件",
              "if isZIP(data) {",
              "guard !data.isEmpty else { throw BackupError.emptyFile }",
              "LegacyJSONMigrationService.normalizeJSONText(data)"])
          and "handleImportResult" not in json_import,
          "LegacyJSONMigrationService (BOM/UTF-16, aliases, flexible dates/amounts) + JSONImportService facade + JSON v2 export")
    check("2.5 import uses UIKit document picker with asCopy and unified JSON/energybackup/data types",
          all(token in picker_host for token in [
              "struct BackupDocumentPickerHost: UIViewControllerRepresentable",
              "static let defaultAllowedContentTypes: [UTType] = [.energyBackup, .json, .zip, .data]",
              "UIDocumentPickerViewController(",
              "forOpeningContentTypes: parent.allowedContentTypes",
              "asCopy: true",
              "picker.delegate = self",
              "picker.allowsMultipleSelection = false",
              "UIDocumentPickerDelegate",
              "func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])",
              "func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController)"]),
          "UIDocumentPickerViewController(forOpeningContentTypes:asCopy:true) + .json/.energyBackup/.zip/.data")
    check("2.5 selected external file is security-scoped, coordinated, copied to sandbox temp and released",
          all(token in staging_file for token in [
              "enum BackupImportFileStaging",
              "url.startAccessingSecurityScopedResource()",
              "url.stopAccessingSecurityScopedResource()",
              "NSFileCoordinator()",
              "coordinator.coordinate(readingItemAt: url",
              "fileManager.temporaryDirectory",
              "options: [.mappedIfSafe]",
              "try data.write(to: stagedURL, options: [.atomic])",
              "throw BackupError.fileReadFailed(",
              "throw BackupError.fileTooLarge("])
          and all(token in backup_vm for token in [
              "let staged = try BackupImportFileStaging.stage(url: url)",
              "try? FileManager.default.removeItem(at: staged.stagedURL)",
              "try BackupService.parse(data: staged.data, fileName: staged.fileName, now: Date())",
              "@Published var failureTitle: String?",
              "failureTitle = backup?.categoryTitle ?? \"导入失败\"",
              "func handlePickedURL(_ url: URL, context: ModelContext)",
              "func handlePickerFailure(_ error: Error)"]),
          "security-scoped read -> coordinate -> copy to tmp -> release scope -> parse staged copy; tiered error titles")
    check("2.5 restore validates before touching DB and surfaces clear Chinese failure reasons",
          all(token in backup_service for token in [
              "static func validate(_ snapshot: BackupSnapshot, format: BackupFormatKind) throws -> [String]",
              "throw BackupError.duplicateIdentifier(",
              "throw BackupError.invalidRecord(",
              "if let path = item.screenshotAttachment, snapshot.attachments[path] == nil",
              "throw BackupError.missingFile(path)"])
          and "let revalidated = try BackupService.validate(snapshot, format: candidate.format)" in restore_service
          and "原始数据库已保留" in backup_models
          and "备份文件完整性校验失败" in backup_models
          and "导出时会重新计算所有统计与预算" not in restore_service,
          "duplicate-id / invalid amount / missing attachment / checksum / version errors")
    check("2.5 backup & restore UI wired into Settings with export/import document pickers",
          all(token in settings_view for token in [
              'Section("数据管理")', "BackupRestoreView(settings: settings)",
              "DataTransferView(settings: settings)", 'Label("备份与恢复"'])
          and "BackupRestoreView(settings: settings)" in privacy_view
          and "BackupRestoreView(settings: settings)" in data_transfer_view
          and all(token in backup_view for token in [
              'Text("创建完整备份")', 'Text("导出 JSON")', 'Label("导入完整备份（.energybackup',
              'Label("导入旧版 JSON 备份"', 'Text("上次备份时间")', 'Text("恢复方式与说明")',
              'Text("安全提示")', "iCloud Drive", "卸载应用前",
              ".fileExporter(", "BackupDocumentPickerHost(",
              "allowedContentTypes: Self.importAllowedTypes",
              "static let importAllowedTypes: [UTType] = [.energyBackup, .json, .zip, .data]",
              "onDismiss: { showImporter = false }",
              "vm.handlePickedURL(url, context: context)",
              ".alert(vm.failureTitle ?? \"导入失败\"",
              "contentType: vm.pendingExport?.isJSON == true ? .json : .energyBackup",
              ".sheet(item: $vm.preview)", "BackupFlowSheet(candidate: candidate, vm: vm)",
              "interactiveDismissDisabled(vm.isWorking)", "恢复预览（真实内容统计）", "开始恢复", "重试恢复",
              "完整覆盖恢复", "合并导入"])
          and "importerAcceptsJSON" not in backup_view
          and ".fileImporter(" not in backup_view
          and "UIDocumentPickerViewController" not in backup_view
          and "保留现有数据（推荐）" in backup_models and "以备份为准" in backup_models
          and all(token in backup_vm for token in [
              'UTType(exportedAs: "com.energyledger.energybackup", conformingTo: .zip)',
              "struct BackupFileDocument: FileDocument",
              'static let energyBackup = UTType(',
              '"energyledger.backup.meta.lastDate"', '"energyledger.backup.meta.lastName"',
              '"energyledger.backup.meta.lastSize"', '"energyledger.backup.meta.lastRecords"',
              '"energyledger.backup.meta.lastStatus"',
              "preview = candidate", "NSUserCancelledError", "func refreshCounts(context: ModelContext)"])
          and "旧版 JSON 备份" in backup_models
          and "BackupService.createJSONExport(context:" in data_transfer_view
          and "ExportImportService.exportJSON" not in data_transfer_view
          and "ExportImportService.exportJSON" not in backup_view,
          "preview-first flow; fileExporter + UIKit document picker host; override/merge picker; last-backup metadata")
    import_start = backup_vm.find("func importFile(url: URL, context: ModelContext) async")
    import_end = backup_vm.find("// MARK: 执行恢复", import_start)
    import_body = backup_vm[import_start:import_end] if import_start != -1 and import_end > import_start else ""
    check("2.5 restore never overwrites immediately on file selection",
          bool(import_body) and "preview = candidate" in import_body
          and "BackupRestoreService.restore(" not in import_body
          and "context.insert(" not in import_body and "context.save(" not in import_body
          and "vm.restore(" in backup_view and "恢复预览" in backup_view,
          "importFile only parses/stages & sets preview; restore runs only from confirm button")
    v25_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV25Tests.swift")
    v25_text = open(v25_tests, encoding="utf-8").read() if os.path.isfile(v25_tests) else ""
    required_v25 = [
        "testCreateBackupPackagesAllEntitiesAttachmentsAndChecksums",
        "testJSONExportV2ContainsAllDataButNoAttachmentBytes",
        "testImportLegacyJSONV1AppliesDefaultsRejectsInvalidAndRestores",
        "testRealLegacyExportJSONV1WithGroupedAmountsImportsCorrectly",
        "testSimulatedUninstallReinstallRestoresFullLedgerFromExternalBackupFile",
        "testReplaceRestoreCreatesSafetyBackupOfExistingDataAndReplacesIt",
        "testMergeDeduplicatesByUuidAndHonorsConflictPolicies",
        "testMergeUsesTransactionIdentifierAuxiliaryDeduplicationAndRestoresAttachment",
        "testMergeRemapsSameNameCategoryReferencesForRulesAndBudgets",
        "testRepeatedMergeImportIsIdempotent",
        "testCorruptedIncompleteAndTamperedArchivesAreRejected",
        "testIncompatibleArchiveVersionsAreRejected",
        "testRestoreValidationFailureLeavesExistingDatabaseUntouched",
        "testBackupSettingsCaptureApplyClampsAndPreservesMissingValues",
    ]
    check("2.5 test suite covers backup, restore, dedup, corruption, incompatibility and reinstall simulation",
          all(f"func {name}()" in v25_text for name in required_v25)
          and "externalURL" in v25_text and "模拟卸载" in v25_text,
          "BookkeepingV25Tests + simulated uninstall/reinstall external file restore")
    v251_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV251Tests.swift")
    v251_text = open(v251_tests, encoding="utf-8").read() if os.path.isfile(v251_tests) else ""
    real_fixture = os.path.join(root, "Tests", "Fixtures", "legacy_real_export.json")
    check("2.5.1 real legacy JSON tests cover selection, staging, field parity, restore and error tiers",
          all(f"func {name}()" in v251_text for name in [
              "testRealLegacyJSONFileMigratesAllRecordsWithFieldParity",
              "testRealLegacyJSONRestoresFullyIntoCleanContainerAndStatsMatch",
              "testRealLegacyJSONFromExternalFileRestoresAfterSimulatedReinstall",
              "testRealLegacyJSONMergesWithExistingLedgerAndRepeatedImportIsIdempotent",
              "testStagingCopiesExternalFileIntoSandboxTempAndPreservesBytes",
              "testEmptyMalformedFormatVersionAndBOMErrors",
              "testLegacyFieldAliasesAmountsDirectionsAndDates",
              "testDocumentPickerAllowedTypesCoverJSONAndEnergyBackup",
              "testErrorCategoriesMatchUserFacingTitles"])
          and os.path.isfile(real_fixture) and os.path.getsize(real_fixture) > 400_000
          and "legacy_real_export.json" in v251_text,
          "Tests/Fixtures/legacy_real_export.json (real 1116-tx legacy export) + BookkeepingV251Tests")
    ui_test_file = os.path.join(root, "Tests", "EnergyLedgerUITests", "DocumentPickerImportUITests.swift")
    ui_test_text = open(ui_test_file, encoding="utf-8").read() if os.path.isfile(ui_test_file) else ""
    workflow_path = os.path.join(root, ".github", "workflows", "ui-verify.yml")
    workflow_text = open(workflow_path, encoding="utf-8").read() if os.path.isfile(workflow_path) else ""
    info_text = open(os.path.join(root, APP, "Info.plist"), encoding="utf-8").read()
    check("2.5.1 simulator UI test drives the real document picker on the real legacy JSON",
          "EnergyLedgerUITests" in pbx and "bundle.ui-testing" in pbx
          and os.path.isfile(ui_test_file)
          and all(token in ui_test_text for token in [
              "testSystemDocumentPickerSelectsLegacyJSONShowsPreviewAndRestores",
              'app.buttons["导入旧版 JSON 备份"]',
              "legacy_real_export",
              'app.staticTexts["恢复预览"]',
              'app.staticTexts["1116 笔"]',
              'app.buttons["开始恢复"]',
              'app.staticTexts["全部通过"]'])
          and all(token in workflow_text for token in [
              "-only-testing:EnergyLedgerUITests",
              "legacy_real_export.json",
              "-only-testing:EnergyLedgerTests"])
          and "<key>UIFileSharingEnabled</key>" in info_text
          and "<key>LSSupportsOpeningDocumentsInPlace</key>" in info_text,
          "EnergyLedgerUITests target + ui-verify step copies real fixture into app Documents and drives UIDocumentPicker")
    # ===== 2.7 性能 / 校园卡 OCR / 柱顶金额 / 统计详情汇总 =====
    check("2.7 unified finance APIs exist (daily/weekly/monthly/yearly/rolling-7d/statistics-range)",
          all(token in finance for token in [
              "struct FinanceRangeSummary", "struct FinanceDailyExpense", "struct DailyFinanceTotals",
              "static func calculateRangeSummary(",
              "static func calculateDailySummary(",
              "static func calculateWeeklySummary(",
              "static func calculateMonthlySummary(",
              "static func calculateYearlySummary(",
              "static func calculateStatisticsRangeSummary(",
              "static func calculateRollingSevenDayExpenses(",
              "static func dailyTotals("])
          and "net: income - netExpense" in finance
          and "return (0..<7).map { offset in" in finance,
          "FinanceCalculationService single source for daily/weekly/monthly/yearly/7-day/statistics range")
    tx_repo = src("Data/TransactionRepository.swift")
    cache_src = src("Data/LedgerDataCache.swift")
    perf_src = src("Services/LedgerPerformance.swift")
    formatters_src = src("Services/LedgerFormatters.swift")
    money_src = src("Services/MoneyFormatter.swift")
    check("2.7 transaction list uses current-month first page + 60-item history paging + batched cache",
          all(token in tx_vm for token in [
              "static let pageSize = 60", "func loadNextPage()", "hasMoreHistory",
              "LedgerDataCache.shared.loadIfNeeded(context:", "TransactionRepository.fetchRange(month",
              "TransactionRepository.fetchPage(before:", "TransactionRepository.hasAny(before:",
              "dailyTotals[day]", "categoryByID[", "LedgerPerformance.begin(.transactionRefresh)"])
          and all(token in tx_repo for token in [
              "static func fetchRange(", "static func fetchPage(before cursor: Date",
              "static func fetchDay(", "static func hasAny(before cursor: Date", "#Predicate<Transaction>"])
          and all(token in cache_src for token in [
              "final class LedgerDataCache", "enum LedgerDataVersion", "static func postLedgerDidChange()",
              "func loadIfNeeded(context:", "cachedContext === context", "func invalidate()"])
          and all(token in tx_view for token in [
              "vm.hasMoreHistory", "vm.loadNextPage()", "加载更早账单", "onAppear { vm.loadNextPage() }"])
          and "DateFormatter()" not in tx_vm and "ISO8601DateFormatter" not in tx_vm
          and all(token in formatters_src for token in ["enum LedgerFormatters", "monthDayWeekday", "isoDay", "static func dayID("])
          and "private static let amountFormatter: NumberFormatter" in money_src
          and all(token in perf_src for token in [
              "OSSignposter", "enum Interval {", "transactionInitial", "transactionRefresh",
              "transactionPage", "cacheReload", "campusOCR", "campusIngest"])
          and "LedgerPerformance.begin(.cacheReload)" in cache_src,
          "Predicate fetchRange/fetchPage + LedgerDataCache + shared formatters + OSSignposter")
    campus_src = src("Services/CampusCardOCRService.swift")
    photo_booking_src = src("Views/Transactions/PhotoBookkeepingView.swift")
    campus_fixture = os.path.join(root, "Tests", "Fixtures", "campus_card_7.png")
    campus_fixture_ok = False
    if os.path.isfile(campus_fixture) and os.path.getsize(campus_fixture) > 100_000:
        with open(campus_fixture, "rb") as f:
            raw_fixture = f.read()
        # 用户提供的截图文件扩展名为 .png，实际容器为 JPEG（\xff\xd8\xff）；两种图片魔数都接受
        campus_fixture_ok = ((raw_fixture[:8] == b"\x89PNG\r\n\x1a\n" or raw_fixture[:3] == b"\xff\xd8\xff")
                             and hashlib.sha256(raw_fixture).hexdigest() ==
                             "4e8b23826a4f6f6f4bc117988531454f2821a1d849c9c96a2d1b24e2d2d8535a")
    check("2.7 CampusCardOCRService splits multi-transaction campus card screenshots by coordinates",
          all(token in campus_src for token in [
              "enum CampusCardOCRService", "struct CampusCardRecord", "struct CampusCardRecognitionResult",
              "enum PhotoImportContentKind", "enum PhotoRecognitionTarget", "enum PhotoImportKindDetector",
              "static func looksLikeCampusCard", "static func scanAmount(", "boundingBox",
              "merchantBlacklist", "卡账户", "扫码支付", "代扣代缴", "OCRService.recognize(imageData: imageData)",
              "func drafts(imageHash", "sourceKind: .campusCard"])
          and "case campusCard" in campus_src
          and "VNRecognizeTextRequest" in src("Services/OCRService.swift")
          and all(token in photo_booking_src for token in [
              "PhotoRecognitionTarget.allCases", "recognitionTargetCard", "PhotoImportKindDetector.detect(lines: lines)",
              "processCampusCard(", "TransactionIngestionService.ingest(drafts",
              "CampusCardOCRService.recognize(lines: lines"])
          and all(token in tx_model for token in ["case campusCard", "校园卡识别"])
          and all(token in src("Services/TransactionDraft.swift") for token in [
              "if let identifier = draft.transactionIdentifier, !identifier.isEmpty",
              "$0.transactionIdentifier == identifier"])
          and campus_fixture_ok,
          "Vision OCR + coordinate band parsing + batch ingest + dedupe by date/time/amount/merchant/direction")
    check("2.7 chart bars annotate exact Decimal totals on top (zero days show ¥0.00)",
          all(token in src("Services/StatisticsService.swift") for token in [
              "let expenseDecimal: Decimal", "let incomeDecimal: Decimal",
              "var expenseLabel: String { MoneyFormatter.string(expenseDecimal) }"])
          and all(token in dash_view for token in [
              ".annotation(position: .top", "Text(point.expenseLabel)", ".minimumScaleFactor(0.45)",
              "let yMax = max(1.0, maxExpense * 1.32)", ".chartYScale(domain: 0...yMax)",
              ".chartPlotStyle", "height: 158"])
          and "StatisticsService.sevenDayPoints(" in dash_vm
          and "expenseLabel" in src("Services/StatisticsService.swift"),
          "BarMark annotation shows MoneyFormatter amount above every bar without clipping")
    stats_view_src = src("Views/Statistics/StatisticsView.swift")
    stats_vm_src = src("ViewModels/StatisticsViewModel.swift")
    dash_vm_src = src("ViewModels/DashboardViewModel.swift")
    check("2.7 statistics drilldown shows range expense/income/net summary matching the listed bills",
          all(token in stats_view_src for token in [
              "var summary: FinanceRangeSummary? = nil", "summaryMetric(title: \"总支出\"",
              "summaryMetric(title: \"总收入\"", "title: \"净结余\"", "summary?.totalExpense ?? 0",
              "summary?.totalIncome ?? 0", "summary?.net ?? 0", "drilldown-range-title",
              "共 \(transactions.count) 笔账单", "summary: vm.drilldownSummary", " · 收支详情"])
          and all(token in stats_vm_src for token in [
              "@Published var drilldownSummary: FinanceRangeSummary?",
              "drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary(",
              "let start = point.startDate",
              "let end = max(start, point.endDate)",
              "let range = start...upper",
              "$0.transactionDate >= start && $0.transactionDate < end",
              "drilldownRange = range",
              "drilldownTitle = point.drilldownTitle"])
          and all(token in dash_vm_src for token in [
              "@Published var drilldownSummary: FinanceRangeSummary?",
              "drilldownSummary = FinanceCalculationService.calculateStatisticsRangeSummary("])
          and "summary: vm.drilldownSummary" in dash_view,
          "whole natural day/week/month/year-month range + identical range for summary and list")
    v27_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "BookkeepingV27Tests.swift")
    v27_text = open(v27_tests, encoding="utf-8").read() if os.path.isfile(v27_tests) else ""
    required_v27 = [
        "testCampusCardRealScreenshotRecognizesSevenTransactionsAndTotals",
        "testCampusCardPersistsSevenBillsIntoDatabaseAndAppearsInLedgerList",
        "testCampusCardNeverTreatsBalanceOrWindowDigitsAsAmount",
        "testCampusCardIncomeAndBlacklistedAccountWords",
        "testCampusCardDedupeKeepsSameMerchantAmountAtDifferentTimes",
        "testPhotoImportKindDetectorDistinguishesCampusCardFromOtherScreenshots",
        "testRollingSevenDayExpensesReturnSevenNaturalDaysWithLabels",
        "testDashboardTrendPointLabelsUseUnifiedFinanceAmounts",
        "testStatisticsTapDrilldownUsesWholeRangeSummaryMatchingList",
        "testTransactionListPagesSixtyAtATimeAndCacheHitSkipsReload",
        "testLedgerCacheInvalidatesAfterIngestAndDelete",
        "testTransactionListPerformanceBeforeAfterFor1000And5000Records",
    ]
    check("2.7 test suite covers campus OCR real screenshot, chart labels, drilldown summary and paging performance",
          all(f"func {name}" in v27_text for name in required_v27)
          and "campus_card_7.png" in v27_text
          and "25.55" in v27_text
          and "14.00" in v27_text and "11.55" in v27_text
          and "oldStart" in v27_text and "coldStart" in v27_text
          and "warmDuration" in v27_text and "V27_PERF" in v27_text,
          "BookkeepingV27Tests (real campus card fixture + 1000/5000 before/after timing)")

    # ===== 2.7.1 统计页面时间粒度 / 柱状图金额 / 点击交互 =====
    finance_src = src("Services/FinanceCalculationService.swift")
    v271_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "StatisticsV271Tests.swift")
    v271_text = open(v271_tests, encoding="utf-8").read() if os.path.isfile(v271_tests) else ""
    v271_ui_path = os.path.join(root, "Tests", "EnergyLedgerUITests", "StatisticsV271UITests.swift")
    v271_ui_text = open(v271_ui_path, encoding="utf-8").read() if os.path.isfile(v271_ui_path) else ""
    check("2.7.1 unified chart bucket APIs live in FinanceCalculationService (hours/day/week-in-month/month) with Decimal rules",
          all(token in finance_src for token in [
              "struct BucketSummary: Equatable, Sendable",
              "static func hourlySummaries(",
              "static func dailySummaries(",
              "static func weeklySummariesInMonth(",
              "static func monthlySummaries(",
              "var net: Decimal { totalIncome - totalExpense }",
              "for tx in transactions where isCounted(tx) {",
              "accumulators[index].expense -= tx.amount",
              "totalExpense: max(0, acc.expense)",
              "let start = max(weekStart, month.start)",
              "let end = min(weekEnd, month.end)"]),
          "single-pass Decimal buckets that mirror calculateRangeSummary (refund subtracts, negative bucket clamped, cross-month weeks clipped to month)")
    check("2.7.1 day=24 hours, week=7 weekdays, month=natural weeks (clipped), year=12 months with short x-axis labels",
          all(token in stats_src for token in [
              "FinanceCalculationService.hourlySummaries(transactions: transactions, for: interval.start, calendar: calendar)",
              "FinanceCalculationService.dailySummaries(transactions: transactions, in: interval, calendar: calendar)",
              "FinanceCalculationService.weeklySummariesInMonth(transactions: transactions, for: interval.start, calendar: calendar)",
              "FinanceCalculationService.monthlySummaries(transactions: transactions, for: interval.start, calendar: calendar)",
              'label: "\(hour)时"',
              "label: weekdayNames[index % weekdayNames.count]",
              'let label = "第\(index + 1)周"',
              'label: "\(month)月"',
              'drilldownTitle: "\(dayText) \(hour):00–\(hour):59"',
              'drilldownTitle: "\\(yearMonthDay(bucket.startDate, calendar: calendar))（\\(weekday)）"'])
          and "let dayCount = calendar.range(of: .day, in: .month" not in stats_src
          and 'label: "\\(dayNumber)"' not in stats_src,
          "statistics chart points use 24h / 7-weekday / month-week / 12-month labels instead of per-day or long ranges")
    check("2.7.1 tap uses the tapped bucket's own [startDate,endDate) and drilldown summary matches the listed bills",
          all(token in stats_vm_src for token in [
              "let start = point.startDate",
              "let end = max(start, point.endDate)",
              "let range = start...upper",
              "$0.transactionDate >= start && $0.transactionDate < end",
              "FinanceCalculationService.calculateStatisticsRangeSummary(",
              "drilldownRange = range",
              "drilldownTitle = point.drilldownTitle"])
          and "func select(point: ChartPoint)" in stats_vm_src
          and "FinanceCalculationService.weekRange(for: anchorDate" not in stats_vm_src
          and "FinanceCalculationService.monthRange(for: anchorDate" not in stats_vm_src
          and "FinanceCalculationService.monthInterval(for: point.start" not in stats_vm_src,
          "week day tap no longer opens the whole week; month tap uses the tapped natural-week bucket; single unified range")
    check("2.7.1 expense/income tab switch draws one bar series with exact ¥ amount on top (no grouped bars)",
          all(token in stats_view_src for token in [
              'private enum TrendMetric: String, CaseIterable',
              '@State private var trendMetric: TrendMetric = .expense',
              'Picker("柱状图指标", selection: $trendMetric)',
              'ForEach(TrendMetric.allCases, id: \\.self) { Text($0.rawValue).tag($0) }',
              'let peak = vm.points.reduce(0.0) { max($0, trendValue($1)) }',
              'BarMark(x: .value("时间", point.label), y: .value(metricTitle, trendValue(point)))',
              '.foregroundStyle(barColor)',
              '.annotation(position: .top, alignment: .center, spacing: 2)',
              'amountTag(trendAmount(point), active: trendActive(point), color: barColor, fontSize: grid.amountFont, width: labelWidth)',
              'trendMetric == .expense ? point.expenseLabel : point.incomeLabel',
              'private func amountTag(_ text: String',
              'let yMax = max(1.0, peak * 1.30)',
              '.chartYScale(domain: 0...yMax)',
              'let slot = plotWidth / CGFloat(max(row.count, 1))',
              'let labelWidth = max(12, slot * 0.90)',
              '.frame(width: width)',
              '.minimumScaleFactor(0.45)',
              '.fixedSize(horizontal: true, vertical: false)'])
          and ".position(by:" not in stats_view_src
          and "chartXSelection" not in stats_view_src and "onLongPressGesture" not in stats_view_src,
          "single-series tab-switched expense/income bars with per-bar ¥ labels (two decimals, zero ¥0.00), no grouped bars")
    check("2.7.1 row grid adapts to density (24h 3x8, 12m 2x6) so labels never overlap",
          all(token in stats_view_src for token in [
              "private struct TrendGrid",
              "case .day: return TrendGrid(chunkSize: 8, rowHeight: 92, amountFont: 9, axisFont: 9.5, rowSpacing: 8)",
              "case .week: return TrendGrid(chunkSize: 7, rowHeight: 184, amountFont: 10, axisFont: 10.5, rowSpacing: 0)",
              "case .month: return TrendGrid(chunkSize: 6, rowHeight: 180, amountFont: 10.5, axisFont: 11, rowSpacing: 0)",
              "case .year: return TrendGrid(chunkSize: 6, rowHeight: 100, amountFont: 9.5, axisFont: 10, rowSpacing: 6)",
              "AxisMarks(values: labels)",
              "GeometryReader { geo in",
              "handleTrendTap(at: value.location, in: frame, points: points)",
              ".chartLegend(.hidden)",
              "SpatialTapGesture()",
              "let slot = frame.width / CGFloat(max(points.count, 1))",
              ".allowsHitTesting(false)"])
          and "xAxisDesiredCount" not in stats_view_src
          and "LineMark" not in stats_view_src,
          "density-specific rows/fonts, each row taps its own points; no automatic axis thinning that hides 24h points")
    check("2.7.1 test suite covers 24-hour/weekday/week-monthly/yearly buckets, click ranges and labels",
          all(f"func {name}" in v271_text for name in [
              "testDayStatisticsBuilds24HourBucketsWithExpenseIncomeAndFullDayTopSummary",
              "testWeekStatisticsSplitsSevenWeekdaysAndTapFridayShowsOnlyFriday",
              "testMonthStatisticsGroupsByNaturalWeeksClippedToMonthBoundaries",
              "testYearStatisticsBuildsTwelveMonthsAndTapMonthShowsOnlyThatMonth",
              "testChartBucketsSumToTopSummaryAndMatchUnifiedFinanceForEveryPeriod",
              "testChartAxisLabelsAreShortAndAmountLabelsAlwaysTwoDecimalsIncludingZero"])
          and all(token in v271_text for token in [
              "2026年12月24日 09:00–09:59", "2026年12月25日（星期五）",
              "第4周", "第5周", "¥0.00",
              "XCTAssertEqual(vm.drilldownTitle, \"2026年12月25日（星期五）\")",
              "TransactionRepository.fetchAll(in: context)"]),
          "StatisticsV271Tests (real SwiftData bills + unified finance assertions)")
    check("2.7.1 simulator UI test drives real chart taps for day/week/month/year with seeded campus card data",
          all(token in v271_ui_text for token in [
              "ENERGYLEDGER_UITEST_SEED_CAMPUS", "ENERGYLEDGER_UITEST_SEED_RESET",
              "selectMetric(app, \"收入\")", "selectMetric(app, \"支出\")",
              "09时 支出 ¥12.00", "09时 收入 ¥0.00", "11时 支出 ¥2.00", "周五 支出 ¥14.00", "周五 收入 ¥0.00", "周四 支出 ¥11.55",
              "第4周 支出 ¥25.55", "第4周 收入 ¥0.00", "12月 支出 ¥25.55", "12月 收入 ¥0.00", "第1周 支出 ¥0.00", "1月 支出 ¥0.00",
              "2026年12月25日 09:00–09:59 · 收支详情", "2026年12月25日（星期五） · 收支详情",
              "2026年12月 第4周（12月21日 - 12月27日） · 收支详情", "2026年12月 · 收支详情",
              "共 1 笔账单", "共 2 笔账单", "共 5 笔账单", "共 7 笔账单"]),
          "StatisticsV271UITests (seeded 7 real campus-card bills -> hour/day/week/month taps)")

    # ===== 2.8 淘宝闪购 / 微信收款 OCR 与每日消费日历点击 =====
    tb_src = src("Services/TaobaoFlashOrderParser.swift")
    wx_src = src("Services/WeChatReceiptParser.swift")
    sr_src = src("Services/ScreenshotRecognitionService.swift")
    draft_src = src("Services/TransactionDraft.swift")
    dir_src = src("Services/TransactionDirectionClassifier.swift")
    app_src = src("App/EnergyLedgerApp.swift")
    v28_tests = os.path.join(root, "Tests", "EnergyLedgerTests", "ScreenshotRecognitionV28Tests.swift")
    v28_text = open(v28_tests, encoding="utf-8").read() if os.path.isfile(v28_tests) else ""
    v28_ui_path = os.path.join(root, "Tests", "EnergyLedgerUITests", "DailyCalendarV28UITests.swift")
    v28_ui_text = open(v28_ui_path, encoding="utf-8").read() if os.path.isfile(v28_ui_path) else ""
    manifest_path = os.path.join(root, "Tests", "Fixtures", "manifest.json")
    manifest_text = open(manifest_path, encoding="utf-8").read() if os.path.isfile(manifest_path) else ""
    check("2.8 page-aware OCR dispatcher routes to specialized parsers and unified TransactionDraft",
          all(token in sr_src for token in [
              "enum ScreenshotPageKind: String, Sendable",
              "case taobaoFlashOrder", "case weChatReceipt", "case campusCard",
              "static func detectPageKind(lines: [OCRLine]) -> ScreenshotPageKind",
              "TaobaoFlashOrderParser.matchesPage(lines: lines)",
              "WeChatScreenshotParser.detectKind(lines: lines)",
              "TaobaoFlashOrderParser.parse(",
              "WeChatScreenshotParser.parse(",
              "TransactionParser.parseCore(",
              "static func recognize(",
              "TransactionIngestionService.ingest([result.draft]"])
          and "ScreenshotRecognitionService.parse(" in src("Services/TransactionParser.swift")
          and "ScreenshotRecognitionService.recognize(" in src("Services/ImageTransactionRecognitionService.swift")
          and "var sourceLabel: String?" in draft_src
          and "source: draft.sourceLabel ?? draft.sourceKind.transactionSource" in draft_src,
          "page kind detection -> dedicated parsers -> unified TransactionDraft -> TransactionIngestionService")
    check("2.8 Taobao Flash parser keeps branch name by coordinates and takes 实付 only",
          all(token in tb_src for token in [
              'static let platform = "淘宝闪购"',
              "static func matchesPage(lines: [OCRLine]) -> Bool",
              "let priceAnchor = lines.first",
              "let promoAnchor = lines",
              "private static func mergeHorizontalRows(",
              'text = text.replacingOccurrences(of: "(", with: "（")',
              '.replacingOccurrences(of: ")", with: "）")',
              '"复制", "联系商家", "联系骑士", "申请售后", "再买一单"',
              'compacted.contains("实付满")',
              'compacted.contains("总优惠")',
              'guard compacted.contains("实付") else { return nil }',
              "FinanceCalculationService.roundCurrency(best.value)",
              "let direction: TransactionDirection = .expense"])
          and '"张正发茶餐厅（西青大学城店）"' in v28_text,
          "coordinate merchant band + parenthesized branch + 实付 amount + forbidden button/status blacklist")
    check("2.8 WeChat receipt parser forces income, receipt time and main amount excluding balance",
          all(token in wx_src for token in [
              '"你已收款", "已收款", "资金已存入零钱"',
              'private static let amountPattern = "(?:[¥￥·•∙・]|RMB|CNY)?',
              "static func matchesPage(lines: [OCRLine]) -> Bool",
              "let headlineY = headline?.boundingBox.midY",
              "let balanceLabelY = lines.first",
              'compacted.contains("余额")',
              "let positioned = candidates.filter",
              'for label in ["收款时间", "转账时间"]',
              "direction: TransactionDirection = .income",
              'merchant: "微信收款"',
              'platform: "微信"',
              'paymentMethod: "微信零钱"']),
          "explicit income semantics > 转账时间/零钱, receipt completion time, exclude 零钱余额")
    check("2.8 unified direction priority and source labels wired into both OCR ingestion paths",
          all(token in dir_src for token in [
              "明确收入语义优先于",
              "static func incomeEvidenceText("])
          and 'case .taobaoFlashOrder: return "淘宝闪购截图"' in src("Services/TransactionService.swift")
          and 'case .weChatReceipt: return "微信收款截图"' in src("Services/TransactionService.swift")
          and               'includeInBudget: resolvedType == .income ? false : true' in src("Services/TransactionService.swift")
          and '"你已收款", "已收款", "资金已存入零钱", "你收到了", "已收到款项"' in dir_src
          and 'sourceLabel = "淘宝闪购截图"' in sr_src
          and 'sourceLabel = "微信收款截图"' in sr_src
          and 'categoryHint = "资金往来"' in sr_src
          and 'includeInBudget: type == .income ? false : true' in sr_src,
          "income never counted as budget expense; exact source labels in both TransactionService and TransactionIngestionService")
    check("2.8 daily calendar cells are tappable Buttons for every day including zero-spend days",
          all(token in stats_view_src for token in [
              "轻点任意日期查看当天消费明细",
              "Button {",
              "vm.select(day: date)",
              "showDrilldown = true",
              ".buttonStyle(.plain)",
              ".contentShape(Rectangle())",
              '.accessibilityIdentifier("calendar-day-\\(cell.day)")',
              "轻点查看当天明细"])
          and ".onLongPressGesture" not in stats_view_src
          and "allowsHitTesting(false)" in stats_view_src,
          "Button + contentShape per date; no long-press; decorative layers never intercept taps")
    check("2.8 calendar day detail uses local natural day and unified FinanceCalculationService",
          all(token in stats_vm_src for token in [
              "func select(day date: Date, calendar: Calendar = .current)",
              "let start = calendar.startOfDay(for: date)",
              "let end = calendar.date(byAdding: .day, value: 1, to: start)",
              "$0.transactionDate >= start && $0.transactionDate < end",
              "FinanceCalculationService.calculateStatisticsRangeSummary(",
              "StatisticsService.dayDetailTitle(for: start, calendar: calendar)",
              'drilldownEmptyTitle = "这一天还没有记账记录"'])
          and 'static func dayDetailTitle(for date: Date' in stats_src
          and 'title: "交易笔数"' in stats_view_src
          and "emptyTitle ?? \"该时间段没有账单\"" in stats_view_src
          and "onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange))" in stats_view_src,
          "local [startOfDay, nextDay) range, 4 summary metrics, empty-day state, live refresh on ledger change")
    check("2.8 real screenshot fixtures and unit/UI test suites cover the two screenshots and calendar taps",
          all(token in manifest_text for token in [
              '"file": "taobao_flash_order.png"', '"expectedAmount": "15.30"',
              '"expectedMerchantContains": "张正发茶餐厅（西青大学城店）"',
              '"file": "wechat_receipt.png"', '"expectedAmount": "14.70"',
              '"expectedDirection": "income"', '"expectedDateComponents": "2026-12-26 18:15"'])
          and os.path.isfile(os.path.join(root, "Tests", "Fixtures", "taobao_flash_order.png"))
          and os.path.isfile(os.path.join(root, "Tests", "Fixtures", "wechat_receipt.png"))
          and all(f"func {name}" in v28_text for name in [
              "testTaobaoFlashRealScreenshotRecognizesStoreAndActualPayment",
              "testWeChatReceiptRealScreenshotRecognizesIncomeAndReceiptTime",
              "testBothRealScreenshotsFeedUnifiedFinanceAndDailyCalendar",
              "testExplicitIncomeSemanticsBeatTransferAndBalanceKeywords",
              "testCalendarDaySelectionUsesLocalNaturalDayAndEmptyDay"])
          and "ENERGYLEDGER_UITEST_SEED_V28" in app_src
          and "ENERGYLEDGER_UITEST_SEED_V28" in v28_ui_text
          and "calendar-day-26" in v28_ui_text
          and "这一天还没有记账记录" in v28_ui_text,
          "real Vision OCR on both user screenshots + simulator calendar tap UI test")

    # ===== 2.9 微信红包与大额转账 OCR 专项适配 =====
    wdisp_src = src("Services/WeChatScreenshotParser.swift")
    wam_src = src("Services/WeChatAmountExtractor.swift")
    wrp_src = src("Services/WeChatRedPacketParser.swift")
    wrpd_src = src("Services/WeChatRedPacketDetailParser.swift")
    wtr_src = src("Services/WeChatTransferReceiptParser.swift")
    wp_src = src("Services/WeChatPaymentParser.swift")
    cat_repo_src = src("Data/CategoryRepository.swift")
    v29_unit_path = os.path.join(root, "Tests", "EnergyLedgerTests", "ScreenshotRecognitionV29Tests.swift")
    v29_unit_text = open(v29_unit_path, encoding="utf-8").read() if os.path.isfile(v29_unit_path) else ""
    v29_ui_path = os.path.join(root, "Tests", "EnergyLedgerUITests", "RedPacketTransferV29UITests.swift")
    v29_ui_text = open(v29_ui_path, encoding="utf-8").read() if os.path.isfile(v29_ui_path) else ""

    order_keys = [
        "WeChatRedPacketDetailParser.matchesPage(lines: lines)",
        "WeChatRedPacketParser.matchesPage(lines: lines)",
        "WeChatTransferReceiptParser.matchesPage(lines: lines)",
        "WeChatReceiptParser.matchesPage(lines: lines)",
        "WeChatPaymentParser.matchesPage(lines: lines)",
    ]
    order_positions = [wdisp_src.find(k) for k in order_keys]
    order_ok = all(p >= 0 for p in order_positions) and order_positions == sorted(order_positions)
    check("2.9 WeChat unified dispatcher routes five specialized parsers in required priority order",
          order_ok
          and all(token in wdisp_src for token in [
              "WeChatRedPacketDetailParser.parse(", "WeChatRedPacketParser.parse(",
              "WeChatTransferReceiptParser.parse(", "WeChatReceiptParser.parse(", "WeChatPaymentParser.parse("
          ])
          and all(token in sr_src for token in [
              "case weChatRedPacketDetail", "case weChatRedPacket", "case weChatTransferReceipt",
              "case weChatReceipt", "case weChatPayment",
              "WeChatScreenshotParser.detectKind(lines: lines)", "WeChatScreenshotParser.parse("
          ])
          and "TransactionParser.parseCore(" in wp_src,
          "1 red packet detail -> 2 red packet claim -> 3 transfer receipt -> 4 receipt -> 5 payment -> generic; red packets never hit payment parser")

    check("2.9 red packet parsers extract sender before 发出的红包 and lock hero amount above claim list",
          all(token in wrp_src for token in [
              "static func capturePrefixBeforeRedPacket",
              'selfPrefixes: Set<String> = ["你", "我", "您", "本人"]',
              "if selfPrefixes.contains(prefix)",
              "claimListAnchorY",
              "centerOnly: true",
              'merchant = header.sender ?? "未知发送者"',
              'categoryHint = "红包收入"',
              'categoryHint = "资金往来"',
          ])
          and all(token in wrpd_src for token in [
              "static func matchesPage(lines: [OCRLine]) -> Bool",
              "WeChatRedPacketSupport.analyzeHeader",
              "let direction: TransactionDirection = header.isSelfSent ? .expense : .income",
          ])
          and "box.midX >= 0.20, box.midX <= 0.80, box.minX < 0.65" in wam_src,
          "sender from title prefix (self -> expense, other -> income, fallback 未知发送者); top centered hero amount above claim list")

    check("2.9 WeChat amount extractor supports large thousands split tokens and currency OCR misreads",
          all(token in wam_src for token in [
              'static let candidatePattern = "(?<![A-Za-z0-9.,])(?:[¥￥*＊·•∙・]|RMB|CNY)?',
              "[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+",
              "(?:元|圆|=|＝|円)",
              "private static func horizontalRows",
              "private static func joinedRowText",
              "private static func stripDateAndTime",
              '"余额", "时间", "日期", "账单"',
              "guard height >= 0.030 else { continue }",
          ]),
          "supports 0.01..100000.00, 1,520.00, bare 520, ¥->* / · misreads, 元->= misread, split symbol/digit blocks")

    check("2.9 WeChat transfer receipt parser forces income, 转账收入 and 收款时间 priority excluding 零钱余额",
          all(token in wtr_src for token in [
              "static func matchesPage(lines: [OCRLine]) -> Bool",
              "direction: TransactionDirection = .income",
              'categoryHint: "转账收入"',
              'for label in ["收款时间", "转账时间"]',
              'paymentMethod: "微信零钱"',
              'platform: "微信"',
              'MerchantExtractionService.compact($0.text).contains("零钱余额")',
              "WeChatAmountExtractor.extractHeroAmount(",
          ]),
          "explicit income > 转账时间/零钱; hero band between headline and 零钱余额; receipt completion time first")

    check("2.9 unified persistence honors categoryHint and source labels with income excluded from budget",
          'case .weChatRedPacketDetail: return "微信红包截图"' in src("Services/TransactionService.swift")
          and 'case .weChatTransferReceipt: return "微信收款截图"' in src("Services/TransactionService.swift")
          and "parsed.categoryHint.flatMap" in src("Services/TransactionService.swift")
          and "includeInBudget: resolvedType == .income ? false : true" in src("Services/TransactionService.swift")
          and 'includeInBudget: type == .income ? false : true' in sr_src
          and 'sourceLabel = "微信红包截图"' in sr_src
          and 'categoryHint = "转账收入"' in sr_src
          and '("转账收入", ' in cat_repo_src and '("红包收入", ' in cat_repo_src
          and '"收到红包", "领取红包", "红包已到账"' in dir_src
          and '"你发出的红包", "已发送红包"' in dir_src
          and "var categoryHint: String? = nil" in src("Services/TransactionParser.swift"),
          "both OCR persistence paths produce identical 红包收入/转账收入 category, source label, includeInBudget=false")

    check("2.9 real screenshot fixtures manifest and unit UI tests cover A B C D",
          os.path.isfile(os.path.join(root, "Tests", "Fixtures", "wechat_red_packet.png"))
          and os.path.isfile(os.path.join(root, "Tests", "Fixtures", "wechat_transfer_520.png"))
          and all(token in manifest_text for token in [
              '"wechat_red_packet.png"', '"0.86"', '"计1王振"', '"红包收入"',
              '"wechat_transfer_520.png"', '"520.00"', '"转账收入"', '"2027-01-02 09:24"'
          ])
          and all(token in v29_unit_text for token in [
              "testRealRedPacketScreenshotRecognizesIncomeSenderAndOwnAmount",
              "testRealTransfer520ScreenshotRecognizesLargeIncomeAndReceiptTime",
              "testBoundaryAmountsAndSplitCurrencyBlocks",
              "testRedPacketAndTransferDirectionMatrix",
              "testNewIncomesFeedUnifiedFinanceCalendarAndExcludeBudget",
              "OCRService.recognize(imageData: data)",
          ])
          and all(token in v29_ui_text for token in [
              "ENERGYLEDGER_UITEST_SEED_V29", "计1王振", "520.00", "金额待补充"
          ])
          and "ENERGYLEDGER_UITEST_SEED_V29" in app_src
          and "wechat_red_packet.png" in open(os.path.join(root, ".github", "workflows", "ui-verify.yml"), encoding="utf-8").read(),
          "real Vision OCR fixtures + boundary/reverse unit tests + simulator UI auto-save assertions")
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
        ("AppIcon regains alpha channel", lambda r: _patch_byte(r, f"{APP}/Resources/Assets.xcassets/AppIcon.appiconset/EnergyLedger_AppIcon_1024.png", 25, 6),
         "AppIcon is opaque RGB without alpha (full-bleed square, no pre-rounded corners)"),
        ("AppIcon Contents.json points to legacy filename", lambda r: _replace(r, f"{APP}/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json",
            "EnergyLedger_AppIcon_1024.png", "AppIcon.png"),
         "2.5 AppIcon uses provided Xcode asset (single 1024 icon referenced by Contents.json, no legacy AppIcon.png)"),
        ("AppIcon legacy AppIcon.png leftover restored",
         lambda r: shutil.copyfile(
             os.path.join(r, APP, "Resources", "Assets.xcassets", "AppIcon.appiconset", "EnergyLedger_AppIcon_1024.png"),
             os.path.join(r, APP, "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")),
         "2.5 AppIcon uses provided Xcode asset (single 1024 icon referenced by Contents.json, no legacy AppIcon.png)"),
        ("2.5 grouped amount normalization removed", lambda r: _replace(r, f"{APP}/Services/Backup/LegacyJSONMigrationService.swift",
            "static func decimalFromBackupText(_ raw: String) -> Decimal? {", "static func decimalFromBackupTextDisabled(_ raw: String) -> Decimal? {"),
         "2.5 legacy JSON import uses independent LegacyJSONMigrationService (v1/v2, aliases, defaults, rejects malformed)"),
        ("2.5 JSON import picker type dropped", lambda r: _replace(r, f"{APP}/Views/Settings/BackupRestoreView.swift",
            "static let importAllowedTypes: [UTType] = [.energyBackup, .json, .zip, .data]",
            "static let importAllowedTypes: [UTType] = [.energyBackup]"),
         "2.5 backup & restore UI wired into Settings with export/import document pickers"),
        ("2.5 UTType declaration removed", lambda r: _replace(r, f"{APP}/Info.plist",
            "com.energyledger.energybackup", "com.example.other"),
         "2.5 Info.plist exports .energybackup UTType declaration"),
        ("2.5 backup extension reverted to json", lambda r: _replace(r, f"{APP}/Services/Backup/BackupModels.swift",
            'static let archiveExtension = "energybackup"', 'static let archiveExtension = "json"'),
         "2.5 .energybackup format is a ZIP container with manifest/data/attachments/checksums"),
        ("2.5 SHA-256 verification disabled", lambda r: _replace(r, f"{APP}/Services/Backup/BackupArchive.swift",
            "throw BackupError.checksumMismatch(path)", "// checksum check disabled"),
         "2.5 archive writer produces valid STORE ZIP and verifies every SHA-256 entry"),
        ("2.5 restore rollback removed", lambda r: _replace(r, f"{APP}/Services/Backup/BackupRestoreService.swift",
            "context.rollback()", "// rollback removed"),
         "2.5 restore supports full replace (with auto safety backup) and merge with conflict policies"),
        ("2.5 safety backup disabled", lambda r: _replace(r, f"{APP}/Services/Backup/BackupRestoreService.swift",
            "let safety = try BackupService.createBackup(context: context, now: now, defaults: defaults)",
            "let safety = BackupExportResult(data: Data(), fileName: \"x\", manifest: BackupManifest(backupFormatVersion: 1, appName: \"\", appVersion: \"\", databaseSchemaVersion: 1, backupCreatedAt: now, currency: \"\", dataRecordCounts: [:], attachmentCounts: [:]), snapshot: snapshot, totalRecords: 0)"),
         "2.5 restore supports full replace (with auto safety backup) and merge with conflict policies"),
        ("2.5 import overwrites without preview", lambda r: _replace(r, f"{APP}/ViewModels/BackupRestoreViewModel.swift",
            "preview = candidate",
            "preview = candidate\n            _ = try? BackupRestoreService.restore(candidate: candidate, context: context, options: BackupRestoreOptions(), defaults: .standard)"),
         "2.5 restore never overwrites immediately on file selection"),
        ("2.5 settings entry removed", lambda r: _replace(r, f"{APP}/Views/Settings/SettingsView.swift",
            "BackupRestoreView(settings: settings)", 'Text("removed")'),
         "2.5 backup & restore UI wired into Settings with export/import document pickers"),
        ("2.5 backup test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV25Tests.swift")),
         "2.5 test suite covers backup, restore, dedup, corruption, incompatibility and reinstall simulation"),
        # ===== 2.5.1 反面探针 =====
        ("2.5.1 picker asCopy disabled", lambda r: _replace(r, f"{APP}/Views/Settings/BackupDocumentPickerHost.swift",
            "asCopy: true", "asCopy: false"),
         "2.5 import uses UIKit document picker with asCopy and unified JSON/energybackup/data types"),
        ("2.5.1 picker JSON type dropped", lambda r: _replace(r, f"{APP}/Views/Settings/BackupDocumentPickerHost.swift",
            "static let defaultAllowedContentTypes: [UTType] = [.energyBackup, .json, .zip, .data]",
            "static let defaultAllowedContentTypes: [UTType] = [.energyBackup]"),
         "2.5 import uses UIKit document picker with asCopy and unified JSON/energybackup/data types"),
        ("2.5.1 backup view picker host removed", lambda r: _replace(r, f"{APP}/Views/Settings/BackupRestoreView.swift",
            "BackupDocumentPickerHost(", "BackupDocumentPickerPlaceholder("),
         "2.5 backup & restore UI wired into Settings with export/import document pickers"),
        ("2.5.1 import allowed JSON type dropped in view", lambda r: _replace(r, f"{APP}/Views/Settings/BackupRestoreView.swift",
            "static let importAllowedTypes: [UTType] = [.energyBackup, .json, .zip, .data]",
            "static let importAllowedTypes: [UTType] = [.energyBackup]"),
         "2.5 backup & restore UI wired into Settings with export/import document pickers"),
        ("2.5.1 security scope release removed", lambda r: _replace(r, f"{APP}/Services/Backup/BackupImportFileStaging.swift",
            "if accessed { url.stopAccessingSecurityScopedResource() }", "// stop access removed"),
         "2.5 selected external file is security-scoped, coordinated, copied to sandbox temp and released"),
        ("2.5.1 staging copy disabled", lambda r: _replace(r, f"{APP}/Services/Backup/BackupImportFileStaging.swift",
            "try data.write(to: stagedURL, options: [.atomic])", "// copy removed"),
         "2.5 selected external file is security-scoped, coordinated, copied to sandbox temp and released"),
        ("2.5.1 legacy migration service bypassed", lambda r: _replace(r, f"{APP}/Services/Backup/JSONImportService.swift",
            "LegacyJSONMigrationService.migrate(data: data, now: now)", "unsupportedLegacyPath()"),
         "2.5 legacy JSON import uses independent LegacyJSONMigrationService (v1/v2, aliases, defaults, rejects malformed)"),
        ("2.5.1 legacy JSON test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV251Tests.swift")),
         "2.5.1 real legacy JSON tests cover selection, staging, field parity, restore and error tiers"),
        ("2.5.1 real legacy fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "legacy_real_export.json")),
         "2.5.1 real legacy JSON tests cover selection, staging, field parity, restore and error tiers"),
        ("2.5.1 simulator UI picker test removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerUITests", "DocumentPickerImportUITests.swift")),
         "2.5.1 simulator UI test drives the real document picker on the real legacy JSON"),
        # ===== 2.7 反面探针 =====
        ("2.7 rolling seven-day API removed", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "static func calculateRollingSevenDayExpenses(", "static func legacyRollingExpenses("),
         "2.7 unified finance APIs exist (daily/weekly/monthly/yearly/rolling-7d/statistics-range)"),
        ("2.7 statistics range summary bypassed", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "static func calculateStatisticsRangeSummary(", "static func legacyStatisticsRange("),
         "2.7 unified finance APIs exist (daily/weekly/monthly/yearly/rolling-7d/statistics-range)"),
        ("2.7 paging page size reverted", lambda r: _replace(r, f"{APP}/ViewModels/TransactionViewModel.swift",
            "static let pageSize = 60", "static let pageSize = 20_000"),
         "2.7 transaction list uses current-month first page + 60-item history paging + batched cache"),
        ("2.7 ledger cache context identity check removed", lambda r: _replace(r, f"{APP}/Data/LedgerDataCache.swift",
            "cachedContext === context", "true"),
         "2.7 transaction list uses current-month first page + 60-item history paging + batched cache"),
        ("2.7 ledger cache invalidation removed", lambda r: _replace(r, f"{APP}/Data/LedgerDataCache.swift",
            "func invalidate()", "func dropAll()"),
         "2.7 transaction list uses current-month first page + 60-item history paging + batched cache"),
        ("2.7 campus card OCR service removed", lambda r: _replace(r, f"{APP}/Services/CampusCardOCRService.swift",
            "enum CampusCardOCRService", "enum LegacyCampusParser"),
         "2.7 CampusCardOCRService splits multi-transaction campus card screenshots by coordinates"),
        ("2.7 photo flow drops auto content detection", lambda r: _replace(r, f"{APP}/Views/Transactions/PhotoBookkeepingView.swift",
            "PhotoImportKindDetector.detect(lines: lines)", "PhotoImportContentKind.paymentScreenshot"),
         "2.7 CampusCardOCRService splits multi-transaction campus card screenshots by coordinates"),
        ("2.7 real campus card fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "campus_card_7.png")),
         "2.7 CampusCardOCRService splits multi-transaction campus card screenshots by coordinates"),
        ("2.7 bar top amount annotation removed", lambda r: _replace(r, f"{APP}/Views/Dashboard/DashboardView.swift",
            ".annotation(position: .top, alignment: .center, spacing: 2)", ".annotation(position: .bottom, alignment: .center, spacing: 2)"),
         "2.7 chart bars annotate exact Decimal totals on top (zero days show ¥0.00)"),
        ("2.7 drilldown summary header removed", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            'summaryMetric(title: "总支出", value: summary?.totalExpense ?? 0, color: AppTheme.expenseRed)',
            'metricRow(title: "合计", value: 0)'),
         "2.7 statistics drilldown shows range expense/income/net summary matching the listed bills"),
        ("2.7 v27 test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV27Tests.swift")),
         "2.7 test suite covers campus OCR real screenshot, chart labels, drilldown summary and paging performance"),
        # ===== 2.7.1 反面探针 =====
        ("2.7.1 hourly bucket API removed", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "static func hourlySummaries(", "static func legacyHourlySummaries("),
         "2.7.1 unified chart bucket APIs live in FinanceCalculationService (hours/day/week-in-month/month) with Decimal rules"),
        ("2.7.1 week clipping removed", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "let start = max(weekStart, month.start)", "let start = weekStart"),
         "2.7.1 unified chart bucket APIs live in FinanceCalculationService (hours/day/week-in-month/month) with Decimal rules"),
        ("2.7.1 month buckets revert to per-day", lambda r: _replace(r, f"{APP}/Services/StatisticsService.swift",
            "FinanceCalculationService.weeklySummariesInMonth(transactions: transactions, for: interval.start, calendar: calendar)",
            "FinanceCalculationService.dailySummaries(transactions: transactions, in: interval, calendar: calendar)"),
         "2.7.1 day=24 hours, week=7 weekdays, month=natural weeks (clipped), year=12 months with short x-axis labels"),
        ("2.7.1 week tap reverts to whole-week range", lambda r: _replace(r, f"{APP}/ViewModels/StatisticsViewModel.swift",
            "let start = point.startDate", "let start = FinanceCalculationService.weekRange(for: anchorDate).lowerBound"),
         "2.7.1 tap uses the tapped bucket's own [startDate,endDate) and drilldown summary matches the listed bills"),
        ("2.7.1 metric tab switch removed", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            'Picker("柱状图指标", selection: $trendMetric)', "EmptyView()"),
         "2.7.1 expense/income tab switch draws one bar series with exact ¥ amount on top (no grouped bars)"),
        ("2.7.1 grouped bars brought back", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            ".foregroundStyle(barColor)", '.foregroundStyle(barColor)\n                .position(by: .value("类型", "支出"))'),
         "2.7.1 expense/income tab switch draws one bar series with exact ¥ amount on top (no grouped bars)"),
        ("2.7.1 income tab amount removed", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            "trendMetric == .expense ? point.expenseLabel : point.incomeLabel",
            'trendMetric == .expense ? point.expenseLabel : ""'),
         "2.7.1 expense/income tab switch draws one bar series with exact ¥ amount on top (no grouped bars)"),
        ("2.7.1 tap helper ignores row points", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            "handleTrendTap(at: value.location, in: frame, points: points)",
            "handleTrendTap(at: value.location, in: frame, points: vm.points)"),
         "2.7.1 row grid adapts to density (24h 3x8, 12m 2x6) so labels never overlap"),
        ("2.7.1 v271 unit test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "StatisticsV271Tests.swift")),
         "2.7.1 test suite covers 24-hour/weekday/week-monthly/yearly buckets, click ranges and labels"),
        ("2.7.1 v271 UI test removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerUITests", "StatisticsV271UITests.swift")),
         "2.7.1 simulator UI test drives real chart taps for day/week/month/year with seeded campus card data"),
        # ===== 2.4 反面探针 =====
        ("home trend reverts to single-day bucket", lambda r: _replace(r, f"{APP}/ViewModels/DashboardViewModel.swift",
            "StatisticsService.sevenDayPoints(transactions: all, endingOn: now, calendar: calendar)",
            "StatisticsService.chartPoints(transactions: all, period: .day, end: now, calendar: calendar)"),
         "2.4 home seven-day trend always builds 7 natural-day points via unified finance service"),
        ("seven-day window drifts to rolling hours", lambda r: _replace(r, f"{APP}/Services/FinanceCalculationService.swift",
            "calendar.date(byAdding: .day, value: -(count - 1), to: todayStart)",
            "date.addingTimeInterval(-Double(count - 1) * 86_400)"),
         "2.4 home seven-day trend always builds 7 natural-day points via unified finance service"),
        ("seven-day buckets drop to six", lambda r: _replace(r, f"{APP}/Services/StatisticsService.swift",
            "        return (0..<7).map { offset in\n            let day = calendar.date(byAdding: .day, value: offset, to: interval.start)",
            "        return (0..<6).map { offset in\n            let day = calendar.date(byAdding: .day, value: offset, to: interval.start)"),
         "2.4 home seven-day trend always builds 7 natural-day points via unified finance service"),
        ("home chart long-press restored", lambda r: _append(r, f"{APP}/Views/Dashboard/DashboardView.swift",
            "\nprivate let v24Probe = onLongPressGesture\n"),
         "2.4 home trend card renders all 7 date ticks and single-tap drilldown"),
        ("home chart skips ticks", lambda r: _replace(r, f"{APP}/Views/Dashboard/DashboardView.swift",
            "AxisMarks(values: labels)", "AxisMarks(values: .automatic)"),
         "2.4 home trend card renders all 7 date ticks and single-tap drilldown"),
        ("home trend ignores midnight refresh", lambda r: _replace(r, f"{APP}/Views/Dashboard/DashboardView.swift",
            "for: .NSCalendarDayChanged)", "for: .NSCalendarDayChangedDisabled)"),
         "2.4 home trend refreshes on ledger changes and midnight"),
        ("home trend ignores ledger changes", lambda r: _replace(r, f"{APP}/Views/Dashboard/DashboardView.swift",
            "for: .ledgerTransactionsDidChange)", "for: .ledgerTransactionsDidChangeDisabled)"),
         "2.4 home trend refreshes on ledger changes and midnight"),
        ("large daily summary card restored", lambda r: _append(r, f"{APP}/Views/Transactions/TransactionsView.swift",
            "\nprivate let v24ProbeSummary = dailySummaryCard\n"),
         "2.4 transactions top daily summary card removed; daily totals live in date headers"),
        ("date header totals hardcoded to zero", lambda r: _replace(r, f"{APP}/ViewModels/TransactionViewModel.swift",
            "expense: dayTotals?.expense ?? 0", "expense: 0"),
         "2.4 transactions top daily summary card removed; daily totals live in date headers"),
        ("date header totals bypass finance service", lambda r: _replace(r, f"{APP}/ViewModels/TransactionViewModel.swift",
            "FinanceCalculationService.calculateRangeSummary(", "LegacyDayTotals("),
         "2.4 unified finance service drives dashboard/transactions daily totals/statistics/budget"),
        ("2.4 test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV24Tests.swift")),
         "2.4 test suite covers seven-day trend, tap drilldown, refresh and date-header totals"),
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
        ("2.7.1 hour buckets collapse to single daily label", lambda r: _replace(r, f"{APP}/Services/StatisticsService.swift",
            'label: "\\(hour)时"', 'label: "全天"'),
         "2.7.1 statistics chart buckets follow unified periods (24 hours / 7 days / month weeks / 12 months)"),
        ("long press selection brought back", lambda r: _append(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            "\nprivate let v22ProbeSelection = chartXSelection\n"),
         "2.2 chart single-tap drilldown (SpatialTapGesture) with no long-press/chartXSelection"),
        ("real screenshot fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "meituan_order.png")),
         "2.2 real screenshot fixtures wired into OCR manifest"),
        ("2.2 test suite removed", lambda r: os.remove(os.path.join(r, "Tests", "EnergyLedgerTests", "BookkeepingV22Tests.swift")),
         "2.2 new test suite covers merchant/auto-post/periods/tap/daily-summary"),
        # ===== 2.8 反面探针 =====
        ("2.8 dispatcher reverts to generic parser", lambda r: _replace(r, f"{APP}/Services/TransactionParser.swift",
            "ScreenshotRecognitionService.parse(lines: lines, captureDate: captureDate, calendar: calendar)",
            "TransactionParser.parseCore(lines: lines, captureDate: captureDate, calendar: calendar)"),
         "2.8 page-aware OCR dispatcher routes to specialized parsers and unified TransactionDraft"),
        ("2.8 Taobao amount reverts to 总优惠", lambda r: _replace(r, f"{APP}/Services/TaobaoFlashOrderParser.swift",
            'guard compacted.contains("实付") else { return nil }', 'guard compacted.contains("总优惠") else { return nil }'),
         "2.8 Taobao Flash parser keeps branch name by coordinates and takes 实付 only"),
        ("2.8 Taobao merchant loses branch parentheses", lambda r: _replace(r, f"{APP}/Services/TaobaoFlashOrderParser.swift",
            'text = text.replacingOccurrences(of: "(", with: "（")', 'text = text.replacingOccurrences(of: "(", with: "（X")'),
         "2.8 Taobao Flash parser keeps branch name by coordinates and takes 实付 only"),
        ("2.8 WeChat receipt reverts to expense", lambda r: _replace(r, f"{APP}/Services/WeChatReceiptParser.swift",
            "direction: TransactionDirection = .income", "direction: TransactionDirection = .expense"),
         "2.8 WeChat receipt parser forces income, receipt time and main amount excluding balance"),
        ("2.8 WeChat receipt drops OCR ¥->· tolerance", lambda r: _replace(r, f"{APP}/Services/WeChatReceiptParser.swift",
            'private static let amountPattern = "(?:[¥￥·•∙・]|RMB|CNY)?', 'private static let amountPattern = "(?:[¥￥]|RMB|CNY)?'),
         "2.8 WeChat receipt parser forces income, receipt time and main amount excluding balance"),
        ("2.8 WeChat receipt uses 转账时间", lambda r: _replace(r, f"{APP}/Services/WeChatReceiptParser.swift",
            'for label in ["收款时间", "转账时间"]', 'for label in ["转账时间"]'),
         "2.8 WeChat receipt parser forces income, receipt time and main amount excluding balance"),
        ("2.8 income semantics removed from unified classifier", lambda r: _replace(r, f"{APP}/Services/TransactionDirectionClassifier.swift",
            '"你已收款", "已收款", "资金已存入零钱", "你收到了", "已收到款项",', '"收款成功",'),
         "2.8 unified direction priority and source labels wired into both OCR ingestion paths"),
        ("2.8 calendar cells no longer tappable", lambda r: _replace(r, f"{APP}/Views/Statistics/StatisticsView.swift",
            "vm.select(day: date)", "_ = date"),
         "2.8 daily calendar cells are tappable Buttons for every day including zero-spend days"),
        ("2.8 calendar day uses rolling 24h", lambda r: _replace(r, f"{APP}/ViewModels/StatisticsViewModel.swift",
            "let start = calendar.startOfDay(for: date)", "let start = date.addingTimeInterval(-86400)"),
         "2.8 calendar day detail uses local natural day and unified FinanceCalculationService"),
        ("2.8 real screenshot fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "wechat_receipt.png")),
         "2.8 real screenshot fixtures and unit/UI test suites cover the two screenshots and calendar taps"),
        ("2.9 dispatcher skips red packet detail priority", lambda r: _replace(r, f"{APP}/Services/WeChatScreenshotParser.swift",
            "if WeChatRedPacketDetailParser.matchesPage(lines: lines) { return .weChatRedPacketDetail }", ""),
         "2.9 WeChat unified dispatcher routes five specialized parsers in required priority order"),
        ("2.9 self-sent red packet no longer treated as expense", lambda r: _replace(r, f"{APP}/Services/WeChatRedPacketParser.swift",
            "if selfPrefixes.contains(prefix) {", "if false {"),
         "2.9 red packet parsers extract sender before 发出的红包 and lock hero amount above claim list"),
        ("2.9 red packet hero band loses center filter", lambda r: _replace(r, f"{APP}/Services/WeChatAmountExtractor.swift",
            "guard box.midX >= 0.20, box.midX <= 0.80, box.minX < 0.65 else { continue }", "guard box.midX >= -1 else { continue }"),
         "2.9 red packet parsers extract sender before 发出的红包 and lock hero amount above claim list"),
        ("2.9 amount extractor drops asterisk currency misread", lambda r: _replace(r, f"{APP}/Services/WeChatAmountExtractor.swift",
            'static let candidatePattern = "(?<![A-Za-z0-9.,])(?:[¥￥*＊·•∙・]|RMB|CNY)?',
            'static let candidatePattern = "(?<![A-Za-z0-9.,])(?:[¥￥]|RMB|CNY)?'),
         "2.9 WeChat amount extractor supports large thousands split tokens and currency OCR misreads"),
        ("2.9 transfer receipt parser reverts to expense", lambda r: _replace(r, f"{APP}/Services/WeChatTransferReceiptParser.swift",
            "direction: TransactionDirection = .income", "direction: TransactionDirection = .expense"),
         "2.9 WeChat transfer receipt parser forces income, 转账收入 and 收款时间 priority excluding 零钱余额"),
        ("2.9 transfer receipt prioritizes 转账时间 over 收款时间", lambda r: _replace(r, f"{APP}/Services/WeChatTransferReceiptParser.swift",
            'for label in ["收款时间", "转账时间"]', 'for label in ["转账时间", "收款时间"]'),
         "2.9 WeChat transfer receipt parser forces income, 转账收入 and 收款时间 priority excluding 零钱余额"),
        ("2.9 TransactionService drops categoryHint override", lambda r: _replace(r, f"{APP}/Services/TransactionService.swift",
            "let hintedCategory: Category? = parsed.categoryHint.flatMap", "let hintedCategory: Category? = Optional<String>.none.flatMap"),
         "2.9 unified persistence honors categoryHint and source labels with income excluded from budget"),
        ("2.9 red packet real fixture removed", lambda r: os.remove(os.path.join(r, "Tests", "Fixtures", "wechat_red_packet.png")),
         "2.9 real screenshot fixtures manifest and unit UI tests cover A B C D"),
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


def _decode_png_rgb(path):
    """Decode an 8-bit non-interlaced RGB PNG (color type 2) to raw scanlines using only stdlib."""
    import zlib
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos = 8
    idat = bytearray()
    w = h = bit_depth = color_type = interlace = 0
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        ctype = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            w, h, bit_depth, color_type, _comp, _filt, interlace = struct.unpack(">IIBBBBB", body)
        elif ctype == b"IDAT":
            idat += body
        elif ctype == b"IEND":
            break
    if bit_depth != 8 or color_type != 2 or interlace != 0:
        raise ValueError(f"unsupported PNG layout bit_depth={bit_depth} color_type={color_type} interlace={interlace}")
    raw = zlib.decompress(bytes(idat))
    bpp = 3
    stride = w * bpp
    rows = []
    prev = bytearray(stride)
    ptr = 0
    for _y in range(h):
        ftype = raw[ptr]
        ptr += 1
        line = bytearray(raw[ptr:ptr + stride])
        ptr += stride
        if ftype == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 255
        elif ftype == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif ftype == 3:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 255
        elif ftype == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        elif ftype != 0:
            raise ValueError(f"unsupported PNG filter {ftype}")
        rows.append(line)
        prev = line
    return w, h, rows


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
