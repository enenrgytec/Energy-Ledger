# GitHub 自动打包 IPA — 凭据准备清单

## 关于 xtool：为什么不能用于本项目

xtool（github.com/xtool-org/xtool）确实能在 Linux/WSL 上构建 SwiftPM iOS 应用，但对本项目有三条硬阻塞（依据 xtool 官方 v1.25.1 / v2.0.0-beta.4 Release Notes 与 Apple 官方能力表）：

| 阻塞项 | 事实 | 对 Energy 记账的影响 |
|---|---|---|
| App Intents / Asset Catalogs | xtool 官方 v1.25.1 明确写明："On Linux/WSL we don't yet support some tools (asset catalogs, app intents, storyboards)" | 本项目核心就是 `EnergyScreenshotImportIntent` / `EnergyAppShortcuts` + `Assets.xcassets`，在 Linux/WSL 上直接不被支持 |
| Xcode SDK 来源 | xtool 2.0 beta 起 `xtool xcode` 需要完整 Xcode app bundle（从 Apple 下载 Xcode.xip，数 GB），GitHub Ubuntu runner 上不具备现实可行的授权来源 | GitHub Actions Linux runner 无法稳定完成环境初始化 |
| 签名与 App Groups | xtool 免费 Apple ID 签名 7 天过期；**App Groups 属于付费 Apple Developer Program 能力**，免费 Personal Team 无法启用 | App Intent 与主 App 依赖 App Group 共享 SwiftData 容器，免费签名无法成立 |

xtool 在 macOS 上运行时底层仍是 SwiftBuild / Xcode 工具链，因此**直接用 GitHub Actions 的 `macos-15` runner 更可靠**（即本文档主流程）。

## 只想先验证「代码能不能编译」？无需任何 Apple 凭据

`.github/workflows/build-unsigned-ipa.yml` 提供一条零凭据路径：在 GitHub `macos-15` runner 上以 `CODE_SIGNING_ALLOWED=NO` 真实编译 Release iphoneos，并打包为 `EnergyLedger-unsigned.ipa`。

```bash
python Tools/github_ipa_pipeline.py --unsigned
```

- 只需 `.secrets/github_token.txt`，**不需要 Apple 账号 / 证书 / 描述文件**。
- 产物价值：真实验证 48 个 Swift 文件、SwiftData、Vision、App Intents、Swift Charts 能否通过 Apple 官方编译器，并拿到结构完整的 IPA。
- 明确限制：**未签名 IPA 无法安装到未越狱的 iPhone，也无法上架**，只能用于编译验证；真机运行仍须走下方付费签名流程。

## 没有 Mac 电脑怎么办？

**不需要 Mac。** 编译与签名在 GitHub Actions 的 `macos-15` 云端 runner 完成；连 Apple Distribution 证书也能在 Windows 上生成：

1. 注册/续费 **Apple Developer Program**（付费账号，年费见 Apple 官网）——这是唯一无法绕过的硬门槛：App Groups、App Intents 与可安装 IPA 必须真签名，免费 Apple ID 无法完成。
2. Windows 上执行 `bash Tools/make_signing_cert.sh --csr`，生成 `.secrets/distribution.key.pem` 与 `.secrets/distribution.csr`。
3. 登录 Apple Developer 后台 → Certificates → `+` → 选 **Apple Distribution** → 上传上一步的 `distribution.csr` → 下载签发的 `distribution.cer`，保存为 `.secrets/distribution.cer`。
4. Windows 上执行 `P12_PASSWORD=你的密码 bash Tools/make_signing_cert.sh --p12`，生成 `.secrets/distribution.p12`（已用 `PBE-SHA1-3DES` 兼容 macOS `codesign`），再执行 `--check` 校验私钥/CSR/证书匹配。
5. 后台 → Identifiers → 注册 App ID `com.energyledger.app`，勾选 **App Groups** 并注册 `group.com.energyledger.app`。
6. 后台 → Profiles → 新建描述文件：
   - **不想找 iPhone UDID**：选 **App Store**，下载 `.mobileprovision` 存为 `.secrets/EnergyLedger.mobileprovision`，`config.json` 里 `export_method` 填 `app-store`；构建出的 IPA 通过 **TestFlight** 安装到 iPhone（同样无需 Mac）。
   - **想直接 Ad Hoc 装到本机**：选 **Ad Hoc**，需先在 Devices 登记 iPhone UDID（可用 iTunes / Apple Configurator / 第三方助手读取），`export_method` 填 `ad-hoc`。
7. 填好 `.secrets/config.json`（模板见 `.secrets/config.example.json`）与 `.secrets/github_token.txt`，即可让我执行全链路。

