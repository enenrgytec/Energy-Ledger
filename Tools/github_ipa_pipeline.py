#!/usr/bin/env python3
"""Energy 记账 — GitHub Actions 自动打包 IPA 全链路（纯 REST API，无需 git push）

适用于 github.com git 传输被拦、但 api.github.com 可达的环境。

必需环境变量：
  GITHUB_TOKEN          PAT（repo / workflow / actions:write 权限）

可选环境变量 / 参数：
  GITHUB_REPO           owner/repo，默认 enenrgytec/Energy-Ledger；不存在则自动创建（私有）
  TEAM_ID               Apple Developer 10 位 Team ID
  CERT_P12_PATH          Distribution 证书 .p12 本地路径
  CERT_PASSWORD         .p12 密码
  PROFILE_PATH          含 App Groups 的 .mobileprovision 本地路径
  BUNDLE_ID             默认 com.energyledger.app
  EXPORT_METHOD         ad-hoc | development | app-store

用法：
  python Tools/github_ipa_pipeline.py --upload                 # 仅上传源码到 GitHub
  python Tools/github_ipa_pipeline.py --secrets                # 仅写入 Actions Secrets
  python Tools/github_ipa_pipeline.py --trigger                # 仅触发并下载 IPA
  python Tools/github_ipa_pipeline.py --unsigned               # 零凭据：编译验证并下载未签名 IPA
  python Tools/github_ipa_pipeline.py --all                    # 全链路
  python Tools/github_ipa_pipeline.py --check                  # 本地前置检查，不发网络请求
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

try:
    from nacl.public import SealedBox
except ImportError:
    sys.exit("缺少 PyNaCl：python -m pip install PyNaCl")

ROOT = Path(__file__).resolve().parent.parent
API = "https://api.github.com"
EXCLUDE_DIRS = {".git", ".workbuddy", ".secrets", "build", "__pycache__", ".venv", "node_modules"}
EXCLUDE_FILES = {".DS_Store", "Thumbs.db"}
MAX_FILE_BYTES = 10 * 1024 * 1024

TOKEN_FILE = ROOT / ".secrets/github_token.txt"


def load_token() -> str:
    env = os.environ.get("GITHUB_TOKEN", "").strip()
    if env:
        return env
    if TOKEN_FILE.is_file():
        return TOKEN_FILE.read_text(encoding="utf-8").strip()
    return ""


TOKEN = load_token()

CONFIG_FILE = ROOT / ".secrets/config.json"
LOCAL_CFG: dict = {}
if CONFIG_FILE.is_file():
    LOCAL_CFG = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))


def cfg(key: str, env_name: str, default: str = "") -> str:
    return str(LOCAL_CFG.get(key) or os.environ.get(env_name) or default)


def log(msg: str) -> None:
    print(msg, flush=True)


def die(msg: str) -> None:
    print(f"FAIL  {msg}", file=sys.stderr, flush=True)
    sys.exit(1)


def _curl_request(method: str, url: str, headers: dict, data: bytes | None, timeout: int):
    """使用 curl 传输：本机到 api.github.com 偶发 TLS EOF / curl(52)，用全新连接重试。"""
    with tempfile.TemporaryDirectory() as tmpdir:
        out = os.path.join(tmpdir, "body")
        cmd = [
            "curl", "-sS", "--location", "--max-time", str(timeout),
            "-o", out, "-w", "%{http_code}", "-X", method,
        ]
        for k, v in headers.items():
            cmd += ["-H", f"{k}: {v}"]
        if data is not None:
            payload = os.path.join(tmpdir, "payload.json")
            with open(payload, "wb") as f:
                f.write(data)
            cmd += ["--data-binary", "@" + payload.replace("\\", "/")]
        cmd.append(url)
        last_err = ""
        for attempt in range(12):
            if os.path.isfile(out):
                os.remove(out)
            proc = subprocess.run(cmd, capture_output=True)
            status_text = proc.stdout.decode("ascii", errors="replace").strip().splitlines()[-1:] or ["000"]
            try:
                status = int(status_text[0])
            except ValueError:
                status = 0
            if status >= 100:
                body = open(out, "rb").read() if os.path.isfile(out) else b""
                return status, body
            last_err = proc.stderr.decode("utf-8", errors="replace")[:300]
        raise RuntimeError(last_err or "curl 无响应")


def api(method: str, path: str, payload: dict | None = None, accept: str | None = None,
        raw: bool = False, timeout: int = 60, allow_status: tuple[int, ...] = ()):
    url = path if path.startswith("https://") else API + path
    headers = {
        "Accept": accept or "application/vnd.github+json",
        "Authorization": f"Bearer {TOKEN}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "EnergyLedger-IPA-Pipeline",
    }
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    try:
        status, body = _curl_request(method, url, headers, data, timeout)
    except Exception as e:
        die(f"GitHub API 网络失败 {method} {path}: {e}")
    if status in allow_status:
        return None
    if status < 200 or status >= 300:
        die(f"GitHub API {method} {path} -> HTTP {status}: {body.decode('utf-8', errors='replace')[:600]}")
    return body if raw else (json.loads(body) if body else {})


def repo_slug() -> str:
    return cfg("github_repo", "GITHUB_REPO", "enenrgytec/Energy-Ledger")


def repo_exists(slug: str) -> bool:
    headers = {"Authorization": f"Bearer {TOKEN}", "User-Agent": "EnergyLedger-IPA-Pipeline"}
    try:
        status, _ = _curl_request("GET", API + f"/repos/{slug}", headers, None, 30)
        if status == 404:
            return False
        if 200 <= status < 300:
            return True
        die(f"查询仓库失败 HTTP {status}")
    except SystemExit:
        raise
    except Exception as e:
        die(f"查询仓库网络失败: {e}")
    return False


def get_or_create_repo() -> tuple[str, str]:
    slug = repo_slug()
    if "/" not in slug:
        die("GITHUB_REPO 格式应为 owner/repo")
    owner, name = slug.split("/", 1)
    if not repo_exists(slug):
        log(f"INFO  创建私有仓库：{slug}")
        created = api("POST", "/user/repos", {
            "name": name, "private": True, "auto_init": False,
            "description": "Energy 记账 — iPhone 背板双击自动记账（SwiftUI + Vision OCR + App Intents）",
        })
        slug = created["full_name"]
        owner = created["owner"]["login"]
        log(f"PASS  仓库创建成功：{slug}")
    else:
        log(f"PASS  仓库已存在：{slug}")
    return slug, owner


def collect_files() -> list[Path]:
    files = []
    for p in sorted(ROOT.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(ROOT)
        if any(part in EXCLUDE_DIRS for part in rel.parts) or p.name in EXCLUDE_FILES:
            continue
        if p.stat().st_size > MAX_FILE_BYTES:
            die(f"文件超过 10MB，跳过上传：{rel}")
        files.append(p)
    return files


def get_default_branch(slug: str) -> str:
    info = api("GET", f"/repos/{slug}")
    return info.get("default_branch", "main")


def upload_source(slug: str) -> None:
    files = collect_files()
    log(f"INFO  待上传文件：{len(files)} 个")
    branch = get_default_branch(slug)
    base_tree = None
    parent_sha = None
    ref = api("GET", f"/repos/{slug}/git/ref/heads/{branch}", allow_status=(404, 409))
    if not ref:
        # 完全空的仓库下 Git Data API 会返回 409 "Git Repository is empty"，
        # 先用 Contents API 建初始提交，再走 Git Data API 上传整棵树
        log("INFO  空仓库，写入初始提交以激活 Git Data API")
        api("PUT", f"/repos/{slug}/contents/.gitkeep", {
            "message": "chore: initialize repository",
            "content": base64.b64encode(b"\n").decode("ascii"),
        })
        ref = api("GET", f"/repos/{slug}/git/ref/heads/{branch}")
    if ref:
        parent_sha = ref["object"]["sha"]
        commit = api("GET", f"/repos/{slug}/git/commits/{parent_sha}")
        base_tree = commit["tree"]["sha"]

    # 增量上传：与远端树中同名 blob 的 SHA 比较，只上传发生变化的文件
    remote_shas: dict[str, str] = {}
    if base_tree:
        remote_tree = api("GET", f"/repos/{slug}/git/trees/{base_tree}?recursive=1")
        for item in remote_tree.get("tree", []):
            if item.get("type") == "blob":
                remote_shas[item["path"]] = item["sha"]

    tree_entries = []
    changed = 0
    for i, p in enumerate(files, 1):
        rel = p.relative_to(ROOT).as_posix()
        payload = p.read_bytes()
        local_sha = hashlib.sha1(b"blob %d\0" % len(payload) + payload).hexdigest()
        if remote_shas.get(rel) == local_sha:
            continue
        b64 = base64.b64encode(payload).decode("ascii")
        try:
            blob = api("POST", f"/repos/{slug}/git/blobs", {"content": b64, "encoding": "base64"})
        except SystemExit:
            log(f"FAIL  上传 blob 失败：{rel} ({i}/{len(files)})")
            raise
        tree_entries.append({"path": rel, "mode": "100644", "type": "blob", "sha": blob["sha"]})
        changed += 1
        if changed % 20 == 0 or i == len(files):
            log(f"INFO  已上传变更 blob {changed}（检查 {i}/{len(files)}）")
    if not tree_entries:
        log(f"PASS  源码无变化，跳过提交（{len(files)} 个文件均与远端一致）")
        return

    tree_body = {"tree": tree_entries}
    if base_tree:
        tree_body["base_tree"] = base_tree
    tree = api("POST", f"/repos/{slug}/git/trees", tree_body)
    commit_body = {
        "message": "chore: publish Energy Ledger Xcode project for signed IPA build",
        "tree": tree["sha"],
    }
    if parent_sha:
        commit_body["parents"] = [parent_sha]
    new_commit = api("POST", f"/repos/{slug}/git/commits", commit_body)
    if parent_sha:
        api("PATCH", f"/repos/{slug}/git/refs/heads/{branch}", {"sha": new_commit["sha"], "force": False})
    else:
        api("POST", f"/repos/{slug}/git/refs", {"ref": f"refs/heads/{branch}", "sha": new_commit["sha"]})
    log(f"PASS  源码已提交至 {slug}@{branch} ({new_commit['sha'][:10]})，共 {len(files)} 个文件")


def set_secret(slug: str, key_id: str, pub_key_b64: str, name: str, value: str) -> None:
    pub = base64.b64decode(pub_key_b64)
    sealed = SealedBox(pub).encrypt(value.encode("utf-8"))
    api("PUT", f"/repos/{slug}/actions/secrets/{name}", {
        "encrypted_value": base64.b64encode(sealed).decode("ascii"),
        "key_id": key_id,
    })
    log(f"PASS  Secret 已写入：{name}")


def upload_secrets(slug: str) -> None:
    team_id = cfg("team_id", "TEAM_ID").strip()
    p12_path = cfg("cert_p12_path", "CERT_P12_PATH").strip()
    p12_pass = cfg("cert_password", "CERT_PASSWORD")
    profile_path = cfg("profile_path", "PROFILE_PATH").strip()
    bundle_id = cfg("bundle_id", "BUNDLE_ID", "com.energyledger.app").strip()
    if p12_path and not os.path.isabs(p12_path):
        p12_path = str(ROOT / p12_path)
    if profile_path and not os.path.isabs(profile_path):
        profile_path = str(ROOT / profile_path)

    missing = [k for k, v in [
        ("TEAM_ID", team_id), ("CERT_P12_PATH", p12_path),
        ("CERT_PASSWORD", p12_pass), ("PROFILE_PATH", profile_path),
    ] if not v]
    if missing:
        die("缺少 Apple 签名凭据：" + ", ".join(missing) + "（无法生成可安装的签名 IPA）")
    for p in (p12_path, profile_path):
        if not Path(p).is_file():
            die(f"凭据文件不存在：{p}")

    pk = api("GET", f"/repos/{slug}/actions/secrets/public-key")
    set_secret(slug, pk["key_id"], pk["key"], "TEAM_ID", team_id)
    set_secret(slug, pk["key_id"], pk["key"], "SIGNING_CERTIFICATE_P12_BASE64",
               base64.b64encode(Path(p12_path).read_bytes()).decode("ascii"))
    set_secret(slug, pk["key_id"], pk["key"], "SIGNING_CERTIFICATE_PASSWORD", p12_pass)
    set_secret(slug, pk["key_id"], pk["key"], "PROVISIONING_PROFILE_BASE64",
               base64.b64encode(Path(profile_path).read_bytes()).decode("ascii"))
    if bundle_id != "com.energyledger.app":
        set_secret(slug, pk["key_id"], pk["key"], "BUNDLE_ID", bundle_id)
    log("PASS  4 项 Apple 签名 Secrets 配置完成")


def download_artifact_bytes(url: str) -> bytes:
    """artifact 下载地址会 302 到 Azure Blob；curl -L 默认跨主机重定向时去掉 Authorization。"""
    headers = {"Authorization": f"Bearer {TOKEN}", "User-Agent": "EnergyLedger-IPA-Pipeline"}
    status, blob = _curl_request("GET", url, headers, None, 300)
    if status < 200 or status >= 300:
        die(f"制品下载失败 HTTP {status}: {blob.decode('utf-8', errors='replace')[:300]}")
    log(f"INFO  制品下载完成：{len(blob)} bytes")
    return blob


def trigger_and_download(slug: str, method: str, unsigned: bool = False,
                         wait_seconds: int = 1500) -> Path:
    branch = get_default_branch(slug)
    wf_file = "build-unsigned-ipa.yml" if unsigned else "build-ipa.yml"
    wf_name = "Build Energy Ledger Unsigned IPA" if unsigned else "Build Energy Ledger IPA"
    before_runs = api("GET", f"/repos/{slug}/actions/runs?event=workflow_dispatch&per_page=30")
    known_ids = {r["id"] for r in before_runs.get("workflow_runs", [])}
    body = {"ref": branch}
    if not unsigned:
        body["inputs"] = {"export_method": method}
    api("POST", f"/repos/{slug}/actions/workflows/{wf_file}/dispatches", body)
    log(f"PASS  已触发 {wf_file}" + ("" if unsigned else f"（{method}）") + "，等待新构建开始...")

    run_id = None
    deadline = time.time() + 180
    while time.time() < deadline:
        runs = api("GET", f"/repos/{slug}/actions/runs?event=workflow_dispatch&per_page=10")
        for r in runs.get("workflow_runs", []):
            if (r["id"] not in known_ids and r.get("head_branch") == branch
                    and r.get("name") == wf_name):
                run_id = r["id"]
                break
        if run_id:
            break
        time.sleep(5)
    if not run_id:
        die("未检测到 workflow run，请检查 Actions 是否启用")
    log(f"INFO  run_id={run_id}  https://github.com/{slug}/actions/runs/{run_id}")

    deadline = time.time() + wait_seconds
    last = ""
    while time.time() < deadline:
        run = api("GET", f"/repos/{slug}/actions/runs/{run_id}")
        status = run.get("status")
        conclusion = run.get("conclusion")
        if status != last:
            log(f"INFO  构建状态：{status} / {conclusion}")
            last = status
        if status == "completed":
            if conclusion != "success":
                die(f"Actions 构建失败（conclusion={conclusion}），请查看 run 日志")
            break
        time.sleep(10)
    else:
        die("等待构建超时")

    return download_run_artifact(slug, run_id, unsigned=unsigned)


def download_run_artifact(slug: str, run_id: int, unsigned: bool = False) -> Path:
    artifacts = api("GET", f"/repos/{slug}/actions/runs/{run_id}/artifacts")
    items = artifacts.get("artifacts", [])
    if not items:
        die("构建成功但未找到 IPA 制品")
    art = items[0]
    blob = download_artifact_bytes(art["archive_download_url"])
    out_dir = ROOT / "build"
    out_dir.mkdir(exist_ok=True)
    art_zip = out_dir / "github_artifact.zip"
    art_zip.write_bytes(blob)
    ipa = out_dir / ("EnergyLedger-unsigned.ipa" if unsigned else "EnergyLedger.ipa")
    report = out_dir / "ipa_build_report.txt"
    with zipfile.ZipFile(art_zip) as z:
        if z.testzip() is not None:
            die("下载的制品 zip 损坏")
        names = z.namelist()
        ipa_names = [n for n in names if n.endswith(".ipa")]
        if not ipa_names:
            die("制品 zip 中未包含 .ipa：" + ", ".join(names))
        ipa.write_bytes(z.read(ipa_names[0]))
        rep_suffix = "build_report.txt" if unsigned else "ipa_build_report.txt"
        rep_names = [n for n in names if n.endswith(rep_suffix)]
        if rep_names:
            report.write_bytes(z.read(rep_names[0]))
        elif report.exists():
            report.unlink()
    with zipfile.ZipFile(ipa) as z:
        if z.testzip() is not None:
            die("IPA zip 完整性校验失败")
        if "Payload/EnergyLedger.app/EnergyLedger" not in z.namelist():
            die("IPA 中缺少 Payload/EnergyLedger.app/EnergyLedger")
    size_mb = ipa.stat().st_size / 1048576
    log(f"PASS  IPA 已下载并校验：{ipa} ({size_mb:.2f} MB)")
    if report.exists():
        log("--- 构建报告 ---")
        log(report.read_text(encoding="utf-8", errors="replace"))
    return ipa


def check_local() -> None:
    checks = [
        ("PyNaCl 可用", True),
        ("工程文件存在", (ROOT / "EnergyLedger.xcodeproj/project.pbxproj").is_file()),
        ("打包脚本存在", (ROOT / "Tools/build_ipa.sh").is_file()),
        ("CI 工作流存在", (ROOT / ".github/workflows/build-ipa.yml").is_file()),
        ("无 App Groups 依赖", "com.apple.security.application-groups" not in
         (ROOT / "EnergyLedger/EnergyLedger.entitlements").read_text(encoding="utf-8")
         and "groupContainer:" not in
         (ROOT / "EnergyLedger/Data/PersistenceController.swift").read_text(encoding="utf-8")),
    ]
    for name, ok in checks:
        log(("PASS  " if ok else "FAIL  ") + name)
    has_token = bool(TOKEN)
    log(("PASS  " if has_token else "FAIL  ") + "GITHUB_TOKEN 已设置")
    log(("PASS  " if cfg("team_id", "TEAM_ID") else "INFO  ") + "TEAM_ID 已设置")
    for key, env in [("cert_p12_path", "CERT_P12_PATH"),
                     ("cert_password", "CERT_PASSWORD"),
                     ("profile_path", "PROFILE_PATH")]:
        log(("PASS  " if cfg(key, env) else "INFO  ") + f"{env} 已设置")
    log("提示：凭据请放入本地 .secrets/（已排除上传），不要粘贴到聊天中。")
    log(f"       PAT：{TOKEN_FILE}（仅一行 token）")
    log(f"       其余：{CONFIG_FILE}")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--upload", action="store_true")
    ap.add_argument("--secrets", action="store_true")
    ap.add_argument("--trigger", action="store_true")
    ap.add_argument("--all", action="store_true")
    ap.add_argument("--unsigned", action="store_true",
                    help="仅编译验证：产出未签名 IPA（无需 Apple 凭据，不可安装到未越狱真机）")
    ap.add_argument("--download", action="store_true",
                    help="仅下载该工作流最近一次成功构建的 IPA 制品")
    ap.add_argument("--method", default=cfg("export_method", "EXPORT_METHOD", "ad-hoc"),
                    choices=["ad-hoc", "development", "app-store"])
    args = ap.parse_args()

    if args.check:
        check_local()
        return
    if not TOKEN:
        die("未设置 GITHUB_TOKEN（PAT 需要 repo / workflow / actions:write 权限）")
    do_all = args.all or not (args.upload or args.secrets or args.trigger or args.download)
    slug, _ = get_or_create_repo()
    if do_all or args.upload:
        upload_source(slug)
    if not args.unsigned and (do_all or args.secrets):
        upload_secrets(slug)
    if args.download:
        wf_name = "Build Energy Ledger Unsigned IPA" if args.unsigned else "Build Energy Ledger IPA"
        runs = api("GET", f"/repos/{slug}/actions/runs?status=success&per_page=30")
        matched = [r for r in runs.get("workflow_runs", []) if r.get("name") == wf_name]
        if not matched:
            die(f"未找到 {wf_name} 的成功构建")
        download_run_artifact(slug, matched[0]["id"], unsigned=args.unsigned)
    elif do_all or args.trigger:
        trigger_and_download(slug, args.method, unsigned=args.unsigned)


if __name__ == "__main__":
    main()
