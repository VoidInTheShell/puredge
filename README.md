<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="puredge - 一整套 Microsoft Edge 环境纯净化与长效守护工具">
</p>

<p align="center">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0EA5E9?style=flat-square" alt="Windows 10 and 11">
  <img src="https://img.shields.io/badge/Shell-PowerShell%205.1%20%2F%207+-334155?style=flat-square" alt="PowerShell 5.1 and 7+">
  <img src="https://img.shields.io/badge/Policies-64%20Edge%20%2B%205%20OS%2FUpdater-0EA5E9?style=flat-square" alt="64 Edge Policies plus 5 OS and Updater Policies">
  <img src="https://img.shields.io/badge/Tests-17%2F17%20PS5.1%20%26%20PS7-10B981?style=flat-square" alt="17 Automated Tests Passing on PS 5.1 and PS 7">
  <img src="https://img.shields.io/badge/Guard-Zero--RAM%20Startup%20Daemon-059669?style=flat-square" alt="Zero-RAM Optional Startup Guard Daemon">
</p>

**puredge** 是一整套面向 Windows 平台的 **Microsoft Edge 全栈环境纯净化与长效守护工具**。它不再只是针对新标签页扩展被云控误杀的单一修复脚本，而是从**组策略、系统后台任务与自启项、本地云控与注入脚本载荷、配置文件、`hosts` 网络层与快捷方式**六个层面协同发力，彻底清除 Edge 擅自下发的云控实验、广告/购物注入脚本、AI 与侧边栏臃肿组件，以及关闭浏览器后仍在后台偷偷运行的数据采集与广告投放进程，同时提供可选的零常驻内存开机守护进程（`PureEdgeGuard`），在后续版本升级与日常使用中持续防止一切复发。

**为什么只关 Edge 设置界面远远不够？** 现代版 Microsoft Edge 在浏览器界面之外维护了多条脱离用户控制的后台通道：
1. **云控动态改配置与扩展拦截**：周期性向 `config.edge.skype.com` 拉取 ECS/Finch 实验（`Variations*`、`Local State`），并通过 Component Updater 静默下发加密名单 `EADPData Component`、`Domain Actions`、`EdgeArbitration`、`Edge Signal Triggers`、`Edge3pSerp`，结合低信任策略拦截反复关闭第三方新标签页或未上架/MV2 扩展。
2. **静默下发广告脚本与页面侵入**：后台拉取超过 `30 MB` 的未授权脚本与规则包（如 `Edge Shopping` 购物/优惠券注入 JS、`Edge Wallet` BNPL 驱动、`Edge Entity Extraction` 商品正则抓取库、`Edge Notifications` / `Nurturing` 弹窗诱导、PDF 内置 Adobe 订阅广告、本地大模型清单等），持续注入网页与界面。
3. **关闭浏览器后的隐蔽后台驻留与采集投放**：通过 `StartupBoost`、`BackgroundMode`、注册表 `MicrosoftEdgeAutoLaunch_*`、`platform_experiences_helper.exe`（每日与解锁触发的独立弹窗/云控助手，自带独立 `ecs_cache.json`）、`EdgeUpdate` 后台 `usagestats` 遥测以及 4 MB `BrowserMetrics/*.pma` 持久化队列，在关窗后依然在后台采集上报与触发推广。
4. **静默跨浏览器收割与版本更新覆写**：支持“每次启动自动从 Chrome 持续迁移数据”（`ImportOnEachLaunch`），且每次 Edge 更新都可能重建桌面快捷方式、恢复自启项或重新下载组件。

**puredge 的设计原则：只精准作用于 Edge 自身的云控、广告、脚本与后台驻留，绝不误伤其他浏览器、绝不触碰用户隐私数据与完整性校验，并刻意保留 Microsoft Edge Add-ons 扩展商店、Edge 主程序安全更新、密码/书签/同步、Web Push 与核心安全/DRM 能力。**

---

## 一键安装（One-Click Install）

> 运行时自动请求 UAC 管理员权限，支持**交互式选择是否安装开机自启守护进程**，执行前自动备份现有策略、`hosts`、`Preferences` 与 `Local State`。

