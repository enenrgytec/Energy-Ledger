#!/usr/bin/env bash
# Windows / Linux 上生成 Apple Distribution 签名材料（无需 macOS）
# 流程：
#   1) bash Tools/make_signing_cert.sh --csr   -> 生成私钥与 CSR，拿 CSR 去 Apple Developer 申请 Apple Distribution 证书
#   2) 下载 Apple 签发的 distribution.cer 到 .secrets/
#   3) bash Tools/make_signing_cert.sh --p12   -> 合成 .secrets/distribution.p12（供 GitHub Actions 导入）
#   4) bash Tools/make_signing_cert.sh --check -> 校验密钥/CSR/证书/p12 匹配
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECRETS="${ROOT}/.secrets"
KEY="${SECRETS}/distribution.key.pem"
CSR="${SECRETS}/distribution.csr"
CER="${SECRETS}/distribution.cer"
P12="${SECRETS}/distribution.p12"

mkdir -p "$SECRETS"
command -v openssl >/dev/null 2>&1 || { echo "FAIL  未找到 openssl"; exit 1; }

usage() {
  echo "用法：bash Tools/make_signing_cert.sh --csr | --p12 | --check"
  echo "      --p12 可用 P12_PASSWORD=xxx 指定密码（默认从 .secrets/config.json 的 cert_password 读取，否则提示输入）"
}

read_password() {
  if [[ -n "${P12_PASSWORD:-}" ]]; then
    printf '%s' "$P12_PASSWORD"
    return
  fi
  if [[ -f "${SECRETS}/config.json" ]]; then
    P12_PASSWORD="$(python3 -c '
import json,sys
try:
    print(json.load(open(sys.argv[1],encoding="utf-8")).get("cert_password",""))
except Exception:
    print("")
' "${SECRETS}/config.json")"
    if [[ -n "$P12_PASSWORD" ]]; then printf '%s' "$P12_PASSWORD"; return; fi
  fi
  echo "FAIL  请设置 P12_PASSWORD 或在 .secrets/config.json 中填写 cert_password" >&2
  return 1
}

case "${1:-}" in
  --csr)
    if [[ -f "$KEY" ]]; then
      echo "INFO  已存在私钥，复用：$KEY"
    else
      openssl genrsa -out "$KEY" 2048 2>/dev/null
      echo "PASS  生成 2048-bit RSA 私钥：$KEY"
    fi
    EMAIL="$(python3 -c '
import json,os
p=os.path.join(".secrets","config.json")
try: print(json.load(open(p,encoding="utf-8")).get("apple_email",""))
except Exception: print("")
')"
    SUBJ="/CN=Energy Ledger Distribution"
    if [[ -n "$EMAIL" ]]; then SUBJ="/emailAddress=${EMAIL}${SUBJ}"; fi
    openssl req -new -key "$KEY" -out "$CSR" -subj "$SUBJ"
    echo "PASS  生成 CSR：$CSR"
    echo "下一步：Apple Developer -> Certificates -> + -> Apple Distribution -> 上传此 CSR -> 下载 .cer 保存为 ${CER}"
    ;;

  --p12)
    [[ -f "$KEY" ]] || { echo "FAIL  缺少私钥 $KEY，先运行 --csr"; exit 1; }
    [[ -f "$CER" ]] || { echo "FAIL  缺少 Apple 签发的证书 $CER（放至 ${CER}）"; exit 1; }
    PASS="$(read_password)" || exit 1
    openssl x509 -in "$CER" -inform DER -out "${SECRETS}/distribution.cer.pem" 2>/dev/null || \
      cp "$CER" "${SECRETS}/distribution.cer.pem"
    # PBE-SHA1-3DES 保证 macOS 钥匙串 / codesign 可导入（OpenSSL 3 默认 AES-256-CBC 不兼容旧工具）
    openssl pkcs12 -export -out "$P12" \
      -inkey "$KEY" -in "${SECRETS}/distribution.cer.pem" \
      -passout "pass:${PASS}" -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
    echo "PASS  生成 $P12"
    echo "校验：openssl pkcs12 -in \"$P12\" -passin pass:**** -nokeys -noout"
    openssl pkcs12 -in "$P12" -passin "pass:${PASS}" -nokeys -noout || { echo "FAIL  p12 校验失败"; exit 1; }
    echo "PASS  p12 完整性校验通过"
    ;;

  --check)
    OK=0
    for f in "$KEY" "$CSR" "$CER" "$P12"; do
      if [[ -f "$f" ]]; then echo "PASS  存在 $(basename "$f")"; OK=$((OK+1));
      else echo "FAIL  缺少 $(basename "$f")"; fi
    done
    if [[ -f "$KEY" && -f "$CSR" ]]; then
      A="$(openssl rsa -in "$KEY" -noout -modulus 2>/dev/null)"
      B="$(openssl req -in "$CSR" -noout -modulus 2>/dev/null)"
      [[ "$A" == "$B" ]] && echo "PASS  私钥与 CSR 匹配" || echo "FAIL  私钥与 CSR 不匹配"
    fi
    if [[ -f "$KEY" && -f "${SECRETS}/distribution.cer.pem" ]]; then
      A="$(openssl rsa -in "$KEY" -noout -modulus 2>/dev/null)"
      C="$(openssl x509 -in "${SECRETS}/distribution.cer.pem" -noout -modulus 2>/dev/null)"
      [[ "$A" == "$C" ]] && echo "PASS  私钥与 Apple 证书匹配" || echo "FAIL  私钥与 Apple 证书不匹配"
    fi
    [[ "$OK" -eq 4 ]]
    ;;

  *) usage; exit 1 ;;
esac
