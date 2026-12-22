<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="puredge - 彻底斩断 Microsoft Edge 云控配置下发，终结新标签页扩展被出于安全原因自动关闭">
</p>

<p align="center">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-10B981?style=flat-square" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0EA5E9?style=flat-square" alt="Windows 10 and 11">
  <img src="https://img.shields.io/badge/Shell-PowerShell%205.1%20%2F%207+-334155?style=flat-square" alt="PowerShell 5.1 and 7+">
  <img src="https://img.shields.io/badge/Guard-Optional%20Startup%20Daemon-059669?style=flat-square" alt="Optional Startup Guard Daemon">
</p>

**puredge** 是一款面向 Windows 平台的 Microsoft Edge 反云控与扩展保护工具。它通过一键写入 23 条官方 `HKLM` 组策略、自动识别并将第三方新标签页扩展（如 MONKNOW、Infinity、iTab、Tabliss 等）纳入白名单、清空本地已下发的云控载荷、屏蔽纯云控域名及加固启动参数，彻底解决 Edge 隔一段时间就以“出于安全原因”自动关闭新标签页扩展的问题，并可选安装零常驻内存的开机自启守护进程（`PureEdgeGuard`），在 Edge 后续运行或版本更新时持续防止云控配置死灰复燃（同时保留扩展商店与同步正常使用）。

**什么是 Edge 云控机制？** 现代版 Microsoft Edge 并不只依赖主程序版本更新，而是在后台维护了多条独立于用户设置的远程配置下发通道：包括每隔数小时向 `config.edge.skype.com` 拉取实验开关的 **ECS / Variations（`Variations*SeedV2`）**、通过 **Component Updater** 静默推送的加密反劫持名单（`EADPData Component`，内含云端维护的新标签页扩展白名单 `kExtensionNtpAllowedIdList`）与域名干预模块（`Domain Actions` / `EdgeArbitration` / `Edge Signal Triggers`），以及 **Edge Asset Delivery**、**UX Config** 和扩展远程吊销/低信任策略拦截（`LowTrustPolicyInstallBlockManager`）。即便用户手动重新启用扩展或修改设置，只要这些云控通道仍在运行，Edge 便会周期性拉取新策略并再次把扩展关闭。

---

## 一键安装（One-Click Install）

> 运行时自动请求 UAC 管理员权限，支持**交互式选择是否安装开机自启守护进程**，执行前自动备份现有策略、`hosts` 与 `Preferences`。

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
<summary>带参数静默执行 / 查看状态 / 一键卸载示例</summary>

```powershell
# 一键全量执行 + 自动关闭 Edge + 安装开机守护进程（无交互）
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge -NonInteractive

# 仅执行一次清理与策略写入，不安装开机守护进程
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -NoGuard -CloseEdge

# 只读体检：查看策略、云控缓存、hosts 与守护进程状态
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Status

# 一键彻底卸载并恢复默认行为
& ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -Uninstall
```

</details>

---

## 实测效果（Edge 159 真实环境验证）

| 检测项 | 清理前（默认云控状态） | 清理并重启 Edge 后 |
| --- | --- | --- |
| `VariationsSeedV2`（ECS 云控实验） | `15,053 B`（含 `msPreventTabUpdateNTPHijack` 等 85 条实验） | `59 B`（空头占位，0 条云控实验） |
| `VariationsSafeSeedV2` | `15,070 B` | `44 B`（空头占位） |
| `EADPData Component`（加密 NTP 白名单） | `156,884 B`（RSA+AES 加密 `data.txt`） | **已清除且不再重新下载** |
| `Domain Actions` / `EdgeArbitration` / `Edge Signal Triggers` / `Edge3pSerp` | 完整下发配置与 `domain_actions.dll` | **空目录（0 个载荷文件）** |
| `ExtensionInstallForcelist` 策略冲突 | 非域控机器触发 `blocked_low_trust_policy_installs` | **已移除并自动迁移至 `ExtensionInstallAllowlist`** |
| `edge.microsoft.com` 扩展商店 | 正常 | **刻意保留，扩展安装与更新不受影响** |

---

## 为什么 Edge 会反复“出于安全原因”关掉新标签页扩展？

