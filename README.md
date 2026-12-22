<p align="center">
  <img src="./assets/readme/hero.png" width="100%" alt="puredge - 一整套 Microsoft Edge 环境纯净化与长效守护工具：去云控改配置、清静默广告脚本、斩关窗后台驻留">
</p>

<p align="center">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0EA5E9?style=flat-square" alt="Windows 10 and 11">
  <img src="https://img.shields.io/badge/Shell-PowerShell%205.1%20%2F%207+-334155?style=flat-square" alt="PowerShell 5.1 and 7+">
  <img src="https://img.shields.io/badge/Policies-64%20Edge%20%2B%205%20System-0EA5E9?style=flat-square" alt="64 Edge Policies plus 5 System and Updater Policies">
  <img src="https://img.shields.io/badge/Tests-19%2F19%20PS5.1%20%26%20PS7-10B981?style=flat-square" alt="19 Automated Tests Passing on PowerShell 5.1 and 7">
</p>

**puredge** 是一整套面向 Windows 平台的 **Microsoft Edge 环境纯净化与长效守护工具**。通过一条命令写入 64 条官方 Edge 策略与 5 条系统/更新器策略、手术式清空 30+ MB 静默下发的云控与广告注入脚本、清剿关闭浏览器后的后台驻留与遥测进程，并可选启用零常驻内存的开机守护进程（`PureEdgeGuard`），把失控臃肿的 Edge 还原为“纯净、克制、关窗即彻底退出”的现代浏览器——同时**刻意保留扩展商店、主程序安全更新、密码/书签/同步、Web Push 与 DRM**。

<p align="center">
  <img src="./assets/readme/proof.svg" width="100%" alt="Edge 159 真实环境净化前后实测对比：清空 15.1 KB 云控实验、20.6 MB 购物与钱包注入脚本、11.5 MB 实体抓取与侧边栏载荷及关窗后台驻留，100% 保留扩展商店与密码">
</p>

---

## 一键净化（One-Click Install）

> 自动请求 UAC 管理员权限，交互式选择是否启用开机守护进程；执行前自动备份原注册表策略、`hosts`、`Preferences` 与 `Local State`。

**PowerShell（国内推荐 jsDelivr 源）：**

```powershell
irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1 | iex
```

**PowerShell（GitHub Raw 源）：**

```powershell
irm https://raw.githubusercontent.com/VoidInTheShell/puredge/main/install.ps1 | iex
```

<details>
<summary>CMD 命令行 / 静默全量执行 / 按需保留功能 / 只读体检 / 一键卸载</summary>

```cmd
:: CMD（jsDelivr 加速源）
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1 | iex"
```

```powershell
# 一键全量纯净化 + 自动关闭 Edge + 安装开机守护进程（无交互）
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge -NonInteractive

# 全量去云控/去广告脚本/斩后台驻留，但按需保留侧边栏与 Copilot
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge -KeepSidebar -KeepCopilot

# 仅执行一次净化与策略写入，不安装开机守护进程
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -NoGuard -CloseEdge

# 只读体检：查看 64+5 项策略、云控/广告脚本缓存、9 项 hosts、后台自启与守护进程状态
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Status

# 一键彻底卸载并恢复默认行为（保留备份与无关用户策略）
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Uninstall
```

</details>

---

## 为什么只关设置界面远远不够？

现代版 Microsoft Edge 在可见设置之外维护了四套独立后台通道，哪怕手动关闭选项，仍会在下次启动或版本更新后被云端与后台进程静默还原：

