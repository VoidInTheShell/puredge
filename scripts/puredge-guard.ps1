# puredge-guard.ps1
# Boot-time and periodic drift guard daemon for Microsoft Edge cloud-config suppression.
# Typically installed as Scheduled Task \PureEdge\PureEdgeGuard running as SYSTEM.

param(
    [switch]$Once,
    [switch]$Watch,
    [int]$IntervalSeconds = 300,
    [string]$ConfigPath = "C:\ProgramData\PureEdge\config.json",
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Continue"

$InstallRoot = "C:\ProgramData\PureEdge"
$DefaultLogPath = Join-Path $InstallRoot "guard.log"
$DefaultHostsPath = "C:\Windows\System32\drivers\etc\hosts"
$DefaultEdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
$DefaultEdgeWowForcelistKey = "HKLM:\SOFTWARE\WOW6432Node\Policies\Microsoft\Edge\ExtensionInstallForcelist"
$DefaultEdgeUpdatePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\EdgeUpdate"
$DefaultEdgeUpdateStateKey = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate"
$DefaultUsersRoot = "C:\Users"
$DefaultSystemShortcutRoots = @(
    "C:\Users\Public\Desktop",
    "C:\ProgramData\Microsoft\Windows\Start Menu"
)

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
        if (Test-Path $LogFile) {
            $logItem = Get-Item -Path $LogFile -ErrorAction SilentlyContinue
            if ($logItem -and ($logItem.Length -gt 524288)) {
                $oldLog = "$LogFile.old"
                Move-Item -Path $LogFile -Destination $oldLog -Force -ErrorAction SilentlyContinue
            }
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
        AllowlistIds          = @()
        ComponentUpdatesMode  = 2
        SkipHosts             = $false
        SkipShortcuts         = $false
        LogPath               = $DefaultLogPath
        EdgePolicyKey         = $DefaultEdgePolicyKey
        EdgeWowForcelistKey   = $DefaultEdgeWowForcelistKey
        EdgeUpdatePolicyKey   = $DefaultEdgeUpdatePolicyKey
        EdgeUpdateStateKey    = $DefaultEdgeUpdateStateKey
        HostsPath             = $DefaultHostsPath
        UsersRoot             = $DefaultUsersRoot
        SystemShortcutRoots   = $DefaultSystemShortcutRoots
        SkipFlushDns          = $false
        ForceEdgeRunningState = "Auto"
    }
    if (-not (Test-Path $Path)) {
        return $defaults
    }

    $raw = $null
    $parsed = $false
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        try {
            $rawText = Get-Content -Path $Path -Raw -Encoding UTF8 -ErrorAction Stop
            if ($rawText) {
                $raw = $rawText | ConvertFrom-Json
                $parsed = $true
                break
            }
        }
        catch {
            if ($attempt -eq 0) {
                Start-Sleep -Milliseconds 50
            }
        }
    }

    if ((-not $parsed) -or (-not $raw)) {
        Write-GuardLog -Message "[WARN] Failed to parse config at $Path; using defaults." -LogFile $DefaultLogPath
        return $defaults
    }

    if (($raw.PSObject.Properties["AllowlistIds"]) -and ($null -ne $raw.AllowlistIds)) {
        $defaults.AllowlistIds = @($raw.AllowlistIds)
    }
    if (($raw.PSObject.Properties["ComponentUpdatesMode"]) -and ($null -ne $raw.ComponentUpdatesMode)) {
        $defaults.ComponentUpdatesMode = [int]$raw.ComponentUpdatesMode
    }
    if ($raw.PSObject.Properties["SkipHosts"]) {
        $defaults.SkipHosts = [bool]$raw.SkipHosts
    }
    if ($raw.PSObject.Properties["SkipShortcuts"]) {
        $defaults.SkipShortcuts = [bool]$raw.SkipShortcuts
    }
    if (($raw.PSObject.Properties["LogPath"]) -and $raw.LogPath) {
        $defaults.LogPath = [string]$raw.LogPath
    }
    if (($raw.PSObject.Properties["EdgePolicyKey"]) -and $raw.EdgePolicyKey) {
        $defaults.EdgePolicyKey = [string]$raw.EdgePolicyKey
    }
    if (($raw.PSObject.Properties["EdgeWowForcelistKey"]) -and $raw.EdgeWowForcelistKey) {
        $defaults.EdgeWowForcelistKey = [string]$raw.EdgeWowForcelistKey
    }
    if (($raw.PSObject.Properties["EdgeUpdatePolicyKey"]) -and $raw.EdgeUpdatePolicyKey) {
        $defaults.EdgeUpdatePolicyKey = [string]$raw.EdgeUpdatePolicyKey
    }
    if (($raw.PSObject.Properties["EdgeUpdateStateKey"]) -and $raw.EdgeUpdateStateKey) {
        $defaults.EdgeUpdateStateKey = [string]$raw.EdgeUpdateStateKey
    }
    if (($raw.PSObject.Properties["HostsPath"]) -and $raw.HostsPath) {
        $defaults.HostsPath = [string]$raw.HostsPath
    }
    if (($raw.PSObject.Properties["UsersRoot"]) -and $raw.UsersRoot) {
        $defaults.UsersRoot = [string]$raw.UsersRoot
    }
    if (($raw.PSObject.Properties["SystemShortcutRoots"]) -and ($null -ne $raw.SystemShortcutRoots)) {
        $defaults.SystemShortcutRoots = @($raw.SystemShortcutRoots)
    }
    if ($raw.PSObject.Properties["SkipFlushDns"]) {
        $defaults.SkipFlushDns = [bool]$raw.SkipFlushDns
    }
    if (($raw.PSObject.Properties["ForceEdgeRunningState"]) -and $raw.ForceEdgeRunningState) {
        $stateVal = [string]$raw.ForceEdgeRunningState
        if ($stateVal -in @("Auto", "Running", "Stopped")) {
            $defaults.ForceEdgeRunningState = $stateVal
        }
    }

    return $defaults
}