### PowerShell（推荐）

**jsDelivr 加速源（国内推荐）：**

```powershell
irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1 | iex
```

**GitHub Raw 源：**

```powershell
irm https://raw.githubusercontent.com/VoidInTheShell/puredge/main/install.ps1 | iex
```

### CMD（命令提示符）

**jsDelivr 加速源（国内推荐）：**

```cmd
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1 | iex"
```

**GitHub Raw 源：**

```cmd
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/VoidInTheShell/puredge/main/install.ps1 | iex"
```

<details>
<summary>静默全量净化 / 按需保留侧边栏或 Copilot / 只读体检 / 一键卸载示例</summary>

```powershell
# 一键全量纯净化 + 自动关闭 Edge + 安装开机守护进程（无交互）
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge -NonInteractive

# 全量去云控/去广告脚本/斩后台驻留，但按需保留侧边栏与 Copilot
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge -KeepSidebar -KeepCopilot

# 仅执行一次净化与策略写入，不安装开机守护进程
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -NoGuard -CloseEdge

# 只读体检：查看 64+5 项策略、本地云控/广告脚本/指标缓存、9 项 hosts、后台自启与守护进程状态
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Status

# 一键彻底卸载并恢复默认行为（保留备份与无关用户策略）
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Uninstall
```

</details>

---

## 净化前后实测对比（Edge 159 真实环境审计）

| 净化维度 / 检测项 | 净化前（默认云控与静默驻留状态） | 使用 puredge 净化并守护后 |
| --- | --- | --- |
| `Variations*` / `Local State` 云控实验 | `15,053 B`（含 85 条 ECS 云控实验） | `<=128 B` 空占位，0 条云控实验（完整保留 `os_crypt`） |
| `EADPData Component` / `Domain Actions` / `EdgeArbitration` / `Edge Signal Triggers` / `Edge3pSerp` | 加密白名单 `156 KB` + `domain_actions.dll` 等云端干预载荷 | **已清除且不再重新下载** |
| `Edge Shopping` & `Edge Wallet`（静默注入 JS） | `5.89 MB` 购物/优惠券注入脚本（`edge_driver.js`、`product_page.js`、`auto_open_controller.js` 等）+ `14.75 MB` BNPL/购物驱动包 | **策略禁用 + 载荷彻底清除**（零触碰用户密码 `Login Data` 与银行卡 `Web Data`） |
| `Edge Entity Extraction` & `Edge Sidebar` | `10.24 MB` 网页商品/实体正则抓取库 + `1.27 MB`（347 文件）云推侧边栏资源 | **彻底清除并阻断重新拉取**（支持 `-KeepSidebar` 保留） |
| `Edge Notifications` / `Nurturing` / Profile `AdPlatform` / `Asset Store` / `EdgeCoupons` | `352 KB` 推送仲裁配置、`campaign_history`、广告位与优惠券 LevelDB 缓存 | **关闭 Edge 后全量安全清理** |
| `PlatformExperiencesHelper`（独立后台弹窗/云控助手） | `platform_experiences_helper.exe` + 每日/解锁计划任务 + 独立 `ecs_cache.json` | **禁用计划任务 + 终止进程 + 清除独立 ECS 缓存** |
| 关闭后后台驻留、自启与遥测采集 | `StartupBoost`/`BackgroundMode` 残留 `msedge.exe --no-startup-window`、`MicrosoftEdgeAutoLaunch_*`、`EdgeUpdate` `usagestats` 遥测、`BrowserMetrics` `4 MB` `.pma` 指标队列 | **组策略 + 系统预启动策略 + 跨用户 Run 键清剿 + 无窗口幽灵进程终止 + `usagestats=0`** |
| `EdgeOptimizationGuideModelsManifest`（本地 AI 模型） | 后台拉取 NPU/WebGPU 模型清单，可触发数 GB 本地大模型静默下载 | **`GenAILocalFoundationalModelSettings=1` 禁止下载并清除清单**（支持 `-KeepCopilot` 保留） |
| `ExtensionInstallForcelist` 冲突与扩展保护 | 非域控机器触发 `blocked_low_trust_policy_installs` 误杀扩展 | **自动识别新标签页扩展并迁移至 `ExtensionInstallAllowlist`，保留无关企业强装项与 MV2 扩展** |
| 扩展商店、安全更新与核心用户数据 | 正常 | **刻意保留 `edge.microsoft.com` 扩展商店、主程序安全更新、密码/书签/同步、Web Push、Widevine/PKI/SmartScreen** |

