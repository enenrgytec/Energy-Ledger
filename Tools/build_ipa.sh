#!/usr/bin/env bash
# Energy 记账 — macOS 真机 IPA 打包脚本
# 用法：
#   TEAM_ID=XXXXXXXXXX bash Tools/build_ipa.sh
#   TEAM_ID=XXXXXXXXXX EXPORT_METHOD=development bash Tools/build_ipa.sh --check
#   TEAM_ID=XXXXXXXXXX EXPORT_METHOD=app-store SIGNING_STYLE=manual \
#     PROVISIONING_PROFILE=<UUID> bash Tools/build_ipa.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="EnergyLedger.xcodeproj"
SCHEME="EnergyLedger"
APP_NAME="EnergyLedger"
ENTITLEMENTS="EnergyLedger/EnergyLedger.entitlements"
CONFIG_SWIFT="EnergyLedger/App/AppConfiguration.swift"

TEAM_ID="${TEAM_ID:-}"
BUNDLE_ID="${BUNDLE_ID:-com.energyledger.app}"
PERSISTENCE_SWIFT="EnergyLedger/Data/PersistenceController.swift"
EXPORT_METHOD="${EXPORT_METHOD:-ad-hoc}"       # ad-hoc | development | app-store | enterprise
SIGNING_STYLE="${SIGNING_STYLE:-automatic}"    # automatic | manual
PROVISIONING_PROFILE="${PROVISIONING_PROFILE:-}"
CONFIGURATION="${CONFIGURATION:-Release}"
OUTPUT_DIR="${OUTPUT_DIR:-${ROOT_DIR}/build}"
RUN_TESTS="${RUN_TESTS:-0}"
CHECK_ONLY=0

if [[ "${1:-}" == "--check" ]]; then CHECK_ONLY=1; fi

PASS=0
FAIL=0
REPORT="${OUTPUT_DIR}/ipa_build_report.txt"

mkdir -p "$OUTPUT_DIR"
: > "$REPORT"

pass() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$1" | tee -a "$REPORT"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$1" | tee -a "$REPORT"; }
info() { printf 'INFO  %s\n' "$1" | tee -a "$REPORT"; }
die()  { printf 'ERROR %s\n' "$1" | tee -a "$REPORT"; exit 1; }

printf '=== Energy 记账 IPA 打包 ===\n' | tee "$REPORT"
info "root=$ROOT_DIR  method=$EXPORT_METHOD  signing=$SIGNING_STYLE  config=$CONFIGURATION"

# ---------- 阶段 0：环境前置检查 ----------
if [[ "$(uname -s)" != "Darwin" ]]; then
  die "当前不是 macOS（$(uname -s)）。IPA 必须是 macOS + Xcode 编译并签名的 Mach-O 产物，Windows/Linux 无法生成真实 IPA。"
fi
command -v xcodebuild >/dev/null 2>&1 || die "未找到 xcodebuild，请安装 Xcode 并执行 xcode-select -p 确认路径。"
command -v python3 >/dev/null 2>&1 || die "未找到 python3（用于解析 plist 与校验产物）。"
command -v unzip >/dev/null 2>&1 || die "未找到 unzip。"
xcodebuild -version | head -n 2 | while IFS= read -r line; do info "xcode: $line"; done
pass "macOS + Xcode 工具链可用"

cd "$ROOT_DIR"
[[ -f "$PROJECT/project.pbxproj" ]] || die "缺少 $PROJECT"
[[ -f "$ENTITLEMENTS" ]] || die "缺少 $ENTITLEMENTS"
[[ -f "$CONFIG_SWIFT" ]] || die "缺少 $CONFIG_SWIFT"
pass "Xcode 工程与签名配置文件存在"

# 反向断言：不得依赖 App Groups（主 App Target 内 App Intent 共享默认沙盒容器）
if grep -Fq "com.apple.security.application-groups" "$ENTITLEMENTS" || \
   grep -Eq "groupContainer:|forSecurityApplicationGroupIdentifier|group\.com\.energyledger\.app" "$PERSISTENCE_SWIFT"; then
  die "仍存在 App Groups 依赖；主 App Target 集成方案不需要 App Groups。"
fi
grep -Fq "PersistenceController.shared" "$PERSISTENCE_SWIFT" || die "PersistenceController 未提供共享单例"
pass "无 App Groups 依赖，主 App 与 Intent 共用默认沙盒容器"