通过直接分析本机 Edge 的 `msedge.dll`、`VariationsSeedV2`、`Preferences` 与注册表，发现主要有 **两套机制** 在联手误杀第三方新标签页扩展（如 MONKNOW、Infinity、iTab、Tabliss、WeTab 等）：

1. **云控反劫持与加密白名单（`ECS` + `EADPData Component` + `entsec_defaults_protection`）**
   - 微软 ECS（`config.edge.skype.com`）针对中国区设备下发 `ExtTabUp` 实验，开启 `msPreventTabUpdateNTPHijack`。
   - 同时通过组件更新静默推送 RSA+AES 加密的 `EADPData Component`，内部包含微软云控的 `kExtensionNtpAllowedIdList`（允许的新标签页扩展白名单）与 `kHijackingBlockList`。
   - 当第三方新标签页扩展不在名单内或触发启动/标签页检测时，`entsec_defaults_protection` 便自动禁用扩展并弹出“出于安全原因已关闭”提示。
2. **非企业设备的策略接管拦截（`LowTrustPolicyInstallBlockManager`）**
   - 如果此前曾通过注册表 `ExtensionInstallForcelist` 强行锁定新标签页扩展，在未加入域控 / MDM 的个人 Windows 电脑（Edge 判定为 `LowTrust` 环境）上，`kBlockPolicyDseNtpOverridesInLowTrust` 会将其标记为 `blocked_low_trust_policy_installs` 并直接拦截。

### 同时封堵的 6 条 Edge 云控下发通道

- **ECS 实验与配置服务**：`config.edge.skype.com/config/v1/Edge/` 及 `EdgeUpdate/`（`Variations*SeedV2`）
- **Component Updater 组件静默下发**：`EADPData Component`、`Domain Actions`、`EdgeArbitration`、`Edge Signal Triggers`、`Edge3pSerp`、`Edge Data Protection Lists`
- **Edge Asset Delivery Service**：`edgeassetservice.azureedge.net` 远程资产与 JS 配置下发
- **UX Config / Service Experimentation**：`edge.microsoft.com/serviceexperimentation/v2,v3/`
- **扩展吊销 / 下架自动禁用 / MV2 停用**：`extensionrevocation/v1`、`extensionpublishinfo/v1/records`、`ExtensionManifestV2Availability`
- **Edge 云管理与 Nurturing 引导弹窗**：`edge.microsoft.com/management/...`、推荐/推广弹窗与遥测

---

## 防护架构与开机自启守护进程

<p align="center">
  <img src="./assets/readme/architecture.svg" width="100%" alt="puredge 五层防护体系与 PureEdgeGuard 开机自启守护进程架构图">
</p>

Edge 主版本升级或 EdgeUpdate 后台任务经常会**重写快捷方式、重新拉取云控组件或还原注册表状态**。安装时可自由选择是否启用 **`PureEdgeGuard`**：

- **零常驻内存**：注册为 Windows 计划任务 `\PureEdge\PureEdgeGuard`（`NT AUTHORITY\SYSTEM` 最高权限、隐藏窗口运行），在 **开机启动（AtStartup）+ 用户登录（AtLogOn）+ 每 15 分钟** 瞬时执行一次（耗时 `< 0.5s`，空闲内存 `0 MB`），无需再次弹窗 UAC。
- **智能漂移检测（Drift Autofix）**：仅在检测到策略篡改、冲突 `Forcelist` 重现、快捷方式被更新覆写、`hosts` 被还原、或出现非空云控载荷（自动忽略 Edge 正常的 `<= 128 B` 空占位文件与空目录）时才写入修复并记录日志到 `C:\ProgramData\PureEdge\guard.log`（自动轮转）。
- **绝不破坏完整性校验**：绝不修改受硬件/HMAC 校验保护的 `Secure Preferences`，且仅在 `msedge.exe` 未运行时才清理 `Preferences` 中的残留云控键，避免触发 Edge 自身的配置篡改重置。

---

## 命令行参数参考

本地克隆后可直接运行 `.\install.ps1` 或 `.\scripts\puredge.ps1`：