---

## 全栈纯净化覆盖范围（4 大维度）

### 1. 反云控改配置与扩展长效保护
- **斩断 ECS 与组件云控**：写入 `ExperimentationAndConfigurationServiceControl=0`、`UpdaterExperimentationAndConfigurationServiceControl=0`、`ChromeVariations=2`、`ComponentUpdatesMode=2`、`EdgeAssetDeliveryServiceEnabled=0`、`EdgeManagementEnabled=0`、`AutoLaunchProtocolsComponentEnabled=0`，并清理 `Variations*`、`Local State` 种子、`EADPData Component`、`Domain Actions`、`EdgeArbitration`、`Edge Signal Triggers`、`Edge3pSerp`、`Edge Data Protection Lists`。
- **终结扩展被静默停用**：自动扫描全部 Profile 中的新标签页扩展加入 `ExtensionInstallAllowlist`，精准剔除 `ExtensionInstallForcelist`（含 `WOW6432Node`）冲突项；关闭 `ExtensionInstallCloudPolicyChecksEnabled`、保留未上架扩展与 Manifest V2 扩展。

### 2. 清除静默广告脚本、页面侵入与 AI / 侧边栏臃肿
- **购物、优惠券与广告注入清理**：禁用 `EdgeShoppingAssistantEnabled`、`ShowMicrosoftRewards`、`NewTabPageContentEnabled`、`NewTabPageHideDefaultTopSites=1`、`NewTabPageAppLauncherEnabled`、`AddressBarTrendingSuggestEnabled`、`ShowAcrobatSubscriptionButton`、`ShowPDFDefaultRecommendationsEnabled`、`PromotionalTabsEnabled`、`ShowRecommendationsEnabled`、`SpotlightExperiencesAndRecommendationsEnabled`、`DefaultBrowserSettingsCampaignEnabled`、`HideFirstRunExperience=1`、`UserFeedbackAllowed`；清理 `Edge Shopping`、`Edge Wallet`、`Edge Notifications`、`Nurturing`、`Edge Theme` / `Edge Themes Resources` 与 Profile 级 `AdPlatform`、`Asset Store`、`EdgeCoupons`、`PriceComparison`、`EntityExtraction` 及 4 个电商追踪库。
- **页面侵入与输入上报阻断**：关闭图片悬浮视觉搜索（`VisualSearchEnabled`）、划词迷你菜单（`QuickSearchShowMiniMenu`）、云端文本预测（`TextPredictionEnabled`）、导航错误网页上报（`AlternateErrorPagesEnabled`、`ResolveNavigationErrorsUseWebService`）以及 `DiagnosticData` / `MetricsReportingEnabled` / `PersonalizationReportingEnabled` / `UrlDiagnosticDataEnabled` / `Edge3PSerpTelemetryEnabled`。
- **侧边栏与 Copilot / 本地大模型**（均提供 `-KeepSidebar` / `-KeepCopilot` 热切换开关）：关闭侧边栏、独立桌面侧边栏、侧边栏搜索与 Drop；关闭 Copilot 按钮、页面上下文读取、文本框内联 Rewrite、AI 历史搜索、内置 Web AI API 与 DALL-E 主题，并通过 `GenAILocalFoundationalModelSettings=1` 阻止后台静默下载本地基础模型。

