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
$GuardDestPath = Join-Path $InstallRoot "puredge-guard.ps1"
$EngineDestPath = Join-Path $InstallRoot "puredge.ps1"
$LogPath = Join-Path $InstallRoot "guard.log"
$TaskFolder = "\PureEdge\"
$TaskName = "PureEdgeGuard"
$HostsMarkerStart = "# >>> puredge cloud-config block >>>"
$HostsMarkerEnd = "# <<< puredge cloud-config block <<<"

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

# Normalize comma-separated AllowlistIds if forwarded via Start-Process
$NormalizedAllowIds = @()
foreach ($item in $AllowlistIds) {
    if (-not $item) { continue }
    foreach ($part in ($item -split ",")) {
        $trimmed = $part.Trim()
        if ($trimmed -match "^[a-p]{32}$") {
            $NormalizedAllowIds += $trimmed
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
        $presentCount = 0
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

    Unregister-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    Register-ScheduledTask `
        -TaskPath $TaskFolder `
        -TaskName $TaskName `
        -Action $action `
        -Trigger @($trigStartup, $trigLogon, $trigRepeat) `
        -Principal $principal `
        -Settings $settings `
        -Description "PureEdge Guard Daemon: prevents Microsoft Edge from restoring cloud-config, ad/script components, and stealth background tasks." `
        -Force | Out-Null

    Write-Output "[OK] Installed startup Guard Daemon: $TaskFolder$TaskName (AtStartup + AtLogOn + every ${IntervalMinutes}m, SYSTEM, Hidden)"
}

function Invoke-PureEdgeUninstall {
    if (-not (Test-IsAdministrator)) {
        Write-Output "[!] Uninstall requires Administrator privileges."
        exit 1
    }

    Write-Output "[INFO] Uninstalling puredge..."

    # 1. Remove Scheduled Task and re-enable any PlatformExperiencesHelper tasks if disabled
    if (-not $SkipScheduledTask) {
        $task = Get-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task) {
            Unregister-ScheduledTask -TaskPath $TaskFolder -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
            Write-Output "[OK] Removed Scheduled Task: $TaskFolder$TaskName"
        }
        try {
            $pehTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
                ($_.TaskName -like "*PlatformExperiencesHelper*") -and ($_.State -eq "Disabled")
            })
            foreach ($pt in $pehTasks) {
                Enable-ScheduledTask -TaskPath $pt.TaskPath -TaskName $pt.TaskName -ErrorAction SilentlyContinue | Out-Null
            }
        }
        catch {
            # Ignore
        }
    }

    # 2. Remove all puredge Registry policies
    if (Test-Path $EdgePolicyKey) {
        foreach ($pn in $AllManagedEdgePolicies) {
            Remove-ItemProperty -Path $EdgePolicyKey -Name $pn -ErrorAction SilentlyContinue
        }
        Write-Output "[OK] Removed puredge policies from $EdgePolicyKey"
    }

    if (Test-Path $EdgeUpdatePolicyKey) {
        foreach ($eup in $AllManagedEdgeUpdatePolicies) {
            Remove-ItemProperty -Path $EdgeUpdatePolicyKey -Name $eup -ErrorAction SilentlyContinue
        }
        Write-Output "[OK] Removed puredge policies from $EdgeUpdatePolicyKey"
    }

    if ($LegacyEdgePolicyKey) {
        $legacyMain = Join-Path $LegacyEdgePolicyKey "Main"
        if (Test-Path $legacyMain) {
            Remove-ItemProperty -Path $legacyMain -Name "AllowPrelaunch" -ErrorAction SilentlyContinue
        }
        $legacyTab = Join-Path $LegacyEdgePolicyKey "TabPreloader"
        if (Test-Path $legacyTab) {
            Remove-ItemProperty -Path $legacyTab -Name "AllowTabPreloading" -ErrorAction SilentlyContinue
        }
        Write-Output "[OK] Removed legacy prelaunch policies from $LegacyEdgePolicyKey"
    }

    # 3. Clean hosts entries added by puredge
    if (Test-Path $HostsPath) {
        $legacyLineSet = @("# Edge Cloud Config Block")
        foreach ($dom in $BlockedDomains) {
            $legacyLineSet += "0.0.0.0 $dom"
        }

        $lines = @(Get-Content -Path $HostsPath -Encoding UTF8)
        $filtered = @()
        $inBlock = $false
        foreach ($line in $lines) {
            if ($null -eq $line) { continue }
            $trimmedLine = $line.Trim()
            if ($trimmedLine -eq $HostsMarkerStart) { $inBlock = $true; continue }
            if ($trimmedLine -eq $HostsMarkerEnd) { $inBlock = $false; continue }
            if ($inBlock) { continue }
            if ($legacyLineSet -contains $trimmedLine) {
                continue
            }
            $filtered += $line
        }
        [System.IO.File]::WriteAllLines($HostsPath, [string[]]$filtered, (New-Object System.Text.UTF8Encoding($false)))
        if (-not $SkipFlushDns) {
            & ipconfig.exe /flushdns 2>$null | Out-Null
        }
        Write-Output "[OK] Removed puredge entries from hosts."
    }

    # 4. Strip --disable-features from Edge shortcuts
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
    $wsh = $null
    try {
        foreach ($dir in $shortcutDirs) {
            if ((-not $dir) -or (-not [System.IO.Directory]::Exists($dir))) { continue }
            $lnks = @(Get-ChildItem -Path $dir -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue)
            foreach ($lnk in $lnks) {
                try {
                    if (($lnk.Length -le 0) -or ($lnk.Length -le 262144)) {
                        if ($lnk.Length -le 0) { continue }
                        $bytes = [System.IO.File]::ReadAllBytes($lnk.FullName)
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
                        $wsh = New-Object -ComObject WScript.Shell
                    }
                    $sc = $wsh.CreateShortcut($lnk.FullName)
                    if ($sc.TargetPath -and ($sc.TargetPath -like "*\msedge.exe") -and $sc.Arguments -and ($sc.Arguments -like "*msPreventTabUpdateNTPHijack*")) {
                        $restoredArgs = ($sc.Arguments -replace "--disable-features=\S+", "")
                        $sc.Arguments = ($restoredArgs -replace "\s{2,}", " ").Trim()
                        $sc.Save()
                        Write-Output "[OK] Restored shortcut: $($lnk.FullName)"
                    }
                }
                catch {
                    # Ignore
                }
            }
        }
    }
    finally {
        if ($null -ne $wsh) {
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wsh)
        }
    }

    # 5. Remove installed runtime files (keep backups directory if present)
    foreach ($f in @($ConfigPath, $GuardDestPath, $EngineDestPath, $LogPath, "$LogPath.old")) {
        if (Test-Path $f) {
            Remove-Item -Path $f -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Output "[OK] Uninstall completed. Reopen Edge to restore default behavior."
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
    Write-Output "[!] Administrator privileges are required. Re-run in an elevated PowerShell window or via install.ps1."
    exit 1
}

# Locate sibling guard script
$ThisScriptPath = $MyInvocation.MyCommand.Path
$ThisScriptDir = Split-Path -Parent $ThisScriptPath
$SourceGuardPath = Join-Path $ThisScriptDir "puredge-guard.ps1"
if (-not (Test-Path $SourceGuardPath)) {
    Write-Output "[!] Missing sibling script: $SourceGuardPath"
    exit 1
}

# 1. Create backup before modifying anything
$BackupDir = Join-Path $InstallRoot ("backups\" + (Get-Date -Format "yyyyMMdd_HHmmss"))
New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
Write-Output "[INFO] Backup directory: $BackupDir"

$regEdgePath = ConvertTo-RegExePath -PsRegPath $EdgePolicyKey
$regWowParent = if ($EdgeWowForcelistKey) { ConvertTo-RegExePath -PsRegPath (Split-Path -Parent $EdgeWowForcelistKey) } else { "" }
$regEdgeUpdatePath = ConvertTo-RegExePath -PsRegPath $EdgeUpdatePolicyKey
$regLegacyEdgePath = ConvertTo-RegExePath -PsRegPath $LegacyEdgePolicyKey

if ($regEdgePath) {
    & reg.exe export $regEdgePath (Join-Path $BackupDir "HKLM_Policies_Edge.reg") /y 2>$null | Out-Null
}
if ($regWowParent) {
    & reg.exe export $regWowParent (Join-Path $BackupDir "HKLM_WOW6432_Policies_Edge.reg") /y 2>$null | Out-Null
}
if ($regEdgeUpdatePath) {
    & reg.exe export $regEdgeUpdatePath (Join-Path $BackupDir "HKLM_Policies_EdgeUpdate.reg") /y 2>$null | Out-Null
}
if ($regLegacyEdgePath) {
    & reg.exe export $regLegacyEdgePath (Join-Path $BackupDir "HKLM_Policies_MicrosoftEdge.reg") /y 2>$null | Out-Null
}
if (Test-Path $HostsPath) {
    Copy-Item -Path $HostsPath -Destination (Join-Path $BackupDir "hosts.bak") -Force
}
$PrefsBackupSrc = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data\Default\Preferences"
if (Test-Path $PrefsBackupSrc) {
    Copy-Item -Path $PrefsBackupSrc -Destination (Join-Path $BackupDir "Preferences.bak") -Force
}
$LocalStateBackupSrc = Join-Path $TargetUserProfile "AppData\Local\Microsoft\Edge\User Data\Local State"
if (Test-Path $LocalStateBackupSrc) {
    Copy-Item -Path $LocalStateBackupSrc -Destination (Join-Path $BackupDir "Local_State.bak") -Force
}
Write-Output "[OK] Backups saved."

# 2. Auto-detect installed NTP extensions across profiles + merge user-provided AllowlistIds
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
        Write-Output "[OK] Edge closed."
    }
    $pehProcs = @(Get-Process -Name "platform_experiences_helper" -ErrorAction SilentlyContinue)
    if ($pehProcs.Count -gt 0) {
        Stop-Process -Name "platform_experiences_helper" -Force -ErrorAction SilentlyContinue
        Write-Output "[OK] Stopped platform_experiences_helper.exe."
    }
}

