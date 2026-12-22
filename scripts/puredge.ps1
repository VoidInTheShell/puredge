# puredge.ps1
# Core engine for disabling Microsoft Edge cloud-config push mechanisms,
# ad/shopping/JS script injection, post-close background telemetry processes,
# preventing NTP extension auto-disable, and managing the PureEdgeGuard startup daemon.

param(
    [switch]$InstallGuard,
    [switch]$NoGuard,
    [switch]$CloseEdge,
    [switch]$KeepComponentUpdates,
    [switch]$KeepStartupBoost,
    [switch]$KeepSidebar,
    [switch]$KeepCopilot,
    [switch]$SkipHosts,
    [switch]$SkipShortcuts,
    [string[]]$AllowlistIds = @(),
    [int]$GuardIntervalMinutes = 15,
    [string]$TargetUserProfile = "",
    [switch]$Status,
    [switch]$Uninstall,
    [switch]$NonInteractive,
    [switch]$PauseOnExit,
    [string]$InstallRoot = "C:\ProgramData\PureEdge",
    [string]$HostsPath = "C:\Windows\System32\drivers\etc\hosts",
    [string]$EdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge",
    [string]$EdgeWowForcelistKey = "HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Edge\ExtensionInstallForcelist",
    [string]$EdgeUpdatePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate",
    [string]$EdgeUpdateStateKey = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate",
    [string]$EdgeUpdateState64Key = "HKLM:\SOFTWARE\Microsoft\EdgeUpdate",
    [string[]]$EdgeUpdateClientStateKeys = @(
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientStateMedium",
        "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\ClientState"
    ),
    [string]$LegacyEdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\MicrosoftEdge",
    [string[]]$AutoLaunchRunKeys = @("Auto"),
    [string]$UsersRoot = "C:\Users",
    [string[]]$SystemShortcutRoots = @("C:\Users\Public\Desktop", "C:\ProgramData\Microsoft\Windows\Start Menu"),
    [switch]$SkipFlushDns,
    [switch]$SkipAdminCheck,
    [switch]$SkipScheduledTask,
    [switch]$SkipBackgroundTaskGuard,
    [switch]$SkipProcessKill,
    [ValidateSet("Auto", "Running", "Stopped")]
    [string]$ForceEdgeRunningState = "Auto"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

$DefaultHostsPath = "C:\Windows\System32\drivers\etc\hosts"
$DefaultEdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
$DefaultEdgeWowForcelistKey = "HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Edge\ExtensionInstallForcelist"
$DefaultEdgeUpdatePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate"
$DefaultEdgeUpdateStateKey = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate"
$DefaultEdgeUpdateState64Key = "HKLM:\SOFTWARE\Microsoft\EdgeUpdate"
$DefaultEdgeUpdateClientStateKeys = @(
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState",
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientStateMedium",
    "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\ClientState"
)
$DefaultLegacyEdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\MicrosoftEdge"
$DefaultUsersRoot = "C:\Users"
$DefaultSystemShortcutRoots = @("C:\Users\Public\Desktop", "C:\ProgramData\Microsoft\Windows\Start Menu")

$ConfigPath = Join-Path $InstallRoot "config.json"
$RollbackStatePath = Join-Path $InstallRoot "rollback-state.json"
$GuardDestPath = Join-Path $InstallRoot "puredge-guard.ps1"
$EngineDestPath = Join-Path $InstallRoot "puredge.ps1"
$LogPath = Join-Path $InstallRoot "guard.log"
$TaskFolder = "\PureEdge\"
$TaskName = "PureEdgeGuard"
$HostsMarkerStart = "# >>> puredge cloud-config block >>>"
$HostsMarkerEnd = "# <<< puredge cloud-config block <<<"

$PureEdgeDisableFeatureTokens = @(
    "msPreventTabUpdateNTPHijack",
    "msPreventStartupNTPHijack",
    "msMicrosoftEdgeEADPDataComponent",
    "msExtensionRegistryHashCheck",
    "msRevokeExtensions",
    "msExtensionRevocationViaOmaha"
)

$BlockedDomains = @(
    "config.edge.skype.com",
    "edgeassetservice.azureedge.net",
    "browser.events.data.microsoft.com",
    "functional.events.data.microsoft.com",
    "self.events.data.microsoft.com",
    "ris.api.iris.microsoft.com",
    "arc.msn.com",
    "ntp.msn.com",
    "shopping.microsoft.com"
)

$StartupBoostPolicyNames = @(
    "StartupBoostEnabled",
    "BackgroundModeEnabled"
)

$SidebarPolicyNames = @(
    "HubsSidebarEnabled",
    "StandaloneHubsSidebarEnabled",
    "SearchInSidebarEnabled",
    "EdgeOpenInSidebarEnabled",
    "EdgeSidebarCustomizeEnabled",
    "PersonalizeTopSitesInCustomizeSidebarEnabled",
    "EdgeEDropEnabled"
)

$CopilotPolicyNames = @(
    "GenAILocalFoundationalModelSettings",
    "BuiltInAIAPIsEnabled",
    "AIGenThemesEnabled",
    "ComposeInlineEnabled",
    "EdgeHistoryAISearchEnabled",
    "Microsoft365CopilotChatIconEnabled",
    "CopilotPageContext",
    "EdgeEntraCopilotPageContext",
    "CopilotAddressBarSuggestionsEnabled",
    "NewTabPageBingChatEnabled",
    "CopilotNewTabPageEnabled"
)

$AllManagedEdgePolicies = @(
    "ExperimentationAndConfigurationServiceControl",
    "UpdaterExperimentationAndConfigurationServiceControl",
    "ChromeVariations",
    "ComponentUpdatesMode",
    "ComponentUpdatesEnabled",
    "AutoLaunchProtocolsComponentEnabled",
    "EdgeAssetDeliveryServiceEnabled",
    "EdgeManagementEnabled",
    "ExtensionUnpublishedAvailability",
    "ExtensionManifestV2Availability",
    "ExtensionInstallCloudPolicyChecksEnabled",
    "PromotionalTabsEnabled",
    "ShowRecommendationsEnabled",
    "SpotlightExperiencesAndRecommendationsEnabled",
    "DefaultBrowserSettingsCampaignEnabled",
    "EdgeShoppingAssistantEnabled",
    "ShowMicrosoftRewards",
    "NewTabPageContentEnabled",
    "NewTabPageHideDefaultTopSites",
    "NewTabPageAppLauncherEnabled",
    "NewTabPagePrerenderEnabled",
    "AddressBarTrendingSuggestEnabled",
    "ShowAcrobatSubscriptionButton",
    "ShowPDFDefaultRecommendationsEnabled",
    "HideFirstRunExperience",
    "UserFeedbackAllowed",
    "DiagnosticData",
    "MetricsReportingEnabled",
    "PersonalizationReportingEnabled",
    "Edge3PSerpTelemetryEnabled",
    "UrlDiagnosticDataEnabled",
    "VisualSearchEnabled",
    "QuickSearchShowMiniMenu",
    "TextPredictionEnabled",
    "AlternateErrorPagesEnabled",
    "ResolveNavigationErrorsUseWebService",
    "SearchbarAllowed",
    "SearchbarIsEnabledOnStartup",
    "ImportOnEachLaunch",
    "AutoImportAtFirstRun",
    "SmartScreenPuaEnabled",
    "ScarewareBlockerProtectionEnabled",
    "TyposquattingCheckerEnabled",
    "CommandLineFlagSecurityWarningsEnabled"
) + $StartupBoostPolicyNames + $SidebarPolicyNames + $CopilotPolicyNames

$AllManagedEdgeUpdatePolicies = @(
    "UpdaterExperimentationAndConfigurationServiceControl",
    "CreateDesktopShortcutDefault",
    "CreateDesktopShortcut{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
)

if (-not $TargetUserProfile) {
    $TargetUserProfile = $env:USERPROFILE
}

# Validate CLI parameter combinations
if ($InstallGuard -and $NoGuard) {
    Write-Output "[ERROR] Conflicting parameters: -InstallGuard and -NoGuard cannot be used together."
    Write-Output "[HINT]  Use -InstallGuard to install the startup daemon, or -NoGuard to run once without it."
    exit 2
}
if ($Status -and $Uninstall) {
    Write-Output "[ERROR] Conflicting parameters: -Status and -Uninstall cannot be used together."
    Write-Output "[HINT]  Run -Status for a read-only check, or -Uninstall to remove puredge."
    exit 2
}
if (($GuardIntervalMinutes -lt 1) -or ($GuardIntervalMinutes -gt 1440)) {
    Write-Output "[ERROR] Invalid parameter: -GuardIntervalMinutes must be between 1 and 1440 (got $GuardIntervalMinutes)."
    exit 2
}

# Normalize comma-separated AllowlistIds if forwarded via Start-Process
$NormalizedAllowIds = @()
foreach ($item in $AllowlistIds) {
    if (-not $item) { continue }
    foreach ($part in ($item -split ",")) {
        $trimmed = $part.Trim()
        if (-not $trimmed) { continue }
        if ($trimmed -match "^[a-p]{32}$") {
            $NormalizedAllowIds += $trimmed
        } else {
            Write-Output "[WARN]  Ignored invalid extension ID '$trimmed' (expected 32 lowercase letters a-p)."
        }
    }
}

function Test-IsAdministrator {
    if ($SkipAdminCheck) {
        return $true
    }
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function ConvertTo-RegExePath {
    param([string]$PsRegPath)
    if (-not $PsRegPath) { return "" }
    $out = $PsRegPath -replace "^HKLM:\\", "HKLM\"
    $out = $out -replace "^HKCU:\\", "HKCU\"
    return $out
}

function Get-DetectedNtpExtensionIds {
    param([string]$UserProfilePath)
    $found = @()
    $userData = Join-Path $UserProfilePath "AppData\Local\Microsoft\Edge\User Data"
    if (-not (Test-Path $userData)) {
        return $found
    }

    $profileDirs = @(Get-ChildItem -Path $userData -Directory -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -eq "Default") -or ($_.Name -like "Profile *")
    })
    foreach ($pDir in $profileDirs) {
        # Check Preferences -> extensions.chrome_url_overrides.newtab and blocked_low_trust_policy_installs
        $prefsPath = Join-Path $pDir.FullName "Preferences"
        if (Test-Path $prefsPath) {
            try {
                $pRaw = Get-Content -Path $prefsPath -Raw -Encoding UTF8
                if ($pRaw) {
                    $pJson = $pRaw | ConvertFrom-Json
                    if ($pJson -and ($pJson -is [PSCustomObject]) -and ($pJson.PSObject.Properties["extensions"]) -and ($pJson.extensions -is [PSCustomObject])) {
                        if (($pJson.extensions.PSObject.Properties["chrome_url_overrides"]) -and ($null -ne $pJson.extensions.chrome_url_overrides) -and ($pJson.extensions.chrome_url_overrides.PSObject.Properties["newtab"])) {
                            foreach ($entry in $pJson.extensions.chrome_url_overrides.newtab) {
                                if (($entry -is [PSCustomObject]) -and ($entry.PSObject.Properties["entry"]) -and ($entry.entry -match "chrome-extension://([a-p]{32})/")) {
                                    $found += $Matches[1]
                                } elseif (($entry -is [string]) -and ($entry -match "chrome-extension://([a-p]{32})/")) {
                                    $found += $Matches[1]
                                }
                            }
                        }
                        if (($pJson.extensions.PSObject.Properties["blocked_low_trust_policy_installs"]) -and ($null -ne $pJson.extensions.blocked_low_trust_policy_installs)) {
                            $blt = $pJson.extensions.blocked_low_trust_policy_installs
                            if (($blt -is [System.Collections.IEnumerable]) -and (-not ($blt -is [string]))) {
                                foreach ($item in $blt) {
                                    if (([string]$item) -match "^[a-p]{32}$") {
                                        $found += [string]$item
                                    }
                                }
                            } else {
                                foreach ($prop in $blt.PSObject.Properties) {
                                    if ($prop.Name -match "^[a-p]{32}$") {
                                        $found += $prop.Name
                                    }
                                }
                            }
                        }
                    }
                }
            }
            catch {
                # Ignore malformed JSON
            }
        }

        # Check Secure Preferences -> extensions.settings (read-only) for chrome_url_overrides.newtab
        $spPath = Join-Path $pDir.FullName "Secure Preferences"
        if (Test-Path $spPath) {
            try {
                $spRaw = Get-Content -Path $spPath -Raw -Encoding UTF8
                if ($spRaw) {
                    $spJson = $spRaw | ConvertFrom-Json
                    if ($spJson -and ($spJson -is [PSCustomObject]) -and ($spJson.PSObject.Properties["extensions"]) -and ($spJson.extensions -is [PSCustomObject]) -and ($spJson.extensions.PSObject.Properties["settings"]) -and ($spJson.extensions.settings -is [PSCustomObject])) {
                        foreach ($prop in $spJson.extensions.settings.PSObject.Properties) {
                            $extInfo = $prop.Value
                            if (($extInfo -is [PSCustomObject]) -and ($extInfo.PSObject.Properties["manifest"]) -and ($null -ne $extInfo.manifest) -and ($extInfo.manifest.PSObject.Properties["chrome_url_overrides"])) {
                                $ov = $extInfo.manifest.chrome_url_overrides
                                if ($ov -and ($ov.PSObject.Properties["newtab"])) {
                                    if ($prop.Name -match "^[a-p]{32}$") {
                                        $found += $prop.Name
                                    }
                                }
                            }
                        }
                    }
                }
            }
            catch {
                # Ignore read error
            }
        }
    }

    return @($found | Select-Object -Unique)
}