case "$EXPORT_METHOD" in
  ad-hoc|development|app-store|enterprise) ;;
  *) die "EXPORT_METHOD 非法：${EXPORT_METHOD}" ;;
esac
case "$SIGNING_STYLE" in
  automatic|manual) ;;
  *) die "SIGNING_STYLE 非法：${SIGNING_STYLE}" ;;
esac
pass "导出方式=${EXPORT_METHOD}，签名方式=${SIGNING_STYLE}"

if [[ "$SIGNING_STYLE" == "automatic" && -z "$TEAM_ID" ]]; then
  die "自动签名必须提供 TEAM_ID（Apple Developer 10 位 Team ID），例：TEAM_ID=ABCDE12345 bash Tools/build_ipa.sh"
fi
if [[ "$SIGNING_STYLE" == "manual" ]]; then
  [[ -n "$TEAM_ID" ]] || die "手动签名必须提供 TEAM_ID"
  [[ -n "$PROVISIONING_PROFILE" ]] || die "手动签名必须提供 PROVISIONING_PROFILE（描述文件 UUID 或文件名）"
fi
pass "签名参数完整"

if [[ "$CHECK_ONLY" == "1" ]]; then
  printf '\n=== 预检结果：%d PASS / %d FAIL（仅检查，未构建） ===\n' "$PASS" "$FAIL"
  [[ "$FAIL" -eq 0 ]]
  exit 0
fi

# ---------- 阶段 1：生成 ExportOptions.plist ----------
EXPORT_OPTIONS="${OUTPUT_DIR}/ExportOptions.plist"
{
  printf '<?xml version="1.0" encoding="UTF-8"?>\n'
  printf '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
  printf '<plist version="1.0"><dict>\n'
  printf '\t<key>method</key><string>%s</string>\n' "$EXPORT_METHOD"
  printf '\t<key>signingStyle</key><string>%s</string>\n' "$SIGNING_STYLE"
  if [[ -n "$TEAM_ID" ]]; then
    printf '\t<key>teamID</key><string>%s</string>\n' "$TEAM_ID"
  fi
  printf '\t<key>destination</key><string>export</string>\n'
  printf '\t<key>compileBitcode</key><false/>\n'
  printf '\t<key>stripSwiftSymbols</key><true/>\n'
  printf '\t<key>alpha</key><false/>\n'
  if [[ "$SIGNING_STYLE" == "manual" ]]; then
    printf '\t<key>provisioningProfiles</key><dict>\n'
    printf '\t\t<key>%s</key><string>%s</string>\n' "$BUNDLE_ID" "$PROVISIONING_PROFILE"
    printf '\t</dict>\n'
  fi
  printf '</dict></plist>\n'
} > "$EXPORT_OPTIONS"
plutil -lint "$EXPORT_OPTIONS" >/dev/null || die "ExportOptions.plist 格式非法"
pass "ExportOptions.plist 已生成并通过 plutil 校验"

# ---------- 阶段 2：可选单测 ----------
if [[ "$RUN_TESTS" == "1" ]]; then
  info "运行 XCTest 单元测试（generic iOS simulator）..."
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO test | tee "${OUTPUT_DIR}/test.log"
  grep -q 'TEST SUCCEEDED' "${OUTPUT_DIR}/test.log" || die "单元测试失败，详见 ${OUTPUT_DIR}/test.log"
  pass "XCTest 单元测试通过"
fi

# ---------- 阶段 3：Archive ----------
ARCHIVE_PATH="${OUTPUT_DIR}/${APP_NAME}.xcarchive"
rm -rf "$ARCHIVE_PATH"
ARCHIVE_LOG="${OUTPUT_DIR}/archive.log"
info "开始 Archive：${SCHEME} / ${CONFIGURATION} / iphoneos"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGN_STYLE="$SIGNING_STYLE" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  archive 2>&1 | tee "$ARCHIVE_LOG"
grep -q 'ARCHIVE SUCCEEDED' "$ARCHIVE_LOG" || die "Archive 失败，详见 ${ARCHIVE_LOG}"
[[ -d "$ARCHIVE_PATH" ]] || die "Archive 未生成：${ARCHIVE_PATH}"
pass "xcodebuild archive 成功"