| 隐蔽通道 | Edge 默认偷偷在做什么 | puredge 的精准处置 |
| --- | --- | --- |
| **云控改配置与扩展误杀** | 周期拉取 `config.edge.skype.com` ECS 实验（`Variations*`、`Local State`）与加密 `EADPData Component`、`Domain Actions`、`EdgeArbitration`、`Edge Signal Triggers`、`Edge3pSerp`，配合低信任策略拦截反复关闭第三方新标签页或未上架/MV2 扩展 | 禁用 ECS / Variations / 云管理与组件静默更新；自动识别所有 Profile 新标签页扩展加入 `ExtensionInstallAllowlist`，精准剔除冲突 `ExtensionInstallForcelist`，保留 MV2 与未上架扩展 |
| **静默下发广告与注入脚本** | 后台拉取 `Edge Shopping`（5.89 MB 购物/优惠券 JS）、`Edge Wallet`（14.75 MB BNPL/购物驱动）、`Edge Entity Extraction`（10.24 MB 商品正则抓取）、`Edge Sidebar`（1.27 MB）、`Edge Notifications`、`Nurturing`、`EdgeOptimizationGuideModelsManifest`（本地 AI 大模型清单）与 Profile 级 `AdPlatform` / `Asset Store` / `EdgeCoupons` | 通过官方策略关闭购物助手、Rewards、MSN 资讯与赞助磁贴、Bing 地址栏热点、PDF 内置 Adobe 广告、视觉搜索、划词菜单、云端文本预测、侧边栏与 Copilot / 本地基础模型下载（支持 `-KeepSidebar` / `-KeepCopilot` 热切换），并清空全部已落盘载荷 |
| **关窗后的后台驻留与采集** | 关闭所有窗口后仍借 `StartupBoost`、`BackgroundMode`、`MicrosoftEdgeAutoLaunch_*`、`platform_experiences_helper.exe`（每日/解锁任务 + 独立 `ecs_cache.json`）、桌面浮动搜索条、`EdgeUpdate` `usagestats` 及 4 MB `BrowserMetrics/*.pma` 持续驻留、采集与推送 | 禁用预启动与后台模式（含系统级 `AllowPrelaunch=0`）；跨用户 `HKEY_USERS\*` 清剿自启键；禁用 `PlatformExperiencesHelper_*` 任务并终止孤儿进程；锁定 `usagestats=0` 并禁止更新后重建桌面快捷方式；阻断 `ImportOnEachLaunch` 偷迁 Chrome 数据 |
| **网络层云控与遥测上报** | 持续连接云控配置、Aria 遥测收集器、Iris 推广引擎、MSN 新闻流与购物脚本后端 | 在 `hosts` 独立标记块屏蔽 9 个纯云控/遥测/推广域名，**绝不屏蔽** `edge.microsoft.com`、主程序更新、账号登录同步与 Bing 搜索 |

<details>
<summary>展开查看 9 个精准屏蔽域名与“刻意保留清单”</summary>

- **屏蔽域名（9 个）**：`config.edge.skype.com`、`edgeassetservice.azureedge.net`、`browser.events.data.microsoft.com`、`functional.events.data.microsoft.com`、`self.events.data.microsoft.com`、`ris.api.iris.microsoft.com`、`arc.msn.com`、`ntp.msn.com`、`shopping.microsoft.com`
- **刻意保留（绝不误伤）**：`edge.microsoft.com`（Edge Add-ons 扩展商店与更新）、Edge 主程序安全更新、微软账号登录与同步、Bing 搜索、其他浏览器（Chrome / Firefox 等）、`Secure Preferences`（HMAC 完整性）、`Local State` `os_crypt`、用户密码（`Login Data`）、银行卡（`Web Data`）、书签、Web Push 订阅，以及 `WidevineCdm` / `PKIMetadata` / `Trust Protection Lists` / `Safe Browsing` / `SmartScreen`。

</details>

---

## 六层防护架构与零常驻守护闭环

<p align="center">
  <img src="./assets/readme/architecture.svg" width="100%" alt="puredge 六层全栈纯净化与 PureEdgeGuard 零常驻自愈守护架构图">
</p>

启用 **`PureEdgeGuard`** 后，脚本注册 Windows 计划任务 `\PureEdge\PureEdgeGuard`（`NT AUTHORITY\SYSTEM` 最高权限、隐藏窗口运行），在 **开机启动 + 用户登录 + 每 15 分钟** 瞬时执行一次漂移自愈：

- **极致性能与空闲零写入**：热路径采用原始 `.lnk` 字节预过滤懒加载 COM、JSON 零解析快速路径与严格 `REG_DWORD` 类型校验，2 用户 / 4 Profile / 20 快捷方式真实规模沙箱下实测空闲巡检平均 **`112–119 ms`（PS 7） / `140–152 ms`（PS 5.1）**，空闲内存 **`0 MB`**，0 漂移时严格 **`0` 次磁盘写入**。
- **不破坏运行中配置**：仅在 `msedge.exe` 未运行时才原子清理 `Preferences`、`Local State` 与 Profile 级广告/优惠券数据库；日志写入 `C:\ProgramData\PureEdge\guard.log`（超过 512 KB 自动轮转）。

---

## 命令行参数与按需保留开关

本地克隆后可直接运行 `.\install.ps1` 或 `.\scripts\puredge.ps1`：