### 3. 斩断关闭浏览器后的后台驻留、数据采集与投放进程
- **关窗即彻底退出**：禁用 `StartupBoostEnabled`、`BackgroundModeEnabled`、`NewTabPagePrerenderEnabled` 及系统级 `MicrosoftEdge\Main\AllowPrelaunch`、`TabPreloader\AllowTabPreloading`；跨所有用户注册表配置单元（含 `HKEY_USERS\*`）清除 `MicrosoftEdgeAutoLaunch_*` 与 `--no-startup-window` 自启项；巡检发现超时残留的无窗口 `--no-startup-window` 幽灵进程自动终止（支持 `-KeepStartupBoost` 保留）。
- **封堵 `platform_experiences_helper.exe`**：自动禁用 `PlatformExperiencesHelper_*` 计划任务、终止运行中进程，并清空其独立 `PlatformExperiencesHelper\ecs_cache.json` 与 `PlatformExperiencesHelperMetrics`。
- **封堵桌面浮动搜索条与跨浏览器持续收割**：禁用 `SearchbarAllowed`、`SearchbarIsEnabledOnStartup`、`ImportOnEachLaunch`（阻断每次启动从 Chrome 持续迁移）与 `AutoImportAtFirstRun=4`。
- **封堵 `EdgeUpdate` 后台遥测与桌面快捷方式重建**：锁定 `ClientState` / `ClientStateMedium` 中 `usagestats=0`，清理 32/64 位两处 ECS 缓存，并设置 `CreateDesktopShortcutDefault=0` 防止版本更新后重建未加固桌面快捷方式。
- **清理持久化遥测队列**：清除 `BrowserMetrics`、`DeferredBrowserMetrics`、`NotificationHelperMetrics`、`PlatformExperiencesHelperMetrics` 与关闭后的 `BrowserMetrics-spare.pma`。

### 4. 网络层 9 域名精准屏蔽与“刻意保留清单”
在 `hosts` 独立标记块中仅屏蔽纯云控、遥测、广告诱导与购物脚本域名：
- 云控与资产下发：`config.edge.skype.com`、`edgeassetservice.azureedge.net`
- 后台与关窗后遥测采集：`browser.events.data.microsoft.com`、`functional.events.data.microsoft.com`、`self.events.data.microsoft.com`
- 广告诱导、新闻流与购物脚本后端：`ris.api.iris.microsoft.com`、`arc.msn.com`、`ntp.msn.com`、`shopping.microsoft.com`
- **刻意保留（绝不误伤）**：`edge.microsoft.com`（扩展商店与扩展更新）、Edge 主程序安全更新、微软账号登录与同步、Bing 搜索、其他浏览器（Chrome/Firefox 等）、用户密码/银行卡/书签/Web Push 订阅与核心安全/DRM 组件。

---

## 六层防护架构与 PureEdgeGuard 守护闭环

<p align="center">
  <img src="./assets/readme/architecture.svg" width="100%" alt="puredge 六层防护体系与 PureEdgeGuard 开机自启守护进程架构图">
</p>

Edge 主版本升级或系统后台任务经常会**覆写快捷方式、重新拉取云控/广告脚本组件、复活自启项或篡改注册表状态**。安装时可自由选择是否启用 **`PureEdgeGuard`**：

- **零常驻内存 & 毫秒级瞬时巡检**：注册为 Windows 计划任务 `\PureEdge\PureEdgeGuard`（`NT AUTHORITY\SYSTEM` 最高权限、隐藏窗口运行），在 **开机启动（AtStartup）+ 用户登录（AtLogOn）+ 每 15 分钟** 瞬时执行一次。经热点优化（原始 `.lnk` 字节预过滤懒加载 COM、JSON 零解析快速路径、严格 `REG_DWORD` 校验），实测空闲巡检耗时仅 **`~112–152 ms`**、空闲内存 **`0 MB`**、0 漂移时严格 **`0` 次磁盘写入**。
- **智能漂移自愈（Drift Autofix）**：仅在检测到 64+5 项策略篡改（含 `REG_SZ` 类型漂移）、冲突 `Forcelist` 重现、`MicrosoftEdgeAutoLaunch_*` / `PlatformExperiencesHelper` 复活、`EdgeUpdate` `usagestats` 复燃、快捷方式覆写、`hosts` 还原、或出现非空云控/广告脚本载荷（自动忽略 `<= 128 B` 空占位与空目录）时才写入修复，并记录日志至 `C:\ProgramData\PureEdge\guard.log`（超过 512 KB 自动轮转）。
- **绝不破坏完整性校验**：绝不修改受 HMAC 校验保护的 `Secure Preferences`，保留 `Local State` 中的 `os_crypt` 加密密钥与用户 Profile 元数据，且仅在 `msedge.exe` 未运行时才原子清理 `Preferences`、`Local State` 与 Profile 级广告/优惠券数据库。