| 参数 | 说明 |
| --- | --- |
| `-Source cdn \| raw` | 远程下载源优先级，默认 `cdn`（jsDelivr），失败自动回退另一源 |
| `-InstallGuard` | 直接安装开机自启守护进程 `\PureEdge\PureEdgeGuard` |
| `-NoGuard` | 仅执行一次加固与清理，不安装守护进程 |
| `-CloseEdge` | 自动关闭正在运行的 Edge 以完成全量缓存与 `Preferences` 清理 |
| `-AllowlistIds @("id1","id2")` | 额外追加要保护的扩展 ID（脚本已自动识别本机所有新标签页扩展） |
| `-GuardIntervalMinutes 15` | 自定义守护进程定时巡检间隔（分钟，默认 `15`） |
| `-KeepComponentUpdates` | 将 `ComponentUpdatesMode` 设为 `1`（仅允许关键安全组件，保留 Widevine/CRLSet 更新） |
| `-SkipHosts` | 跳过修改 `C:\Windows\System32\drivers\etc\hosts` |
| `-SkipShortcuts` | 跳过为 Edge 快捷方式添加 `--disable-features=...` 启动参数 |
| `-Status` | 只读检查当前策略、本地云控缓存、`hosts` 与守护进程运行状态 |
| `-Uninstall` | 卸载守护进程、移除组策略、`hosts` 规则与快捷方式参数，恢复默认状态 |
| `-NonInteractive` | 静默模式，跳过所有交互提示 |

### 本地手动运行守护进程（可选）

```powershell
# 单次漂移检测与修复
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Once

# 前台持续轮询模式（默认每 300 秒）
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\PureEdge\puredge-guard.ps1 -Watch -IntervalSeconds 300
```

---

## 自动化测试（Automated Tests）

项目内置零外部依赖的隔离测试套件 [tests/Run-Tests.ps1](./tests/Run-Tests.ps1)，使用临时目录与独立 `HKCU:\Software\PureEdgeTest_*` 注册表分支运行，**不修改本机真实策略、`hosts`、Edge 配置或运行中进程**，并覆盖：

- **Suite A（精确检测与手术式剔除）**：多 Profile 新标签页扩展识别、`ExtensionInstallForcelist` 仅剔除冲突项（保留无关强装项）、空占位（`<=128 B`）与真实云控载荷区分、`Preferences` 精确清理与 `Secure Preferences` SHA256 零改动、`hosts` 保留扩展商店、快捷方式 `<260` 字符与非 Edge 快捷方式零误伤。
- **Suite B（Edge 运行期持续阻断）**：Edge 运行中实时拦截并修复策略回退、云控载荷重生、快捷方式覆写与 `hosts` 还原；Edge 退出后自动清理 `Preferences`；真实拉起 `puredge-guard.ps1 -Watch` 后台进程完成 3 波连续攻击注入与自动拦截验证。
- **Suite C（幂等性、卸载回滚与双引擎语法）**：二次巡检 `0` 漂移、`-Status` / `-Uninstall` 闭环、纯 ASCII 检查与 PowerShell 5.1 / 7+ 语法检查。

```powershell
# PowerShell 7+
.\tests\Run-Tests.ps1

# Windows PowerShell 5.1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

---

## 注意事项与回滚

- **备份路径**：每次运行均会在 `C:\ProgramData\PureEdge\backups\<时间戳>\` 自动导出原 `HKLM` Edge 策略（`.reg`）、`hosts.bak` 与 `Preferences.bak`。
- **关于 DRM / 证书列表组件**：默认 `ComponentUpdatesMode = 2` 会禁止所有后台组件更新（不影响 Edge 主程序安全更新和扩展商店更新）。若观看 Netflix / 流媒体 DRM 提示 Widevine 过旧，可带上 `-KeepComponentUpdates` 参数重跑一次即可改为仅允许关键安全组件更新。
- **关于扩展商店**：脚本**不会**屏蔽 `edge.microsoft.com`，因此 Microsoft Edge Add-ons 商店及扩展自动更新均保持正常。
- **验证方式**：执行完成后打开 Edge，访问 `edge://policy` 确认 23 条策略生效，访问 `edge://extensions` 确认你的新标签页扩展正常运行。

---

## License

本项目基于 [MIT License](./LICENSE) 开源。