# ---------- 阶段 4：导出 IPA ----------
EXPORT_DIR="${OUTPUT_DIR}/ipa"
rm -rf "$EXPORT_DIR"
EXPORT_LOG="${OUTPUT_DIR}/export.log"
info "开始导出 IPA：${EXPORT_METHOD}"
xcodebuild -exportArchive -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -exportPath "$EXPORT_DIR" \
  -allowProvisioningUpdates 2>&1 | tee "$EXPORT_LOG"
grep -q 'EXPORT SUCCEEDED' "$EXPORT_LOG" || die "导出 IPA 失败，详见 ${EXPORT_LOG}"
IPA="${EXPORT_DIR}/${APP_NAME}.ipa"
[[ -f "$IPA" ]] || die "未找到导出产物：${IPA}"
pass "IPA 已导出：${IPA}"

# ---------- 阶段 5：产物级验收 ----------
unzip -tq "$IPA" >/dev/null || die "IPA zip 结构损坏"
pass "IPA zip 完整性校验通过"

STAGING="${OUTPUT_DIR}/.verify"
rm -rf "$STAGING"
unzip -qq "$IPA" -d "$STAGING"
APP_BUNDLE="${STAGING}/Payload/${APP_NAME}.app"
[[ -d "$APP_BUNDLE" ]] || die "IPA 内缺少 Payload/${APP_NAME}.app"
[[ -f "${APP_BUNDLE}/${APP_NAME}" ]] || die "IPA 内缺少主可执行文件 ${APP_NAME}"
pass "Payload/${APP_NAME}.app 与主可执行文件存在"

file "${APP_BUNDLE}/${APP_NAME}" | grep -q 'Mach-O' || die "主可执行文件不是 Mach-O"
file "${APP_BUNDLE}/${APP_NAME}" | grep -q 'arm64' || die "主可执行文件缺少 arm64 架构"
pass "主二进制为 arm64 Mach-O"

python3 - "$APP_BUNDLE/Info.plist" "$BUNDLE_ID" <<'PY' || die "Info.plist 校验失败"
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    p = plistlib.load(f)
expected = sys.argv[2]
assert p.get('CFBundleIdentifier') == expected, f"CFBundleIdentifier={p.get('CFBundleIdentifier')} != {expected}"
assert p.get('MinimumOSVersion') == '17.0', f"MinimumOSVersion={p.get('MinimumOSVersion')} != 17.0"
assert p.get('UIRequiredDeviceCapabilities') == ['arm64'], "UIRequiredDeviceCapabilities 缺少 arm64"
print('INFO  bundle=%s  minOS=%s  version=%s' % (expected, p['MinimumOSVersion'], p.get('CFBundleShortVersionString')))
PY
pass "Info.plist：Bundle ID / iOS 17.0 / arm64 符合要求"

ENT_OUT="$(codesign -d --entitlements :- "$APP_BUNDLE" 2>/dev/null || true)"
if printf '%s' "$ENT_OUT" | grep -Fq "com.apple.security.application-groups"; then
  die "签名 entitlements 中仍包含 App Groups，整改未完成"
fi
pass "签名不含 App Groups entitlement（免费签名兼容）"

codesign --verify --strict --verbose=2 "$APP_BUNDLE" >/dev/null 2>&1 || die "codesign --verify --strict 失败"
if [[ -n "$TEAM_ID" ]]; then
  codesign -dv --verbose=4 "$APP_BUNDLE" 2>&1 | grep -q "TeamIdentifier=${TEAM_ID}" || \
    die "签名 TeamIdentifier 与 TEAM_ID=${TEAM_ID} 不一致"
fi
pass "代码签名与 TeamIdentifier 校验通过"

# 反向断言：IPA 内不得含源码或测试包
if find "$STAGING" \( -name '*.swift' -o -name '*.xctest' -o -name '*.pbxproj' \) | grep -q .; then
  die "IPA 中混入了源码或测试产物"
fi
pass "反向检查：IPA 内无 Swift 源码 / 测试包"

rm -rf "$STAGING"
SIZE_MB="$(python3 -c 'import os,sys; print(round(os.path.getsize(sys.argv[1])/1048576, 2))' "$IPA")"
info "IPA 大小：${SIZE_MB} MB"
printf '\n=== 打包结果：%d PASS / %d FAIL ===\nIPA: %s\n报告: %s\n' "$PASS" "$FAIL" "$IPA" "$REPORT" | tee -a "$REPORT"
[[ "$FAIL" -eq 0 ]]