function Show-PureEdgeStatus {
    Write-Output "================ puredge status ================"

    $savedCfg = $null
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $rawCfg = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($rawCfg) { $savedCfg = $rawCfg | ConvertFrom-Json }
        }
        catch {
            $savedCfg = $null
        }
    }
    $cfgKeepStartup = ($null -ne $savedCfg) -and ($savedCfg.PSObject.Properties["KeepStartupBoost"]) -and ([bool]$savedCfg.KeepStartupBoost)
    $cfgKeepSidebar = ($null -ne $savedCfg) -and ($savedCfg.PSObject.Properties["KeepSidebar"]) -and ([bool]$savedCfg.KeepSidebar)
    $cfgKeepCopilot = ($null -ne $savedCfg) -and ($savedCfg.PSObject.Properties["KeepCopilot"]) -and ([bool]$savedCfg.KeepCopilot)
    $cfgSkipHosts = ($null -ne $savedCfg) -and ($savedCfg.PSObject.Properties["SkipHosts"]) -and ([bool]$savedCfg.SkipHosts)

    $expectedPolicyCount = $AllManagedEdgePolicies.Count
    if ($cfgKeepStartup) { $expectedPolicyCount -= $StartupBoostPolicyNames.Count }
    if ($cfgKeepSidebar) { $expectedPolicyCount -= $SidebarPolicyNames.Count }
    if ($cfgKeepCopilot) { $expectedPolicyCount -= $CopilotPolicyNames.Count }

    $presentCount = 0
    $activeCacheCount = 0
    $blockedHostsCount = 0
    $openHostsCount = 0
    $taskInstalled = $false

    $keyPolicies = @(
        "ExperimentationAndConfigurationServiceControl",
        "UpdaterExperimentationAndConfigurationServiceControl",
        "ChromeVariations",
        "ComponentUpdatesMode",
        "EdgeAssetDeliveryServiceEnabled",
        "EdgeManagementEnabled",
        "ExtensionManifestV2Availability",
        "EdgeShoppingAssistantEnabled",
        "ShowMicrosoftRewards",
        "NewTabPageContentEnabled",
        "ImportOnEachLaunch",
        "StartupBoostEnabled",
        "BackgroundModeEnabled",
        "SearchbarAllowed",
        "HubsSidebarEnabled",
        "GenAILocalFoundationalModelSettings",
        "Microsoft365CopilotChatIconEnabled"
    )
    Write-Output ""
    Write-Output "[1] Registry Policies ($EdgePolicyKey):"
    if (Test-Path $EdgePolicyKey) {
        $props = Get-ItemProperty -Path $EdgePolicyKey -ErrorAction SilentlyContinue
        foreach ($mp in $AllManagedEdgePolicies) {
            if ($props -and ($props.PSObject.Properties[$mp])) {
                $presentCount++
            }
        }
        Write-Output ("    Managed Edge policies active: {0}/{1}" -f $presentCount, $AllManagedEdgePolicies.Count)
        foreach ($kp in $keyPolicies) {
            if ($props -and ($props.PSObject.Properties[$kp])) {
                Write-Output ("    [OK]   {0} = {1}" -f $kp, $props.$kp)
            } else {
                Write-Output ("    [MISS] {0}" -f $kp)
            }
        }
    } else {
        Write-Output "    [MISS] Policy key not configured."
    }

    if (Test-Path $EdgeUpdatePolicyKey) {
        $euProps = Get-ItemProperty -Path $EdgeUpdatePolicyKey -ErrorAction SilentlyContinue
        $euEcs = if ($euProps -and ($euProps.PSObject.Properties["UpdaterExperimentationAndConfigurationServiceControl"])) { $euProps.UpdaterExperimentationAndConfigurationServiceControl } else { "MISS" }
        $euShortcut = if ($euProps -and ($euProps.PSObject.Properties["CreateDesktopShortcutDefault"])) { $euProps.CreateDesktopShortcutDefault } else { "MISS" }
        Write-Output ("    EdgeUpdate policies: ECS={0}, CreateDesktopShortcutDefault={1}" -f $euEcs, $euShortcut)
    }

    $flNormal = Test-Path (Join-Path $EdgePolicyKey "ExtensionInstallForcelist")
    $flWow = if ($EdgeWowForcelistKey) { Test-Path $EdgeWowForcelistKey } else { $false }
    Write-Output ("    Forcelist conflict check: Normal={0}, WOW6432={1}" -f $flNormal, $flWow)

    $allowKey = Join-Path $EdgePolicyKey "ExtensionInstallAllowlist"
    if (Test-Path $allowKey) {
        $allowProps = Get-ItemProperty -Path $allowKey -ErrorAction SilentlyContinue
        $ids = @()
        if ($allowProps) {
            foreach ($p in $allowProps.PSObject.Properties) {
                if ($p.Name -notlike "PS*") { $ids += [string]$p.Value }
            }
        }
        Write-Output ("    ExtensionInstallAllowlist: " + ($ids -join ", "))
    }

    Write-Output ""
    Write-Output "[2] Local Cloud-Config, Ad/JS Script & Metrics Caches ($TargetUserProfile):"
    $ud = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data"
    foreach ($sf in @("VariationsSeedV2", "VariationsRuntimeSeedV2", "VariationsSafeSeedV2", "Variations")) {
        $fp = Join-Path $ud $sf
        if (-not (Test-Path $fp)) {
            Write-Output "    [CLEAN]   $sf"
        } else {
            $item = Get-Item $fp -ErrorAction SilentlyContinue
            $len = if ($item) { $item.Length } else { 0 }
            if ($len -le 128) {
                Write-Output "    [CLEAN]   $sf (empty stub, $len B)"
            } else {
                $activeCacheCount++
                Write-Output "    [ACTIVE]  $sf ($len B payload)"
            }
        }
    }
    $statusDirs = @(
        "EADPData Component",
        "Domain Actions",
        "EdgeArbitration",
        "Edge Signal Triggers",
        "Edge3pSerp",
        "Edge Shopping",
        "Edge Wallet",
        "Edge Entity Extraction",
        "Edge Sidebar",
        "Edge Notifications",
        "Nurturing",
        "PlatformExperiencesHelper",
        "EdgeOptimizationGuideModelsManifest",
        "BrowserMetrics"
    )
    foreach ($cd in $statusDirs) {
        $dp = Join-Path $ud $cd
        if (-not (Test-Path $dp)) {
            Write-Output "    [CLEAN]   $cd"
        } else {
            $fCount = @(Get-ChildItem -Path $dp -File -Recurse -ErrorAction SilentlyContinue).Count
            if ($fCount -eq 0) {
                Write-Output "    [CLEAN]   $cd (empty dir)"
            } else {
                $activeCacheCount++
                Write-Output "    [ACTIVE]  $cd ($fCount payload file(s))"
            }
        }
    }
    $defProf = Join-Path $ud "Default"
    if (Test-Path $defProf) {
        foreach ($pd in @("AdPlatform", "Asset Store", "EdgeCoupons", "Nurturing", "EntityExtraction")) {
            $pdp = Join-Path $defProf $pd
            if (Test-Path $pdp) {
                $pfCount = @(Get-ChildItem -Path $pdp -File -Recurse -ErrorAction SilentlyContinue).Count
                if ($pfCount -gt 0) {
                    $activeCacheCount++
                    Write-Output "    [ACTIVE]  Default\$pd ($pfCount file(s))"
                }
            }
        }
    }

    Write-Output ""
    Write-Output "[3] Hosts Block:"
    if (Test-Path $HostsPath) {
        $hContent = Get-Content -Path $HostsPath -Raw -Encoding UTF8
        if (-not $hContent) { $hContent = "" }
        foreach ($dom in $BlockedDomains) {
            $blocked = $hContent -match [regex]::Escape($dom)
            if ($blocked) { $blockedHostsCount++ } else { $openHostsCount++ }
            $tag = if ($blocked) { "[BLOCKED]" } else { "[OPEN]   " }
            Write-Output "    $tag $dom"
        }
        $storeBlocked = $hContent -match "(?m)^\s*0\.0\.0\.0\s+edge\.microsoft\.com\s*$"
        $storeTag = if ($storeBlocked) { "[WARN]   " } else { "[OK]     " }
        Write-Output "    $storeTag edge.microsoft.com (Add-ons Store kept open)"
    }

    Write-Output ""
    Write-Output "[4] Post-Close Stealth Persistence & Background Processes:"
    $autoLaunchHits = @()
    $runPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    if (($AutoLaunchRunKeys.Count -gt 0) -and ($AutoLaunchRunKeys[0] -ne "Auto")) {
        $runPath = $AutoLaunchRunKeys[0]
    }
    if (Test-Path $runPath) {
        $rProps = Get-ItemProperty -Path $runPath -ErrorAction SilentlyContinue
        if ($rProps) {
            foreach ($rp in $rProps.PSObject.Properties) {
                if ($rp.Name -like "MicrosoftEdgeAutoLaunch_*") {
                    $autoLaunchHits += $rp.Name
                }
            }
        }
    }
    if ($autoLaunchHits.Count -eq 0) {
        Write-Output "    [CLEAN]   MicrosoftEdgeAutoLaunch Run key"
    } else {
        Write-Output ("    [ACTIVE]  MicrosoftEdgeAutoLaunch Run key: " + ($autoLaunchHits -join ", "))
    }

    if (-not $SkipProcessKill) {
        $pehNow = @(Get-Process -Name "platform_experiences_helper" -ErrorAction SilentlyContinue)
        if ($pehNow.Count -eq 0) {
            Write-Output "    [CLEAN]   platform_experiences_helper.exe (not running)"
        } else {
            Write-Output "    [ACTIVE]  platform_experiences_helper.exe ($($pehNow.Count) process(es))"
        }
    }

    Write-Output ""
    Write-Output "[5] Startup Guard Daemon (\PureEdge\PureEdgeGuard):"
    if ($SkipScheduledTask) {
        Write-Output "    [SKIPPED]"
    } else {
        try {
            $task = Get-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -ErrorAction SilentlyContinue
            if ($task) {
                $taskInstalled = $true
                $tInfo = Get-ScheduledTaskInfo -TaskPath $TaskFolder -TaskName $TaskName -ErrorAction SilentlyContinue
                Write-Output ("    [INSTALLED] State={0}, LastRun={1}, LastResult={2}" -f $task.State, $tInfo.LastRunTime, $tInfo.LastTaskResult)
            } else {
                Write-Output "    [NOT INSTALLED]"
            }
        }
        catch {
            Write-Output "    [UNKNOWN] Run as Administrator to query SYSTEM scheduled task."
        }
    }

    if (Test-Path $LogPath) {
        Write-Output "    Recent guard log ($LogPath):"
        Get-Content -Path $LogPath -Tail 5 -ErrorAction SilentlyContinue | ForEach-Object {
            Write-Output "      $_"
        }
    }

    Write-Output ""
    $statusIssues = @()
    if ($presentCount -lt $expectedPolicyCount) {
        $statusIssues += ("policies {0}/{1}" -f $presentCount, $expectedPolicyCount)
    }
    if ($activeCacheCount -gt 0) {
        $statusIssues += ("$activeCacheCount active cloud/ad cache(s)")
    }
    if ((-not $cfgSkipHosts) -and ($openHostsCount -gt 0)) {
        $statusIssues += ("$openHostsCount unblocked domain(s) in hosts")
    }
    if ((-not $cfgKeepStartup) -and ($autoLaunchHits.Count -gt 0)) {
        $statusIssues += ("$($autoLaunchHits.Count) stealth AutoLaunch entry(ies)")
    }

    if (($presentCount -eq 0) -and ($blockedHostsCount -eq 0) -and (-not $taskInstalled) -and (-not (Test-Path -LiteralPath $ConfigPath))) {
        Write-Output "[SUMMARY] NOT INSTALLED / DEFAULT (no active puredge protections detected)."
    } elseif ($statusIssues.Count -eq 0) {
        Write-Output "[SUMMARY] ALREADY HARDENED / FULLY PROTECTED (all active protections in place)."
    } else {
        Write-Output ("[SUMMARY] PARTIALLY HARDENED (" + ($statusIssues -join "; ") + "). Re-run puredge to repair.")
    }
    Write-Output "================================================"
}