| 参数 | 说明 |
| --- | --- |
| `-Source cdn \| raw` | 远程下载源优先级，默认 `cdn`（jsDelivr），失败自动回退另一源 |
| `-InstallGuard` / `-NoGuard` | 直接安装或跳过安装开机自启守护进程 `\PureEdge\PureEdgeGuard` |
| `-CloseEdge` | 自动关闭运行中的 Edge 及 `platform_experiences_helper.exe` 以完成全量清理 |
| `-AllowlistIds @("id1","id2")` | 额外追加受保护扩展 ID（脚本已自动识别全部新标签页扩展） |
| `-GuardIntervalMinutes 15` | 自定义守护进程定时巡检间隔（分钟，默认 `15`） |
| `-KeepComponentUpdates` | 将 `ComponentUpdatesMode` 设为 `1`（仅允许关键安全组件，保留 Widevine / CRLSet 更新） |
| `-KeepStartupBoost` | 保留启动增强与关窗后后台运行（不禁用 `StartupBoostEnabled` / `BackgroundModeEnabled`，不清理自启键） |
| `-KeepSidebar` | 保留 Edge 侧边栏与 Drop（不清理 `Edge Sidebar` 与 `EdgeHubAppUsage`） |
| `-KeepCopilot` | 保留 Copilot 与本地 AI 模型策略（不清理 `EdgeOptimizationGuideModelsManifest`） |
| `-SkipHosts` / `-SkipShortcuts` | 跳过修改 `hosts` 或跳过为快捷方式写入 `--disable-features` |
| `-Status` / `-Uninstall` | 只读体检当前状态，或一键停止守护并依据 `rollback-state.json` 精准还原全部注册表、`hosts`、快捷方式、计划任务与配置键值 |
| `-NonInteractive` | 静默模式，跳过所有交互确认 |

```powershell
# 手动触发一次漂移检测与修复 / 或前台持续轮询
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Once
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Watch -IntervalSeconds 300
```

---

## 自动化测试与双引擎验证（19/19 通过）

内置零依赖全隔离测试套件 [tests/Run-Tests.ps1](./tests/Run-Tests.ps1)，全程仅操作临时目录与 `HKCU:\Software\PureEdgeTest_*`，**零改动本机真实策略、`hosts`、Edge 数据与进程**，在 PowerShell 7.6 与 Windows PowerShell 5.1 下均 **19/19 全部通过、0 残留、0 非 ASCII 字节**：

- **Suites A–C（A1–A8, B1–B3, C1–C4）**：多 Profile 扩展识别、64+5 策略全量校验、`ExtensionInstallForcelist` 手术剔除、30+ MB 静默脚本与 Profile 广告库清理、9 域名 `hosts` 精准屏蔽、`-Keep*` 热切换、Edge 运行期 + 退出期联动、真实 `-Watch` 3 波攻击中和、0 漂移幂等性、`-Status`、全量精准回滚（含原有策略值、`Allowlist`/`Forcelist`、`ClientState`/`Run` 键、`hosts`、快捷方式原参数与 `Local State`/`Preferences` 键值无损恢复）、`irm | iex` StrictMode 安全/分类错误提示/已加固与已清理状态提示/只读 `hosts` 容错，以及双引擎语法校验。
- **Suites D–G（D1, E1–E2, F1, G1）**：Chrome/Firefox 与诱饵快捷方式/无关策略/核心用户数据 **100% 零误伤**、`REG_SZ` 类型漂移修复、`128 B` vs `129 B` 精确边界、畸形 JSON 容错、512 KB 日志轮转、部分独占锁定目录恢复、**5 轮连续混合复发对抗**，以及 **112–152 ms 空闲 0 写入性能基准**。

```powershell
.\tests\Run-Tests.ps1                                                         # PowerShell 7+
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1     # Windows PowerShell 5.1
```

---

## 备份与回滚

- **自动备份**：每次执行均在 `C:\ProgramData\PureEdge\backups\<时间戳>\` 自动保存原 `HKLM` Edge / EdgeUpdate / `ClientState` / Legacy 策略（`.reg`）、`hosts.bak`、`Preferences.bak` 与 `Local_State.bak`。
- **效果验证**：执行后打开 Edge 访问 `edge://policy` 确认 64 条 Edge 策略生效，访问 `edge://extensions` 确认扩展正常；关闭所有 Edge 窗口后打开任务管理器，确认无 `msedge.exe` 或 `platform_experiences_helper.exe` 残留。
- **一键精准回滚**：puredge 会在首次改动任何注册表项、快捷方式、`hosts`、计划任务或 `Local State`/`Preferences` 键值前记录基线至 `rollback-state.json`（空闲 0 漂移巡检零读写）。运行 `-Uninstall` 会自动停止运行中的守护进程、注销任务并清理空文件夹，按基线精准还原原有策略值与类型、清除 puredge 新增的 `Allowlist`/空键、恢复被清理的 `Forcelist`/`ClientState`/`Run` 键、计划任务、`hosts`、快捷方式原参数以及（Edge 关闭状态下）`Local State`/`Preferences` 键值（不覆盖安装后用户的其他设置），同时完整保留 `backups/` 目录；瞬态下载的组件/遥测缓存目录由 Edge 重开后按需自动重新拉取。

---

## License

本项目基于 [MIT License](./LICENSE) 开源。
