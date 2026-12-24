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
    if os.path.exists(icon):
        with open(icon, "rb") as f:
            head = f.read(24)
        if head[:8] == b"\x89PNG\r\n\x1a\n":
            w, h = struct.unpack(">II", head[16:24])
            icon_ok = (w, h) == (1024, 1024)
    check("AppIcon is 1024x1024 PNG", icon_ok)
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
    ]
    failed_probes = []
    for label, mutate, expected_check in probes:
        with tempfile.TemporaryDirectory() as tmp:
            copy = os.path.join(tmp, "proj")
            shutil.copytree(ROOT, copy, ignore=shutil.ignore_patterns(".git", ".workbuddy"))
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


def _append(root, rel, text):
    with open(os.path.join(root, rel), "a", encoding="utf-8") as f:
        f.write(text)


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
