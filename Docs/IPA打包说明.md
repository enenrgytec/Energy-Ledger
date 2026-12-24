# Energy 记账 — IPA 打包说明

## 一句话结论

**IPA 无法在 Windows 上生成。** `.ipa` 是包含已编译、已签名 `arm64 Mach-O` 可执行文件与资源包的 zip，必须由 macOS + Xcode（Apple 签名工具链）产出；Windows 侧任何"手工 zip 成 .ipa"都是不可安装、不可上架的假产物，本项目不提供这种伪装文件。

`Tools/build_ipa.sh` 是面向 macOS 的一键打包脚本：从源码 `archive` → 签名导出 → 产物级验收，全部命令与检查项均为真实 Xcode 操作。

## 前置条件

| 项 | 要求 |
|---|---|
| 系统 | macOS（已安装 Xcode 15.0+，推荐 Xcode 16+ / iOS 26 SDK） |
| 命令行工具 | `xcodebuild`、`python3`、`unzip`、`plutil`、`codesign`（Xcode 自带） |
| 账号 | Apple Developer 付费账号（个人/组织均可），需 10 位 Team ID |
| Apple Developer 后台 | 注册 App ID `com.energyledger.app`，启用 **App Groups** 并注册 `group.com.energyledger.app` |
| 真机分发 | Ad Hoc 需提前登记目标 iPhone 的 UDID；Development 需注册设备；App Store 无需登记设备 |

> 若使用自定义 Bundle ID / App Group，必须同时修改 `Tools/build_ipa.sh` 传参、`EnergyLedger/EnergyLedger.entitlements` 与 `EnergyLedger/App/AppConfiguration.swift` 三处；脚本内置三处一致性校验，不一致会直接 FAIL，杜绝 App Intent 与主 App 容器错位。

## 一条命令打包（Ad Hoc，自动签名）

把工程目录拷到 Mac 上，在其根目录执行：

```bash
TEAM_ID=你的10位TeamID bash Tools/build_ipa.sh
```

产出：

- `build/ipa/EnergyLedger.ipa` —— 可安装到已登记 UDID 真机的签名 IPA
- `build/ExportOptions.plist` —— 本次导出配置
- `build/archive.log`、`build/export.log` —— 完整构建日志
- `build/ipa_build_report.txt` —— PASS/FAIL 验收报告

## 其他分发方式

```bash
# 仅预检环境，不构建（快速确认 Team ID / App Group / Xcode 是否就绪）
TEAM_ID=你的10位TeamID bash Tools/build_ipa.sh --check

# 开发签名（Xcode 自动管理设备与描述文件）
TEAM_ID=你的10位TeamID EXPORT_METHOD=development bash Tools/build_ipa.sh

# 上架 App Store Connect
TEAM_ID=你的10位TeamID EXPORT_METHOD=app-store bash Tools/build_ipa.sh

# 先跑 XCTest 单元测试，再打包
TEAM_ID=你的10位TeamID RUN_TESTS=1 bash Tools/build_ipa.sh

# 手动签名（需预先在开发者后台生成含 App Groups 的 Ad Hoc 描述文件）
TEAM_ID=你的10位TeamID SIGNING_STYLE=manual \
  PROVISIONING_PROFILE=你的描述文件UUID bash Tools/build_ipa.sh
```

## 脚本执行的产物级校验（全部为可证伪检查）

| # | 检查项 | 失败含义 |
|---|---|---|
| 1 | macOS + `xcodebuild` 可用 | 环境不是 Apple 工具链 |
| 2 | 工程与 entitlements 文件存在 | 源码不完整 |
| 3 | App Group 三处一致（脚本 / entitlements / Swift 常量） | App Intent 与主 App 数据容器会错位 |
| 4 | `ExportOptions.plist` 通过 `plutil -lint` | 导出配置非法 |
| 5 | `xcodebuild archive` + `exportArchive` 返回 SUCCEEDED | 编译或签名失败 |
| 6 | IPA zip 完整性 `unzip -tq` | 压缩包损坏 |
| 7 | `Payload/EnergyLedger.app/EnergyLedger` 存在且为 arm64 Mach-O | 产物结构或架构错误 |
| 8 | Info.plist：Bundle ID / `MinimumOSVersion=17.0` / `arm64` | 打包配置与签名目标不一致 |
| 9 | `codesign -d --entitlements` 内含目标 App Group | 后台 App Intent 无法访问共享数据库 |
| 10 | `codesign --verify --strict` + TeamIdentifier 一致 | 签名无效或签错账号 |
| 11 | 反向检查：IPA 内无 `.swift` / `.xctest` / `.pbxproj` | 混入源码或测试产物 |

## 安装到真机

- **Ad Hoc / Development**：Xcode → Window → Devices and Simulators → 选中 iPhone → Add App 选择 `build/ipa/EnergyLedger.ipa`；或用 Apple Configurator / `ios-deploy` 安装。
- 首次启动会自动写入 19 个默认分类；随后按 `Docs/快捷指令与背板双击配置教程.md` 创建快捷指令并绑定「轻点背面 → 轻点两下」。

## 无本地 Mac：GitHub Actions 云端打包

仓库已包含 `.github/workflows/build-ipa.yml`（`macos-15` runner，手动触发 `workflow_dispatch`）。在 GitHub 仓库 Settings → Secrets and variables → Actions 配置：

| Secret | 说明 |
|---|---|
| `TEAM_ID` | Apple Developer 10 位 Team ID |
| `SIGNING_CERTIFICATE_P12_BASE64` | 「Apple Distribution」证书导出的 `.p12` 文件 base64 |
| `SIGNING_CERTIFICATE_PASSWORD` | `.p12` 导入密码 |
| `PROVISIONING_PROFILE_BASE64` | 含 App Groups 的 Ad Hoc / App Store 描述文件 `.mobileprovision` base64 |
| `BUNDLE_ID`（可选） | 默认 `com.energyledger.app` |

然后在 Actions → **Build Energy Ledger IPA** → Run workflow 选择分发方式，即可在 Artifacts 下载 `EnergyLedger.ipa` 与 `ipa_build_report.txt`。此路径仍调用同一个 `Tools/build_ipa.sh`，走完全相同的 11 项产物级校验。

## 已知前置红线

1. 在 macOS 上首次编译前仍可能暴露 Swift 语法/API 差异（本机 Windows 无法编译验证），以 `build/archive.log` 中的真实编译器报错为准修复；修复后重跑同一条命令即可。
2. 自动签名需要 Xcode 登录 Apple 账号并联网获取/更新描述文件；脚本已带 `-allowProvisioningUpdates`。
3. App Group 必须在 Apple Developer 后台由同一 Team 注册并启用到 App ID，否则归档会成功但导出或运行时共享容器不可用。