# 4. If user opted to keep StartupBoost / Sidebar / Copilot, remove previously set policies for those categories
if (Test-Path $EdgePolicyKey) {
    if ($KeepStartupBoost) {
        foreach ($pn in $StartupBoostPolicyNames) {
            Remove-ItemProperty -Path $EdgePolicyKey -Name $pn -ErrorAction SilentlyContinue
        }
        if ($LegacyEdgePolicyKey) {
            $lm = Join-Path $LegacyEdgePolicyKey "Main"
            if (Test-Path $lm) { Remove-ItemProperty -Path $lm -Name "AllowPrelaunch" -ErrorAction SilentlyContinue }
            $lt = Join-Path $LegacyEdgePolicyKey "TabPreloader"
            if (Test-Path $lt) { Remove-ItemProperty -Path $lt -Name "AllowTabPreloading" -ErrorAction SilentlyContinue }
        }
    }
    if ($KeepSidebar) {
        foreach ($pn in $SidebarPolicyNames) {
            Remove-ItemProperty -Path $EdgePolicyKey -Name $pn -ErrorAction SilentlyContinue
        }
    }
    if ($KeepCopilot) {
        foreach ($pn in $CopilotPolicyNames) {
            Remove-ItemProperty -Path $EdgePolicyKey -Name $pn -ErrorAction SilentlyContinue
        }
    }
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
Write-Output "[INFO] Applying Edge policies, purging cloud/ad/script caches, neutralizing stealth auto-launch, updating hosts & shortcuts..."
& $GuardDestPath -Once -ConfigPath $ConfigPath
Write-Output "[OK] Enforcement pass complete."

# 7. Install or remove startup Guard Daemon as selected
if ($ShouldInstallGuard) {
    Install-GuardTask -IntervalMinutes $GuardIntervalMinutes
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