---

## 命令行参数与按需保留开关

本地克隆后可直接运行 `.\install.ps1` 或 `.\scripts\puredge.ps1`：

| 参数 | 说明 |
| --- | --- |
| `-Source cdn \| raw` | 远程下载源优先级，默认 `cdn`（jsDelivr），失败自动回退另一源 |
| `-InstallGuard` | 直接安装开机自启守护进程 `\PureEdge\PureEdgeGuard` |
| `-NoGuard` | 仅执行一次纯净化与策略写入，不安装守护进程 |
| `-CloseEdge` | 自动关闭正在运行的 Edge（及 `platform_experiences_helper.exe`）以完成全量缓存、`Local State` 与 `Preferences` 清理 |
| `-AllowlistIds @("id1","id2")` | 额外追加要保护的扩展 ID（脚本已自动识别本机所有新标签页扩展） |
| `-GuardIntervalMinutes 15` | 自定义守护进程定时巡检间隔（分钟，默认 `15`） |
| `-KeepComponentUpdates` | 将 `ComponentUpdatesMode` 设为 `1`（仅允许关键安全组件，保留 Widevine/CRLSet 更新） |
| `-KeepStartupBoost` | 保留启动增强与关窗后后台运行（不禁用 `StartupBoostEnabled`/`BackgroundModeEnabled`，不清理 `MicrosoftEdgeAutoLaunch_*`） |
| `-KeepSidebar` | 保留 Edge 侧边栏与 Drop 功能（不清理 `Edge Sidebar` 与 `EdgeHubAppUsage`） |
| `-KeepCopilot` | 保留 Copilot 与本地 AI 模型策略（不清理 `EdgeOptimizationGuideModelsManifest`） |
| `-SkipHosts` | 跳过修改 `C:\Windows\System32\drivers\etc\hosts` |
| `-SkipShortcuts` | 跳过为 Edge 快捷方式添加 `--disable-features=...` 启动参数 |
| `-Status` | 只读体检当前 64+5 项策略、本地云控/广告脚本缓存、`hosts`、后台自启与守护进程状态 |
| `-Uninstall` | 一键卸载守护进程、移除全部组策略、`hosts` 规则与快捷方式参数，并恢复默认状态 |
| `-NonInteractive` | 静默模式，跳过所有交互提示 |

### 本地手动运行守护进程（可选）

```powershell
# 单次漂移检测与修复
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Once

# 前台持续轮询模式（默认每 300 秒）
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Watch -IntervalSeconds 300
```

---

## 自动化测试与性能验证（17 项全隔离用例）

项目内置零外部依赖的隔离测试套件 [tests/Run-Tests.ps1](./tests/Run-Tests.ps1)，使用临时目录与独立 `HKCU:\Software\PureEdgeTest_*` 注册表分支运行，**不修改本机真实策略、`hosts`、Edge 配置、计划任务或运行中进程**，在 PowerShell 7 与 Windows PowerShell 5.1 双引擎下均 **17/17 全部通过、0 残留**：

