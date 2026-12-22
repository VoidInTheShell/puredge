# puredge-guard.ps1
# Boot-time and periodic drift guard daemon for Microsoft Edge cloud-config suppression.
# Typically installed as Scheduled Task \PureEdge\PureEdgeGuard running as SYSTEM.

param(
    [switch]$Once,
    [switch]$Watch,
    [int]$IntervalSeconds = 300,
    [string]$ConfigPath = "C:\ProgramData\PureEdge\config.json"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

$InstallRoot = "C:\ProgramData\PureEdge"
$DefaultLogPath = Join-Path $InstallRoot "guard.log"
$HostsPath = "C:\Windows\System32\drivers\etc\hosts"
$HostsMarkerStart = "# >>> puredge cloud-config block >>>"
$HostsMarkerEnd = "# <<< puredge cloud-config block <<<"

$DisableFeaturesValue = "msPreventTabUpdateNTPHijack,msPreventStartupNTPHijack,msMicrosoftEdgeEADPDataComponent,msExtensionRegistryHashCheck,msRevokeExtensions,msExtensionRevocationViaOmaha"
$FlagArg = "--disable-features=$DisableFeaturesValue"

function Write-GuardLog {
    param(
        [string]$Message,
        [string]$LogFile
    )
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    try {
        $parentDir = Split-Path -Parent $LogFile
        if ($parentDir -and (-not (Test-Path $parentDir))) {
            New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
        }
        if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 524288)) {
            $oldLog = "$LogFile.old"
            Move-Item -Path $LogFile -Destination $oldLog -Force -ErrorAction SilentlyContinue
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    }
    catch {
        # Never fail daemon run due to log IO
    }
}

function Load-GuardConfig {
    param([string]$Path)
    $defaults = @{
        AllowlistIds         = @()
        ComponentUpdatesMode = 2
        SkipHosts            = $false
        SkipShortcuts        = $false
        LogPath              = $DefaultLogPath
    }
    if (-not (Test-Path $Path)) {
        return $defaults
    }
    try {
        $raw = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($raw.PSObject.Properties["AllowlistIds"] -and $raw.AllowlistIds) {
            $defaults.AllowlistIds = @($raw.AllowlistIds)
        }
        if ($raw.PSObject.Properties["ComponentUpdatesMode"]) {
            $defaults.ComponentUpdatesMode = [int]$raw.ComponentUpdatesMode
        }
        if ($raw.PSObject.Properties["SkipHosts"]) {
            $defaults.SkipHosts = [bool]$raw.SkipHosts
        }
        if ($raw.PSObject.Properties["SkipShortcuts"]) {
            $defaults.SkipShortcuts = [bool]$raw.SkipShortcuts
        }
        if ($raw.PSObject.Properties["LogPath"] -and $raw.LogPath) {
            $defaults.LogPath = [string]$raw.LogPath
        }
    }
    catch {
        Write-GuardLog -Message "[WARN] Failed to parse config at $Path; using defaults." -LogFile $DefaultLogPath
    }
    return $defaults
}