> 关键结论：**没有 Mac ≠ 不能打包**，只是必须有 Apple 开发者账号；如果连付费账号也没有，任何人都无法合法产出可安装到真机的 IPA（不要相信"免签名 IPA"）。
>
> 云端 runner 费用：GitHub 私有仓库免费额度含每月 2000 分钟，macOS runner 按 10 倍系数计费（以 GitHub 当前规则为准），单次构建数分钟，个人使用通常足够。

## 为什么还差一步

`Tools/github_ipa_pipeline.py` 已把「建仓库 → 传源码 → 写入 Actions Secrets → 触发 `build-ipa.yml` → 下载并校验 IPA」串成一条命令；本机 GitHub API 可达，且脚本通过 REST API 上传文件，绕开了本机 `github.com` git 传输被拦的问题。

但 **Apple 签名材料无法由本机或 GitHub 生成**：可安装 IPA 必须用 Apple 签发的 Distribution 证书 + 包含 App Groups 的描述文件签名，且 Ad Hoc 分发需登记目标 iPhone 的 UDID。缺任一项，Actions 只能编译成功，无法导出可安装 IPA。

## 需要你提供的 4 项材料（放本地，不要发到聊天）

在工作区创建 `.secrets/`（脚本已把该目录排除出上传范围）：

| 文件 | 内容 | 获取方式 |
|---|---|---|
| `.secrets/github_token.txt` | 一行 GitHub PAT | GitHub → Settings → Developer settings → Personal access tokens → Fine-grained tokens，勾选目标仓库的 `Contents: Read/Write`、`Actions: Read/Write`、`Administration: Read/Write`、`Metadata: Read`；或 classic token 勾 `repo` + `workflow` |
| `.secrets/distribution.p12` | Apple Distribution 证书私钥 | macOS 钥匙串访问 → 导出「Apple Distribution」证书为 `.p12`，设置导入密码 |
| `.secrets/EnergyLedger.mobileprovision` | 含 App Groups 的描述文件 | Apple Developer 后台 → Profiles → 新建 Ad Hoc（需目标 iPhone UDID）或 App Store，App ID 选 `com.energyledger.app`，勾选 App Groups `group.com.energyledger.app`，下载 |
| `.secrets/config.json` | 配置 | 见下方模板 |

`.secrets/config.json` 模板：

```json
{
  "github_repo": "enenrgytec/Energy-Ledger",
  "team_id": "你的10位TeamID",
  "cert_p12_path": ".secrets/distribution.p12",
  "cert_password": "你的p12密码",
  "profile_path": ".secrets/EnergyLedger.mobileprovision",
  "bundle_id": "com.energyledger.app",
  "export_method": "ad-hoc"
}
```

> 若 App Store 分发，`export_method` 改为 `app-store` 且无需 UDID；若 Ad Hoc 真机安装，必须先在 Apple Developer → Devices 登记 iPhone UDID 后重新生成描述文件。

## 放好后我执行的命令

```bash
python Tools/github_ipa_pipeline.py --check   # 前置检查
python Tools/github_ipa_pipeline.py --all     # 全链路，自动下载 build/EnergyLedger.ipa
```

## 自动链路的每一步与验收

1. 创建/复用私有仓库 `enenrgytec/Energy-Ledger`（通过 REST API，无需 git push）。
2. 用 Git Data API 一次提交上传全部源码与 `.github/workflows/build-ipa.yml`。
3. 用 GitHub 仓库公钥 + libsodium SealedBox 加密写入 4 个 Actions Secrets（明文不落盘、不进日志）。
4. `workflow_dispatch` 触发 `Build Energy Ledger IPA`（macOS runner），轮询直到完成。
5. 下载制品 zip，解出 `EnergyLedger.ipa`，校验 zip 完整性与 `Payload/EnergyLedger.app/EnergyLedger` 存在，输出 `build/ipa_build_report.txt`。

## 失败排查

| 现象 | 原因与处理 |
|---|---|
| `HTTP 401/403` | PAT 权限不足或过期；fine-grained token 需给 Actions 读写权限 |
| `HTTP 422` Secrets 写入失败 | 仓库公钥过期或 secret 名不合规，重跑 `--secrets` |
| Actions `codesign` 报 no matching profile | 描述文件未勾选 App Groups / Bundle ID 不匹配 / Ad Hoc 未含目标 UDID |
| Actions `ARCHIVE SUCCEEDED` 但编译报错 | 首次在 macOS 编译真实 Swift 代码，以 `build/archive.log` 报错修复后重跑 `--all` |
