#!/usr/bin/env python3
"""触发指定 GitHub Actions 工作流，等待结束并可选下载日志。

用法：
  python Tools/github_run.py ui-verify.yml --timeout 1800 --logs
  python Tools/github_run.py build-unsigned-ipa.yml --download
"""
from __future__ import annotations

import argparse
import io
import os
import re
import sys
import time
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import github_ipa_pipeline as gh  # noqa: E402


def find_workflow_name(slug: str, wf_file: str) -> str:
    wfs = gh.api("GET", f"/repos/{slug}/actions/workflows")
    for wf in wfs.get("workflows", []):
        if wf.get("path", "").endswith("/" + wf_file) or wf.get("path") == wf_file:
            return wf.get("name", wf_file)
    return wf_file


def download_logs(slug: str, run_id: int, out_dir: str) -> None:
    blob = gh.api("GET", f"/repos/{slug}/actions/runs/{run_id}/logs", raw=True)
    if blob is None:
        print("FAIL  日志接口未返回二进制内容")
        return
    os.makedirs(out_dir, exist_ok=True)
    zip_path = os.path.join(out_dir, f"run_{run_id}_logs.zip")
    with open(zip_path, "wb") as f:
        f.write(blob)
    print(f"INFO  日志压缩包：{zip_path} ({len(blob)} bytes)")
    try:
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            zf.extractall(os.path.join(out_dir, f"run_{run_id}"))
            names = zf.namelist()
            print(f"INFO  日志文件 {len(names)} 个")
    except zipfile.BadZipFile:
        print("INFO  日志不是 ZIP，保存为纯文本")
        return
    base = os.path.join(out_dir, f"run_{run_id}")
    pattern = re.compile(r"(error:|fatal error:|failed|FAILED|Testing failed|TEST FAILED|BUILD FAILED|Compiling|SwiftCompile|XCTAssert)", re.I)
    for root, _, files in os.walk(base):
        for name in sorted(files):
            path = os.path.join(root, name)
            try:
                text = open(path, "r", encoding="utf-8", errors="replace").read()
            except OSError:
                continue
            hits = [line for line in text.splitlines() if pattern.search(line)]
            if hits:
                print(f"--- {os.path.relpath(path, base)} ---")
                for line in hits[:80]:
                    print(line[:400])


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("workflow")
    ap.add_argument("--timeout", type=int, default=1800)
    ap.add_argument("--logs", action="store_true")
    ap.add_argument("--download", action="store_true", help="成功后下载 IPA 制品")
    args = ap.parse_args()

    slug, _ = gh.get_or_create_repo()
    branch = gh.get_default_branch(slug)
    wf_name = find_workflow_name(slug, args.workflow)
    before = gh.api("GET", f"/repos/{slug}/actions/runs?event=workflow_dispatch&per_page=40")
    known = {r["id"] for r in before.get("workflow_runs", [])}
    gh.api("POST", f"/repos/{slug}/actions/workflows/{args.workflow}/dispatches", {"ref": branch})
    print(f"INFO  已触发 {args.workflow}（{wf_name}）")

    run_id = None
    deadline = time.time() + 180
    while time.time() < deadline:
        runs = gh.api("GET", f"/repos/{slug}/actions/runs?event=workflow_dispatch&per_page=15")
        for r in runs.get("workflow_runs", []):
            if (r["id"] not in known and r.get("head_branch") == branch
                    and (r.get("name") == wf_name or r.get("path", "").endswith(args.workflow))):
                run_id = r["id"]
                break
        if run_id:
            break
        time.sleep(5)
    if not run_id:
        gh.die("未检测到 workflow run")

    print(f"INFO  run_id={run_id}  https://github.com/{slug}/actions/runs/{run_id}")
    conclusion = None
    last = ""
    deadline = time.time() + args.timeout
    while time.time() < deadline:
        run = gh.api("GET", f"/repos/{slug}/actions/runs/{run_id}")
        state = f"{run.get('status')} / {run.get('conclusion')}"
        if state != last:
            print(f"INFO  构建状态：{state}  [{time.strftime('%H:%M:%S')}]")
            last = state
        if run.get("status") == "completed":
            conclusion = run.get("conclusion")
            break
        time.sleep(10)
    if conclusion is None:
        gh.die("等待构建超时")

    print(f"RESULT  conclusion={conclusion}  sha={run.get('head_sha', '')[:10]}")
    jobs = gh.api("GET", f"/repos/{slug}/actions/runs/{run_id}/jobs")
    for job in jobs.get("jobs", []):
        print(f"JOB  {job.get('name')} -> {job.get('conclusion')}")
        for step in job.get("steps", []):
            if step.get("conclusion") not in ("success", "skipped", None):
                print(f"  STEP FAILED  {step.get('name')} -> {step.get('conclusion')}")

    if args.logs:
        try:
            download_logs(slug, run_id, os.path.join(gh.ROOT, "build"))
        except SystemExit as exc:
            print(f"WARN  日志下载失败：{exc}")

    if args.download and conclusion == "success":
        unsigned = "unsigned" in args.workflow
        gh.download_run_artifact(slug, run_id, unsigned=unsigned)

    if conclusion != "success":
        sys.exit(1)


if __name__ == "__main__":
    main()