function Invoke-GuardPass {
    param([hashtable]$Config)

    $logFile = $Config.LogPath
    $edgePolicyKey = $Config.EdgePolicyKey
    $edgeWowForcelistKey = $Config.EdgeWowForcelistKey
    $edgeUpdatePolicyKey = $Config.EdgeUpdatePolicyKey
    $edgeUpdateStateKey = $Config.EdgeUpdateStateKey
    $hostsFilePath = $Config.HostsPath
    $usersRoot = $Config.UsersRoot
    $systemShortcutRoots = @($Config.SystemShortcutRoots)
    $skipFlushDns = [bool]$Config.SkipFlushDns
    $forceEdgeState = [string]$Config.ForceEdgeRunningState

    $driftCount = 0

    # -----------------------------------------------------------------------
    # 1. Enforce Edge & EdgeUpdate registry policies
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
            try {
                if ([int]$currentProps.$name -eq [int]$targetVal) {
                    $needsSet = $false
                }
            }
            catch {
                $needsSet = $true
            }
        }
        if ($needsSet) {
            New-ItemProperty -Path $edgePolicyKey -Name $name -Value $targetVal -PropertyType DWord -Force | Out-Null
            $driftCount++
            Write-GuardLog -Message "[DRIFT] Restored policy $name=$targetVal" -LogFile $logFile
        }
    }

    # Enforce EdgeUpdate ECS policy
    if (-not (Test-Path $edgeUpdatePolicyKey)) {
        New-Item -Path $edgeUpdatePolicyKey -Force | Out-Null
    }
    $euProps = Get-ItemProperty -Path $edgeUpdatePolicyKey -ErrorAction SilentlyContinue
    $euNeedsSet = $true
    if ($euProps -and ($euProps.PSObject.Properties["UpdaterExperimentationAndConfigurationServiceControl"])) {
        try {
            if ([int]$euProps.UpdaterExperimentationAndConfigurationServiceControl -eq 0) {
                $euNeedsSet = $false
            }
        }
        catch {
            $euNeedsSet = $true
        }
    }
    if ($euNeedsSet) {
        New-ItemProperty -Path $edgeUpdatePolicyKey -Name "UpdaterExperimentationAndConfigurationServiceControl" -Value 0 -PropertyType DWord -Force | Out-Null
        $driftCount++
        Write-GuardLog -Message "[DRIFT] Restored EdgeUpdate ECS policy=0" -LogFile $logFile
    }

    # Clear cached ECS state in EdgeUpdate if regenerated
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
        $existingNames = @()
        $allowProps = Get-ItemProperty -Path $allowKey -ErrorAction SilentlyContinue
        if ($allowProps) {
            foreach ($p in $allowProps.PSObject.Properties) {
                if ($p.Name -notlike "PS*") {
                    $existingNames += [string]$p.Name
                    $existingAllow += [string]$p.Value
                }
            }
        }
        $nextIdx = 1
        foreach ($extId in $allowIds) {
            if ($existingAllow -notcontains $extId) {
                while ($existingNames -contains $nextIdx.ToString()) {
                    $nextIdx++
                }
                $slotName = $nextIdx.ToString()
                New-ItemProperty -Path $allowKey -Name $slotName -Value $extId -PropertyType String -Force | Out-Null
                $existingNames += $slotName
                $existingAllow += $extId
                $nextIdx++
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Restored ExtensionInstallAllowlist entry: $extId" -LogFile $logFile
            }
        }

        # Scrub allowlisted NTP IDs from ExtensionInstallForcelist to prevent LowTrustPolicyInstallBlockManager triggers
        $forcelistKeys = @(
            (Join-Path $edgePolicyKey "ExtensionInstallForcelist"),
            $edgeWowForcelistKey
        )
        foreach ($flKey in $forcelistKeys) {
            if ((-not $flKey) -or (-not (Test-Path $flKey))) { continue }
            $flProps = Get-ItemProperty -Path $flKey -ErrorAction SilentlyContinue
            if (-not $flProps) { continue }
            $remaining = 0
            $removedAny = $false
            foreach ($p in $flProps.PSObject.Properties) {
                if ($p.Name -like "PS*") { continue }
                $valStr = ([string]$p.Value).Trim()
                $matched = $false
                foreach ($extId in $allowIds) {
                    if (($valStr -eq $extId) -or ($valStr -like "$extId;*")) {
                        $matched = $true
                        break
                    }
                }
                if ($matched) {
                    Remove-ItemProperty -Path $flKey -Name $p.Name -ErrorAction SilentlyContinue
                    $removedAny = $true
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Removed conflicting ExtensionInstallForcelist value $($p.Name) ($valStr) from $flKey" -LogFile $logFile
                } else {
                    $remaining++
                }
            }
            if ($removedAny -and ($remaining -eq 0)) {
                Remove-Item -Path $flKey -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -----------------------------------------------------------------------
    # 2. Purge regenerated local cloud-config caches across all user profiles
    # -----------------------------------------------------------------------
    $edgeRunning = $false
    if ($forceEdgeState -eq "Running") {
        $edgeRunning = $true
    } elseif ($forceEdgeState -eq "Stopped") {
        $edgeRunning = $false
    } else {
        $edgeRunning = [bool](Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
    }

    $userDirs = @()
    if ($usersRoot -and (Test-Path $usersRoot)) {
        $userDirs = @(Get-ChildItem -Path $usersRoot -Directory -ErrorAction SilentlyContinue)
    }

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
            if (Test-Path -Path $fp -PathType Leaf) {
                $fItem = Get-Item -Path $fp -ErrorAction SilentlyContinue
                if ($fItem -and ($fItem.Length -gt 128)) {
                    try {
                        Remove-Item -Path $fp -Force -ErrorAction Stop
                    }
                    catch {
                        Write-GuardLog -Message "[WARN] Could not purge locked cloud seed (will retry): $fp" -LogFile $logFile
                    }
                    if (-not (Test-Path -Path $fp)) {
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Purged non-empty cloud seed: $fp" -LogFile $logFile
                    }
                }
            }
        }

        foreach ($cd in $cloudDirs) {
            $dp = Join-Path $ud $cd
            if (Test-Path -Path $dp -PathType Container) {
                $payloadFiles = @(Get-ChildItem -Path $dp -File -Recurse -ErrorAction SilentlyContinue)
                if ($payloadFiles.Count -gt 0) {
                    Remove-Item -Path $dp -Recurse -Force -ErrorAction SilentlyContinue
                    $remainingFiles = @()
                    if (Test-Path -Path $dp) {
                        $remainingFiles = @(Get-ChildItem -Path $dp -File -Recurse -ErrorAction SilentlyContinue)
                    }
                    if (-not (Test-Path -Path $dp)) {
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Purged populated cloud component ($($payloadFiles.Count) files): $dp" -LogFile $logFile
                    } elseif ($remainingFiles.Count -lt $payloadFiles.Count) {
                        $purgedCount = $payloadFiles.Count - $remainingFiles.Count
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Partially purged cloud component ($purgedCount/$($payloadFiles.Count) files; $($remainingFiles.Count) locked): $dp" -LogFile $logFile
                    } else {
                        Write-GuardLog -Message "[WARN] Cloud component locked (will retry): $dp" -LogFile $logFile
                    }
                }
            }
        }

        # Clean non-MAC-protected keys from Preferences ONLY when Edge is not running
        if (-not $edgeRunning) {
            $profileDirs = @(Get-ChildItem -Path $ud -Directory -ErrorAction SilentlyContinue | Where-Object {
                ($_.Name -eq "Default") -or ($_.Name -like "Profile *")
            })
            foreach ($pDir in $profileDirs) {
                $prefsPath = Join-Path $pDir.FullName "Preferences"
                if (-not (Test-Path $prefsPath)) { continue }
                try {
                    $prefsRaw = Get-Content -Path $prefsPath -Raw -Encoding UTF8
                    if (-not $prefsRaw) { continue }
                    $prefsObj = $prefsRaw | ConvertFrom-Json
                    if (-not $prefsObj) { continue }
                    $modified = $false
                    if ($prefsObj.PSObject.Properties["entsec_defaults_protection"]) {
                        $prefsObj.PSObject.Properties.Remove("entsec_defaults_protection")
                        $modified = $true
                    }
                    if ($prefsObj.PSObject.Properties["edge_ux_config"]) {
                        $prefsObj.PSObject.Properties.Remove("edge_ux_config")
                        $modified = $true
                    }
                    if (($prefsObj.PSObject.Properties["extensions"]) -and ($null -ne $prefsObj.extensions) -and ($prefsObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) {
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
        if (Test-Path $hostsFilePath) {
            $rawHosts = Get-Content -Path $hostsFilePath -Raw -Encoding UTF8
            if ($rawHosts) {
                $hostsText = $rawHosts
            }
        }
        $missingHosts = @()
        foreach ($h in $requiredHosts) {
            if ($hostsText -notmatch ("(?m)^\s*" + [regex]::Escape($h) + "\s*$")) {
                $missingHosts += $h
            }
        }
        if ($missingHosts.Count -gt 0) {
            try {
                $hostsParent = Split-Path -Parent $hostsFilePath
                if ($hostsParent -and (-not (Test-Path $hostsParent))) {
                    New-Item -ItemType Directory -Path $hostsParent -Force | Out-Null
                }

                # Strip any partial existing puredge marker block before writing a clean unified block
                $existingLines = @()
                if ($hostsText) {
                    $existingLines = @($hostsText -split "\r?\n")
                    # Remove trailing empty element produced by trailing newline
                    if (($existingLines.Count -gt 0) -and ($existingLines[$existingLines.Count - 1] -eq "")) {
                        if ($existingLines.Count -eq 1) {
                            $existingLines = @()
                        } else {
                            $existingLines = @($existingLines[0..($existingLines.Count - 2)])
                        }
                    }
                }

                $keptLines = @()
                $inBlock = $false
                foreach ($line in $existingLines) {
                    $trimmedLine = $line.Trim()
                    if ($trimmedLine -eq $HostsMarkerStart) { $inBlock = $true; continue }
                    if ($trimmedLine -eq $HostsMarkerEnd) { $inBlock = $false; continue }
                    if ($inBlock) { continue }
                    $keptLines += $line
                }

                $keptText = ($keptLines -join "`r`n")
                $entriesToAdd = @()
                foreach ($h in $requiredHosts) {
                    if ($keptText -notmatch ("(?m)^\s*" + [regex]::Escape($h) + "\s*$")) {
                        $entriesToAdd += $h
                    }
                }

                $outLines = @()
                if ($keptLines.Count -gt 0) {
                    $outLines += $keptLines
                    if ($outLines[$outLines.Count - 1].Trim() -ne "") {
                        $outLines += ""
                    }
                }
                if ($entriesToAdd.Count -gt 0) {
                    $outLines += $HostsMarkerStart
                    $outLines += $entriesToAdd
                    $outLines += $HostsMarkerEnd
                }

                [System.IO.File]::WriteAllLines($hostsFilePath, [string[]]$outLines, (New-Object System.Text.UTF8Encoding($false)))
                if (-not $skipFlushDns) {
                    & ipconfig.exe /flushdns 2>$null | Out-Null
                }
                $driftCount++
                Write-GuardLog -Message ("[DRIFT] Restored hosts entries: " + ($missingHosts -join ", ")) -LogFile $logFile
            }
            catch {
                Write-GuardLog -Message "[WARN] Failed updating hosts file at $hostsFilePath : $_" -LogFile $logFile
            }
        }
    }

    # -----------------------------------------------------------------------
    # 4. Enforce Edge shortcuts (Edge updates frequently overwrite .lnk files)
    # -----------------------------------------------------------------------
    if (-not $Config.SkipShortcuts) {
        $shortcutDirs = @()
        if ($systemShortcutRoots -and ($systemShortcutRoots.Count -gt 0)) {
            $shortcutDirs += $systemShortcutRoots
        }
        foreach ($uDir in $userDirs) {
            $shortcutDirs += (Join-Path $uDir.FullName "Desktop")
            $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Windows\Start Menu")
            $shortcutDirs += (Join-Path $uDir.FullName "AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar")
        }

        try {
            $wsh = New-Object -ComObject WScript.Shell
            foreach ($dir in $shortcutDirs) {
                if ((-not $dir) -or (-not (Test-Path $dir))) { continue }
                $lnks = @(Get-ChildItem -Path $dir -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue)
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
                                $cleanArgs = ($cleanArgs -replace "\s{2,}", " ").Trim()
                            }

                            $newArgs = $FlagArg
                            if ($cleanArgs) {
                                $candidate = "$cleanArgs $FlagArg"
                                if ($candidate.Length -lt 260) {
                                    $newArgs = $candidate
                                } else {
                                    # Preserve profile-directory if present and fits within 259-char WScript.Shell limit
                                    if ($cleanArgs -match '(--profile-directory=(?:"[^"]+"|\S+))') {
                                        $profCandidate = ($Matches[1] + " " + $FlagArg)
                                        if ($profCandidate.Length -lt 260) {
                                            $newArgs = $profCandidate
                                        }
                                    }
                                }
                            }

                            $sc.Arguments = $newArgs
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
    $repaired = Invoke-GuardPass -Config $cfg
    if ($PassThru) {
        Write-Output $repaired
    }
    exit 0
}