- **Suite A（精确检测、手术式剔除与热切换，A1–A8）**：多 Profile 新标签页扩展识别与全量 64+5 策略写入、`ExtensionInstallForcelist` 手术式剔除、`Edge Shopping`/`Edge Wallet`/`Entity Extraction`/`Nurturing`/`PlatformExperiencesHelper`/`BrowserMetrics` 清理与核心安全组件零误删、`Local State` 与 `Preferences` 精确清理、9 域名 `hosts` 精准屏蔽与 `edge.microsoft.com` 保留、快捷方式 `<260` 字符防截断、`MicrosoftEdgeAutoLaunch_*` 与 `EdgeUpdate usagestats` 清剿，以及 `-KeepStartupBoost`/`-KeepSidebar`/`-KeepCopilot` 热切换。
- **Suite B（运行期持续阻断与 `-Watch` 实战，B1–B3）**：Edge 运行中实时拦截策略回退、自启复活、遥测复燃、广告脚本/云控载荷重生、快捷方式覆写与 `hosts` 还原，同时保护打开中的 `Preferences`/`Local State`/Profile DB；退出后自动收尾；真实拉起 `puredge-guard.ps1 -Watch` 后台进程中和 3 波连续混合攻击。
- **Suite C（幂等性、体检、回滚与双引擎语法，C1–C2）**：二次巡检 `0` 漂移、`-Status` 全维度体检、`-Uninstall` 完整回滚并保留备份、全仓 `.ps1` 纯 ASCII 检查（0 非 ASCII 字节）与 PowerShell 5.1 / 7+ 双引擎语法校验。
- **Suite D（Edge 独占精度与零误伤，D1）**：验证 Chrome/Firefox `User Data`（含 Chrome 16 KB `VariationsSeedV2`）、指向 `chrome.exe` 的诱饵快捷方式、无关用户 Edge 策略（贯穿安装/守护/卸载全周期）、诱饵自启项与可见启动项，以及 `Secure Preferences`/`Login Data`/`Web Data`/`Bookmarks`/Web Push/`WidevineCdm`/`PKIMetadata`/`Trust Protection Lists`/`os_crypt` 100% 零改动，同时验证 `REG_SZ` 类型漂移修复为 `REG_DWORD`。
- **Suite E（边界阈值与异常容错，E1–E2）**：验证 `128 B` 保留（0 漂移）vs `129 B` 清理（1 漂移）精确边界、多用户多 Profile 全覆盖、损坏/空/非对象 JSON 安全容错、`guard.log` 超 512 KB 自动轮转与卸载清理，以及部分独占锁定目录的逐文件清理与解锁回收。
- **Suite F（多轮复发阻断，F1）**：连续 5 轮高强度模拟 Edge 升级 + 云控重推 + 隐蔽自启回潮混合攻击，每轮 100% 中和并回归 0 漂移稳态。
- **Suite G（热路径性能基准与空闲零写入，G1）**：2 用户 / 4 Profile / 20 快捷方式真实规模沙箱压测，实测空闲 0 漂移巡检平均 **`112–119 ms`（PS 7） / `140–152 ms`（PS 5.1）**，且 `hosts`、`Preferences`、`Local State`、`.lnk` 与 `guard.log` 的 SHA256 与 `LastWriteTimeUtc` 严格 **0 写入**。

```powershell
# PowerShell 7+
.\tests\Run-Tests.ps1

# Windows PowerShell 5.1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

---

## 备份、注意事项与一键回滚

- **自动备份路径**：每次运行均会在 `C:\ProgramData\PureEdge\backups\<时间戳>\` 自动导出原 `HKLM` Edge / EdgeUpdate / Legacy 策略（`.reg`）、`hosts.bak`、`Preferences.bak` 与 `Local_State.bak`。
- **关于 DRM / 证书列表组件**：默认 `ComponentUpdatesMode = 2` 会禁止所有后台组件更新（不影响 Edge 主程序安全更新和扩展商店更新）。若观看 Netflix / 流媒体 DRM 提示 Widevine 过旧，可带上 `-KeepComponentUpdates` 参数重跑一次即可改为仅允许关键安全组件更新。
- **关于侧边栏 / Copilot / 启动增强**：默认全部关闭以杜绝后台驻留、资源占用与脚本/模型静默下载；如需保留其中任意一项，重跑时加上 `-KeepSidebar`、`-KeepCopilot` 或 `-KeepStartupBoost` 即可无缝切换。
- **效果验证**：执行完成后打开 Edge，访问 `edge://policy` 确认 64 条 Edge 策略生效，访问 `edge://extensions` 确认扩展正常运行；关闭所有 Edge 窗口后打开任务管理器，确认无 `msedge.exe` 或 `platform_experiences_helper.exe` 后台驻留。

---

## License

本项目基于 [MIT License](./LICENSE) 开源。