function Install-GuardTask {
    param([int]$IntervalMinutes)

    if ($SkipScheduledTask) {
        Write-Output "[INFO] Scheduled Task installation skipped by override."
        return
    }

    $shellExe = "powershell.exe"
    if (Get-Command "pwsh.exe" -ErrorAction SilentlyContinue) {
        $shellExe = (Get-Command "pwsh.exe").Source
    }

    $actionArgs = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$GuardDestPath`" -Once -ConfigPath `"$ConfigPath`""
    $action = New-ScheduledTaskAction -Execute $shellExe -Argument $actionArgs

    $trigStartup = New-ScheduledTaskTrigger -AtStartup
    $trigLogon = New-ScheduledTaskTrigger -AtLogOn
    $startTime = (Get-Date).AddMinutes(1)
    $trigRepeat = New-ScheduledTaskTrigger -Once -At $startTime -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)

    $principal = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -Hidden `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    try {
        Unregister-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

        Register-ScheduledTask `
            -TaskPath $TaskFolder `
            -TaskName $TaskName `
            -Action $action `
            -Trigger @($trigStartup, $trigLogon, $trigRepeat) `
            -Principal $principal `
            -Settings $settings `
            -Description "PureEdge Guard Daemon: prevents Microsoft Edge from restoring cloud-config, ad/script components, and stealth background tasks." `
            -Force -ErrorAction Stop | Out-Null

        Write-Output "[OK] Installed startup Guard Daemon: $TaskFolder$TaskName (AtStartup + AtLogOn + every ${IntervalMinutes}m, SYSTEM, Hidden)"
        return $true
    }
    catch {
        Write-Output "[ERROR] Failed to register Scheduled Task $TaskFolder${TaskName}: $($_.Exception.Message)"
        Write-Output "[HINT]  Ensure the Windows Task Scheduler service ('Schedule') is running and PowerShell is elevated as Administrator."
        return $false
    }
}

function Write-TextFileAtomic {
    param(
        [string]$Path,
        [string]$Content
    )
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $tmpPath = "$Path.puredge.tmp"
    try {
        [System.IO.File]::WriteAllText($tmpPath, $Content, $utf8NoBom)
        Move-Item -Path $tmpPath -Destination $Path -Force -ErrorAction Stop
    }
    catch {
        if ([System.IO.File]::Exists($tmpPath)) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
        [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
    }
}

function ConvertTo-CaseInsensitiveMap {
    param($InputObj)
    $map = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -eq $InputObj) {
        return $map
    }
    if ($InputObj -is [System.Collections.IDictionary]) {
        foreach ($k in $InputObj.Keys) {
            $map[[string]$k] = $InputObj[$k]
        }
        return $map
    }
    if ($InputObj -is [PSCustomObject]) {
        foreach ($p in $InputObj.PSObject.Properties) {
            $map[[string]$p.Name] = $p.Value
        }
    }
    return $map
}

function Read-RollbackStateFile {
    param([string]$StatePath)
    if ((-not $StatePath) -or (-not [System.IO.File]::Exists($StatePath))) {
        return $null
    }
    try {
        $rawText = [System.IO.File]::ReadAllText($StatePath, [System.Text.Encoding]::UTF8)
        if (-not $rawText) { return $null }
        $raw = $rawText | ConvertFrom-Json
        if ((-not $raw) -or (-not ($raw -is [PSCustomObject]))) { return $null }

        $state = @{
            Version        = 1
            CreatedKeys    = @()
            RegistryValues = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
            DisabledTasks  = @()
            Shortcuts      = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
            Hosts          = $null
            JsonRemovals   = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
        }
        if (($raw.PSObject.Properties["CreatedKeys"]) -and ($null -ne $raw.CreatedKeys)) {
            $state.CreatedKeys = @($raw.CreatedKeys | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
        if (($raw.PSObject.Properties["RegistryValues"]) -and ($null -ne $raw.RegistryValues)) {
            $state.RegistryValues = ConvertTo-CaseInsensitiveMap -InputObj $raw.RegistryValues
        }
        if (($raw.PSObject.Properties["DisabledTasks"]) -and ($null -ne $raw.DisabledTasks)) {
            $state.DisabledTasks = @($raw.DisabledTasks)
        }
        if (($raw.PSObject.Properties["Shortcuts"]) -and ($null -ne $raw.Shortcuts)) {
            $state.Shortcuts = ConvertTo-CaseInsensitiveMap -InputObj $raw.Shortcuts
        }
        if (($raw.PSObject.Properties["Hosts"]) -and ($null -ne $raw.Hosts)) {
            $state.Hosts = $raw.Hosts
        }
        if (($raw.PSObject.Properties["JsonRemovals"]) -and ($null -ne $raw.JsonRemovals)) {
            $outer = ConvertTo-CaseInsensitiveMap -InputObj $raw.JsonRemovals
            $normOuter = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($fp in $outer.Keys) {
                $normOuter[$fp] = ConvertTo-CaseInsensitiveMap -InputObj $outer[$fp]
            }
            $state.JsonRemovals = $normOuter
        }
        return $state
    }
    catch {
        return $null
    }
}

function Save-RollbackStateFile {
    param(
        [string]$StatePath,
        [hashtable]$State
    )
    if ((-not $StatePath) -or (-not $State)) { return }
    try {
        $payload = [ordered]@{
            Version        = 1
            CreatedKeys    = @($State.CreatedKeys)
            RegistryValues = $State.RegistryValues
            DisabledTasks  = @($State.DisabledTasks)
            Shortcuts      = $State.Shortcuts
            Hosts          = $State.Hosts
            JsonRemovals   = $State.JsonRemovals
        }
        $jsonText = $payload | ConvertTo-Json -Depth 100
        Write-TextFileAtomic -Path $StatePath -Content $jsonText
    }
    catch {
        # Best effort save
    }
}

function Get-EntryField {
    param(
        $Obj,
        [string]$FieldName,
        $Default = $null
    )
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($FieldName)) { return $Obj[$FieldName] }
        return $Default
    }
    if ($Obj.PSObject.Properties[$FieldName]) {
        return $Obj.$FieldName
    }
    return $Default
}

function Restore-RegistryValueEntry {
    param($Entry)
    if ($null -eq $Entry) { return $false }
    $keyPath = [string](Get-EntryField -Obj $Entry -FieldName "KeyPath" -Default "")
    $valName = [string](Get-EntryField -Obj $Entry -FieldName "Name" -Default "")
    $existed = [bool](Get-EntryField -Obj $Entry -FieldName "Existed" -Default $false)
    if (-not $keyPath) { return $false }

    try {
        if ($existed) {
            if (-not (Test-Path -LiteralPath $keyPath)) {
                New-Item -Path $keyPath -Force | Out-Null
            }
            $kind = [string](Get-EntryField -Obj $Entry -FieldName "Kind" -Default "String")
            $rawVal = Get-EntryField -Obj $Entry -FieldName "Value" -Default ""
            $typedVal = $rawVal
            if ($kind -eq "Binary") {
                if ($rawVal) {
                    $typedVal = [Convert]::FromBase64String([string]$rawVal)
                } else {
                    $typedVal = [byte[]]@()
                }
            } elseif ($kind -eq "MultiString") {
                $typedVal = [string[]]@($rawVal | ForEach-Object { [string]$_ })
            } elseif ($kind -eq "DWord") {
                $typedVal = [int]$rawVal
            } elseif ($kind -eq "QWord") {
                $typedVal = [long]$rawVal
            } else {
                $typedVal = [string]$rawVal
            }
            New-ItemProperty -LiteralPath $keyPath -Name $valName -Value $typedVal -PropertyType $kind -Force | Out-Null
            return $true
        } else {
            if (Test-Path -LiteralPath $keyPath) {
                Remove-ItemProperty -LiteralPath $keyPath -Name $valName -ErrorAction SilentlyContinue
            }
            return $true
        }
    }
    catch {
        return $false
    }
}

function Remove-EmptyRegistryKey {
    param([string]$KeyPath)
    if ((-not $KeyPath) -or (-not (Test-Path -LiteralPath $KeyPath))) {
        return $false
    }
    $rk = $null
    try {
        $rk = Get-Item -LiteralPath $KeyPath -ErrorAction SilentlyContinue
        if (-not $rk) { return $false }
        $subCount = $rk.SubKeyCount
        $valCount = $rk.ValueCount
        $rk.Close()
        $rk = $null
        if (($subCount -eq 0) -and ($valCount -eq 0)) {
            Remove-Item -LiteralPath $KeyPath -Force -ErrorAction SilentlyContinue
            return $true
        }
    }
    catch {
        # Ignore
    }
    finally {
        if ($rk) {
            try { $rk.Close() } catch {}
        }
    }
    return $false
}

function Remove-PureEdgeDisableFeatureTokens {
    param([string]$Arguments)
    if (-not $Arguments) { return "" }
    $tokenSet = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($tk in $PureEdgeDisableFeatureTokens) {
        $tokenSet[$tk] = $true
    }
    $result = [regex]::Replace($Arguments, '--disable-features=(\S+)', {
        param($m)
        $rawList = $m.Groups[1].Value
        $kept = @()
        foreach ($part in ($rawList -split ",")) {
            $t = $part.Trim()
            if ($t -and (-not $tokenSet.ContainsKey($t))) {
                $kept += $t
            }
        }
        if ($kept.Count -gt 0) {
            return ("--disable-features=" + ($kept -join ","))
        }
        return ""
    })
    return ($result -replace "\s{2,}", " ").Trim()
}

function Stop-RunningGuardWatchProcesses {
    if ($SkipProcessKill) { return 0 }
    $stopped = 0
    try {
        $procs = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue)
        foreach ($p in $procs) {
            if ((-not $p) -or ($p.ProcessId -eq $PID)) { continue }
            $cmd = if ($p.CommandLine) { [string]$p.CommandLine } else { "" }
            if (-not $cmd) { continue }
            if ($cmd.IndexOf("puredge-guard.ps1", [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $matchesInstall = (
                ($cmd.IndexOf($GuardDestPath, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                ($cmd.IndexOf($ConfigPath, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                (($InstallRoot -eq "C:\ProgramData\PureEdge") -and ($cmd -match "(?i)-Watch\b"))
            )
            if ($matchesInstall) {
                try {
                    Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
                    $stopped++
                    Write-Output "[OK] Stopped running PureEdgeGuard process (PID $($p.ProcessId))."
                }
                catch {
                    Write-Output "[WARN] Could not stop running PureEdgeGuard process (PID $($p.ProcessId)): $($_.Exception.Message)"
                }
            }
        }
    }
    catch {
        # Ignore CIM errors in restricted environments
    }
    return $stopped
}

function Invoke-PureEdgeUninstall {
    if (-not (Test-IsAdministrator)) {
        Write-Output "[ERROR] Uninstall requires Administrator privileges."
        Write-Output "[HINT]  Re-run in an elevated PowerShell window or via install.ps1 -Uninstall."
        exit 1
    }

    Write-Output "[INFO] Uninstalling puredge..."
    $revertedCount = 0
    $warnCount = 0

    # 0. Stop any running PureEdgeGuard -Watch processes first so they cannot re-apply changes
    $revertedCount += (Stop-RunningGuardWatchProcesses)

    $rollbackFilePresent = [System.IO.File]::Exists($RollbackStatePath)
    $rollbackState = Read-RollbackStateFile -StatePath $RollbackStatePath
    if ($rollbackFilePresent -and ($null -eq $rollbackState)) {
        Write-Output "[WARN] rollback-state.json at '$RollbackStatePath' is corrupted or unreadable; falling back to standard cleanup."
        $warnCount++
    }

    $existingConfig = $null
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $cfgRaw = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($cfgRaw) {
                $existingConfig = $cfgRaw | ConvertFrom-Json
            }
        }
        catch {
            Write-Output "[WARN] config.json at '$ConfigPath' is malformed; proceeding with default uninstall targets."
            $warnCount++
            $existingConfig = $null
        }
    }

    # 1. Remove Scheduled Task, empty \PureEdge folder, and restore disabled Edge tasks
    if (-not $SkipScheduledTask) {
        $task = Get-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task) {
            try {
                Unregister-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -Confirm:$false -ErrorAction Stop
                $revertedCount++
                Write-Output "[OK] Removed Scheduled Task: $TaskFolder$TaskName"
            }
            catch {
                $warnCount++
                Write-Output "[WARN] Failed to remove Scheduled Task $TaskFolder${TaskName}: $($_.Exception.Message)"
            }
        }
        try {
            $ts = New-Object -ComObject Schedule.Service
            $ts.Connect()
            $rootFolder = $ts.GetFolder("\")
            $peFolder = $ts.GetFolder("\PureEdge")
            if (($peFolder.GetTasks(1).Count -eq 0) -and ($peFolder.GetFolders(0).Count -eq 0)) {
                $rootFolder.DeleteFolder("PureEdge", 0)
                $revertedCount++
                Write-Output "[OK] Removed empty Scheduled Task folder: $TaskFolder"
            }
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($peFolder)
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($rootFolder)
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ts)
        }
        catch {
            # Folder already absent or not empty
        }

        try {
            if ($null -ne $rollbackState) {
                foreach ($dt in $rollbackState.DisabledTasks) {
                    $dtPath = [string](Get-EntryField -Obj $dt -FieldName "TaskPath" -Default "")
                    $dtName = [string](Get-EntryField -Obj $dt -FieldName "TaskName" -Default "")
                    if ($dtName) {
                        $tObj = Get-ScheduledTask -TaskPath $dtPath -TaskName $dtName -ErrorAction SilentlyContinue
                        if ($tObj -and ($tObj.State -eq "Disabled")) {
                            Enable-ScheduledTask -TaskPath $dtPath -TaskName $dtName -ErrorAction SilentlyContinue | Out-Null
                            $revertedCount++
                            Write-Output "[OK] Re-enabled Scheduled Task: $dtPath$dtName"
                        }
                    }
                }
            } else {
                $allTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
                foreach ($pt in $allTasks) {
                    if ((-not $pt) -or ($pt.State -ne "Disabled")) { continue }
                    $isStealth = ($pt.TaskName -like "*PlatformExperiencesHelper*")
                    if ((-not $isStealth) -and $pt.Actions) {
                        foreach ($act in $pt.Actions) {
                            if (($act.PSObject.Properties["Execute"]) -and $act.Execute -and ([string]$act.Execute -like "*platform_experiences_helper.exe*")) {
                                $isStealth = $true
                                break
                            }
                        }
                    }
                    if ($isStealth) {
                        Enable-ScheduledTask -TaskPath $pt.TaskPath -TaskName $pt.TaskName -ErrorAction SilentlyContinue | Out-Null
                        $revertedCount++
                    }
                }
            }
        }
        catch {
            $warnCount++
            Write-Output "[WARN] Could not query/restore Scheduled Tasks: $($_.Exception.Message)"
        }
    }

    # 2. Restore exact pre-puredge registry state (policies, Allowlist, Forcelist, ClientState usagestats, ECS cache, Run keys)
    $restoredRegMap = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $rollbackState) {
        $restoredCount = 0
        foreach ($entryKey in $rollbackState.RegistryValues.Keys) {
            $entry = $rollbackState.RegistryValues[$entryKey]
            $ekPath = ([string](Get-EntryField -Obj $entry -FieldName "KeyPath" -Default "")).TrimEnd("\")
            $ekName = [string](Get-EntryField -Obj $entry -FieldName "Name" -Default "")
            if (Restore-RegistryValueEntry -Entry $entry) {
                $restoredCount++
                $revertedCount++
            } else {
                $warnCount++
                Write-Output "[WARN] Failed to restore registry value '$ekName' at '$ekPath' (check permissions or registry protection)."
            }
            if ($ekPath) {
                $restoredRegMap["$ekPath||$ekName"] = $true
            }
        }
        if ($restoredCount -gt 0) {
            Write-Output "[OK] Restored $restoredCount tracked registry value(s) to pre-puredge state."
        }
    }

    # Fallback removal for any managed policies not tracked in rollback-state.json
    # (Skip opt-out categories that were explicitly kept in config.json so user policies in those categories are preserved)
    $skipStartupFallback = ($null -ne $existingConfig) -and ($existingConfig.PSObject.Properties["KeepStartupBoost"]) -and ([bool]$existingConfig.KeepStartupBoost)
    $skipSidebarFallback = ($null -ne $existingConfig) -and ($existingConfig.PSObject.Properties["KeepSidebar"]) -and ([bool]$existingConfig.KeepSidebar)
    $skipCopilotFallback = ($null -ne $existingConfig) -and ($existingConfig.PSObject.Properties["KeepCopilot"]) -and ([bool]$existingConfig.KeepCopilot)

    $normEdgeKey = $EdgePolicyKey.TrimEnd("\")
    if (Test-Path $EdgePolicyKey) {
        $edgePropsNow = Get-ItemProperty -Path $EdgePolicyKey -ErrorAction SilentlyContinue
        $removedFallback = 0
        foreach ($pn in $AllManagedEdgePolicies) {
            if ($skipStartupFallback -and ($StartupBoostPolicyNames -contains $pn)) { continue }
            if ($skipSidebarFallback -and ($SidebarPolicyNames -contains $pn)) { continue }
            if ($skipCopilotFallback -and ($CopilotPolicyNames -contains $pn)) { continue }
            if ((-not $restoredRegMap.ContainsKey("$normEdgeKey||$pn")) -and $edgePropsNow -and ($edgePropsNow.PSObject.Properties[$pn])) {
                Remove-ItemProperty -Path $EdgePolicyKey -Name $pn -ErrorAction SilentlyContinue
                $removedFallback++
                $revertedCount++
            }
        }
        if ($removedFallback -gt 0) {
            Write-Output "[OK] Cleaned $removedFallback unmanaged puredge policy value(s) from $EdgePolicyKey"
        }
    }

    if (($null -eq $rollbackState) -and $existingConfig -and ($existingConfig.PSObject.Properties["AllowlistIds"]) -and ($null -ne $existingConfig.AllowlistIds)) {
        $allowKey = Join-Path $EdgePolicyKey "ExtensionInstallAllowlist"
        if (Test-Path $allowKey) {
            $cfgAllowIds = @($existingConfig.AllowlistIds | ForEach-Object { [string]$_ })
            $allowProps = Get-ItemProperty -Path $allowKey -ErrorAction SilentlyContinue
            if ($allowProps) {
                foreach ($ap in $allowProps.PSObject.Properties) {
                    if ($ap.Name -like "PS*") { continue }
                    if ($cfgAllowIds -contains [string]$ap.Value) {
                        Remove-ItemProperty -Path $allowKey -Name $ap.Name -ErrorAction SilentlyContinue
                        $revertedCount++
                    }
                }
            }
        }
    }

    $normEdgeUpdateKey = $EdgeUpdatePolicyKey.TrimEnd("\")
    if (Test-Path $EdgeUpdatePolicyKey) {
        $euPropsNow = Get-ItemProperty -Path $EdgeUpdatePolicyKey -ErrorAction SilentlyContinue
        $removedEuFallback = 0
        foreach ($eup in $AllManagedEdgeUpdatePolicies) {
            if ((-not $restoredRegMap.ContainsKey("$normEdgeUpdateKey||$eup")) -and $euPropsNow -and ($euPropsNow.PSObject.Properties[$eup])) {
                Remove-ItemProperty -Path $EdgeUpdatePolicyKey -Name $eup -ErrorAction SilentlyContinue
                $removedEuFallback++
                $revertedCount++
            }
        }
        if ($removedEuFallback -gt 0) {
            Write-Output "[OK] Cleaned $removedEuFallback puredge policy value(s) from $EdgeUpdatePolicyKey"
        }
    }

    if ($LegacyEdgePolicyKey -and (-not $skipStartupFallback)) {
        $legacyMain = (Join-Path $LegacyEdgePolicyKey "Main").TrimEnd("\")
        if ((Test-Path $legacyMain) -and (-not $restoredRegMap.ContainsKey("$legacyMain||AllowPrelaunch"))) {
            $lmProps = Get-ItemProperty -Path $legacyMain -ErrorAction SilentlyContinue
            if ($lmProps -and ($lmProps.PSObject.Properties["AllowPrelaunch"])) {
                Remove-ItemProperty -Path $legacyMain -Name "AllowPrelaunch" -ErrorAction SilentlyContinue
                $revertedCount++
            }
        }
        $legacyTab = (Join-Path $LegacyEdgePolicyKey "TabPreloader").TrimEnd("\")
        if ((Test-Path $legacyTab) -and (-not $restoredRegMap.ContainsKey("$legacyTab||AllowTabPreloading"))) {
            $ltProps = Get-ItemProperty -Path $legacyTab -ErrorAction SilentlyContinue
            if ($ltProps -and ($ltProps.PSObject.Properties["AllowTabPreloading"])) {
                Remove-ItemProperty -Path $legacyTab -Name "AllowTabPreloading" -ErrorAction SilentlyContinue
                $revertedCount++
            }
        }
    }

    # Remove empty registry keys created by puredge (deepest first, only when 0 values and 0 subkeys)
    $candidateEmptyKeys = @()
    if (($null -ne $rollbackState) -and ($rollbackState.CreatedKeys.Count -gt 0)) {
        $candidateEmptyKeys += @($rollbackState.CreatedKeys)
    }
    $candidateEmptyKeys += @(
        (Join-Path $EdgePolicyKey "ExtensionInstallAllowlist"),
        $EdgePolicyKey,
        $EdgeUpdatePolicyKey
    )
    if ($LegacyEdgePolicyKey) {
        $candidateEmptyKeys += @(
            (Join-Path $LegacyEdgePolicyKey "Main"),
            (Join-Path $LegacyEdgePolicyKey "TabPreloader"),
            $LegacyEdgePolicyKey
        )
    }
    $uniqueEmptyKeys = @($candidateEmptyKeys | Where-Object { $_ } | Select-Object -Unique | Sort-Object { $_.Length } -Descending)
    foreach ($ek in $uniqueEmptyKeys) {
        if (Remove-EmptyRegistryKey -KeyPath $ek) {
            $revertedCount++
        }
    }

    # 3. Clean hosts entries added by puredge (preserving any pre-existing user entries outside the marker block)
    if (Test-Path $HostsPath) {
        try {
            $hostsRaw = [System.IO.File]::ReadAllText($HostsPath, [System.Text.Encoding]::UTF8)
            $hasMarker = ($hostsRaw -and ($hostsRaw.IndexOf($HostsMarkerStart, [System.StringComparison]::Ordinal) -ge 0))
            $hostsMeta = if ($null -ne $rollbackState) { $rollbackState.Hosts } else { $null }
            $hostsExistedBefore = if ($null -ne $hostsMeta) { [bool](Get-EntryField -Obj $hostsMeta -FieldName "Existed" -Default $true) } else { $true }
            $addedLeadingBlank = if ($null -ne $hostsMeta) { [bool](Get-EntryField -Obj $hostsMeta -FieldName "AddedLeadingBlankLine" -Default $false) } else { $false }

            $lines = @()
            if ($hostsRaw) {
                $lines = @($hostsRaw -split "\r?\n")
                if (($lines.Count -gt 0) -and ($lines[$lines.Count - 1] -eq "")) {
                    if ($lines.Count -eq 1) {
                        $lines = @()
                    } else {
                        $lines = @($lines[0..($lines.Count - 2)])
                    }
                }
            }

            $filtered = @()
            $hostsChanged = $false
            if ($hasMarker -or ($null -ne $hostsMeta)) {
                $inBlock = $false
                $removedMarkerIdx = -1
                foreach ($line in $lines) {
                    if ($null -eq $line) { continue }
                    $trimmedLine = $line.Trim()
                    if ($trimmedLine -eq $HostsMarkerStart) {
                        $inBlock = $true
                        $hostsChanged = $true
                        if ($removedMarkerIdx -lt 0) {
                            $removedMarkerIdx = $filtered.Count
                        }
                        continue
                    }
                    if ($trimmedLine -eq $HostsMarkerEnd) { $inBlock = $false; $hostsChanged = $true; continue }
                    if ($inBlock) { $hostsChanged = $true; continue }
                    $filtered += $line
                }
                if (($removedMarkerIdx -gt 0) -and ($filtered[$removedMarkerIdx - 1].Trim() -eq "")) {
                    $shouldTrimBlank = $addedLeadingBlank -or ($removedMarkerIdx -eq $filtered.Count)
                    if ($shouldTrimBlank) {
                        $trimmedList = @()
                        for ($idx = 0; $idx -lt $filtered.Count; $idx++) {
                            if ($idx -ne ($removedMarkerIdx - 1)) {
                                $trimmedList += $filtered[$idx]
                            }
                        }
                        $filtered = $trimmedList
                    }
                }
            } else {
                # Legacy pre-marker fallback
                $legacyLineSet = @("# Edge Cloud Config Block")
                foreach ($dom in $BlockedDomains) {
                    $legacyLineSet += "0.0.0.0 $dom"
                }
                foreach ($line in $lines) {
                    if ($null -eq $line) { continue }
                    if ($legacyLineSet -contains $line.Trim()) {
                        $hostsChanged = $true
                        continue
                    }
                    $filtered += $line
                }
            }

            $nonEmptyRemaining = @($filtered | Where-Object { $_.Trim() -ne "" })
            if ((-not $hostsExistedBefore) -and ($nonEmptyRemaining.Count -eq 0)) {
                $attrs = [System.IO.File]::GetAttributes($HostsPath)
                if (($attrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    [System.IO.File]::SetAttributes($HostsPath, ($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
                }
                Remove-Item -LiteralPath $HostsPath -Force -ErrorAction Stop
                $revertedCount++
                Write-Output "[OK] Removed puredge-created hosts file."
            } elseif ($hostsChanged) {
                $attrs = [System.IO.File]::GetAttributes($HostsPath)
                if (($attrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    [System.IO.File]::SetAttributes($HostsPath, ($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
                }
                [System.IO.File]::WriteAllLines($HostsPath, [string[]]$filtered, (New-Object System.Text.UTF8Encoding($false)))
                if (-not $SkipFlushDns) {
                    & ipconfig.exe /flushdns 2>$null | Out-Null
                }
                $revertedCount++
                Write-Output "[OK] Removed puredge entries from hosts."
            }
        }
        catch {
            $warnCount++
            if ($_.Exception -is [System.UnauthorizedAccessException]) {
                Write-Output "[WARN] Cannot clean hosts file ($HostsPath): Access Denied (often caused by antivirus hosts protection)."
            } elseif ($_.Exception -is [System.IO.IOException]) {
                Write-Output "[WARN] Cannot clean hosts file ($HostsPath): File is locked by another process ($($_.Exception.Message))."
            } else {
                Write-Output "[WARN] Failed cleaning hosts file ($HostsPath): $($_.Exception.Message)"
            }
        }
    }

    # 4. Restore Edge shortcuts (exact original arguments for tracked shortcuts, token-only strip fallback)
    $restoredShortcuts = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    $wsh = $null
    $wshFailed = $false
    try {
        if (($null -ne $rollbackState) -and ($rollbackState.Shortcuts.Count -gt 0)) {
            foreach ($scKey in $rollbackState.Shortcuts.Keys) {
                $scEntry = $rollbackState.Shortcuts[$scKey]
                $scPath = [string](Get-EntryField -Obj $scEntry -FieldName "Path" -Default $scKey)
                $origArgs = [string](Get-EntryField -Obj $scEntry -FieldName "OriginalArguments" -Default "")
                if ((-not $scPath) -or (-not [System.IO.File]::Exists($scPath))) { continue }
                $fullScPath = [System.IO.Path]::GetFullPath($scPath)
                try {
                    if ($null -eq $wsh) {
                        try {
                            $wsh = New-Object -ComObject WScript.Shell
                        }
                        catch {
                            $wshFailed = $true
                            $warnCount++
                            Write-Output "[WARN] WScript.Shell COM unavailable; skipped shortcut restoration ($($_.Exception.Message))."
                            break
                        }
                    }
                    $sc = $wsh.CreateShortcut($fullScPath)
                    if ($sc.TargetPath -and ($sc.TargetPath -like "*\msedge.exe")) {
                        if ([string]$sc.Arguments -ne $origArgs) {
                            $sc.Arguments = $origArgs
                            $sc.Save()
                            $revertedCount++
                            Write-Output "[OK] Restored shortcut: $fullScPath"
                        }
                        $restoredShortcuts[$fullScPath] = $true
                    }
                }
                catch {
                    $warnCount++
                    Write-Output "[WARN] Failed to restore shortcut $fullScPath : $($_.Exception.Message)"
                }
            }
        }

        if (-not $wshFailed) {
            $shortcutDirs = @()
            if ($SystemShortcutRoots -and ($SystemShortcutRoots.Count -gt 0)) {
                $shortcutDirs += $SystemShortcutRoots
            }
            if ($UsersRoot -and (Test-Path $UsersRoot)) {
                $userDirs = @(Get-ChildItem -Path $UsersRoot -Directory -ErrorAction SilentlyContinue)
                foreach ($uDir in $userDirs) {
                    $shortcutDirs += (Join-Path $uDir.FullName "Desktop")
                    $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Windows\Start Menu")
                    $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar")
                }
            }
            foreach ($dir in $shortcutDirs) {
                if ((-not $dir) -or (-not [System.IO.Directory]::Exists($dir))) { continue }
                $lnks = @(Get-ChildItem -Path $dir -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue)
                foreach ($lnk in $lnks) {
                    $fullLnkPath = [System.IO.Path]::GetFullPath($lnk.FullName)
                    if ($restoredShortcuts.ContainsKey($fullLnkPath)) { continue }
                    try {
                        if ($lnk.Length -le 0) { continue }
                        if ($lnk.Length -le 262144) {
                            $bytes = [System.IO.File]::ReadAllBytes($fullLnkPath)
                            $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
                            $hasFlag = ($ascii.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                            if ((-not $hasFlag) -and ($bytes.Length -ge 2)) {
                                $evenLen = $bytes.Length - ($bytes.Length % 2)
                                $u0 = [System.Text.Encoding]::Unicode.GetString($bytes, 0, $evenLen)
                                $hasFlag = ($u0.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                                if ((-not $hasFlag) -and ($bytes.Length -ge 3)) {
                                    $oddLen = ($bytes.Length - 1) - (($bytes.Length - 1) % 2)
                                    $u1 = [System.Text.Encoding]::Unicode.GetString($bytes, 1, $oddLen)
                                    $hasFlag = ($u1.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
                                }
                            }
                            if (-not $hasFlag) { continue }
                        }
                        if ($null -eq $wsh) {
                            try {
                                $wsh = New-Object -ComObject WScript.Shell
                            }
                            catch {
                                $wshFailed = $true
                                $warnCount++
                                Write-Output "[WARN] WScript.Shell COM unavailable; skipped shortcut restoration ($($_.Exception.Message))."
                                break
                            }
                        }
                        $sc = $wsh.CreateShortcut($fullLnkPath)
                        if ($sc.TargetPath -and ($sc.TargetPath -like "*\msedge.exe") -and $sc.Arguments -and ($sc.Arguments -like "*msPreventTabUpdateNTPHijack*")) {
                            $sc.Arguments = Remove-PureEdgeDisableFeatureTokens -Arguments ([string]$sc.Arguments)
                            $sc.Save()
                            $revertedCount++
                            Write-Output "[OK] Restored shortcut: $fullLnkPath"
                        }
                    }
                    catch {
                        $warnCount++
                        Write-Output "[WARN] Failed to restore shortcut $fullLnkPath : $($_.Exception.Message)"
                    }
                }
                if ($wshFailed) { break }
            }
        }
    }
    finally {
        if ($null -ne $wsh) {
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wsh)
        }
    }

    # 5. Surgically restore removed keys in Local State & Preferences (when Edge is stopped)
    if (($null -ne $rollbackState) -and ($rollbackState.JsonRemovals.Count -gt 0)) {
        $edgeRunning = $false
        if ($ForceEdgeRunningState -eq "Running") {
            $edgeRunning = $true
        } elseif ($ForceEdgeRunningState -eq "Stopped") {
            $edgeRunning = $false
        } else {
            $edgeProcsNow = @(Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
            $edgeRunning = ($edgeProcsNow.Count -gt 0)
            if ($edgeRunning -and (-not $SkipProcessKill)) {
                $closeNow = [bool]$CloseEdge
                if ((-not $closeNow) -and (-not $NonInteractive)) {
                    $ansClose = Read-Host "Microsoft Edge is running ($($edgeProcsNow.Count) processes). Close Edge now to restore cleaned Preferences/Local State keys? [Y/n]"
                    if ((-not $ansClose) -or ($ansClose -match "^[Yy]")) {
                        $closeNow = $true
                    }
                }
                if ($closeNow) {
                    Stop-Process -Name "msedge" -Force -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 2
                    $edgeRunning = [bool](Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
                }
            }
        }

        if (-not $edgeRunning) {
            $restoredJsonFiles = 0
            foreach ($filePath in $rollbackState.JsonRemovals.Keys) {
                if (-not [System.IO.File]::Exists($filePath)) { continue }
                try {
                    $rawJson = [System.IO.File]::ReadAllText($filePath, [System.Text.Encoding]::UTF8)
                    if (-not $rawJson) { continue }
                    $docObj = $rawJson | ConvertFrom-Json
                    if ((-not $docObj) -or (-not ($docObj -is [PSCustomObject]))) { continue }
                    $fileModified = $false
                    $keyMap = $rollbackState.JsonRemovals[$filePath]
                    foreach ($entryId in $keyMap.Keys) {
                        $jEntry = $keyMap[$entryId]
                        $section = [string](Get-EntryField -Obj $jEntry -FieldName "Section" -Default "")
                        $keyName = [string](Get-EntryField -Obj $jEntry -FieldName "Key" -Default "")
                        $valJson = [string](Get-EntryField -Obj $jEntry -FieldName "ValueJson" -Default "")
                        if ((-not $keyName) -or (-not $valJson)) { continue }
                        $wrapper = $valJson | ConvertFrom-Json
                        $restoredVal = $wrapper.v
                        if (-not $section) {
                            if (-not ($docObj.PSObject.Properties[$keyName])) {
                                $docObj | Add-Member -NotePropertyName $keyName -NotePropertyValue $restoredVal -Force
                                $fileModified = $true
                            }
                        } else {
                            if (-not ($docObj.PSObject.Properties[$section])) {
                                $docObj | Add-Member -NotePropertyName $section -NotePropertyValue ([PSCustomObject]@{}) -Force
                            }
                            $secObj = $docObj.$section
                            if (($secObj -is [PSCustomObject]) -and (-not ($secObj.PSObject.Properties[$keyName]))) {
                                $secObj | Add-Member -NotePropertyName $keyName -NotePropertyValue $restoredVal -Force
                                $fileModified = $true
                            }
                        }
                    }
                    if ($fileModified) {
                        $outJson = $docObj | ConvertTo-Json -Depth 100 -Compress
                        if ($outJson -and ($outJson.Length -ge 2)) {
                            Write-TextFileAtomic -Path $filePath -Content $outJson
                            $restoredJsonFiles++
                            $revertedCount++
                        }
                    }
                }
                catch {
                    $warnCount++
                    Write-Output "[WARN] Skipped restoring JSON keys in '$filePath' (file may be malformed or locked): $($_.Exception.Message)"
                }
            }
            if ($restoredJsonFiles -gt 0) {
                Write-Output "[OK] Restored cleaned JSON keys in $restoredJsonFiles Edge configuration file(s)."
            }
        } else {
            $warnCount++
            Write-Output "[WARN] Edge is currently running; skipped restoring Local State/Preferences keys (re-run with -Uninstall -CloseEdge or let Edge regenerate them on next launch)."
        }
    }

    # 6. Remove installed runtime files (keep backups directory if present)
    foreach ($f in @($ConfigPath, $RollbackStatePath, $GuardDestPath, $EngineDestPath, $LogPath, "$LogPath.old")) {
        if (Test-Path $f) {
            try {
                Remove-Item -Path $f -Force -ErrorAction Stop
                $revertedCount++
            }
            catch {
                $warnCount++
                Write-Output "[WARN] Could not remove runtime file '$f': $($_.Exception.Message)"
            }
        }
    }

    if (($revertedCount -eq 0) -and ($warnCount -eq 0)) {
        Write-Output "[INFO] Already clean / not installed: no active puredge policies, guard tasks, hosts rules, shortcuts, or runtime files were found."
    } elseif ($warnCount -gt 0) {
        Write-Output "[WARN] Uninstall completed with $warnCount warning(s) ($revertedCount item(s) reverted). Review the warnings above."
    } else {
        Write-Output "[OK] Uninstall completed ($revertedCount item(s) reverted). Reopen Edge to restore default behavior (transient component caches will re-fetch automatically if needed)."
    }
    if ($PauseOnExit -and (-not $NonInteractive)) {
        Read-Host "Press Enter to exit" | Out-Null
    }
}

# ---------------------------------------------------------------------------
# Main dispatch
# ---------------------------------------------------------------------------
if ($Status) {
    Show-PureEdgeStatus
    exit 0
}

if ($Uninstall) {
    Invoke-PureEdgeUninstall
    exit 0
}

if (-not (Test-IsAdministrator)) {
    Write-Output "[ERROR] Administrator privileges are required to modify Edge policies, hosts, and system tasks."
    Write-Output "[HINT]  Re-run in an elevated PowerShell window or use install.ps1 (which prompts for UAC elevation automatically)."
    exit 1
}

# Locate sibling guard script safely under StrictMode
$ThisScriptPath = ""
try {
    if ((Test-Path variable:PSCommandPath) -and $PSCommandPath) {
        $ThisScriptPath = [string]$PSCommandPath
    } elseif ($MyInvocation -and $MyInvocation.MyCommand) {
        $pathProp = $MyInvocation.MyCommand.PSObject.Properties["Path"]
        if ($pathProp -and $pathProp.Value) {
            $ThisScriptPath = [string]$pathProp.Value
        }
    }
}
catch {
    $ThisScriptPath = ""
}
if (-not $ThisScriptPath) {
    Write-Output "[ERROR] scripts/puredge.ps1 cannot run directly via Invoke-Expression without sibling script files."
    Write-Output "[HINT]  Run via install.ps1 (irm .../install.ps1 | iex) or execute scripts/puredge.ps1 from a local checkout."
    exit 1
}
$ThisScriptDir = Split-Path -Parent $ThisScriptPath
$SourceGuardPath = Join-Path $ThisScriptDir "puredge-guard.ps1"
if (-not (Test-Path $SourceGuardPath)) {
    Write-Output "[ERROR] Missing sibling script: $SourceGuardPath"
    Write-Output "[HINT]  Ensure both scripts/puredge.ps1 and scripts/puredge-guard.ps1 are present, or run via install.ps1."
    exit 1
}

# 1. Create backup before modifying anything
$BackupDir = Join-Path $InstallRoot ("backups\" + (Get-Date -Format "yyyyMMdd_HHmmss"))
try {
    New-Item -ItemType Directory -Path $BackupDir -Force -ErrorAction Stop | Out-Null
}
catch {
    Write-Output "[ERROR] Unable to create backup directory '$BackupDir': $($_.Exception.Message)"
    Write-Output "[HINT]  Check permissions on '$InstallRoot' or antivirus folder protection."
    exit 1
}
Write-Output "[INFO] Backup directory: $BackupDir"

$backupCount = 0
$backupExports = @(
    @{ PsPath = $EdgePolicyKey; File = "HKLM_Policies_Edge.reg" },
    @{ PsPath = $(if ($EdgeWowForcelistKey) { Split-Path -Parent $EdgeWowForcelistKey } else { "" }); File = "HKLM_WOW6432_Policies_Edge.reg" },
    @{ PsPath = $EdgeUpdatePolicyKey; File = "HKLM_Policies_EdgeUpdate.reg" },
    @{ PsPath = $LegacyEdgePolicyKey; File = "HKLM_Policies_MicrosoftEdge.reg" }
)
foreach ($bx in $backupExports) {
    if ($bx.PsPath -and (Test-Path $bx.PsPath)) {
        $regExeKey = ConvertTo-RegExePath -PsRegPath $bx.PsPath
        if ($regExeKey) {
            & reg.exe export $regExeKey (Join-Path $BackupDir $bx.File) /y 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $backupCount++
            } else {
                Write-Output "[WARN] Failed to export registry backup for $($bx.PsPath) (reg.exe exit code $LASTEXITCODE)."
            }
        }
    }
}
$csBackupIdx = 0
foreach ($csKey in $EdgeUpdateClientStateKeys) {
    if ($csKey -and (Test-Path $csKey)) {
        $regCsPath = ConvertTo-RegExePath -PsRegPath $csKey
        if ($regCsPath) {
            $csBackupIdx++
            & reg.exe export $regCsPath (Join-Path $BackupDir ("EdgeUpdate_ClientState_$csBackupIdx.reg")) /y 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $backupCount++
            } else {
                Write-Output "[WARN] Failed to export ClientState backup for $csKey (reg.exe exit code $LASTEXITCODE)."
            }
        }
    }
}
if (Test-Path $HostsPath) {
    try {
        Copy-Item -Path $HostsPath -Destination (Join-Path $BackupDir "hosts.bak") -Force -ErrorAction Stop
        $backupCount++
    }
    catch {
        Write-Output "[WARN] Failed to back up hosts file ($HostsPath): $($_.Exception.Message)"
    }
}
$PrefsBackupSrc = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data\Default\Preferences"
if (Test-Path $PrefsBackupSrc) {
    try {
        Copy-Item -Path $PrefsBackupSrc -Destination (Join-Path $BackupDir "Preferences.bak") -Force -ErrorAction Stop
        $backupCount++
    }
    catch {
        Write-Output "[WARN] Failed to back up Preferences ($PrefsBackupSrc): $($_.Exception.Message)"
    }
}
$LocalStateBackupSrc = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data\Local State"
if (Test-Path $LocalStateBackupSrc) {
    try {
        Copy-Item -Path $LocalStateBackupSrc -Destination (Join-Path $BackupDir "Local_State.bak") -Force -ErrorAction Stop
        $backupCount++
    }
    catch {
        Write-Output "[WARN] Failed to back up Local State ($LocalStateBackupSrc): $($_.Exception.Message)"
    }
}
Write-Output "[OK] Backups saved ($backupCount item(s))."

# 2. Auto-detect installed NTP extensions across profiles + merge user-provided AllowlistIds
$EdgeUserDataCheck = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data"
if (-not (Test-Path $EdgeUserDataCheck)) {
    Write-Output "[INFO] Microsoft Edge User Data directory not found for $TargetUserProfile (Edge may not have been launched yet); system-wide policies will still be applied."
}
$DetectedIds = Get-DetectedNtpExtensionIds -UserProfilePath $TargetUserProfile
$CombinedIds = @()
if ($DetectedIds) { $CombinedIds += @($DetectedIds) }
if ($NormalizedAllowIds -and ($NormalizedAllowIds.Count -gt 0)) { $CombinedIds += @($NormalizedAllowIds) }
$AllAllowIds = @($CombinedIds | Where-Object { $_ } | Select-Object -Unique)
if ($AllAllowIds.Count -gt 0) {
    Write-Output ("[INFO] Protected NTP extension ID(s): " + ($AllAllowIds -join ", "))
} else {
    Write-Output "[INFO] No NTP-overriding extensions detected in Edge profile (policies will still protect future installs)."
}

# 3. Interactive choices (if not specified via flags)
$ShouldCloseEdge = [bool]$CloseEdge
$edgeProcs = @()
if ($ForceEdgeRunningState -eq "Auto") {
    $edgeProcs = @(Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
}
if (($edgeProcs.Count -gt 0) -and (-not $ShouldCloseEdge) -and (-not $NonInteractive)) {
    $procCount = $edgeProcs.Count
    $ans = Read-Host "Microsoft Edge is running ($procCount processes). Close Edge now for full cache/Preferences/Local State cleanup? [Y/n]"
    if ((-not $ans) -or ($ans -match "^[Yy]")) {
        $ShouldCloseEdge = $true
    }
}

$ShouldInstallGuard = $false
if ($InstallGuard) {
    $ShouldInstallGuard = $true
} elseif ($NoGuard) {
    $ShouldInstallGuard = $false
} elseif (-not $NonInteractive) {
    $ansGuard = Read-Host "Install boot-start Guard Daemon (PureEdgeGuard) to prevent Edge from restoring cloud configs and stealth tasks? [Y/n]"
    if ((-not $ansGuard) -or ($ansGuard -match "^[Yy]")) {
        $ShouldInstallGuard = $true
    }
}

if ($ShouldCloseEdge -and ($ForceEdgeRunningState -eq "Auto") -and (-not $SkipProcessKill)) {
    if ($edgeProcs.Count -gt 0) {
        Write-Output "[INFO] Closing running msedge processes..."
        Stop-Process -Name "msedge" -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $remainingEdge = @(Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
        if ($remainingEdge.Count -eq 0) {
            Write-Output "[OK] Edge closed."
        } else {
            Write-Output "[WARN] Microsoft Edge is still running ($($remainingEdge.Count) process(es) could not be closed). Profile/Local State cleanup will be deferred until Edge exits."
        }
    }
    $pehProcs = @(Get-Process -Name "platform_experiences_helper" -ErrorAction SilentlyContinue)
    if ($pehProcs.Count -gt 0) {
        Stop-Process -Name "platform_experiences_helper" -Force -ErrorAction SilentlyContinue
        $remainingPeh = @(Get-Process -Name "platform_experiences_helper" -ErrorAction SilentlyContinue)
        if ($remainingPeh.Count -eq 0) {
            Write-Output "[OK] Stopped platform_experiences_helper.exe."
        } else {
            Write-Output "[WARN] Could not stop platform_experiences_helper.exe ($($remainingPeh.Count) process(es) remaining)."
        }
    }
}

# 4. If user opted to keep StartupBoost / Sidebar / Copilot, restore/remove previously set policies for those categories
$existingRollback = Read-RollbackStateFile -StatePath $RollbackStatePath
$rollbackMutated = $false
$optOutTargets = @()
if ($KeepStartupBoost) {
    foreach ($pn in $StartupBoostPolicyNames) {
        $optOutTargets += @{ KeyPath = $EdgePolicyKey; Name = $pn }
    }
    if ($LegacyEdgePolicyKey) {
        $optOutTargets += @{ KeyPath = (Join-Path $LegacyEdgePolicyKey "Main"); Name = "AllowPrelaunch" }
        $optOutTargets += @{ KeyPath = (Join-Path $LegacyEdgePolicyKey "TabPreloader"); Name = "AllowTabPreloading" }
    }
}
if ($KeepSidebar) {
    foreach ($pn in $SidebarPolicyNames) {
        $optOutTargets += @{ KeyPath = $EdgePolicyKey; Name = $pn }
    }
}
if ($KeepCopilot) {
    foreach ($pn in $CopilotPolicyNames) {
        $optOutTargets += @{ KeyPath = $EdgePolicyKey; Name = $pn }
    }
}
foreach ($target in $optOutTargets) {
    $tk = $target.KeyPath.TrimEnd("\")
    $tn = $target.Name
    $rbKey = "$tk||$tn"
    if (($null -ne $existingRollback) -and $existingRollback.RegistryValues.ContainsKey($rbKey)) {
        Restore-RegistryValueEntry -Entry $existingRollback.RegistryValues[$rbKey] | Out-Null
        $existingRollback.RegistryValues.Remove($rbKey)
        $rollbackMutated = $true
    } elseif (Test-Path $tk) {
        Remove-ItemProperty -Path $tk -Name $tn -ErrorAction SilentlyContinue
    }
}
if ($KeepStartupBoost -and $LegacyEdgePolicyKey) {
    Remove-EmptyRegistryKey -KeyPath (Join-Path $LegacyEdgePolicyKey "Main") | Out-Null
    Remove-EmptyRegistryKey -KeyPath (Join-Path $LegacyEdgePolicyKey "TabPreloader") | Out-Null
    Remove-EmptyRegistryKey -KeyPath $LegacyEdgePolicyKey | Out-Null
}
if ($rollbackMutated -and ($null -ne $existingRollback)) {
    Save-RollbackStateFile -StatePath $RollbackStatePath -State $existingRollback
}

# 5. Stage scripts & write persistent config under InstallRoot
if (-not (Test-Path $InstallRoot)) {
    New-Item -ItemType Directory -Path $InstallRoot -Force | Out-Null
}
if ($SourceGuardPath -ne $GuardDestPath) {
    Copy-Item -Path $SourceGuardPath -Destination $GuardDestPath -Force
}
if ($ThisScriptPath -ne $EngineDestPath) {
    Copy-Item -Path $ThisScriptPath -Destination $EngineDestPath -Force
}

$CompMode = if ($KeepComponentUpdates) { 1 } else { 2 }
$ConfigObj = [ordered]@{
    Version              = "2.0.0"
    InstalledAt          = (Get-Date -Format "o")
    AllowlistIds         = $AllAllowIds
    ComponentUpdatesMode = $CompMode
    KeepStartupBoost     = [bool]$KeepStartupBoost
    KeepSidebar          = [bool]$KeepSidebar
    KeepCopilot          = [bool]$KeepCopilot
    SkipHosts            = [bool]$SkipHosts
    SkipShortcuts        = [bool]$SkipShortcuts
    GuardEnabled         = [bool]$ShouldInstallGuard
    GuardIntervalMinutes = $GuardIntervalMinutes
    LogPath              = $LogPath
    RollbackStatePath    = $RollbackStatePath
}

# Include optional path/state overrides only when customized (preserves clean production config schema)
if ($EdgePolicyKey -ne $DefaultEdgePolicyKey) { $ConfigObj["EdgePolicyKey"] = $EdgePolicyKey }
if ($EdgeWowForcelistKey -ne $DefaultEdgeWowForcelistKey) { $ConfigObj["EdgeWowForcelistKey"] = $EdgeWowForcelistKey }
if ($EdgeUpdatePolicyKey -ne $DefaultEdgeUpdatePolicyKey) { $ConfigObj["EdgeUpdatePolicyKey"] = $EdgeUpdatePolicyKey }
if ($EdgeUpdateStateKey -ne $DefaultEdgeUpdateStateKey) { $ConfigObj["EdgeUpdateStateKey"] = $EdgeUpdateStateKey }
if ($EdgeUpdateState64Key -ne $DefaultEdgeUpdateState64Key) { $ConfigObj["EdgeUpdateState64Key"] = $EdgeUpdateState64Key }
$defaultCsSig = ($DefaultEdgeUpdateClientStateKeys -join "|")
$currentCsSig = (@($EdgeUpdateClientStateKeys) -join "|")
if ($currentCsSig -ne $defaultCsSig) { $ConfigObj["EdgeUpdateClientStateKeys"] = @($EdgeUpdateClientStateKeys) }
if ($LegacyEdgePolicyKey -ne $DefaultLegacyEdgePolicyKey) { $ConfigObj["LegacyEdgePolicyKey"] = $LegacyEdgePolicyKey }
$autoRunSig = (@($AutoLaunchRunKeys) -join "|")
if ($autoRunSig -ne "Auto") { $ConfigObj["AutoLaunchRunKeys"] = @($AutoLaunchRunKeys) }
if ($HostsPath -ne $DefaultHostsPath) { $ConfigObj["HostsPath"] = $HostsPath }
if ($UsersRoot -ne $DefaultUsersRoot) { $ConfigObj["UsersRoot"] = $UsersRoot }
$defaultShortcutSig = ($DefaultSystemShortcutRoots -join "|")
$currentShortcutSig = (@($SystemShortcutRoots) -join "|")
if ($currentShortcutSig -ne $defaultShortcutSig) { $ConfigObj["SystemShortcutRoots"] = @($SystemShortcutRoots) }
if ($SkipFlushDns) { $ConfigObj["SkipFlushDns"] = $true }
if ($SkipBackgroundTaskGuard) { $ConfigObj["SkipBackgroundTaskGuard"] = $true }
if ($SkipProcessKill) { $ConfigObj["SkipProcessKill"] = $true }
if ($ForceEdgeRunningState -ne "Auto") { $ConfigObj["ForceEdgeRunningState"] = $ForceEdgeRunningState }

$ConfigJson = $ConfigObj | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($ConfigPath, $ConfigJson, (New-Object System.Text.UTF8Encoding($false)))
Write-Output "[OK] Saved configuration: $ConfigPath"

# 6. Execute immediate enforcement pass via puredge-guard.ps1 -Once
Write-Output "[INFO] Checking and enforcing Edge policies, caches, stealth auto-launch, hosts & shortcuts..."
& $GuardDestPath -Once -ConfigPath $ConfigPath -EmitSummary

# 7. Install or remove startup Guard Daemon as selected
if ($ShouldInstallGuard) {
    $guardTaskOk = Install-GuardTask -IntervalMinutes $GuardIntervalMinutes
    if (-not $guardTaskOk) {
        Write-Output "[WARN] Edge hardening was applied, but the startup Guard Daemon task could not be registered."
    }
} else {
    if (-not $SkipScheduledTask) {
        $existingTask = Get-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($existingTask) {
            Unregister-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
            Write-Output "[INFO] Guard Daemon skipped (removed previous task)."
        } else {
            Write-Output "[INFO] Guard Daemon skipped as requested."
        }
    } else {
        Write-Output "[INFO] Guard Daemon skipped as requested."
    }
}

Write-Output ""
Show-PureEdgeStatus
Write-Output "[OK] puredge finished! Reopen Microsoft Edge and inspect edge://policy to verify."
if ($PauseOnExit -and (-not $NonInteractive)) {
    Read-Host "Press Enter to exit" | Out-Null
}
exit 0