function Invoke-GuardPass {
    param([hashtable]$Config)

    $logFile = $Config.LogPath
    $driftCount = 0

    # -----------------------------------------------------------------------
    # 1. Enforce HKLM Edge & EdgeUpdate policies
    # -----------------------------------------------------------------------
    $compMode = [int]$Config.ComponentUpdatesMode
    $compEnabled = if ($compMode -eq 2) { 0 } else { 1 }

    $expectedPolicies = @{
        "ExperimentationAndConfigurationServiceControl"        = 0
        "UpdaterExperimentationAndConfigurationServiceControl" = 0
        "ChromeVariations"                                     = 2
        "ComponentUpdatesMode"                                 = $compMode
        "ComponentUpdatesEnabled"                              = $compEnabled
        "AutoLaunchProtocolsComponentEnabled"                  = 0
        "EdgeAssetDeliveryServiceEnabled"                      = 0
        "EdgeManagementEnabled"                                = 0
        "ExtensionUnpublishedAvailability"                     = 0
        "ExtensionManifestV2Availability"                      = 2
        "ExtensionInstallCloudPolicyChecksEnabled"             = 0
        "PromotionalTabsEnabled"                               = 0
        "ShowRecommendationsEnabled"                           = 0
        "SpotlightExperiencesAndRecommendationsEnabled"        = 0
        "DefaultBrowserSettingsCampaignEnabled"                = 0
        "DiagnosticData"                                       = 0
        "MetricsReportingEnabled"                              = 0
        "PersonalizationReportingEnabled"                      = 0
        "Edge3PSerpTelemetryEnabled"                           = 0
        "SmartScreenPuaEnabled"                                = 0
        "ScarewareBlockerProtectionEnabled"                    = 0
        "TyposquattingCheckerEnabled"                          = 0
        "CommandLineFlagSecurityWarningsEnabled"               = 0
    }

    $edgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
    if (-not (Test-Path $edgePolicyKey)) {
        New-Item -Path $edgePolicyKey -Force | Out-Null
        $driftCount++
        Write-GuardLog -Message "[DRIFT] Recreated missing key $edgePolicyKey" -LogFile $logFile
    }

    $currentProps = Get-ItemProperty -Path $edgePolicyKey -ErrorAction SilentlyContinue
    foreach ($name in $expectedPolicies.Keys) {
        $targetVal = $expectedPolicies[$name]
        $needsSet = $true
        if ($currentProps -and ($currentProps.PSObject.Properties[$name])) {
            if ([int]$currentProps.$name -eq [int]$targetVal) {
                $needsSet = $false
            }
        }
        if ($needsSet) {
            New-ItemProperty -Path $edgePolicyKey -Name $name -Value $targetVal -PropertyType DWord -Force | Out-Null
            $driftCount++
            Write-GuardLog -Message "[DRIFT] Restored policy $name=$targetVal" -LogFile $logFile
        }
    }

    # Enforce EdgeUpdate ECS policy
    $edgeUpdatePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate"
    if (-not (Test-Path $edgeUpdatePolicyKey)) {
        New-Item -Path $edgeUpdatePolicyKey -Force | Out-Null
    }
    $euProps = Get-ItemProperty -Path $edgeUpdatePolicyKey -ErrorAction SilentlyContinue
    if ((-not $euProps) -or (-not $euProps.PSObject.Properties["UpdaterExperimentationAndConfigurationServiceControl"]) -or ([int]$euProps.UpdaterExperimentationAndConfigurationServiceControl -ne 0)) {
        New-ItemProperty -Path $edgeUpdatePolicyKey -Name "UpdaterExperimentationAndConfigurationServiceControl" -Value 0 -PropertyType DWord -Force | Out-Null
        $driftCount++
        Write-GuardLog -Message "[DRIFT] Restored EdgeUpdate ECS policy=0" -LogFile $logFile
    }

    # Clear cached ECS state in EdgeUpdate if regenerated
    $edgeUpdateStateKey = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate"
    if (Test-Path $edgeUpdateStateKey) {
        $stateProps = Get-ItemProperty -Path $edgeUpdateStateKey -ErrorAction SilentlyContinue
        foreach ($prop in @("LastECSETag", "ECSExpiryConfig", "ECSExpiryTime")) {
            if ($stateProps -and ($stateProps.PSObject.Properties[$prop])) {
                Remove-ItemProperty -Path $edgeUpdateStateKey -Name $prop -ErrorAction SilentlyContinue
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Cleared EdgeUpdate ECS cache property: $prop" -LogFile $logFile
            }
        }
    }

    # Enforce ExtensionInstallAllowlist and scrub conflicting ExtensionInstallForcelist entries
    $allowIds = @($Config.AllowlistIds | Where-Object { $_ -and ($_.Trim() -ne "") } | Select-Object -Unique)
    if ($allowIds.Count -gt 0) {
        $allowKey = Join-Path $edgePolicyKey "ExtensionInstallAllowlist"
        if (-not (Test-Path $allowKey)) {
            New-Item -Path $allowKey -Force | Out-Null
        }
        $existingAllow = @()
        $allowProps = Get-ItemProperty -Path $allowKey -ErrorAction SilentlyContinue
        if ($allowProps) {
            foreach ($p in $allowProps.PSObject.Properties) {
                if ($p.Name -notlike "PS*") {
                    $existingAllow += [string]$p.Value
                }
            }
        }
        $nextIdx = $existingAllow.Count + 1
        foreach ($extId in $allowIds) {
            if ($existingAllow -notcontains $extId) {
                New-ItemProperty -Path $allowKey -Name $nextIdx.ToString() -Value $extId -PropertyType String -Force | Out-Null
                $nextIdx++
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Restored ExtensionInstallAllowlist entry: $extId" -LogFile $logFile
            }
        }

        # Scrub allowlisted NTP IDs from ExtensionInstallForcelist to prevent LowTrustPolicyInstallBlockManager triggers
        $forcelistKeys = @(
            "HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist",
            "HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Edge\ExtensionInstallForcelist"
        )
        foreach ($flKey in $forcelistKeys) {
            if (-not (Test-Path $flKey)) { continue }
            $flProps = Get-ItemProperty -Path $flKey -ErrorAction SilentlyContinue
            if (-not $flProps) { continue }
            $remaining = 0
            foreach ($p in $flProps.PSObject.Properties) {
                if ($p.Name -like "PS*") { continue }
                $valStr = [string]$p.Value
                $matched = $false
                foreach ($extId in $allowIds) {
                    if ($valStr -like "$extId*") {
                        $matched = $true
                        break
                    }
                }
                if ($matched) {
                    Remove-ItemProperty -Path $flKey -Name $p.Name -ErrorAction SilentlyContinue
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Removed conflicting ExtensionInstallForcelist value $($p.Name) ($valStr) from $flKey" -LogFile $logFile
                } else {
                    $remaining++
                }
            }
            if ($remaining -eq 0) {
                Remove-Item -Path $flKey -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -----------------------------------------------------------------------
    # 2. Purge regenerated local cloud-config caches across all user profiles
    # -----------------------------------------------------------------------
    $edgeRunning = [bool](Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
    $userDirs = Get-ChildItem -Path "C:\Users" -Directory -ErrorAction SilentlyContinue
    $seedFiles = @("VariationsSeedV2", "VariationsRuntimeSeedV2", "VariationsSafeSeedV2")
    $cloudDirs = @(
        "EADPData Component",
        "Domain Actions",
        "EdgeArbitration",
        "Edge Signal Triggers",
        "Edge3pSerp",
        "Edge Data Protection Lists"
    )

    foreach ($uDir in $userDirs) {
        $ud = Join-Path $uDir.FullName "AppData\Local\Microsoft\Edge\User Data"
        if (-not (Test-Path $ud)) { continue }

        foreach ($sf in $seedFiles) {
            $fp = Join-Path $ud $sf
            if ((Test-Path $fp) -and ((Get-Item $fp -ErrorAction SilentlyContinue).Length -gt 128)) {
                Remove-Item -Path $fp -Force -ErrorAction SilentlyContinue
                if (-not (Test-Path $fp)) {
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Purged non-empty cloud seed: $fp" -LogFile $logFile
                }
            }
        }

        foreach ($cd in $cloudDirs) {
            $dp = Join-Path $ud $cd
            if (Test-Path $dp) {
                $payloadFiles = @(Get-ChildItem -Path $dp -File -Recurse -ErrorAction SilentlyContinue)
                if ($payloadFiles.Count -gt 0) {
                    Remove-Item -Path $dp -Recurse -Force -ErrorAction SilentlyContinue
                    if (-not (Test-Path $dp)) {
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Purged populated cloud component ($($payloadFiles.Count) files): $dp" -LogFile $logFile
                    }
                }
            }
        }

        # Clean non-MAC-protected keys from Preferences ONLY when Edge is not running
        if (-not $edgeRunning) {
            $profileDirs = Get-ChildItem -Path $ud -Directory -ErrorAction SilentlyContinue | Where-Object {
                ($_.Name -eq "Default") -or ($_.Name -like "Profile *")
            }
            foreach ($pDir in $profileDirs) {
                $prefsPath = Join-Path $pDir.FullName "Preferences"
                if (-not (Test-Path $prefsPath)) { continue }
                try {
                    $prefsObj = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $modified = $false
                    if ($prefsObj.PSObject.Properties["entsec_defaults_protection"]) {
                        $prefsObj.PSObject.Properties.Remove("entsec_defaults_protection")
                        $modified = $true
                    }
                    if ($prefsObj.PSObject.Properties["edge_ux_config"]) {
                        $prefsObj.PSObject.Properties.Remove("edge_ux_config")
                        $modified = $true
                    }
                    if (($prefsObj.PSObject.Properties["extensions"]) -and ($prefsObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) {
                        $prefsObj.extensions.PSObject.Properties.Remove("blocked_low_trust_policy_installs")
                        $modified = $true
                    }
                    if ($modified) {
                        $jsonOut = $prefsObj | ConvertTo-Json -Depth 100 -Compress
                        [System.IO.File]::WriteAllText($prefsPath, $jsonOut, (New-Object System.Text.UTF8Encoding($false)))
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Cleaned hijacking/cloud keys from $prefsPath" -LogFile $logFile
                    }
                }
                catch {
                    Write-GuardLog -Message "[WARN] Failed cleaning $prefsPath : $_" -LogFile $logFile
                }
            }
        }
    }

    # -----------------------------------------------------------------------
    # 3. Enforce hosts entries (keeps edge.microsoft.com intact for Add-ons Store)
    # -----------------------------------------------------------------------
    if (-not $Config.SkipHosts) {
        $requiredHosts = @(
            "0.0.0.0 config.edge.skype.com",
            "0.0.0.0 edgeassetservice.azureedge.net"
        )
        $hostsText = ""
        if (Test-Path $HostsPath) {
            $hostsText = Get-Content -Path $HostsPath -Raw -Encoding UTF8
        }
        $missingHosts = @()
        foreach ($h in $requiredHosts) {
            if ($hostsText -notmatch ("(?m)^\s*" + [regex]::Escape($h) + "\s*$")) {
                $missingHosts += $h
            }
        }
        if ($missingHosts.Count -gt 0) {
            $block = "`r`n$HostsMarkerStart`r`n" + ($missingHosts -join "`r`n") + "`r`n$HostsMarkerEnd`r`n"
            Add-Content -Path $HostsPath -Value $block -Encoding UTF8 -ErrorAction SilentlyContinue
            & ipconfig.exe /flushdns 2>$null | Out-Null
            $driftCount++
            Write-GuardLog -Message ("[DRIFT] Restored hosts entries: " + ($missingHosts -join ", ")) -LogFile $logFile
        }
    }

    # -----------------------------------------------------------------------
    # 4. Enforce Edge shortcuts (Edge updates frequently overwrite .lnk files)
    # -----------------------------------------------------------------------
    if (-not $Config.SkipShortcuts) {
        $shortcutDirs = @(
            "C:\Users\Public\Desktop",
            "C:\ProgramData\Microsoft\Windows\Start Menu"
        )
        foreach ($uDir in $userDirs) {
            $shortcutDirs += (Join-Path $uDir.FullName "Desktop")
            $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Windows\Start Menu")
            $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar")
        }

        try {
            $wsh = New-Object -ComObject WScript.Shell
            foreach ($dir in $shortcutDirs) {
                if (-not (Test-Path $dir)) { continue }
                $lnks = Get-ChildItem -Path $dir -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue
                foreach ($lnk in $lnks) {
                    try {
                        $sc = $wsh.CreateShortcut($lnk.FullName)
                        if ($sc.TargetPath -and ($sc.TargetPath -like "*\msedge.exe")) {
                            $curArgs = $sc.Arguments
                            if ($curArgs -and ($curArgs -like "*msPreventTabUpdateNTPHijack*")) {
                                continue
                            }
                            $cleanArgs = ""
                            if ($curArgs) {
                                $cleanArgs = ($curArgs -replace "--source-shortcut-location=\S+", "").Trim()
                            }
                            if ($cleanArgs) {
                                $sc.Arguments = "$cleanArgs $FlagArg"
                            } else {
                                $sc.Arguments = $FlagArg
                            }
                            $sc.Save()
                            $driftCount++
                            Write-GuardLog -Message "[DRIFT] Re-patched Edge shortcut: $($lnk.FullName)" -LogFile $logFile
                        }
                    }
                    catch {
                        # Ignore unreadable shortcuts
                    }
                }
            }
        }
        catch {
            Write-GuardLog -Message "[WARN] Shortcut guard error: $_" -LogFile $logFile
        }
    }

    if ($driftCount -gt 0) {
        Write-GuardLog -Message "[OK] Guard pass finished. Repaired $driftCount drift item(s)." -LogFile $logFile
    }
    return $driftCount
}

# Entry point
$cfg = Load-GuardConfig -Path $ConfigPath

if ($Watch) {
    Write-GuardLog -Message "[INFO] PureEdgeGuard started in continuous watch mode (interval=${IntervalSeconds}s)." -LogFile $cfg.LogPath
    while ($true) {
        $cfg = Load-GuardConfig -Path $ConfigPath
        Invoke-GuardPass -Config $cfg | Out-Null
        Start-Sleep -Seconds $IntervalSeconds
    }
} else {
    Invoke-GuardPass -Config $cfg | Out-Null
    exit 0
}
