# Run-Tests.ps1
# Comprehensive, zero-dependency, isolated automated test suite for puredge.
# Compatible with Windows PowerShell 5.1 (powershell.exe) and PowerShell 7+ (pwsh).
# Guarantees ZERO modifications to real HKLM policies, real hosts, real Edge data,
# real Edge shortcuts, Scheduled Tasks, or running msedge.exe processes.

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$TestDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $TestDir
$InstallScript = Join-Path $RepoRoot "install.ps1"
$EngineScript = Join-Path $RepoRoot "scripts\puredge.ps1"
$GuardScript = Join-Path $RepoRoot "scripts\puredge-guard.ps1"

$CurrentShellExe = (Get-Process -Id $PID).MainModule.FileName
$PsVersionLabel = $PSVersionTable.PSVersion.ToString()

$Script:PassedCount = 0
$Script:FailedCount = 0
$Script:TestResults = @()
$Script:CreatedSandboxes = @()

# ---------------------------------------------------------------------------
# Assertion & test harness helpers
# ---------------------------------------------------------------------------
function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param(
        $Actual,
        $Expected,
        [string]$Message
    )
    if ($Actual -ne $Expected) {
        throw "Assertion failed: $Message (Expected: '$Expected', Actual: '$Actual')"
    }
}

function Assert-Contains {
    param(
        [string]$Haystack,
        [string]$Needle,
        [string]$Message
    )
    if ((-not $Haystack) -or ($Haystack.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -lt 0)) {
        throw "Assertion failed: $Message (Expected to contain: '$Needle')"
    }
}

function Assert-NotContains {
    param(
        [string]$Haystack,
        [string]$Needle,
        [string]$Message
    )
    if ($Haystack -and ($Haystack.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)) {
        throw "Assertion failed: $Message (Expected NOT to contain: '$Needle')"
    }
}

function Get-FileSha256 {
    param([string]$Path)
    $hashObj = Get-FileHash -Path $Path -Algorithm SHA256
    return $hashObj.Hash
}

function Write-Utf8NoBom {
    param(
        [string]$Path,
        [string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and (-not (Test-Path $parent))) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-JsonFile {
    param(
        [string]$Path,
        $Object
    )
    $json = $Object | ConvertTo-Json -Depth 20
    $tmpPath = "$Path.tmp"
    Write-Utf8NoBom -Path $tmpPath -Content $json
    for ($i = 0; $i -lt 5; $i++) {
        try {
            Move-Item -Path $tmpPath -Destination $Path -Force -ErrorAction Stop
            return
        }
        catch {
            Start-Sleep -Milliseconds 50
        }
    }
    Write-Utf8NoBom -Path $Path -Content $json
    if (Test-Path $tmpPath) {
        Remove-Item -Path $tmpPath -Force -ErrorAction SilentlyContinue
    }
}

function New-TestShortcut {
    param(
        [string]$ShortcutPath,
        [string]$TargetPath,
        [string]$Arguments = ""
    )
    $parent = Split-Path -Parent $ShortcutPath
    if ($parent -and (-not (Test-Path $parent))) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $wsh = New-Object -ComObject WScript.Shell
    $sc = $wsh.CreateShortcut($ShortcutPath)
    $sc.TargetPath = $TargetPath
    $sc.Arguments = $Arguments
    $sc.Save()
}

function Get-ShortcutArguments {
    param([string]$ShortcutPath)
    $wsh = New-Object -ComObject WScript.Shell
    $sc = $wsh.CreateShortcut($ShortcutPath)
    return [string]$sc.Arguments
}

function New-TestSandbox {
    $id = [guid]::NewGuid().ToString("N")
    $rootDir = Join-Path $env:TEMP ("PureEdgeTest_" + $id)
    $regRoot = "HKCU:\Software\PureEdgeTest_" + $id

    $installRoot = Join-Path $rootDir "ProgramData\PureEdge"
    $usersRoot = Join-Path $rootDir "Users"
    $userProfile = Join-Path $usersRoot "TestUser"
    $userData = Join-Path $userProfile "AppData\Local\Microsoft\Edge\User Data"
    $defaultProfile = Join-Path $userData "Default"
    $profile1 = Join-Path $userData "Profile 1"
    $userDesktop = Join-Path $userProfile "Desktop"
    $userStartMenu = Join-Path $userProfile "AppData\Roaming\Microsoft\Windows\Start Menu\Programs"
    $userTaskbar = Join-Path $userProfile "AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"
    $pubDesktop = Join-Path $rootDir "SystemShortcuts\PublicDesktop"
    $progStartMenu = Join-Path $rootDir "SystemShortcuts\ProgramDataStartMenu"
    $hostsPath = Join-Path $rootDir "etc\hosts"
    $fakeEdgeDir = Join-Path $rootDir "FakeEdge"
    $fakeEdgeExe = Join-Path $fakeEdgeDir "msedge.exe"

    foreach ($d in @(
        $installRoot, $defaultProfile, $profile1,
        $userDesktop, $userStartMenu, $userTaskbar,
        $pubDesktop, $progStartMenu, $fakeEdgeDir
    )) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }
    Write-Utf8NoBom -Path $fakeEdgeExe -Content "dummy-msedge-binary"
    Write-Utf8NoBom -Path $hostsPath -Content "127.0.0.1 localhost`r`n10.0.0.5 internal.corp.local`r`n"

    $edgePolicyKey = Join-Path $regRoot "Policies\Microsoft\Edge"
    $edgeWowForcelistKey = Join-Path $regRoot "WOW6432Node\Policies\Microsoft\Edge\ExtensionInstallForcelist"
    $edgeUpdatePolicyKey = Join-Path $regRoot "Policies\Microsoft\EdgeUpdate"
    $edgeUpdateStateKey = Join-Path $regRoot "WOW6432Node\Microsoft\EdgeUpdate"
    $edgeUpdateState64Key = Join-Path $regRoot "Microsoft\EdgeUpdate"
    $edgeUpdateClientStateKey = Join-Path $regRoot "WOW6432Node\Microsoft\EdgeUpdate\ClientState"
    $edgeUpdateClientStateMediumKey = Join-Path $regRoot "WOW6432Node\Microsoft\EdgeUpdate\ClientStateMedium"
    $legacyEdgePolicyKey = Join-Path $regRoot "Policies\Microsoft\MicrosoftEdge"
    $autoLaunchRunKey = Join-Path $regRoot "Run"

    try {
        New-Item -Path $regRoot -Force | Out-Null
    }
    catch {
        if (Test-Path $rootDir) {
            Remove-Item -Path $rootDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw
    }

    $sb = @{
        Id                             = $id
        RootDir                        = $rootDir
        RegRoot                        = $regRoot
        InstallRoot                    = $installRoot
        ConfigPath                     = (Join-Path $installRoot "config.json")
        LogPath                        = (Join-Path $installRoot "guard.log")
        UsersRoot                      = $usersRoot
        UserProfile                    = $userProfile
        UserData                       = $userData
        DefaultProfile                 = $defaultProfile
        Profile1                       = $profile1
        UserDesktop                    = $userDesktop
        UserStartMenu                  = $userStartMenu
        UserTaskbar                    = $userTaskbar
        SystemShortcutRoots            = @($pubDesktop, $progStartMenu)
        HostsPath                      = $hostsPath
        FakeEdgeExe                    = $fakeEdgeExe
        EdgePolicyKey                  = $edgePolicyKey
        EdgeWowForcelistKey            = $edgeWowForcelistKey
        EdgeUpdatePolicyKey            = $edgeUpdatePolicyKey
        EdgeUpdateStateKey             = $edgeUpdateStateKey
        EdgeUpdateState64Key           = $edgeUpdateState64Key
        EdgeUpdateClientStateKey       = $edgeUpdateClientStateKey
        EdgeUpdateClientStateMediumKey = $edgeUpdateClientStateMediumKey
        EdgeUpdateClientStateKeys      = @($edgeUpdateClientStateKey, $edgeUpdateClientStateMediumKey)
        LegacyEdgePolicyKey            = $legacyEdgePolicyKey
        AutoLaunchRunKey               = $autoLaunchRunKey
        AutoLaunchRunKeys              = @($autoLaunchRunKey)
    }
    $Script:CreatedSandboxes += $sb
    return $sb
}

function Remove-TestSandbox {
    param([hashtable]$Sandbox)
    if (-not $Sandbox) { return }
    if ($Sandbox.RegRoot -and (Test-Path $Sandbox.RegRoot)) {
        Remove-Item -Path $Sandbox.RegRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($Sandbox.RootDir -and (Test-Path $Sandbox.RootDir)) {
        Remove-Item -Path $Sandbox.RootDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Write-SandboxGuardConfig {
    param(
        [hashtable]$Sandbox,
        [string[]]$AllowlistIds = @(),
        [int]$ComponentUpdatesMode = 2,
        [bool]$KeepStartupBoost = $false,
        [bool]$KeepSidebar = $false,
        [bool]$KeepCopilot = $false,
        [bool]$SkipHosts = $false,
        [bool]$SkipShortcuts = $false,
        [string]$ForceEdgeRunningState = "Stopped"
    )
    $cfgObj = [ordered]@{
        Version                   = "2.0.0"
        AllowlistIds              = @($AllowlistIds)
        ComponentUpdatesMode      = $ComponentUpdatesMode
        KeepStartupBoost          = $KeepStartupBoost
        KeepSidebar               = $KeepSidebar
        KeepCopilot               = $KeepCopilot
        SkipHosts                 = $SkipHosts
        SkipShortcuts             = $SkipShortcuts
        SkipBackgroundTaskGuard   = $true
        SkipProcessKill           = $true
        LogPath                   = $Sandbox.LogPath
        EdgePolicyKey             = $Sandbox.EdgePolicyKey
        EdgeWowForcelistKey       = $Sandbox.EdgeWowForcelistKey
        EdgeUpdatePolicyKey       = $Sandbox.EdgeUpdatePolicyKey
        EdgeUpdateStateKey        = $Sandbox.EdgeUpdateStateKey
        EdgeUpdateState64Key      = $Sandbox.EdgeUpdateState64Key
        EdgeUpdateClientStateKeys = @($Sandbox.EdgeUpdateClientStateKeys)
        LegacyEdgePolicyKey       = $Sandbox.LegacyEdgePolicyKey
        AutoLaunchRunKeys         = @($Sandbox.AutoLaunchRunKeys)
        HostsPath                 = $Sandbox.HostsPath
        UsersRoot                 = $Sandbox.UsersRoot
        SystemShortcutRoots       = @($Sandbox.SystemShortcutRoots)
        SkipFlushDns              = $true
        ForceEdgeRunningState     = $ForceEdgeRunningState
    }
    Write-JsonFile -Path $Sandbox.ConfigPath -Object $cfgObj
}

function Invoke-GuardOnce {
    param([hashtable]$Sandbox)
    $out = & $GuardScript -Once -ConfigPath $Sandbox.ConfigPath -PassThru
    $val = @($out | Select-Object -Last 1)
    if ($val.Count -gt 0) {
        return [int]$val[0]
    }
    return 0
}

function Wait-Until {
    param(
        [scriptblock]$Condition,
        [int]$TimeoutSeconds = 10,
        [int]$PollMs = 200
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            if (& $Condition) {
                return $true
            }
        }
        catch {
            # Transient read contention while daemon writes; keep polling
        }
        Start-Sleep -Milliseconds $PollMs
    }
    try {
        return [bool](& $Condition)
    }
    catch {
        return $false
    }
}

function Invoke-TestCase {
    param(
        [string]$Suite,
        [string]$Name,
        [scriptblock]$Body
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $sb = $null
    try {
        $sb = New-TestSandbox
        & $Body $sb
        $sw.Stop()
        $Script:PassedCount++
        $ms = [int]$sw.ElapsedMilliseconds
        $Script:TestResults += [PSCustomObject]@{
            Suite  = $Suite
            Name   = $Name
            Status = "PASS"
            Ms     = $ms
            Error  = ""
        }
        Write-Output ("[PASS] [{0}] {1} ({2} ms)" -f $Suite, $Name, $ms)
    }
    catch {
        $sw.Stop()
        $Script:FailedCount++
        $ms = [int]$sw.ElapsedMilliseconds
        $errMsg = $_.Exception.Message
        $Script:TestResults += [PSCustomObject]@{
            Suite  = $Suite
            Name   = $Name
            Status = "FAIL"
            Ms     = $ms
            Error  = $errMsg
        }
        Write-Output ("[FAIL] [{0}] {1} ({2} ms) -> {3}" -f $Suite, $Name, $ms, $errMsg)
    }
    finally {
        if ($sb) {
            Remove-TestSandbox -Sandbox $sb
        }
    }
}

# ---------------------------------------------------------------------------
# Banner
# ---------------------------------------------------------------------------
Write-Output "================================================================="
Write-Output "  puredge Automated Test Suite (PowerShell $PsVersionLabel)"
Write-Output "  Repository: $RepoRoot"
Write-Output "================================================================="
Write-Output ""

# ===========================================================================
# SUITE A - Precise Detection & Surgical Removal
# ===========================================================================

Invoke-TestCase -Suite "A" -Name "A1: Multi-profile NTP detection, full policy suite, and backups via puredge.ps1" -Body {
    param($sb)
    $idA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $idB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    $idC = "cccccccccccccccccccccccccccccccc"
    $idNonNtp = "dddddddddddddddddddddddddddddddd"

    $defaultPrefs = [ordered]@{
        extensions = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @(
                    [ordered]@{
                        active = $true
                        entry  = "chrome-extension://$idA/index.html"
                    }
                )
            }
            blocked_low_trust_policy_installs = [ordered]@{
                $idB = [ordered]@{ reason = "low_trust" }
            }
        }
    }
    Write-JsonFile -Path (Join-Path $sb.DefaultProfile "Preferences") -Object $defaultPrefs
    Write-JsonFile -Path (Join-Path $sb.UserData "Local State") -Object ([ordered]@{
        os_crypt = [ordered]@{ encrypted_key = "KEEP_THIS_KEY" }
        variations_compressed_seed = "BASE64_CLOUD_SEED"
    })

    $spSettings = [ordered]@{}
    $spSettings[$idC] = [ordered]@{
        manifest = [ordered]@{
            name                 = "Custom NTP Ext"
            chrome_url_overrides = [ordered]@{ newtab = "newtab.html" }
        }
    }
    $spSettings[$idNonNtp] = [ordered]@{
        manifest = [ordered]@{
            name = "Regular Adblocker"
        }
    }
    $p1SecurePrefs = [ordered]@{
        extensions = [ordered]@{
            settings = $spSettings
        }
        protection = [ordered]@{
            macs = [ordered]@{ hmac = "deadbeef1234567890" }
        }
    }
    $p1SpPath = Join-Path $sb.Profile1 "Secure Preferences"
    Write-JsonFile -Path $p1SpPath -Object $p1SecurePrefs
    $spHashBefore = Get-FileSha256 -Path $p1SpPath

    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    Assert-True (Test-Path $sb.ConfigPath) "config.json should be created"
    $cfg = Get-Content -Path $sb.ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $ids = @($cfg.AllowlistIds)

    Assert-True ($ids -contains $idA) "Should detect idA from Default Preferences"
    Assert-True ($ids -contains $idB) "Should detect idB from blocked_low_trust_policy_installs"
    Assert-True ($ids -contains $idC) "Should detect idC from Profile 1 Secure Preferences"
    Assert-True ($ids -notcontains $idNonNtp) "Must NOT include non-NTP extension idNonNtp"
    Assert-Equal $ids.Count 3 "Should detect exactly 3 unique NTP extension IDs"

    # Verify key new policies enforced
    $ep = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal ([int]$ep.EdgeShoppingAssistantEnabled) 0 "EdgeShoppingAssistantEnabled must be 0"
    Assert-Equal ([int]$ep.ShowMicrosoftRewards) 0 "ShowMicrosoftRewards must be 0"
    Assert-Equal ([int]$ep.NewTabPageContentEnabled) 0 "NewTabPageContentEnabled must be 0"
    Assert-Equal ([int]$ep.NewTabPageHideDefaultTopSites) 1 "NewTabPageHideDefaultTopSites must be 1"
    Assert-Equal ([int]$ep.HideFirstRunExperience) 1 "HideFirstRunExperience must be 1"
    Assert-Equal ([int]$ep.ImportOnEachLaunch) 0 "ImportOnEachLaunch must be 0"
    Assert-Equal ([int]$ep.AutoImportAtFirstRun) 4 "AutoImportAtFirstRun must be 4"
    Assert-Equal ([int]$ep.StartupBoostEnabled) 0 "StartupBoostEnabled must be 0"
    Assert-Equal ([int]$ep.BackgroundModeEnabled) 0 "BackgroundModeEnabled must be 0"
    Assert-Equal ([int]$ep.SearchbarAllowed) 0 "SearchbarAllowed must be 0"
    Assert-Equal ([int]$ep.SearchbarIsEnabledOnStartup) 0 "SearchbarIsEnabledOnStartup must be 0"
    Assert-Equal ([int]$ep.HubsSidebarEnabled) 0 "HubsSidebarEnabled must be 0"
    Assert-Equal ([int]$ep.SearchInSidebarEnabled) 2 "SearchInSidebarEnabled must be 2"
    Assert-Equal ([int]$ep.GenAILocalFoundationalModelSettings) 1 "GenAILocalFoundationalModelSettings must be 1"
    Assert-Equal ([int]$ep.Microsoft365CopilotChatIconEnabled) 0 "Microsoft365CopilotChatIconEnabled must be 0"
    Assert-Equal ([int]$ep.VisualSearchEnabled) 0 "VisualSearchEnabled must be 0"

    $eu = Get-ItemProperty -Path $sb.EdgeUpdatePolicyKey
    Assert-Equal ([int]$eu.CreateDesktopShortcutDefault) 0 "EdgeUpdate CreateDesktopShortcutDefault must be 0"
    Assert-Equal ([int]$eu."CreateDesktopShortcut{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}") 0 "EdgeUpdate Stable shortcut policy must be 0"

    $legMain = Get-ItemProperty -Path (Join-Path $sb.LegacyEdgePolicyKey "Main")
    $legTab = Get-ItemProperty -Path (Join-Path $sb.LegacyEdgePolicyKey "TabPreloader")
    Assert-Equal ([int]$legMain.AllowPrelaunch) 0 "AllowPrelaunch must be 0"
    Assert-Equal ([int]$legTab.AllowTabPreloading) 0 "AllowTabPreloading must be 0"

    # Verify ExtensionInstallAllowlist registry values
    $allowKey = Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"
    Assert-True (Test-Path $allowKey) "ExtensionInstallAllowlist key should exist"
    $allowProps = Get-ItemProperty -Path $allowKey
    $regValues = @()
    foreach ($p in $allowProps.PSObject.Properties) {
        if ($p.Name -notlike "PS*") { $regValues += [string]$p.Value }
    }
    Assert-True ($regValues -contains $idA) "Allowlist registry should contain idA"
    Assert-True ($regValues -contains $idB) "Allowlist registry should contain idB"
    Assert-True ($regValues -contains $idC) "Allowlist registry should contain idC"

    # Verify Secure Preferences hash untouched
    $spHashAfter = Get-FileSha256 -Path $p1SpPath
    Assert-Equal $spHashAfter $spHashBefore "Profile 1 Secure Preferences SHA256 must remain 100% unchanged"

    # Verify backups created (including Local_State.bak)
    $backupRoot = Join-Path $sb.InstallRoot "backups"
    Assert-True (Test-Path $backupRoot) "Backups directory should exist"
    $backupDirs = @(Get-ChildItem -Path $backupRoot -Directory)
    Assert-True ($backupDirs.Count -ge 1) "At least one timestamped backup directory should exist"
    Assert-True (Test-Path (Join-Path $backupDirs[0].FullName "hosts.bak")) "hosts.bak should exist in backup"
    Assert-True (Test-Path (Join-Path $backupDirs[0].FullName "Preferences.bak")) "Preferences.bak should exist in backup"
    Assert-True (Test-Path (Join-Path $backupDirs[0].FullName "Local_State.bak")) "Local_State.bak should exist in backup"
}

Invoke-TestCase -Suite "A" -Name "A2: Surgical ExtensionInstallForcelist scrubbing and Allowlist slot preservation" -Body {
    param($sb)
    $idNtp1 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $idNtp2 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    $idCorp = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    $idExistingAllow = "ffffffffffffffffffffffffffffffff"

    $allowKey = Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"
    New-Item -Path $allowKey -Force | Out-Null
    New-ItemProperty -Path $allowKey -Name "2" -Value $idExistingAllow -PropertyType String -Force | Out-Null

    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    New-Item -Path $flNormal -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp1;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "2" -Value "$idCorp;https://corp.example.com/update.xml" -PropertyType String -Force | Out-Null

    New-Item -Path $sb.EdgeWowForcelistKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeWowForcelistKey -Name "1" -Value "$idNtp2;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp1, $idNtp2) -SkipHosts $true -SkipShortcuts $true
    $drift = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift -gt 0) "First guard pass should detect and repair drift"

    Assert-True (Test-Path $flNormal) "Normal Forcelist key must remain when unrelated entry exists"
    $flProps = Get-ItemProperty -Path $flNormal
    Assert-True (-not ($flProps.PSObject.Properties["1"])) "Conflicting NTP Forcelist entry '1' must be removed"
    Assert-True ([bool]($flProps.PSObject.Properties["2"])) "Unrelated corp Forcelist entry '2' must be preserved"
    Assert-Equal $flProps."2" "$idCorp;https://corp.example.com/update.xml" "Corp Forcelist value must be unchanged"
    Assert-True (-not (Test-Path $sb.EdgeWowForcelistKey)) "WOW6432 Forcelist key must be deleted when 0 entries remain"

    $allowProps = Get-ItemProperty -Path $allowKey
    Assert-Equal $allowProps."2" $idExistingAllow "Existing Allowlist slot '2' must not be overwritten"
    $allowVals = @()
    foreach ($p in $allowProps.PSObject.Properties) {
        if ($p.Name -notlike "PS*") { $allowVals += [string]$p.Value }
    }
    Assert-True ($allowVals -contains $idNtp1) "Allowlist must contain idNtp1"
    Assert-True ($allowVals -contains $idNtp2) "Allowlist must contain idNtp2"

    Remove-ItemProperty -Path $flNormal -Name "2" -Force
    New-ItemProperty -Path $flNormal -Name "1" -Value $idNtp1 -PropertyType String -Force | Out-Null
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift2 -gt 0) "Re-injected Normal Forcelist conflict should be repaired"
    Assert-True (-not (Test-Path $flNormal)) "Normal Forcelist key must be deleted when no entries remain"
}

Invoke-TestCase -Suite "A" -Name "A3: Cloud/JS/ad/metrics payload purge vs empty stubs, safe components, and locked files" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $true
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    # Benign <=128 B stubs and empty dirs + essential security/media components (must NEVER be deleted)
    $seedMain = Join-Path $sb.UserData "VariationsSeedV2"
    $seedSafe = Join-Path $sb.UserData "VariationsSafeSeedV2"
    $seedRuntime = Join-Path $sb.UserData "VariationsRuntimeSeedV2"
    $seedLegacy = Join-Path $sb.UserData "Variations"
    $eadpDir = Join-Path $sb.UserData "EADPData Component"
    $domainDir = Join-Path $sb.UserData "Domain Actions"
    $widevineFile = Join-Path $sb.UserData "WidevineCdm\4.10\widevinecdm.dll"
    $pkiFile = Join-Path $sb.UserData "PKIMetadata\1.0\crs.pb"
    $tplFile = Join-Path $sb.UserData "Trust Protection Lists\1.0\list.json"

    Write-Utf8NoBom -Path $seedMain -Content ("x" * 59)
    Write-Utf8NoBom -Path $seedSafe -Content ("y" * 44)
    Write-Utf8NoBom -Path $seedRuntime -Content ("z" * 128)
    Write-Utf8NoBom -Path $seedLegacy -Content ("v" * 86)
    New-Item -ItemType Directory -Path $eadpDir -Force | Out-Null
    New-Item -ItemType Directory -Path $domainDir -Force | Out-Null
    Write-Utf8NoBom -Path $widevineFile -Content "legit-widevine-drm"
    Write-Utf8NoBom -Path $pkiFile -Content "legit-pki-roots"
    Write-Utf8NoBom -Path $tplFile -Content "legit-tracking-protection"

    $logLenBefore = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    $driftStubs = Invoke-GuardOnce -Sandbox $sb
    $logLenAfter = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }

    Assert-Equal $driftStubs 0 "Empty stubs (<=128 B) and empty dirs must produce 0 drift"
    Assert-Equal $logLenAfter $logLenBefore "guard.log must not grow when only empty stubs/dirs exist"

    # Inject real payloads across old + newly discovered sneaky JS/ad/nurturing/helper/AI/metrics dirs
    $shopDir = Join-Path $sb.UserData "Edge Shopping"
    $walletDir = Join-Path $sb.UserData "Edge Wallet"
    $entityDir = Join-Path $sb.UserData "Edge Entity Extraction"
    $sidebarDir = Join-Path $sb.UserData "Edge Sidebar"
    $notifDir = Join-Path $sb.UserData "Edge Notifications"
    $nurtDir = Join-Path $sb.UserData "Nurturing"
    $pehDir = Join-Path $sb.UserData "PlatformExperiencesHelper"
    $aiManDir = Join-Path $sb.UserData "EdgeOptimizationGuideModelsManifest"
    $metricsDir = Join-Path $sb.UserData "BrowserMetrics"

    Write-Utf8NoBom -Path $seedMain -Content ("A" * 15360)
    Write-Utf8NoBom -Path (Join-Path $eadpDir "4.0.4.27\data.txt") -Content ("B" * 4096)
    Write-Utf8NoBom -Path (Join-Path $shopDir "2.2.32.0\edge_driver.js") -Content ("S" * 4096)
    Write-Utf8NoBom -Path (Join-Path $walletDir "128.1\bnpl_driver.js") -Content ("W" * 4096)
    Write-Utf8NoBom -Path (Join-Path $entityDir "2026.12\domains_config") -Content ("E" * 2048)
    Write-Utf8NoBom -Path (Join-Path $sidebarDir "2026.2\amazon.png") -Content ("I" * 1024)
    Write-Utf8NoBom -Path (Join-Path $notifDir "0.0.0.46\arbitration_metadata.txt") -Content ("N" * 2048)
    Write-Utf8NoBom -Path (Join-Path $nurtDir "campaign_history") -Content ("C" * 1024)
    Write-Utf8NoBom -Path (Join-Path $pehDir "ecs_cache.json") -Content '{"ecs":"push"}'
    Write-Utf8NoBom -Path (Join-Path $aiManDir "2026.12\manifest.binarypb") -Content ("M" * 1024)
    Write-Utf8NoBom -Path (Join-Path $metricsDir "BrowserMetrics-1.pma") -Content ("P" * 2048)

    $driftPayloads = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftPayloads 11 "Should detect and purge 1 seed + 10 populated sneaky component/metrics dirs"
    Assert-True (-not (Test-Path $seedMain)) "15 KB VariationsSeedV2 must be purged"
    Assert-True (-not (Test-Path $eadpDir)) "EADPData Component must be purged"
    Assert-True (-not (Test-Path $shopDir)) "Edge Shopping JS injection component must be purged"
    Assert-True (-not (Test-Path $walletDir)) "Edge Wallet JS bundle component must be purged"
    Assert-True (-not (Test-Path $entityDir)) "Edge Entity Extraction component must be purged"
    Assert-True (-not (Test-Path $sidebarDir)) "Edge Sidebar cloud assets must be purged"
    Assert-True (-not (Test-Path $notifDir)) "Edge Notifications arbitration metadata must be purged"
    Assert-True (-not (Test-Path $nurtDir)) "Nurturing campaign history must be purged"
    Assert-True (-not (Test-Path $pehDir)) "PlatformExperiencesHelper ecs_cache.json must be purged"
    Assert-True (-not (Test-Path $aiManDir)) "EdgeOptimizationGuideModelsManifest must be purged"
    Assert-True (-not (Test-Path $metricsDir)) "BrowserMetrics must be purged"

    # Essential components and <=128 B stubs MUST remain untouched
    Assert-True (Test-Path $widevineFile) "WidevineCdm must NEVER be deleted"
    Assert-True (Test-Path $pkiFile) "PKIMetadata must NEVER be deleted"
    Assert-True (Test-Path $tplFile) "Trust Protection Lists must NEVER be deleted"
    Assert-True (Test-Path $seedRuntime) "128 B VariationsRuntimeSeedV2 stub must remain untouched"
    Assert-True (Test-Path $seedLegacy) "86 B Variations stub must remain untouched"

    # Locked file resilience while Edge is running
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $true -ForceEdgeRunningState "Running"
    Write-Utf8NoBom -Path $seedMain -Content ("L" * 16384)
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($seedMain, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $driftLocked = Invoke-GuardOnce -Sandbox $sb
        Assert-Equal $driftLocked 0 "Locked seed file must not crash guard or count as falsely purged"
        Assert-True (Test-Path $seedMain) "Locked file should still exist while locked"
        $logText = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8
        Assert-Contains $logText "locked" "guard.log should record warning for locked cloud seed"
    }
    finally {
        if ($fs) {
            $fs.Close()
            $fs.Dispose()
        }
    }

    $driftUnlocked = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftUnlocked 1 "Unlocked 16 KB seed must be purged on next pass"
    Assert-True (-not (Test-Path $seedMain)) "Unlocked 16 KB seed must no longer exist"
}

Invoke-TestCase -Suite "A" -Name "A4: Local State, Preferences & Profile ad-DB cleanup vs Secure Preferences & user data safety" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $localStatePath = Join-Path $sb.UserData "Local State"
    $sparePmaPath = Join-Path $sb.UserData "BrowserMetrics-spare.pma"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"
    $loginDataPath = Join-Path $sb.DefaultProfile "Login Data"
    $webPushPath = Join-Path $sb.DefaultProfile "EdgePushStorageWithWinRt\000003.log"

    # Populate Local State with os_crypt (must keep!) + variations/ecs cloud keys (must remove!)
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{
        os_crypt = [ordered]@{ encrypted_key = "DPAPI_SECRET_DO_NOT_TOUCH" }
        profile  = [ordered]@{ last_used = "Default" }
        variations_compressed_seed = "COMPRESSED_CLOUD_SEED_DATA"
        variations_seed_signature  = "SIG_DATA"
        variations_safe_compressed_seed = "SAFE_SEED"
        edge_ecs = [ordered]@{ etag = "abc123" }
    })
    Write-Utf8NoBom -Path $sparePmaPath -Content ("M" * 4096)

    # Populate Preferences with user keys (must keep!) + cloud/nurturing/ad keys (must remove!)
    $prefsData = [ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        custom_user_setting = "preserve-this-value"
        entsec_defaults_protection = [ordered]@{ enabled = $true; ntp_disabled = $true }
        edge_ux_config = [ordered]@{ campaign_id = "cn_hijack_test" }
        nurturing = [ordered]@{ last_shown = 1700000000 }
        edge_nurturing = [ordered]@{ active = $true }
        ad_platform = [ordered]@{ slot = "ntp_banner" }
        extensions = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @(
                    [ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" }
                )
            }
            blocked_low_trust_policy_installs = [ordered]@{
                $idNtp = [ordered]@{ timestamp = 1700000000 }
            }
        }
    }
    Write-JsonFile -Path $prefsPath -Object $prefsData

    # Populate profile ad/shopping/asset DBs (must remove!) + Login Data & Web Push (must keep!)
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "AdPlatform\auto_show_data.db\000003.log") -Content "ad-data"
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "Asset Store\assets.db\000003.ldb") -Content "asset-data"
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "EdgeCoupons\coupons_data.db\000038.ldb") -Content "coupon-data"
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "Nurturing\campaign_history") -Content "nurturing-data"
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "EntityExtraction\domains_config.json") -Content '{"domains":[]}'
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "EdgeHubAppUsage\EdgeHubAppUsageSQLite.db") -Content "hub-usage"
    Write-Utf8NoBom -Path $loginDataPath -Content "USER_SAVED_PASSWORDS_SQLITE"
    Write-Utf8NoBom -Path $webPushPath -Content "USER_WEB_PUSH_SUBSCRIPTION"

    $spData = [ordered]@{
        extensions = [ordered]@{
            settings = [ordered]@{
                $idNtp = [ordered]@{
                    manifest = [ordered]@{ chrome_url_overrides = [ordered]@{ newtab = "index.html" } }
                }
            }
        }
        protection = [ordered]@{ super_mac = "ABC123DEF456" }
    }
    Write-JsonFile -Path $spPath -Object $spData
    $spHashBefore = Get-FileSha256 -Path $spPath

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -SkipHosts $true -SkipShortcuts $true -ForceEdgeRunningState "Stopped"
    $drift = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift -gt 0) "Guard should clean Local State, Preferences, and profile ad caches when Edge is stopped"

    # Local State assertions
    $lsAfter = Get-Content -Path $localStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal $lsAfter.os_crypt.encrypted_key "DPAPI_SECRET_DO_NOT_TOUCH" "Local State os_crypt must be preserved"
    Assert-Equal $lsAfter.profile.last_used "Default" "Local State profile metadata must be preserved"
    Assert-True (-not ($lsAfter.PSObject.Properties["variations_compressed_seed"])) "variations_compressed_seed must be removed"
    Assert-True (-not ($lsAfter.PSObject.Properties["variations_seed_signature"])) "variations_seed_signature must be removed"
    Assert-True (-not ($lsAfter.PSObject.Properties["edge_ecs"])) "edge_ecs must be removed"
    Assert-True (-not (Test-Path $sparePmaPath)) "BrowserMetrics-spare.pma must be removed when Edge is stopped"

    # Preferences assertions
    $prefsAfter = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not ($prefsAfter.PSObject.Properties["entsec_defaults_protection"])) "entsec_defaults_protection must be removed"
    Assert-True (-not ($prefsAfter.PSObject.Properties["edge_ux_config"])) "edge_ux_config must be removed"
    Assert-True (-not ($prefsAfter.PSObject.Properties["nurturing"])) "nurturing must be removed"
    Assert-True (-not ($prefsAfter.PSObject.Properties["edge_nurturing"])) "edge_nurturing must be removed"
    Assert-True (-not ($prefsAfter.PSObject.Properties["ad_platform"])) "ad_platform must be removed"
    Assert-True (-not ($prefsAfter.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) "blocked_low_trust_policy_installs must be removed"
    Assert-Equal $prefsAfter.bookmark_bar.show_on_all_tabs $true "bookmark_bar must be preserved"
    Assert-Equal $prefsAfter.custom_user_setting "preserve-this-value" "custom_user_setting must be preserved"
    Assert-Equal $prefsAfter.extensions.chrome_url_overrides.newtab[0].entry "chrome-extension://$idNtp/index.html" "newtab override must be preserved"

    # Profile ad/shopping dirs purged; user passwords & web push preserved
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "AdPlatform"))) "Default\AdPlatform must be purged"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "Asset Store"))) "Default\Asset Store must be purged"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "EdgeCoupons"))) "Default\EdgeCoupons must be purged"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "Nurturing"))) "Default\Nurturing must be purged"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "EntityExtraction"))) "Default\EntityExtraction must be purged"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "EdgeHubAppUsage"))) "Default\EdgeHubAppUsage must be purged"
    Assert-True (Test-Path $loginDataPath) "User Login Data (passwords) must NEVER be deleted"
    Assert-True (Test-Path $webPushPath) "User Web Push storage must NEVER be deleted"

    $spHashAfter = Get-FileSha256 -Path $spPath
    Assert-Equal $spHashAfter $spHashBefore "Secure Preferences SHA256 must be 100% unchanged"
}

Invoke-TestCase -Suite "A" -Name "A5: 9-domain hosts precision, partial tampering repair, idempotency, and Store preservation" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $false -SkipShortcuts $true
    $drift1 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift1 -gt 0) "First pass should write hosts block"

    $hostsText1 = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsText1 "# >>> puredge cloud-config block >>>" "Start marker should be present"
    foreach ($dom in @(
        "config.edge.skype.com",
        "edgeassetservice.azureedge.net",
        "browser.events.data.microsoft.com",
        "functional.events.data.microsoft.com",
        "self.events.data.microsoft.com",
        "ris.api.iris.microsoft.com",
        "arc.msn.com",
        "ntp.msn.com",
        "shopping.microsoft.com"
    )) {
        Assert-Contains $hostsText1 "0.0.0.0 $dom" "$dom should be blocked"
    }
    Assert-Contains $hostsText1 "# <<< puredge cloud-config block <<<" "End marker should be present"
    Assert-Contains $hostsText1 "127.0.0.1 localhost" "Unrelated localhost entry must be preserved"
    Assert-Contains $hostsText1 "10.0.0.5 internal.corp.local" "Unrelated custom host entry must be preserved"
    Assert-NotContains $hostsText1 "edge.microsoft.com" "edge.microsoft.com must NEVER be blocked"

    # Second pass must be idempotent
    $hostsHash1 = Get-FileSha256 -Path $sb.HostsPath
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    $hostsHash2 = Get-FileSha256 -Path $sb.HostsPath
    Assert-Equal $drift2 0 "Second pass on intact hosts must produce 0 drift"
    Assert-Equal $hostsHash2 $hostsHash1 "hosts file bytes must not change on idempotent pass"

    # Partial tampering: delete shopping.microsoft.com and browser.events.data.microsoft.com
    $tampered = $hostsText1 -replace "(?m)^0\.0\.0\.0 shopping\.microsoft\.com\r?\n?", ""
    $tampered = $tampered -replace "(?m)^0\.0\.0\.0 browser\.events\.data\.microsoft\.com\r?\n?", ""
    Write-Utf8NoBom -Path $sb.HostsPath -Content $tampered
    $drift3 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift3 1 "Partial hosts tampering must be detected as 1 drift item"

    $hostsText3 = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsText3 "0.0.0.0 shopping.microsoft.com" "Removed shopping domain must be restored"
    Assert-Contains $hostsText3 "0.0.0.0 browser.events.data.microsoft.com" "Removed telemetry domain must be restored"
    Assert-Contains $hostsText3 "10.0.0.5 internal.corp.local" "Unrelated host must still be preserved"
    $markerCount = ([regex]::Matches($hostsText3, [regex]::Escape("# >>> puredge cloud-config block >>>"))).Count
    Assert-Equal $markerCount 1 "Must NOT accumulate duplicate marker blocks after partial repair"
}

Invoke-TestCase -Suite "A" -Name "A6: Shortcut precision, source-location strip, <260 char limit, and non-Edge preservation" -Body {
    param($sb)
    $edgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    $edgeLongLnk = Join-Path $sb.SystemShortcutRoots[0] "Edge LongArgs.lnk"
    $notepadLnk = Join-Path $sb.UserDesktop "Notepad.lnk"

    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default" --source-shortcut-location=1'
    $longPadding = "x" * 120
    New-TestShortcut -ShortcutPath $edgeLongLnk -TargetPath $sb.FakeEdgeExe -Arguments ('--profile-directory="Profile 1" --extra-long-flag=' + $longPadding)
    New-TestShortcut -ShortcutPath $notepadLnk -TargetPath "C:\Windows\System32\notepad.exe" -Arguments "C:\notes.txt"

    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $false
    $drift1 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift1 -gt 0) "First pass should patch Edge shortcuts"

    $edgeArgs = Get-ShortcutArguments -ShortcutPath $edgeLnk
    Assert-NotContains $edgeArgs "--source-shortcut-location" "--source-shortcut-location must be stripped"
    Assert-Contains $edgeArgs '--profile-directory="Default"' "Profile directory arg must be preserved"
    Assert-Contains $edgeArgs "--disable-features=msPreventTabUpdateNTPHijack" "Disable features flag must be added"
    Assert-Contains $edgeArgs "msExtensionRevocationViaOmaha" "Disable features flag must not be truncated"
    Assert-True ($edgeArgs.Length -lt 260) "Edge shortcut args must stay under 260 chars"

    $longArgs = Get-ShortcutArguments -ShortcutPath $edgeLongLnk
    Assert-Contains $longArgs "--disable-features=msPreventTabUpdateNTPHijack" "Long-args Edge shortcut must still receive disable-features"
    Assert-Contains $longArgs "msExtensionRevocationViaOmaha" "Long-args Edge shortcut disable-features must not be truncated"
    Assert-True ($longArgs.Length -lt 260) "Long-args Edge shortcut args must stay under 260 chars"

    $notepadArgs = Get-ShortcutArguments -ShortcutPath $notepadLnk
    Assert-Equal $notepadArgs "C:\notes.txt" "Non-Edge shortcut must remain completely untouched"

    $drift2 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift2 0 "Second pass on patched shortcuts must produce 0 drift"
}

Invoke-TestCase -Suite "A" -Name "A7: Post-close stealth persistence (AutoLaunch Run keys, EdgeUpdate usagestats & 64-bit ECS)" -Body {
    param($sb)
    # Seed Run key with MicrosoftEdgeAutoLaunch_* + headless msedge + unrelated legit app
    New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_ABC123DEF" -Value '"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --no-startup-window --win-session-start' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "SneakyEdgeStart" -Value '"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --no-startup-window' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "LegitUserApp" -Value '"C:\Tools\MyApp.exe" --minimized' -PropertyType String -Force | Out-Null

    # Seed both 32-bit and 64-bit EdgeUpdate ECS state caches (create parent before ClientState subkeys!)
    if (-not (Test-Path $sb.EdgeUpdateStateKey)) { New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null }
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "etag32" -PropertyType String -Force | Out-Null
    if (-not (Test-Path $sb.EdgeUpdateState64Key)) { New-Item -Path $sb.EdgeUpdateState64Key -Force | Out-Null }
    New-ItemProperty -Path $sb.EdgeUpdateState64Key -Name "LastECSETag" -Value "etag64" -PropertyType String -Force | Out-Null

    # Seed EdgeUpdate ClientState (usagestats=1) & ClientStateMedium (missing usagestats)
    $csApp1 = Join-Path $sb.EdgeUpdateClientStateKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
    $csmApp1 = Join-Path $sb.EdgeUpdateClientStateMediumKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
    if (-not (Test-Path $csApp1)) { New-Item -Path $csApp1 -Force | Out-Null }
    New-ItemProperty -Path $csApp1 -Name "usagestats" -Value 1 -PropertyType DWord -Force | Out-Null
    if (-not (Test-Path $csmApp1)) { New-Item -Path $csmApp1 -Force | Out-Null }

    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $true
    $drift1 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift1 -gt 0) "Guard must detect and neutralize stealth Run keys, usagestats, and ECS caches"

    $runProps = Get-ItemProperty -Path $sb.AutoLaunchRunKey
    Assert-True (-not ($runProps.PSObject.Properties["MicrosoftEdgeAutoLaunch_ABC123DEF"])) "MicrosoftEdgeAutoLaunch_* must be scrubbed"
    Assert-True (-not ($runProps.PSObject.Properties["SneakyEdgeStart"])) "Headless --no-startup-window Run entry must be scrubbed"
    Assert-Equal $runProps.LegitUserApp '"C:\Tools\MyApp.exe" --minimized' "Unrelated startup app must be preserved"

    $csProps = Get-ItemProperty -Path $csApp1
    $csmProps = Get-ItemProperty -Path $csmApp1
    Assert-Equal ([int]$csProps.usagestats) 0 "ClientState usagestats must be forced to 0"
    Assert-Equal ([int]$csmProps.usagestats) 0 "ClientStateMedium usagestats must be set to 0"

    $eu32 = Get-ItemProperty -Path $sb.EdgeUpdateStateKey -ErrorAction SilentlyContinue
    $eu64 = Get-ItemProperty -Path $sb.EdgeUpdateState64Key -ErrorAction SilentlyContinue
    Assert-True (-not ($eu32 -and ($eu32.PSObject.Properties["LastECSETag"]))) "32-bit EdgeUpdate LastECSETag must be cleared"
    Assert-True (-not ($eu64 -and ($eu64.PSObject.Properties["LastECSETag"]))) "64-bit EdgeUpdate LastECSETag must be cleared"

    # Second pass must be 0 drift
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift2 0 "Second pass after stealth cleanup must produce 0 drift"
}

Invoke-TestCase -Suite "A" -Name "A8: Opt-out flags (-KeepStartupBoost, -KeepSidebar, -KeepCopilot) and live mode switch" -Body {
    param($sb)
    # 1. Install full default lockdown first
    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -SkipHosts `
        -SkipShortcuts `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    $epBefore = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal ([int]$epBefore.StartupBoostEnabled) 0 "Default mode must disable StartupBoost"
    Assert-Equal ([int]$epBefore.HubsSidebarEnabled) 0 "Default mode must disable HubsSidebar"
    Assert-Equal ([int]$epBefore.GenAILocalFoundationalModelSettings) 1 "Default mode must block local GenAI models"

    # Seed opt-out protected artifacts + always-blocked Shopping artifact
    New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_KEEP" -Value '"msedge.exe" --no-startup-window' -PropertyType String -Force | Out-Null
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "Edge Sidebar\2026\icon.png") -Content "keep-sidebar"
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "EdgeOptimizationGuideModelsManifest\2026\m.pb") -Content "keep-ai"
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "EdgeHubAppUsage\db.sqlite") -Content "keep-hub"
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "Edge Shopping\2.2\edge_driver.js") -Content "kill-shopping"

    # 2. Re-run with -KeepStartupBoost -KeepSidebar -KeepCopilot
    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -KeepStartupBoost `
        -KeepSidebar `
        -KeepCopilot `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -SkipHosts `
        -SkipShortcuts `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    $epAfter = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-True (-not ($epAfter.PSObject.Properties["StartupBoostEnabled"])) "StartupBoostEnabled must be removed on -KeepStartupBoost"
    Assert-True (-not ($epAfter.PSObject.Properties["BackgroundModeEnabled"])) "BackgroundModeEnabled must be removed on -KeepStartupBoost"
    Assert-True (-not ($epAfter.PSObject.Properties["HubsSidebarEnabled"])) "HubsSidebarEnabled must be removed on -KeepSidebar"
    Assert-True (-not ($epAfter.PSObject.Properties["GenAILocalFoundationalModelSettings"])) "GenAI policy must be removed on -KeepCopilot"
    Assert-True (-not ($epAfter.PSObject.Properties["Microsoft365CopilotChatIconEnabled"])) "Copilot icon policy must be removed on -KeepCopilot"

    # Core cloud-config / shopping / ads policies MUST remain active
    Assert-Equal ([int]$epAfter.ExperimentationAndConfigurationServiceControl) 0 "ECS policy must stay active"
    Assert-Equal ([int]$epAfter.EdgeShoppingAssistantEnabled) 0 "EdgeShoppingAssistantEnabled must stay active"
    Assert-Equal ([int]$epAfter.ImportOnEachLaunch) 0 "ImportOnEachLaunch must stay active"

    # Opt-out artifacts preserved; Edge Shopping still purged
    $runAfter = Get-ItemProperty -Path $sb.AutoLaunchRunKey
    Assert-True ([bool]($runAfter.PSObject.Properties["MicrosoftEdgeAutoLaunch_KEEP"])) "AutoLaunch must be preserved with -KeepStartupBoost"
    Assert-True (Test-Path (Join-Path $sb.UserData "Edge Sidebar\2026\icon.png")) "Edge Sidebar must be preserved with -KeepSidebar"
    Assert-True (Test-Path (Join-Path $sb.UserData "EdgeOptimizationGuideModelsManifest\2026\m.pb")) "AI manifest must be preserved with -KeepCopilot"
    Assert-True (Test-Path (Join-Path $sb.DefaultProfile "EdgeHubAppUsage\db.sqlite")) "EdgeHubAppUsage must be preserved with -KeepSidebar"
    Assert-True (-not (Test-Path (Join-Path $sb.UserData "Edge Shopping"))) "Edge Shopping must STILL be purged"

    # Idempotent guard pass under opt-out mode
    $driftOpt = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftOpt 0 "Guard pass under opt-out mode must produce 0 drift"
}

# ===========================================================================
# SUITE B - Continuous Cloud-Config Blocking During Live Edge Lifecycle
# ===========================================================================

Invoke-TestCase -Suite "B" -Name "B1+B2: Running Edge blocks live drift while protecting open DBs; Stopped Edge cleans them" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $localStatePath = Join-Path $sb.UserData "Local State"
    $sparePmaPath = Join-Path $sb.UserData "BrowserMetrics-spare.pma"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"
    $edgeLnk = Join-Path $sb.UserTaskbar "Microsoft Edge.lnk"

    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{ os_crypt = [ordered]@{ key = "safe" } })
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    })
    Write-JsonFile -Path $spPath -Object ([ordered]@{ protection = [ordered]@{ mac = "immutable-hmac-token" } })
    $spHashInitial = Get-FileSha256 -Path $spPath

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Running"
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    # --- Simulate tampering WHILE Edge is RUNNING ---
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExperimentationAndConfigurationServiceControl" -Value 2 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "StartupBoostEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    Remove-ItemProperty -Path $sb.EdgePolicyKey -Name "ChromeVariations" -Force
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExtensionManifestV2Availability" -Value "corrupted-string" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdatePolicyKey -Name "CreateDesktopShortcutDefault" -Value 1 -PropertyType DWord -Force | Out-Null

    New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_LIVE1" -Value '"msedge.exe" --no-startup-window' -PropertyType String -Force | Out-Null

    if (-not (Test-Path $sb.EdgeUpdateStateKey)) { New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null }
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "etag-live-1" -PropertyType String -Force | Out-Null

    $csApp = Join-Path $sb.EdgeUpdateClientStateKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
    if (-not (Test-Path $csApp)) { New-Item -Path $csApp -Force | Out-Null }
    New-ItemProperty -Path $csApp -Name "usagestats" -Value 1 -PropertyType DWord -Force | Out-Null

    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    New-Item -Path $flNormal -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null

    Write-Utf8NoBom -Path $sb.HostsPath -Content "127.0.0.1 localhost`r`n"
    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments "--source-shortcut-location=2"

    $seedPath = Join-Path $sb.UserData "VariationsSeedV2"
    $eadpPath = Join-Path $sb.UserData "EADPData Component"
    $shopPath = Join-Path $sb.UserData "Edge Shopping"
    $pehPath = Join-Path $sb.UserData "PlatformExperiencesHelper"
    Write-Utf8NoBom -Path $seedPath -Content ("S" * 16384)
    Write-Utf8NoBom -Path (Join-Path $eadpPath "4.0.4.27\data.txt") -Content ("E" * 8192)
    Write-Utf8NoBom -Path (Join-Path $shopPath "2.2\edge_driver.js") -Content ("J" * 4096)
    Write-Utf8NoBom -Path (Join-Path $pehPath "ecs_cache.json") -Content '{"campaign":1}'

    # Inject files that MUST wait until Edge stops (Local State, Preferences, BrowserMetrics-spare, profile DBs)
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{
        os_crypt = [ordered]@{ key = "safe" }
        variations_compressed_seed = "LIVE_SEED"
    })
    Write-Utf8NoBom -Path $sparePmaPath -Content ("P" * 2048)
    Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "AdPlatform\auto_show_data.db\000003.log") -Content "live-ad"
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        entsec_defaults_protection = [ordered]@{ triggered = $true }
        nurturing = [ordered]@{ promo = $true }
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
            blocked_low_trust_policy_installs = [ordered]@{ $idNtp = $true }
        }
    })
    $prefsHashWhileRunning = Get-FileSha256 -Path $prefsPath
    $lsHashWhileRunning = Get-FileSha256 -Path $localStatePath

    $driftRunning = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($driftRunning -ge 12) "Guard must repair all live drift items while Edge runs"

    $ep = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal ([int]$ep.ExperimentationAndConfigurationServiceControl) 0 "ECS policy must be restored"
    Assert-Equal ([int]$ep.EdgeShoppingAssistantEnabled) 0 "Shopping policy must be restored"
    Assert-Equal ([int]$ep.StartupBoostEnabled) 0 "StartupBoost policy must be restored"
    Assert-Equal ([int]$ep.ChromeVariations) 2 "ChromeVariations must be restored"
    Assert-Equal ([int]$ep.ExtensionManifestV2Availability) 2 "Corrupted string policy must be repaired to DWord 2"

    $eu = Get-ItemProperty -Path $sb.EdgeUpdatePolicyKey
    Assert-Equal ([int]$eu.CreateDesktopShortcutDefault) 0 "CreateDesktopShortcutDefault must be restored"
    Assert-Equal ([int](Get-ItemProperty -Path $csApp).usagestats) 0 "usagestats must be forced to 0"

    $runProps = Get-ItemProperty -Path $sb.AutoLaunchRunKey -ErrorAction SilentlyContinue
    Assert-True (-not ($runProps -and ($runProps.PSObject.Properties["MicrosoftEdgeAutoLaunch_LIVE1"]))) "AutoLaunch must be scrubbed live"

    Assert-True (-not (Test-Path $flNormal)) "Re-injected Forcelist must be removed"
    Assert-True (-not (Test-Path $seedPath)) "VariationsSeedV2 must be purged live"
    Assert-True (-not (Test-Path $eadpPath)) "EADPData must be purged live"
    Assert-True (-not (Test-Path $shopPath)) "Edge Shopping JS must be purged live"
    Assert-True (-not (Test-Path $pehPath)) "PlatformExperiencesHelper ecs_cache must be purged live"

    # CRITICAL: Open-profile files MUST NOT be edited while Edge is running!
    Assert-Equal (Get-FileSha256 -Path $prefsPath) $prefsHashWhileRunning "Preferences must NOT be modified while Edge runs"
    Assert-Equal (Get-FileSha256 -Path $localStatePath) $lsHashWhileRunning "Local State must NOT be modified while Edge runs"
    Assert-True (Test-Path $sparePmaPath) "BrowserMetrics-spare.pma must wait until Edge stops"
    Assert-True (Test-Path (Join-Path $sb.DefaultProfile "AdPlatform")) "Profile AdPlatform DB must wait until Edge stops"
    Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences must remain unchanged"

    # --- B2: Edge transitions Running -> Stopped ---
    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Stopped"
    $driftStopped = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftStopped 4 "Stopped pass should clean Local State + BrowserMetrics-spare + AdPlatform + Preferences (4 items)"

    $prefsCleaned = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not ($prefsCleaned.PSObject.Properties["entsec_defaults_protection"])) "entsec_defaults_protection must be cleaned"
    Assert-True (-not ($prefsCleaned.PSObject.Properties["nurturing"])) "nurturing must be cleaned"
    Assert-True (-not ($prefsCleaned.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) "blocked_low_trust_policy_installs must be cleaned"

    $lsCleaned = Get-Content -Path $localStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not ($lsCleaned.PSObject.Properties["variations_compressed_seed"])) "Local State variations seed must be cleaned"
    Assert-Equal $lsCleaned.os_crypt.key "safe" "Local State os_crypt must remain intact"
    Assert-True (-not (Test-Path $sparePmaPath)) "BrowserMetrics-spare.pma must be cleaned"
    Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "AdPlatform"))) "Profile AdPlatform must be cleaned"
    Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences must STILL be 100% unchanged"
}

Invoke-TestCase -Suite "B" -Name "B3: Live -Watch continuous daemon neutralizes 3 successive attack waves" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $localStatePath = Join-Path $sb.UserData "Local State"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"
    $edgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    $seedPath = Join-Path $sb.UserData "VariationsSeedV2"
    $eadpPath = Join-Path $sb.UserData "EADPData Component"
    $shopPath = Join-Path $sb.UserData "Edge Shopping"
    $pehPath = Join-Path $sb.UserData "PlatformExperiencesHelper"
    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"

    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{ os_crypt = [ordered]@{ key = "watch-safe" } })
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    })
    Write-JsonFile -Path $spPath -Object ([ordered]@{ protection = [ordered]@{ mac = "watch-test-immutable" } })
    $spHashInitial = Get-FileSha256 -Path $spPath

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Running"
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    $watchArgs = @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", "`"$GuardScript`"",
        "-Watch",
        "-IntervalSeconds", "1",
        "-ConfigPath", "`"$($sb.ConfigPath)`""
    )
    $proc = $null
    try {
        $proc = Start-Process -FilePath $CurrentShellExe -ArgumentList $watchArgs -WindowStyle Hidden -PassThru

        $started = Wait-Until -TimeoutSeconds 10 -Condition {
            if (-not (Test-Path $sb.LogPath)) { return $false }
            $txt = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            return ($txt -and ($txt -like "*started in continuous watch mode*"))
        }
        Assert-True $started "Watcher daemon must start and log startup message"
        Assert-True (-not $proc.HasExited) "Watcher daemon process must remain alive"

        # ---- WAVE 1: Policy reverts + 16 KB VariationsSeedV2 + EADPData + Edge Shopping + PlatformExperiencesHelper ----
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExperimentationAndConfigurationServiceControl" -Value 2 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "StartupBoostEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
        Write-Utf8NoBom -Path $seedPath -Content ("W" * 16384)
        Write-Utf8NoBom -Path (Join-Path $eadpPath "4.0.4.28\data.txt") -Content ("P" * 4096)
        Write-Utf8NoBom -Path (Join-Path $shopPath "2.2\edge_driver.js") -Content ("J" * 4096)
        Write-Utf8NoBom -Path (Join-Path $pehPath "ecs_cache.json") -Content '{"ecs":1}'

        $wave1Ok = Wait-Until -TimeoutSeconds 10 -Condition {
            $ep = Get-ItemProperty -Path $sb.EdgePolicyKey -ErrorAction SilentlyContinue
            if (-not $ep) { return $false }
            $pOk = ([int]$ep.ExperimentationAndConfigurationServiceControl -eq 0) -and
                   ([int]$ep.EdgeShoppingAssistantEnabled -eq 0) -and
                   ([int]$ep.StartupBoostEnabled -eq 0)
            $cOk = (-not (Test-Path $seedPath)) -and (-not (Test-Path $eadpPath)) -and (-not (Test-Path $shopPath)) -and (-not (Test-Path $pehPath))
            return ($pOk -and $cOk)
        }
        Assert-True $wave1Ok "Wave 1 (policies + seed + EADPData + Edge Shopping + PlatformExperiencesHelper) must be neutralized"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 1"

        # ---- WAVE 2: Shortcut overwrite + hosts wipe + Forcelist + AutoLaunch Run key + EdgeUpdate usagestats ----
        New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments "--source-shortcut-location=3"
        Write-Utf8NoBom -Path $sb.HostsPath -Content "127.0.0.1 localhost`r`n"
        New-Item -Path $flNormal -Force | Out-Null
        New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
        New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
        New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_WAVE2" -Value '"msedge.exe" --no-startup-window' -PropertyType String -Force | Out-Null
        $csApp = Join-Path $sb.EdgeUpdateClientStateKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
        New-Item -Path $csApp -Force | Out-Null
        New-ItemProperty -Path $csApp -Name "usagestats" -Value 1 -PropertyType DWord -Force | Out-Null

        $wave2Ok = Wait-Until -TimeoutSeconds 10 -Condition {
            $lnkNow = Get-ShortcutArguments -ShortcutPath $edgeLnk
            $lnkOk = ($lnkNow -like "*msPreventTabUpdateNTPHijack*") -and ($lnkNow -notlike "*--source-shortcut-location*")
            $hTxt = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            $hOk = $hTxt -and ($hTxt -like "*0.0.0.0 config.edge.skype.com*") -and ($hTxt -like "*0.0.0.0 shopping.microsoft.com*") -and ($hTxt -like "*0.0.0.0 browser.events.data.microsoft.com*")
            $flOk = (-not (Test-Path $flNormal))
            $rkProps = Get-ItemProperty -Path $sb.AutoLaunchRunKey -ErrorAction SilentlyContinue
            $rkOk = (-not ($rkProps -and ($rkProps.PSObject.Properties["MicrosoftEdgeAutoLaunch_WAVE2"])))
            $csProps = Get-ItemProperty -Path $csApp -ErrorAction SilentlyContinue
            $csOk = ($csProps -and ([int]$csProps.usagestats -eq 0))
            return ($lnkOk -and $hOk -and $flOk -and $rkOk -and $csOk)
        }
        Assert-True $wave2Ok "Wave 2 (shortcut + 9-domain hosts + Forcelist + AutoLaunch + usagestats) must be neutralized"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 2"

        # ---- WAVE 3: Switch to Stopped + inject Preferences, Local State & Profile EdgeCoupons ----
        Write-JsonFile -Path $localStatePath -Object ([ordered]@{
            os_crypt = [ordered]@{ key = "watch-safe" }
            variations_compressed_seed = "WAVE3_SEED"
        })
        Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "EdgeCoupons\coupons_data.db\001.ldb") -Content "wave3-coupon"
        Write-JsonFile -Path $prefsPath -Object ([ordered]@{
            bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
            entsec_defaults_protection = [ordered]@{ wave = 3 }
            edge_ux_config = [ordered]@{ wave = 3 }
            nurturing = [ordered]@{ wave = 3 }
            extensions   = [ordered]@{
                chrome_url_overrides = [ordered]@{
                    newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
                }
                blocked_low_trust_policy_installs = [ordered]@{ $idNtp = "blocked" }
            }
        })
        Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Stopped"

        $wave3Ok = Wait-Until -TimeoutSeconds 10 -Condition {
            $pRaw = Get-Content -Path $prefsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            $lsRaw = Get-Content -Path $localStatePath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ((-not $pRaw) -or (-not $lsRaw)) { return $false }
            $pObj = $pRaw | ConvertFrom-Json
            $lsObj = $lsRaw | ConvertFrom-Json
            if ((-not $pObj) -or (-not $lsObj)) { return $false }
            $noEntsec = -not ($pObj.PSObject.Properties["entsec_defaults_protection"])
            $noNurt = -not ($pObj.PSObject.Properties["nurturing"])
            $noBlt = -not (($pObj.PSObject.Properties["extensions"]) -and ($pObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"]))
            $noLsSeed = -not ($lsObj.PSObject.Properties["variations_compressed_seed"])
            $noCoupons = -not (Test-Path (Join-Path $sb.DefaultProfile "EdgeCoupons"))
            return ($noEntsec -and $noNurt -and $noBlt -and $noLsSeed -and $noCoupons)
        }
        Assert-True $wave3Ok "Wave 3 (Preferences + Local State + EdgeCoupons cleanup on Edge stop) must be neutralized"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 3"
        Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences SHA256 must remain unchanged through all 3 waves"

        $logContent = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8
        Assert-Contains $logContent "[DRIFT] Removed stealth Edge auto-launch Run entry" "guard.log should record AutoLaunch scrub"
        Assert-Contains $logContent "[DRIFT] Disabled EdgeUpdate background telemetry usagestats=0" "guard.log should record usagestats fix"
        Assert-Contains $logContent "[DRIFT] Cleaned cloud/variations keys from" "guard.log should record Local State cleanup"
    }
    finally {
        if ($proc -and (-not $proc.HasExited)) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            $proc.WaitForExit(5000) | Out-Null
        }
    }
}

# ===========================================================================
# SUITE C - Idempotency, Status, Uninstall, ASCII & Multi-Shell Compatibility
# ===========================================================================

Invoke-TestCase -Suite "C" -Name "C1: Idempotent second pass (0 drift), -Status output, and clean -Uninstall" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $edgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default" --source-shortcut-location=1'

    Write-JsonFile -Path (Join-Path $sb.DefaultProfile "Preferences") -Object ([ordered]@{
        extensions = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    })

    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    $logSizeBefore = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    $driftSecond = Invoke-GuardOnce -Sandbox $sb
    $logSizeAfter = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    Assert-Equal $driftSecond 0 "Idempotent second pass must return 0 drift"
    Assert-Equal $logSizeAfter $logSizeBefore "Idempotent second pass must not write spurious log lines"

    $statusLines = & $EngineScript `
        -Status `
        -SkipScheduledTask `
        -SkipProcessKill `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys
    $statusText = ($statusLines -join "`n")
    Assert-Contains $statusText "Managed Edge policies active: 64/64" "-Status should report all 64/64 managed Edge policies active"
    Assert-Contains $statusText "[OK]   EdgeShoppingAssistantEnabled = 0" "-Status should report Shopping policy"
    Assert-Contains $statusText "[OK]   StartupBoostEnabled = 0" "-Status should report StartupBoost policy"
    Assert-Contains $statusText "[BLOCKED] shopping.microsoft.com" "-Status should report blocked shopping domain"
    Assert-Contains $statusText "[OK]      edge.microsoft.com" "-Status should confirm Add-ons Store kept open"
    Assert-Contains $statusText "[CLEAN]   MicrosoftEdgeAutoLaunch Run key" "-Status should report clean AutoLaunch"

    & $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots | Out-Null

    Assert-True (-not (Test-Path $sb.EdgePolicyKey)) "Empty EdgePolicyKey created by puredge must be removed on uninstall"
    Assert-True (-not (Test-Path (Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"))) "ExtensionInstallAllowlist created by puredge must be removed on uninstall"
    Assert-True (-not (Test-Path $sb.EdgeUpdatePolicyKey)) "Empty EdgeUpdatePolicyKey created by puredge must be removed on uninstall"
    Assert-True (-not (Test-Path $sb.LegacyEdgePolicyKey)) "Empty LegacyEdgePolicyKey created by puredge must be removed on uninstall"

    $hostsAfter = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-NotContains $hostsAfter "config.edge.skype.com" "puredge hosts block must be removed on uninstall"
    Assert-NotContains $hostsAfter "shopping.microsoft.com" "puredge shopping hosts block must be removed on uninstall"
    Assert-NotContains $hostsAfter "browser.events.data.microsoft.com" "puredge telemetry hosts block must be removed on uninstall"
    Assert-Contains $hostsAfter "127.0.0.1 localhost" "Unrelated hosts entry must remain after uninstall"
    Assert-Contains $hostsAfter "10.0.0.5 internal.corp.local" "Unrelated custom host must remain after uninstall"

    $lnkRestored = Get-ShortcutArguments -ShortcutPath $edgeLnk
    Assert-Equal $lnkRestored '--profile-directory="Default" --source-shortcut-location=1' "Tracked shortcut must be restored to exact pre-puredge arguments on uninstall"

    Assert-True (-not (Test-Path $sb.ConfigPath)) "config.json must be removed on uninstall"
    Assert-True (-not (Test-Path (Join-Path $sb.InstallRoot "rollback-state.json"))) "rollback-state.json must be removed on uninstall"
    Assert-True (-not (Test-Path (Join-Path $sb.InstallRoot "puredge-guard.ps1"))) "Staged guard script must be removed on uninstall"
    Assert-True (Test-Path (Join-Path $sb.InstallRoot "backups")) "Backups directory must be preserved on uninstall"
}

Invoke-TestCase -Suite "C" -Name "C3: Faithful full rollback of pre-existing policies, Allowlist/Forcelist, ClientState, Run keys, hosts, shortcuts & JSON keys" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $idPreAllow = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    $idCorpForce = "cccccccccccccccccccccccccccccccc"

    # 1. Seed pre-existing custom policy values & Allowlist/Forcelist
    New-Item -Path $sb.EdgePolicyKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "DiagnosticData" -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "HubsSidebarEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "CustomOrgPolicy" -Value "keep-me" -PropertyType String -Force | Out-Null

    $allowKey = Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"
    New-Item -Path $allowKey -Force | Out-Null
    New-ItemProperty -Path $allowKey -Name "1" -Value $idPreAllow -PropertyType String -Force | Out-Null

    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    New-Item -Path $flNormal -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "2" -Value "$idCorpForce;https://corp.example.com/crx" -PropertyType String -Force | Out-Null

    New-Item -Path $sb.EdgeWowForcelistKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeWowForcelistKey -Name "1" -Value $idNtp -PropertyType String -Force | Out-Null

    New-Item -Path $sb.EdgeUpdatePolicyKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdatePolicyKey -Name "CreateDesktopShortcutDefault" -Value 1 -PropertyType DWord -Force | Out-Null

    $legacyMain = Join-Path $sb.LegacyEdgePolicyKey "Main"
    New-Item -Path $legacyMain -Force | Out-Null
    New-ItemProperty -Path $legacyMain -Name "AllowPrelaunch" -Value 1 -PropertyType DWord -Force | Out-Null

    # 2. Seed EdgeUpdate ECS cache & ClientState / ClientStateMedium usagestats
    New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "etag-orig-123" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "ECSExpiryTime" -Value 987654321 -PropertyType DWord -Force | Out-Null

    $csApp = Join-Path $sb.EdgeUpdateClientStateKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
    $csmApp = Join-Path $sb.EdgeUpdateClientStateMediumKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"
    New-Item -Path $csApp -Force | Out-Null
    New-Item -Path $csmApp -Force | Out-Null
    New-ItemProperty -Path $csApp -Name "usagestats" -Value 1 -PropertyType DWord -Force | Out-Null

    # 3. Seed AutoLaunch Run key
    New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
    $origRunVal = '"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --no-startup-window --win-session-start'
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_ORIG" -Value $origRunVal -PropertyType String -Force | Out-Null

    # 4. Seed hosts with a pre-existing user-owned domain (arc.msn.com)
    $origHosts = "127.0.0.1 localhost`r`n0.0.0.0 arc.msn.com`r`n10.0.0.5 internal.corp.local`r`n"
    Write-Utf8NoBom -Path $sb.HostsPath -Content $origHosts
    $origHostsHash = Get-FileSha256 -Path $sb.HostsPath

    # 5. Seed shortcuts (custom --disable-features + long args that exceed 259 chars when patched)
    $lnkCustom = Join-Path $sb.UserDesktop "Edge Custom.lnk"
    $origCustomArgs = '--profile-directory="Default" --source-shortcut-location=1 --disable-features=UserCustomFeat'
    New-TestShortcut -ShortcutPath $lnkCustom -TargetPath $sb.FakeEdgeExe -Arguments $origCustomArgs

    $lnkLong = Join-Path $sb.UserTaskbar "Edge Long.lnk"
    $origLongArgs = '--profile-directory="Default" --proxy-server="http://proxy.corp.local:8080" --user-agent="CustomAgent/1.0" --lang=en-US'
    New-TestShortcut -ShortcutPath $lnkLong -TargetPath $sb.FakeEdgeExe -Arguments $origLongArgs

    # 6. Seed Local State & Preferences
    $lsPath = Join-Path $sb.UserData "Local State"
    Write-JsonFile -Path $lsPath -Object ([ordered]@{
        os_crypt = [ordered]@{ encrypted_key = "KEEP_OS_CRYPT" }
        variations_compressed_seed = "ORIG_SEED_VALUE"
        edge_ecs = [ordered]@{ etag = "orig-ecs"; count = 3 }
    })
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        user_theme = "dark"
        nurturing = [ordered]@{ campaign = "orig-camp" }
        entsec_defaults_protection = [ordered]@{ enabled = $true }
        extensions = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
            blocked_low_trust_policy_installs = @($idNtp)
        }
    })

    # Step 1: Full install
    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    # Verify install mutated everything as expected
    Assert-Equal ([int](Get-ItemProperty -Path $sb.EdgePolicyKey).DiagnosticData) 0 "Install must override DiagnosticData to 0"
    Assert-Equal ([int](Get-ItemProperty -Path $sb.EdgePolicyKey).HubsSidebarEnabled) 0 "Install must override HubsSidebarEnabled to 0"
    Assert-True (-not (Test-Path $sb.EdgeWowForcelistKey)) "Install must remove empty WOW6432 Forcelist key"
    Assert-Equal ([int](Get-ItemProperty -Path $csApp).usagestats) 0 "Install must set ClientState usagestats to 0"
    Assert-Equal ([int](Get-ItemProperty -Path $csmApp).usagestats) 0 "Install must create ClientStateMedium usagestats = 0"
    Assert-True (-not ((Get-ItemProperty -Path $sb.AutoLaunchRunKey).PSObject.Properties["MicrosoftEdgeAutoLaunch_ORIG"])) "Install must scrub AutoLaunch Run key"

    # Step 2: Hot-toggle -KeepSidebar should restore pre-existing HubsSidebarEnabled=1 (not delete it)
    & $EngineScript `
        -NoGuard `
        -KeepSidebar `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    Assert-Equal ([int](Get-ItemProperty -Path $sb.EdgePolicyKey).HubsSidebarEnabled) 1 "Hot-toggle -KeepSidebar must restore pre-existing HubsSidebarEnabled=1"

    # Simulate a user changing another Preferences setting while puredge was installed + an untracked fallback shortcut
    $prefsMid = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $prefsMid | Add-Member -NotePropertyName "user_added_later" -NotePropertyValue "must-survive" -Force
    Write-JsonFile -Path $prefsPath -Object $prefsMid

    $lnkFallback = Join-Path $sb.UserStartMenu "Edge Fallback.lnk"
    New-TestShortcut -ShortcutPath $lnkFallback -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Profile 1" --disable-features=KeepMyFeat,msPreventTabUpdateNTPHijack,msRevokeExtensions'

    # Step 3: Full -Uninstall
    & $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    # Assert 1: Pre-existing policies restored to original values, puredge-added policies removed
    $epFinal = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal ([int]$epFinal.DiagnosticData) 1 "Pre-existing DiagnosticData=1 must be restored"
    Assert-Equal ([int]$epFinal.EdgeShoppingAssistantEnabled) 1 "Pre-existing EdgeShoppingAssistantEnabled=1 must be restored"
    Assert-Equal ([int]$epFinal.HubsSidebarEnabled) 1 "Pre-existing HubsSidebarEnabled=1 must stay restored"
    Assert-Equal $epFinal.CustomOrgPolicy "keep-me" "Unrelated CustomOrgPolicy must remain untouched"
    Assert-True (-not ($epFinal.PSObject.Properties["ExperimentationAndConfigurationServiceControl"])) "Puredge-added ECS policy must be removed"
    Assert-True (-not ($epFinal.PSObject.Properties["StartupBoostEnabled"])) "Puredge-added StartupBoostEnabled must be removed"

    $euFinal = Get-ItemProperty -Path $sb.EdgeUpdatePolicyKey
    Assert-Equal ([int]$euFinal.CreateDesktopShortcutDefault) 1 "Pre-existing CreateDesktopShortcutDefault=1 must be restored"
    Assert-True (-not ($euFinal.PSObject.Properties["UpdaterExperimentationAndConfigurationServiceControl"])) "Puredge-added EdgeUpdate ECS policy must be removed"

    $lmFinal = Get-ItemProperty -Path $legacyMain
    Assert-Equal ([int]$lmFinal.AllowPrelaunch) 1 "Pre-existing AllowPrelaunch=1 must be restored"
    Assert-True (-not (Test-Path (Join-Path $sb.LegacyEdgePolicyKey "TabPreloader"))) "Empty TabPreloader key created by puredge must be removed"

    # Assert 2: ExtensionInstallAllowlist keeps only pre-existing entry, removes puredge-added NTP entry
    $allowFinal = Get-ItemProperty -Path $allowKey
    $allowVals = @($allowFinal.PSObject.Properties | Where-Object { $_.Name -notlike "PS*" } | ForEach-Object { [string]$_.Value })
    Assert-True ($allowVals -contains $idPreAllow) "Pre-existing ExtensionInstallAllowlist entry must be preserved"
    Assert-True ($allowVals -notcontains $idNtp) "Puredge-added ExtensionInstallAllowlist entry must be removed"

    # Assert 3: ExtensionInstallForcelist (normal & WOW6432) restored completely
    $flNormFinal = Get-ItemProperty -Path $flNormal
    Assert-Equal $flNormFinal."1" "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" "Removed normal Forcelist entry must be restored"
    Assert-Equal $flNormFinal."2" "$idCorpForce;https://corp.example.com/crx" "Unrelated normal Forcelist entry must remain intact"
    Assert-True (Test-Path $sb.EdgeWowForcelistKey) "Deleted WOW6432 Forcelist key must be recreated on uninstall"
    Assert-Equal (Get-ItemProperty -Path $sb.EdgeWowForcelistKey)."1" $idNtp "Removed WOW6432 Forcelist entry must be restored"

    # Assert 4: EdgeUpdate ECS state & ClientState / ClientStateMedium usagestats restored
    $euStateFinal = Get-ItemProperty -Path $sb.EdgeUpdateStateKey
    Assert-Equal $euStateFinal.LastECSETag "etag-orig-123" "Cleared EdgeUpdate LastECSETag must be restored"
    Assert-Equal ([int]$euStateFinal.ECSExpiryTime) 987654321 "Cleared EdgeUpdate ECSExpiryTime must be restored"
    Assert-Equal ([int](Get-ItemProperty -Path $csApp).usagestats) 1 "ClientState usagestats must be restored to 1"
    $csmFinal = Get-ItemProperty -Path $csmApp -ErrorAction SilentlyContinue
    Assert-True (-not ($csmFinal -and ($csmFinal.PSObject.Properties["usagestats"]))) "Puredge-created ClientStateMedium usagestats must be removed"

    # Assert 5: Run key restored
    $runFinal = Get-ItemProperty -Path $sb.AutoLaunchRunKey
    Assert-Equal $runFinal.MicrosoftEdgeAutoLaunch_ORIG $origRunVal "Removed AutoLaunch Run key must be restored"

    # Assert 6: hosts matches exact pre-install bytes (user arc.msn.com preserved, no extra blank line)
    $hostsFinal = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsFinal "0.0.0.0 arc.msn.com" "Pre-existing user arc.msn.com hosts entry must be preserved"
    Assert-NotContains $hostsFinal "config.edge.skype.com" "Puredge hosts entries must be removed"
    Assert-Equal (Get-FileSha256 -Path $sb.HostsPath) $origHostsHash "hosts file must match exact pre-install SHA256 after uninstall"

    # Assert 7: Shortcuts restored exactly (and fallback preserves user --disable-features token)
    Assert-Equal (Get-ShortcutArguments -ShortcutPath $lnkCustom) $origCustomArgs "Custom shortcut must restore --source-shortcut-location and user --disable-features"
    Assert-Equal (Get-ShortcutArguments -ShortcutPath $lnkLong) $origLongArgs "Long-argument shortcut must restore exact pre-puredge arguments"
    $fbArgs = Get-ShortcutArguments -ShortcutPath $lnkFallback
    Assert-Contains $fbArgs "--disable-features=KeepMyFeat" "Fallback shortcut strip must preserve user --disable-features token"
    Assert-NotContains $fbArgs "msPreventTabUpdateNTPHijack" "Fallback shortcut strip must remove puredge feature tokens"
    Assert-NotContains $fbArgs "msRevokeExtensions" "Fallback shortcut strip must remove all puredge feature tokens"

    # Assert 8: Local State & Preferences surgically restored without clobbering post-install user settings
    $lsFinal = Get-Content -Path $lsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal $lsFinal.os_crypt.encrypted_key "KEEP_OS_CRYPT" "os_crypt must remain untouched"
    Assert-Equal $lsFinal.variations_compressed_seed "ORIG_SEED_VALUE" "Local State variations_compressed_seed must be restored"
    Assert-Equal $lsFinal.edge_ecs.etag "orig-ecs" "Local State edge_ecs must be restored"

    $prefsFinal = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal $prefsFinal.user_theme "dark" "Original user setting in Preferences must remain"
    Assert-Equal $prefsFinal.user_added_later "must-survive" "Post-install user setting in Preferences must NOT be clobbered on uninstall"
    Assert-Equal $prefsFinal.nurturing.campaign "orig-camp" "Preferences nurturing must be restored"
    Assert-Equal $prefsFinal.entsec_defaults_protection.enabled $true "Preferences entsec_defaults_protection must be restored"
    Assert-True (@($prefsFinal.extensions.blocked_low_trust_policy_installs) -contains $idNtp) "Preferences blocked_low_trust_policy_installs must be restored"

    # Assert 9: Runtime state files removed
    Assert-True (-not (Test-Path (Join-Path $sb.InstallRoot "rollback-state.json"))) "rollback-state.json must be removed on uninstall"
    Assert-True (-not (Test-Path $sb.ConfigPath)) "config.json must be removed on uninstall"
}

Invoke-TestCase -Suite "C" -Name "C4: Error diagnostics, iex/StrictMode safety, already-hardened/already-clean prompts, ReadOnly hosts & corrupt rollback fallback" -Body {
    param($sb)

    # 1. Verify install.ps1 works under Invoke-Expression & ScriptBlock::Create without StrictMode .Path errors
    $installRaw = Get-Content -Path $InstallScript -Raw -Encoding UTF8
    $conflictOut = & $CurrentShellExe -NoProfile -ExecutionPolicy Bypass -Command "`$s = Get-Content -Path '$InstallScript' -Raw -Encoding UTF8; & ([scriptblock]::Create(`$s)) -InstallGuard -NoGuard" 2>&1
    $conflictCode = $LASTEXITCODE
    $conflictText = ($conflictOut -join "`n")
    Assert-Equal $conflictCode 2 "install.ps1 via ScriptBlock::Create with -InstallGuard -NoGuard must exit 2"
    Assert-Contains $conflictText "[ERROR] Conflicting parameters" "Conflicting flags must emit clear [ERROR] message"
    Assert-NotContains $conflictText "PropertyNotFoundException" "ScriptBlock execution must NOT hit StrictMode Path error"

    $badIntervalOut = & $CurrentShellExe -NoProfile -ExecutionPolicy Bypass -Command "`$s = Get-Content -Path '$InstallScript' -Raw -Encoding UTF8; & ([scriptblock]::Create(`$s)) -GuardIntervalMinutes 0" 2>&1
    Assert-Equal $LASTEXITCODE 2 "install.ps1 with -GuardIntervalMinutes 0 must exit 2"
    Assert-Contains ($badIntervalOut -join "`n") "[ERROR] Invalid parameter" "Invalid interval must emit clear [ERROR]"

    # Simulate remote irm | iex path-detection & parameter handling up to download call
    $dlIdx = $installRaw.IndexOf("`$okEngine = Download-PureEdgeFile")
    Assert-True ($dlIdx -gt 0) "install.ps1 must contain Download-PureEdgeFile call"
    $iexStub = $installRaw.Substring(0, $dlIdx) + "Write-Output '[TEST] IEX_PATH_OK'`n}`nexit 0"
    $iexStubFile = Join-Path $sb.RootDir "iex-stub.ps1"
    Write-Utf8NoBom -Path $iexStubFile -Content $iexStub
    $iexOut = & $CurrentShellExe -NoProfile -ExecutionPolicy Bypass -Command "Get-Content -Path '$iexStubFile' -Raw -Encoding UTF8 | Invoke-Expression" 2>&1
    Assert-Equal $LASTEXITCODE 0 "install.ps1 via Invoke-Expression must exit 0"
    Assert-Contains ($iexOut -join "`n") "[TEST] IEX_PATH_OK" "install.ps1 via Invoke-Expression must pass StrictMode path detection cleanly"

    # 2. Verify puredge.ps1 parameter conflict & invalid AllowlistIds warning
    $engConflictOut = & $CurrentShellExe -NoProfile -ExecutionPolicy Bypass -File $EngineScript -Status -Uninstall 2>&1
    Assert-Equal $LASTEXITCODE 2 "puredge.ps1 with -Status -Uninstall must exit 2"
    Assert-Contains ($engConflictOut -join "`n") "[ERROR] Conflicting parameters" "puredge.ps1 must emit clear conflict [ERROR]"

    # 3. Verify -Status on clean/not-installed environment emits NOT INSTALLED verdict
    $cleanStatus = (& $EngineScript `
        -Status `
        -SkipScheduledTask `
        -SkipProcessKill `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys) -join "`n"
    Assert-Contains $cleanStatus "[SUMMARY] NOT INSTALLED / DEFAULT" "Clean -Status must report NOT INSTALLED / DEFAULT"

    # 4. Verify ReadOnly hosts file is handled cleanly + invalid AllowlistIds emits [WARN]
    [System.IO.File]::SetAttributes($sb.HostsPath, [System.IO.FileAttributes]::ReadOnly)
    $firstRunOut = (& $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -AllowlistIds @("not-a-valid-id") `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped") -join "`n"
    Assert-Contains $firstRunOut "Ignored invalid extension ID 'not-a-valid-id'" "Invalid AllowlistId must emit clear [WARN]"
    Assert-Contains $firstRunOut "[OK] Applied " "First install must report applied hardening count"
    Assert-Contains $firstRunOut "[SUMMARY] ALREADY HARDENED / FULLY PROTECTED" "Post-install status must report ALREADY HARDENED / FULLY PROTECTED"
    Assert-Contains (Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8) "config.edge.skype.com" "ReadOnly hosts must be updated cleanly"

    # 5. Verify second run on already-hardened system emits clear "Already hardened: 0 drift detected"
    $secondRunOut = (& $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped") -join "`n"
    Assert-Contains $secondRunOut "[OK] Already hardened: 0 drift detected" "Re-running on hardened machine must clearly say Already hardened: 0 drift detected"

    # 6. Verify running Edge emits deferred cleanup notice
    $runningOut = (& $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Running") -join "`n"
    Assert-Contains $runningOut "Edge is running so profile/Local State cleanup was deferred" "Running Edge must emit clear deferred notice"

    # 7. Verify ReadOnly hosts + corrupted rollback-state.json fallback warning on -Uninstall
    [System.IO.File]::SetAttributes($sb.HostsPath, [System.IO.FileAttributes]::ReadOnly)
    Write-Utf8NoBom -Path (Join-Path $sb.InstallRoot "rollback-state.json") -Content "{corrupted-json"
    $uninstCorruptOut = (& $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped") -join "`n"
    Assert-Contains $uninstCorruptOut "rollback-state.json" "Corrupted rollback-state.json must emit [WARN]"
    Assert-Contains $uninstCorruptOut "corrupted or unreadable" "Corrupted rollback-state.json warning must explain fallback"
    Assert-NotContains (Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8) "config.edge.skype.com" "ReadOnly hosts must still be cleaned on uninstall"
    Assert-True (-not (Test-Path $sb.EdgePolicyKey)) "Fallback uninstall must still remove empty policy key"

    # 8. Verify second -Uninstall on already-clean system emits "Already clean / not installed" and does not rewrite hosts
    $hostsTicksBefore = (Get-Item -Path $sb.HostsPath).LastWriteTimeUtc.Ticks
    Start-Sleep -Milliseconds 30
    $secondUninstOut = (& $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped") -join "`n"
    Assert-Contains $secondUninstOut "[INFO] Already clean / not installed" "Second uninstall on clean machine must report Already clean / not installed"
    Assert-Equal (Get-Item -Path $sb.HostsPath).LastWriteTimeUtc.Ticks $hostsTicksBefore "Second uninstall on clean machine must NOT rewrite hosts"
}

Invoke-TestCase -Suite "C" -Name "C2: ASCII-only (0 non-ASCII bytes) and PS 5.1 + PS 7 parser syntax check on all .ps1 files" -Body {
    param($sb)
    $psFiles = @(Get-ChildItem -Path $RepoRoot -Recurse -Filter "*.ps1" | Select-Object -ExpandProperty FullName)
    Assert-True ($psFiles.Count -ge 4) "Expected at least 4 .ps1 files (install, puredge, puredge-guard, Run-Tests)"

    foreach ($f in $psFiles) {
        $bytes = [System.IO.File]::ReadAllBytes($f)
        $nonAsciiOffsets = @()
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -gt 127) {
                $nonAsciiOffsets += $i
            }
        }
        Assert-Equal $nonAsciiOffsets.Count 0 ("File $f contains non-ASCII byte(s) at offset(s): " + ($nonAsciiOffsets -join ", "))
    }

    foreach ($f in $psFiles) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errors) | Out-Null
        $errCount = if ($errors) { $errors.Count } else { 0 }
        Assert-Equal $errCount 0 ("Parse error(s) in $f under PS ${PsVersionLabel}: " + ($errors -join "; "))
    }

    $shells = @()
    $ps51 = Get-Command "powershell.exe" -ErrorAction SilentlyContinue
    if ($ps51) { $shells += $ps51.Source }
    $ps7 = Get-Command "pwsh.exe" -ErrorAction SilentlyContinue
    if ($ps7) { $shells += $ps7.Source }

    $parseHelperPath = Join-Path $sb.RootDir "check-parse.ps1"
    $parseHelperCode = @'
param([string]$Root)
Set-StrictMode -Version Latest
$files = @(Get-ChildItem -Path $Root -Recurse -Filter "*.ps1" | Select-Object -ExpandProperty FullName)
$totalErrors = 0
foreach ($f in $files) {
    $t = $null
    $e = $null
    [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$t, [ref]$e) | Out-Null
    if ($e -and ($e.Count -gt 0)) {
        Write-Output ("PARSE_ERR: " + $f + " -> " + ($e -join "; "))
        $totalErrors += $e.Count
    }
}
exit $totalErrors
'@
    Write-Utf8NoBom -Path $parseHelperPath -Content $parseHelperCode

    foreach ($sh in $shells) {
        $parseOut = & $sh -NoProfile -ExecutionPolicy Bypass -File $parseHelperPath -Root $RepoRoot
        $exitCode = $LASTEXITCODE
        Assert-Equal $exitCode 0 ("Syntax check failed under ${sh}: " + ($parseOut -join " | "))
    }

    $installText = Get-Content -Path $InstallScript -Raw -Encoding UTF8
    Assert-Contains $installText 'PSObject.Properties["Path"]' "install.ps1 must guard MyInvocation.MyCommand.Path for irm | iex under StrictMode"
    Assert-Contains $installText 'KeepStartupBoost' "install.ps1 must forward -KeepStartupBoost"
    Assert-Contains $installText 'KeepSidebar' "install.ps1 must forward -KeepSidebar"
    Assert-Contains $installText 'KeepCopilot' "install.ps1 must forward -KeepCopilot"
}

# ===========================================================================
# SUITE D - Edge-Only Precision & Zero Collateral Damage
# ===========================================================================

Invoke-TestCase -Suite "D" -Name "D1: Edge-only precision (Chrome/Firefox, decoy shortcuts/Run keys, user Edge policies & user data)" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    # 1. Seed non-Edge browsers (Chrome & Firefox) including a Chrome 16 KB VariationsSeedV2
    $chromeUserData = Join-Path $sb.UserProfile "AppData\Local\Google\Chrome\User Data"
    $chromeDefault = Join-Path $chromeUserData "Default"
    $firefoxProfile = Join-Path $sb.UserProfile "AppData\Roaming\Mozilla\Firefox\Profiles\default-release"
    $fakeChromeExe = Join-Path $sb.RootDir "FakeChrome\chrome.exe"
    $fakeFirefoxExe = Join-Path $sb.RootDir "FakeFirefox\firefox.exe"
    Write-Utf8NoBom -Path $fakeChromeExe -Content "dummy-chrome-binary"
    Write-Utf8NoBom -Path $fakeFirefoxExe -Content "dummy-firefox-binary"

    $chromeFiles = @(
        (Join-Path $chromeUserData "Local State"),
        (Join-Path $chromeUserData "VariationsSeedV2"),
        (Join-Path $chromeDefault "Preferences"),
        (Join-Path $chromeDefault "Login Data")
    )
    Write-JsonFile -Path $chromeFiles[0] -Object ([ordered]@{ variations_compressed_seed = "CHROME_KEEP"; os_crypt = [ordered]@{ key = "chrome" } })
    Write-Utf8NoBom -Path $chromeFiles[1] -Content ("C" * 16384)
    Write-JsonFile -Path $chromeFiles[2] -Object ([ordered]@{ entsec_defaults_protection = [ordered]@{ enabled = $true }; browser = "chrome" })
    Write-Utf8NoBom -Path $chromeFiles[3] -Content "CHROME_PASSWORDS_SQLITE"

    $firefoxFiles = @(
        (Join-Path $firefoxProfile "prefs.js"),
        (Join-Path $firefoxProfile "logins.json")
    )
    Write-Utf8NoBom -Path $firefoxFiles[0] -Content 'user_pref("browser.startup.homepage", "https://mozilla.org");'
    Write-Utf8NoBom -Path $firefoxFiles[1] -Content '{"logins":[{"id":1}]}'

    # 2. Seed non-Edge shortcuts (including decoy "Microsoft Edge Helper.lnk" pointing to chrome.exe) + real Edge shortcut
    $chromeLnk = Join-Path $sb.UserDesktop "Google Chrome.lnk"
    $decoyEdgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge Helper.lnk"
    $firefoxLnk = Join-Path $sb.UserStartMenu "Mozilla Firefox.lnk"
    $realEdgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    New-TestShortcut -ShortcutPath $chromeLnk -TargetPath $fakeChromeExe -Arguments '--profile-directory="Default"'
    New-TestShortcut -ShortcutPath $decoyEdgeLnk -TargetPath $fakeChromeExe -Arguments '--app=https://helper.example.com'
    New-TestShortcut -ShortcutPath $firefoxLnk -TargetPath $fakeFirefoxExe -Arguments '-P default-release'
    New-TestShortcut -ShortcutPath $realEdgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'

    # 3. Seed unrelated user Edge policies + type-drifted REG_SZ "0" policy
    New-Item -Path $sb.EdgePolicyKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "HomepageLocation" -Value "https://intranet.example.com" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "BookmarkBarEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value "0" -PropertyType String -Force | Out-Null

    # 4. Seed Run keys: decoy MicrosoftEdgeCompanion + normal visible Edge launch + real stealth AutoLaunch
    New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeCompanion" -Value '"C:\Tools\app.exe" --tray' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "UserVisibleEdge" -Value '"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" https://example.com' -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_DECOYTEST" -Value '"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --no-startup-window' -PropertyType String -Force | Out-Null

    # 5. Seed protected Edge user data, Web Push stores & essential security/DRM components
    $protectedEdgeFiles = @(
        (Join-Path $sb.DefaultProfile "Secure Preferences"),
        (Join-Path $sb.DefaultProfile "Login Data"),
        (Join-Path $sb.DefaultProfile "Web Data"),
        (Join-Path $sb.DefaultProfile "Bookmarks"),
        (Join-Path $sb.DefaultProfile "EdgePushStorageWithConnectTokenAndKey\000001.ldb"),
        (Join-Path $sb.DefaultProfile "EdgePushStorageWithWinRt\000002.log"),
        (Join-Path $sb.UserData "WidevineCdm\4.10.2830\widevinecdm.dll"),
        (Join-Path $sb.UserData "PKIMetadata\2026\crs.pb"),
        (Join-Path $sb.UserData "Trust Protection Lists\1.0\entities.json")
    )
    Write-JsonFile -Path $protectedEdgeFiles[0] -Object ([ordered]@{ protection = [ordered]@{ mac = "KEEP_HMAC" } })
    Write-Utf8NoBom -Path $protectedEdgeFiles[1] -Content "EDGE_SAVED_PASSWORDS"
    Write-Utf8NoBom -Path $protectedEdgeFiles[2] -Content "EDGE_AUTOFILL_CARDS"
    Write-JsonFile -Path $protectedEdgeFiles[3] -Object ([ordered]@{ checksum = "bm123"; roots = [ordered]@{ bookmark_bar = [ordered]@{ children = @() } } })
    Write-Utf8NoBom -Path $protectedEdgeFiles[4] -Content "WEB_PUSH_CONNECT_TOKEN"
    Write-Utf8NoBom -Path $protectedEdgeFiles[5] -Content "WEB_PUSH_WINRT_SUB"
    Write-Utf8NoBom -Path $protectedEdgeFiles[6] -Content "WIDEVINE_DRM_BINARY"
    Write-Utf8NoBom -Path $protectedEdgeFiles[7] -Content "PKI_ROOT_STORE"
    Write-Utf8NoBom -Path $protectedEdgeFiles[8] -Content '{"entities":[]}'

    $localStatePath = Join-Path $sb.UserData "Local State"
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{
        os_crypt = [ordered]@{ encrypted_key = "DPAPI_MASTER_KEY_KEEP" }
        variations_compressed_seed = "EDGE_SEED_PURGE"
    })
    Write-JsonFile -Path (Join-Path $sb.DefaultProfile "Preferences") -Object ([ordered]@{
        extensions = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    })

    # Record SHA256 hashes of every file that MUST NOT change
    $immutablePaths = @($chromeFiles + $firefoxFiles + @($chromeLnk, $decoyEdgeLnk, $firefoxLnk) + $protectedEdgeFiles)
    $hashesBefore = @{}
    foreach ($p in $immutablePaths) {
        $hashesBefore[$p] = Get-FileSha256 -Path $p
    }

    # Execute full puredge install + extra guard pass
    & $EngineScript `
        -NoGuard `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipBackgroundTaskGuard `
        -SkipProcessKill `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -EdgeUpdateState64Key $sb.EdgeUpdateState64Key `
        -EdgeUpdateClientStateKeys $sb.EdgeUpdateClientStateKeys `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -AutoLaunchRunKeys $sb.AutoLaunchRunKeys `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    $driftAfter = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftAfter 0 "Follow-up guard pass after install must report 0 drift"

    # Verify EVERY immutable file SHA256 is 100% untouched
    foreach ($p in $immutablePaths) {
        Assert-Equal (Get-FileSha256 -Path $p) $hashesBefore[$p] "Immutable file must remain 100% unchanged: $p"
    }

    # Verify Edge shortcut was patched while decoy shortcut arguments remain intact
    Assert-Contains (Get-ShortcutArguments -ShortcutPath $realEdgeLnk) "msPreventTabUpdateNTPHijack" "Real Edge shortcut must be patched"
    Assert-Equal (Get-ShortcutArguments -ShortcutPath $decoyEdgeLnk) '--app=https://helper.example.com' "Decoy shortcut pointing to chrome.exe must remain untouched"

    # Verify unrelated Edge policies preserved AND REG_SZ "0" repaired to real REG_DWORD 0
    $epAfter = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal $epAfter.HomepageLocation "https://intranet.example.com" "User policy HomepageLocation must be preserved during install/guard"
    Assert-Equal ([int]$epAfter.BookmarkBarEnabled) 1 "User policy BookmarkBarEnabled must be preserved during install/guard"
    Assert-True ($epAfter.EdgeShoppingAssistantEnabled -is [int]) "REG_SZ '0' must be repaired to real REG_DWORD [int]"
    Assert-Equal $epAfter.EdgeShoppingAssistantEnabled 0 "Repaired EdgeShoppingAssistantEnabled must be 0"

    # Verify Run keys: decoy & visible launch kept, stealth AutoLaunch scrubbed
    $runAfter = Get-ItemProperty -Path $sb.AutoLaunchRunKey
    Assert-Equal $runAfter.MicrosoftEdgeCompanion '"C:\Tools\app.exe" --tray' "Decoy Run key MicrosoftEdgeCompanion must be preserved"
    Assert-Contains $runAfter.UserVisibleEdge "https://example.com" "Visible user Edge startup entry must be preserved"
    Assert-True (-not ($runAfter.PSObject.Properties["MicrosoftEdgeAutoLaunch_DECOYTEST"])) "Stealth MicrosoftEdgeAutoLaunch_* must be scrubbed"

    # Verify Local State os_crypt preserved while cloud seed removed
    $lsAfter = Get-Content -Path $localStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal $lsAfter.os_crypt.encrypted_key "DPAPI_MASTER_KEY_KEEP" "Local State os_crypt must be preserved"
    Assert-True (-not ($lsAfter.PSObject.Properties["variations_compressed_seed"])) "Edge Local State variations_compressed_seed must be removed"

    # Verify -Uninstall ALSO preserves unrelated Edge policies, Chrome/Firefox, and decoy shortcuts
    & $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots | Out-Null

    $epUninstall = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal $epUninstall.HomepageLocation "https://intranet.example.com" "HomepageLocation must survive -Uninstall"
    Assert-Equal ([int]$epUninstall.BookmarkBarEnabled) 1 "BookmarkBarEnabled must survive -Uninstall"
    Assert-Equal $epUninstall.EdgeShoppingAssistantEnabled "0" "Pre-existing EdgeShoppingAssistantEnabled must be restored to its pre-install value on -Uninstall"
    Assert-True (-not ($epUninstall.PSObject.Properties["ExperimentationAndConfigurationServiceControl"])) "Puredge-added Edge policy must be removed on -Uninstall"
    Assert-True (-not ($epUninstall.PSObject.Properties["StartupBoostEnabled"])) "Puredge-added StartupBoostEnabled must be removed on -Uninstall"
    Assert-True (-not (Test-Path (Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"))) "Puredge-created ExtensionInstallAllowlist must be removed on -Uninstall"
    foreach ($p in $immutablePaths) {
        Assert-Equal (Get-FileSha256 -Path $p) $hashesBefore[$p] "Immutable file must remain 100% unchanged after -Uninstall: $p"
    }
}

# ===========================================================================
# SUITE E - Boundary Detection & Resilience
# ===========================================================================

Invoke-TestCase -Suite "E" -Name "E1: 128B vs 129B seed threshold, multi-user/multi-profile cleanup, malformed/empty JSON resilience" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $false -ForceEdgeRunningState "Stopped"
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    # 1. Exact 128 B (kept, 0 drift) vs 129 B (purged, 1 drift) seed boundary
    $seed128 = Join-Path $sb.UserData "VariationsSeedV2"
    $seed129 = Join-Path $sb.UserData "VariationsSafeSeedV2"
    Write-Utf8NoBom -Path $seed128 -Content ("a" * 128)
    Assert-Equal (Get-Item $seed128).Length 128 "Test fixture seed128 must be exactly 128 bytes"

    $drift128 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift128 0 "Exact 128 B seed stub must produce 0 drift"
    Assert-True (Test-Path $seed128) "Exact 128 B seed stub must be kept"

    Write-Utf8NoBom -Path $seed129 -Content ("b" * 129)
    Assert-Equal (Get-Item $seed129).Length 129 "Test fixture seed129 must be exactly 129 bytes"

    $drift129 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift129 1 "Exact 129 B seed must trigger exactly 1 drift"
    Assert-True (-not (Test-Path $seed129)) "Exact 129 B seed must be purged"
    Assert-True (Test-Path $seed128) "Exact 128 B stub must still be kept"

    # 2. Multi-user (TestUser + TestUser2) and multi-profile (Default, Profile 1, Profile 2)
    $profile2 = Join-Path $sb.UserData "Profile 2"
    $user2Root = Join-Path $sb.UsersRoot "TestUser2"
    $user2Data = Join-Path $user2Root "AppData\Local\Microsoft\Edge\User Data"
    $user2Default = Join-Path $user2Data "Default"
    $user2Profile1 = Join-Path $user2Data "Profile 1"
    $user2Profile2 = Join-Path $user2Data "Profile 2"
    $user2Desktop = Join-Path $user2Root "Desktop"
    foreach ($d in @($profile2, $user2Default, $user2Profile1, $user2Profile2, $user2Desktop)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }

    # Populate cloud payloads across TestUser2 and all 3 profiles on both users
    Write-Utf8NoBom -Path (Join-Path $user2Data "VariationsSeedV2") -Content ("U" * 512)
    Write-Utf8NoBom -Path (Join-Path $user2Data "Edge Shopping\2.2\driver.js") -Content "u2-shop"
    Write-JsonFile -Path (Join-Path $user2Data "Local State") -Object ([ordered]@{
        os_crypt = [ordered]@{ key = "u2-safe" }
        edge_ecs = [ordered]@{ etag = "u2-ecs" }
    })
    foreach ($prof in @($sb.DefaultProfile, $sb.Profile1, $profile2, $user2Default, $user2Profile1, $user2Profile2)) {
        Write-Utf8NoBom -Path (Join-Path $prof "EdgeCoupons\coupons.ldb") -Content "coupon-payload"
        Write-JsonFile -Path (Join-Path $prof "Preferences") -Object ([ordered]@{
            user_ok = $true
            nurturing = [ordered]@{ shown = $true }
            entsec_defaults_protection = [ordered]@{ blocked = $true }
        })
    }
    $u2EdgeLnk = Join-Path $user2Desktop "Microsoft Edge.lnk"
    New-TestShortcut -ShortcutPath $u2EdgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Profile 2"'

    $driftMulti = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($driftMulti -ge 16) "Multi-user/multi-profile cleanup must repair all 2 users x 3 profiles + shortcut"
    Assert-True (-not (Test-Path (Join-Path $user2Data "VariationsSeedV2"))) "TestUser2 VariationsSeedV2 must be purged"
    Assert-True (-not (Test-Path (Join-Path $user2Data "Edge Shopping"))) "TestUser2 Edge Shopping must be purged"
    $u2Ls = Get-Content -Path (Join-Path $user2Data "Local State") -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Equal $u2Ls.os_crypt.key "u2-safe" "TestUser2 Local State os_crypt must be preserved"
    Assert-True (-not ($u2Ls.PSObject.Properties["edge_ecs"])) "TestUser2 Local State edge_ecs must be removed"
    Assert-Contains (Get-ShortcutArguments -ShortcutPath $u2EdgeLnk) "msPreventTabUpdateNTPHijack" "TestUser2 Edge shortcut must be patched"

    foreach ($prof in @($sb.DefaultProfile, $sb.Profile1, $profile2, $user2Default, $user2Profile1, $user2Profile2)) {
        Assert-True (-not (Test-Path (Join-Path $prof "EdgeCoupons"))) "EdgeCoupons must be purged in $prof"
        $pObj = Get-Content -Path (Join-Path $prof "Preferences") -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal $pObj.user_ok $true "User setting must be preserved in $prof"
        Assert-True (-not ($pObj.PSObject.Properties["nurturing"])) "nurturing must be removed in $prof"
        Assert-True (-not ($pObj.PSObject.Properties["entsec_defaults_protection"])) "entsec_defaults_protection must be removed in $prof"
    }

    # 3. Malformed, empty, and non-object JSON in Preferences & Local State must NOT crash or destroy files
    $malformedPrefs = Join-Path $sb.DefaultProfile "Preferences"
    $emptyPrefs = Join-Path $sb.Profile1 "Preferences"
    $arrayPrefs = Join-Path $profile2 "Preferences"
    $malformedLs = Join-Path $sb.UserData "Local State"

    Write-Utf8NoBom -Path $malformedPrefs -Content '{"entsec_defaults_protection": {"enabled": true'
    Write-Utf8NoBom -Path $emptyPrefs -Content ""
    Write-Utf8NoBom -Path $arrayPrefs -Content '["entsec_defaults_protection", 123]'
    Write-Utf8NoBom -Path $malformedLs -Content '{"variations_compressed_seed": [broken'

    $hMalPrefs = Get-FileSha256 -Path $malformedPrefs
    $hEmptyPrefs = Get-FileSha256 -Path $emptyPrefs
    $hArrPrefs = Get-FileSha256 -Path $arrayPrefs
    $hMalLs = Get-FileSha256 -Path $malformedLs

    $driftMalformed = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftMalformed 0 "Malformed/empty/array JSON must be handled gracefully with 0 drift and no crash"
    Assert-Equal (Get-FileSha256 -Path $malformedPrefs) $hMalPrefs "Malformed Preferences must NOT be corrupted or wiped"
    Assert-Equal (Get-FileSha256 -Path $emptyPrefs) $hEmptyPrefs "Empty Preferences must remain untouched"
    Assert-Equal (Get-FileSha256 -Path $arrayPrefs) $hArrPrefs "Non-object JSON array Preferences must remain untouched"
    Assert-Equal (Get-FileSha256 -Path $malformedLs) $hMalLs "Malformed Local State must NOT be corrupted or wiped"

    $logTxt = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8
    Assert-Contains $logTxt "[WARN] Failed cleaning" "guard.log should record warning for malformed JSON"
}

Invoke-TestCase -Suite "E" -Name "E2: guard.log >512 KB auto-rotation (including .old overwrite) & partial locked dir recovery" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $true -ForceEdgeRunningState "Stopped"
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    # 1. Log rotation when exceeding 524,288 bytes (512 KB)
    $bigPadding = ("[" + ("X" * 98) + "]`r`n") * 5300
    Write-Utf8NoBom -Path $sb.LogPath -Content $bigPadding
    $sizeBeforeRot1 = (Get-Item $sb.LogPath).Length
    Assert-True ($sizeBeforeRot1 -gt 524288) "Pre-seeded guard.log must exceed 512 KB"

    New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    $driftRot1 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftRot1 1 "Drift trigger during rotation test 1 should repair 1 policy"

    $oldLogPath = "$($sb.LogPath).old"
    Assert-True (Test-Path $oldLogPath) "guard.log.old must be created on rotation"
    Assert-Equal (Get-Item $oldLogPath).Length $sizeBeforeRot1 "guard.log.old must hold previous oversized log"
    Assert-True ((Get-Item $sb.LogPath).Length -lt 8192) "Rotated guard.log must start fresh and small"
    Assert-Contains (Get-Content -Path $sb.LogPath -Raw -Encoding UTF8) "EdgeShoppingAssistantEnabled=0" "Fresh guard.log must contain new drift entry"

    # Second rotation when guard.log.old ALREADY exists
    $bigPadding2 = ("[" + ("Y" * 98) + "]`r`n") * 5400
    Write-Utf8NoBom -Path $sb.LogPath -Content $bigPadding2
    $sizeBeforeRot2 = (Get-Item $sb.LogPath).Length
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ShowMicrosoftRewards" -Value 1 -PropertyType DWord -Force | Out-Null
    $driftRot2 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftRot2 1 "Second rotation pass should succeed cleanly"
    Assert-Equal (Get-Item $oldLogPath).Length $sizeBeforeRot2 "guard.log.old must be overwritten cleanly on subsequent rotation"
    Assert-True ((Get-Item $sb.LogPath).Length -lt 8192) "Second rotated guard.log must be small"

    # 2. Partial locked component directory recovery
    $eadpVerDir = Join-Path $sb.UserData "EADPData Component\4.0.4.27"
    $lockedFile = Join-Path $eadpVerDir "00_locked_first.dat"
    $unlockedA = Join-Path $eadpVerDir "01_unlocked_a.js"
    $unlockedB = Join-Path $eadpVerDir "02_unlocked_b.txt"
    Write-Utf8NoBom -Path $lockedFile -Content ("L" * 2048)
    Write-Utf8NoBom -Path $unlockedA -Content ("A" * 2048)
    Write-Utf8NoBom -Path $unlockedB -Content ("B" * 2048)

    $fs = $null
    try {
        $fs = [System.IO.File]::Open($lockedFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $driftPartial = Invoke-GuardOnce -Sandbox $sb
        Assert-Equal $driftPartial 1 "Partial locked directory purge must report 1 drift when unlocked files are deleted"
        Assert-True (Test-Path $lockedFile) "Locked file must remain while handle is open"
        Assert-True (-not (Test-Path $unlockedA)) "Unlocked sibling file A must be deleted despite locked file"
        Assert-True (-not (Test-Path $unlockedB)) "Unlocked sibling file B must be deleted despite locked file"
        Assert-Contains (Get-Content -Path $sb.LogPath -Raw -Encoding UTF8) "Partially purged" "guard.log should record partial purge"

        $driftStillLocked = Invoke-GuardOnce -Sandbox $sb
        Assert-Equal $driftStillLocked 0 "Retry while only locked file remains must report 0 drift"
        Assert-Contains (Get-Content -Path $sb.LogPath -Raw -Encoding UTF8) "locked (will retry)" "guard.log should record locked retry warning"
    }
    finally {
        if ($fs) {
            $fs.Close()
            $fs.Dispose()
        }
    }

    $driftRecovered = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftRecovered 1 "After lock release, guard must complete full directory purge"
    Assert-True (-not (Test-Path (Join-Path $sb.UserData "EADPData Component"))) "EADPData Component directory must be completely removed after lock release"

    # Verify -Uninstall cleans up guard.log.old as well as guard.log
    & $EngineScript `
        -Uninstall `
        -NonInteractive `
        -SkipAdminCheck `
        -SkipScheduledTask `
        -SkipFlushDns `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey `
        -EdgeUpdatePolicyKey $sb.EdgeUpdatePolicyKey `
        -EdgeUpdateStateKey $sb.EdgeUpdateStateKey `
        -LegacyEdgePolicyKey $sb.LegacyEdgePolicyKey `
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots | Out-Null

    Assert-True (-not (Test-Path $sb.LogPath)) "guard.log must be removed on -Uninstall"
    Assert-True (-not (Test-Path $oldLogPath)) "guard.log.old must be removed on -Uninstall"
}

# ===========================================================================
# SUITE F - Multi-Cycle Recurrence Prevention
# ===========================================================================

Invoke-TestCase -Suite "F" -Name "F1: 5 back-to-back Edge-update + cloud-repush + stealth-autolaunch attack cycles & steady state" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $deskLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    $barLnk = Join-Path $sb.UserTaskbar "Microsoft Edge.lnk"
    $localStatePath = Join-Path $sb.UserData "Local State"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    $csApp = Join-Path $sb.EdgeUpdateClientStateKey "{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}"

    New-TestShortcut -ShortcutPath $deskLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
    New-TestShortcut -ShortcutPath $barLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
    Write-JsonFile -Path $localStatePath -Object ([ordered]@{ os_crypt = [ordered]@{ key = "recurrence-safe" } })
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    })

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Stopped"
    Invoke-GuardOnce -Sandbox $sb | Out-Null
    Assert-Equal (Invoke-GuardOnce -Sandbox $sb) 0 "Baseline before 5-cycle test must be 0 drift"

    for ($cycle = 1; $cycle -le 5; $cycle++) {
        # 1. Policy reverts + type corruption
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExperimentationAndConfigurationServiceControl" -Value 2 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeShoppingAssistantEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "StartupBoostEnabled" -Value "0" -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "GenAILocalFoundationalModelSettings" -Value 0 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgeUpdatePolicyKey -Name "CreateDesktopShortcutDefault" -Value 1 -PropertyType DWord -Force | Out-Null
        if (-not (Test-Path $sb.EdgeUpdateStateKey)) { New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null }
        New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "etag-cycle-$cycle" -PropertyType String -Force | Out-Null
        if (-not (Test-Path $csApp)) { New-Item -Path $csApp -Force | Out-Null }
        New-ItemProperty -Path $csApp -Name "usagestats" -Value 1 -PropertyType DWord -Force | Out-Null

        # 2. Forcelist + stealth AutoLaunch
        New-Item -Path $flNormal -Force | Out-Null
        New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
        New-Item -Path $sb.AutoLaunchRunKey -Force | Out-Null
        New-ItemProperty -Path $sb.AutoLaunchRunKey -Name "MicrosoftEdgeAutoLaunch_CYCLE$cycle" -Value '"msedge.exe" --no-startup-window --win-session-start' -PropertyType String -Force | Out-Null

        # 3. Shortcut overwrite + hosts wipe
        New-TestShortcut -ShortcutPath $deskLnk -TargetPath $sb.FakeEdgeExe -Arguments "--source-shortcut-location=$cycle"
        New-TestShortcut -ShortcutPath $barLnk -TargetPath $sb.FakeEdgeExe -Arguments "--profile-directory=`"Default`" --source-shortcut-location=$cycle"
        Write-Utf8NoBom -Path $sb.HostsPath -Content "127.0.0.1 localhost`r`n10.0.0.5 internal.corp.local`r`n"

        # 4. Cloud repush payloads + Local State + Preferences + AdPlatform
        Write-Utf8NoBom -Path (Join-Path $sb.UserData "VariationsSeedV2") -Content ("R" * 16384)
        Write-Utf8NoBom -Path (Join-Path $sb.UserData "EADPData Component\4.0.$cycle\data.txt") -Content "eadp-$cycle"
        Write-Utf8NoBom -Path (Join-Path $sb.UserData "Edge Shopping\2.$cycle\edge_driver.js") -Content "shop-$cycle"
        Write-Utf8NoBom -Path (Join-Path $sb.UserData "PlatformExperiencesHelper\ecs_cache.json") -Content "{`"cycle`":$cycle}"
        Write-Utf8NoBom -Path (Join-Path $sb.UserData "BrowserMetrics\BrowserMetrics-$cycle.pma") -Content "pma-$cycle"
        Write-Utf8NoBom -Path (Join-Path $sb.DefaultProfile "AdPlatform\ad_$cycle.ldb") -Content "ad-$cycle"
        Write-JsonFile -Path $localStatePath -Object ([ordered]@{
            os_crypt = [ordered]@{ key = "recurrence-safe" }
            variations_compressed_seed = "SEED_CYCLE_$cycle"
        })
        Write-JsonFile -Path $prefsPath -Object ([ordered]@{
            bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
            entsec_defaults_protection = [ordered]@{ cycle = $cycle }
            nurturing = [ordered]@{ cycle = $cycle }
            extensions   = [ordered]@{
                chrome_url_overrides = [ordered]@{
                    newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
                }
            }
        })

        # Neutralize cycle
        $cycleDrift = Invoke-GuardOnce -Sandbox $sb
        Assert-True ($cycleDrift -ge 18) "Cycle $cycle must detect and repair all >=18 simulated attack vectors (actual: $cycleDrift)"

        # Verify 100% neutralization
        $ep = Get-ItemProperty -Path $sb.EdgePolicyKey
        Assert-Equal ([int]$ep.ExperimentationAndConfigurationServiceControl) 0 "Cycle ${cycle}: ECS restored"
        Assert-Equal ([int]$ep.EdgeShoppingAssistantEnabled) 0 "Cycle ${cycle}: Shopping restored"
        Assert-True (($ep.StartupBoostEnabled -is [int]) -and ($ep.StartupBoostEnabled -eq 0)) "Cycle ${cycle}: StartupBoost restored to DWord 0"
        Assert-Equal ([int]$ep.GenAILocalFoundationalModelSettings) 1 "Cycle ${cycle}: GenAI restored"
        Assert-Equal ([int](Get-ItemProperty -Path $csApp).usagestats) 0 "Cycle ${cycle}: usagestats=0"
        Assert-True (-not (Test-Path $flNormal)) "Cycle ${cycle}: Forcelist scrubbed"
        $rk = Get-ItemProperty -Path $sb.AutoLaunchRunKey -ErrorAction SilentlyContinue
        Assert-True (-not ($rk -and ($rk.PSObject.Properties["MicrosoftEdgeAutoLaunch_CYCLE$cycle"]))) "Cycle ${cycle}: AutoLaunch scrubbed"
        Assert-Contains (Get-ShortcutArguments -ShortcutPath $deskLnk) "msPreventTabUpdateNTPHijack" "Cycle ${cycle}: Desktop shortcut re-patched"
        Assert-Contains (Get-ShortcutArguments -ShortcutPath $barLnk) "msPreventTabUpdateNTPHijack" "Cycle ${cycle}: Taskbar shortcut re-patched"
        Assert-True (-not (Test-Path (Join-Path $sb.UserData "VariationsSeedV2"))) "Cycle ${cycle}: VariationsSeedV2 purged"
        Assert-True (-not (Test-Path (Join-Path $sb.UserData "Edge Shopping"))) "Cycle ${cycle}: Edge Shopping purged"
        Assert-True (-not (Test-Path (Join-Path $sb.DefaultProfile "AdPlatform"))) "Cycle ${cycle}: AdPlatform purged"

        # Immediate follow-up pass must hit 0 drift
        $cycleSteady = Invoke-GuardOnce -Sandbox $sb
        Assert-Equal $cycleSteady 0 "Cycle ${cycle}: immediate follow-up pass must be 0 drift"
    }

    # Final steady-state verification
    Assert-Equal (Invoke-GuardOnce -Sandbox $sb) 0 "Post-5-cycle steady state pass 1 must be 0 drift"
    Assert-Equal (Invoke-GuardOnce -Sandbox $sb) 0 "Post-5-cycle steady state pass 2 must be 0 drift"
    $hostsFinal = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    $markerCount = ([regex]::Matches($hostsFinal, [regex]::Escape("# >>> puredge cloud-config block >>>"))).Count
    Assert-Equal $markerCount 1 "hosts must contain exactly 1 puredge marker block after 5 wipe/restore cycles"
}

# ===========================================================================
# SUITE G - Performance & Zero-Write Idle Benchmark
# ===========================================================================

Invoke-TestCase -Suite "G" -Name "G1: Warm 0-drift latency benchmark & strict ZERO-write idle assertion" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    # Build a realistic multi-user, multi-profile, multi-shortcut, multi-component sandbox
    $profile2 = Join-Path $sb.UserData "Profile 2"
    $user2Root = Join-Path $sb.UsersRoot "TestUser2"
    $user2Data = Join-Path $user2Root "AppData\Local\Microsoft\Edge\User Data"
    $user2Default = Join-Path $user2Data "Default"
    $user2Desktop = Join-Path $user2Root "Desktop"
    foreach ($d in @($profile2, $user2Default, $user2Desktop)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }

    # Realistic ~150 KB clean Preferences and ~80 KB clean Local State (no cloud keys)
    $largePrefsPadding = @{}
    for ($i = 0; $i -lt 250; $i++) {
        $largePrefsPadding["site_setting_$i"] = ("https://app$i.example.com/path/to/resource/" + ("z" * 450))
    }
    $cleanPrefsObj = [ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        profile      = [ordered]@{ name = "Work" }
        custom_map   = $largePrefsPadding
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
        }
    }
    $cleanLsPadding = @{}
    for ($i = 0; $i -lt 120; $i++) {
        $cleanLsPadding["meta_$i"] = ("profile_cache_entry_" + ("k" * 500))
    }
    $cleanLsObj = [ordered]@{
        os_crypt = [ordered]@{ encrypted_key = "BENCH_OS_CRYPT_KEY" }
        profile  = [ordered]@{ info_cache = $cleanLsPadding }
    }

    $lsPath1 = Join-Path $sb.UserData "Local State"
    $lsPath2 = Join-Path $user2Data "Local State"
    $prefsDef = Join-Path $sb.DefaultProfile "Preferences"
    $prefsP1 = Join-Path $sb.Profile1 "Preferences"
    $prefsP2 = Join-Path $profile2 "Preferences"
    $prefsU2 = Join-Path $user2Default "Preferences"
    Write-JsonFile -Path $lsPath1 -Object $cleanLsObj
    Write-JsonFile -Path $lsPath2 -Object $cleanLsObj
    foreach ($pp in @($prefsDef, $prefsP1, $prefsP2, $prefsU2)) {
        Write-JsonFile -Path $pp -Object $cleanPrefsObj
    }

    # Seed benign <=128 B stubs, empty component dirs, and essential components
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "VariationsSeedV2") -Content ("s" * 59)
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "VariationsSafeSeedV2") -Content ("s" * 44)
    New-Item -ItemType Directory -Path (Join-Path $sb.UserData "EADPData Component") -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $sb.UserData "Domain Actions") -Force | Out-Null
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "WidevineCdm\4.10\widevinecdm.dll") -Content ("W" * 4096)
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "PKIMetadata\1.0\crs.pb") -Content ("P" * 4096)
    Write-Utf8NoBom -Path (Join-Path $sb.UserData "Trust Protection Lists\1.0\list.json") -Content ("T" * 4096)

    # Seed 20 shortcuts (4 Edge + 16 non-Edge across Desktop, Start Menu, Taskbar, Public Desktop, ProgramData)
    $edgeLnk1 = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    $edgeLnk2 = Join-Path $sb.UserTaskbar "Microsoft Edge.lnk"
    $edgeLnk3 = Join-Path $sb.SystemShortcutRoots[0] "Microsoft Edge Public.lnk"
    $edgeLnk4 = Join-Path $user2Desktop "Microsoft Edge.lnk"
    New-TestShortcut -ShortcutPath $edgeLnk1 -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
    New-TestShortcut -ShortcutPath $edgeLnk2 -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Profile 1"'
    New-TestShortcut -ShortcutPath $edgeLnk3 -TargetPath $sb.FakeEdgeExe -Arguments ""
    New-TestShortcut -ShortcutPath $edgeLnk4 -TargetPath $sb.FakeEdgeExe -Arguments ""

    $nonEdgeLnks = @()
    $shortcutTargets = @($sb.UserDesktop, $sb.UserStartMenu, $sb.SystemShortcutRoots[0], $sb.SystemShortcutRoots[1])
    for ($i = 1; $i -le 16; $i++) {
        $dir = $shortcutTargets[$i % $shortcutTargets.Count]
        $lnkP = Join-Path $dir "NonEdgeApp_$i.lnk"
        New-TestShortcut -ShortcutPath $lnkP -TargetPath "C:\Windows\System32\notepad.exe" -Arguments "C:\file_$i.txt"
        $nonEdgeLnks += $lnkP
    }

    # Initial enforcement + warm-up to establish clean 0-drift steady state
    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Stopped"
    $initDrift = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($initDrift -gt 0) "Initial enforcement pass should harden benchmark sandbox"
    Assert-Equal (Invoke-GuardOnce -Sandbox $sb) 0 "Warm-up pass must report 0 drift"

    # Snapshot SHA256 + LastWriteTimeUtc.Ticks on watched files + guard.log byte size before idle runs
    $rbPath = Join-Path $sb.InstallRoot "rollback-state.json"
    Assert-True (Test-Path $rbPath) "rollback-state.json should exist after initial enforcement pass"
    $watchedFiles = @(
        $sb.HostsPath, $rbPath, $lsPath1, $lsPath2, $prefsDef, $prefsP1, $prefsP2, $prefsU2,
        $edgeLnk1, $edgeLnk2, $edgeLnk3, $edgeLnk4, $nonEdgeLnks[0], $nonEdgeLnks[1]
    )
    $snapHash = @{}
    $snapTicks = @{}
    foreach ($wf in $watchedFiles) {
        $snapHash[$wf] = Get-FileSha256 -Path $wf
        $snapTicks[$wf] = (Get-Item -Path $wf).LastWriteTimeUtc.Ticks
    }
    $logBeforeLen = (Get-Item -Path $sb.LogPath).Length
    $logBeforeTicks = (Get-Item -Path $sb.LogPath).LastWriteTimeUtc.Ticks

    # Small delay so any accidental write would produce a distinct LastWriteTimeUtc
    Start-Sleep -Milliseconds 30

    # Part 1: Warm in-process Invoke-GuardPass latency benchmark (10 runs via isolated dot-source scope)
    $inProcResult = & {
        param($guardFile, $cfgFile)
        . $guardFile
        $cfg = Load-GuardConfig -Path $cfgFile
        $warmDrift = Invoke-GuardPass -Config $cfg
        if ($warmDrift -ne 0) {
            throw "In-process warm-up returned non-zero drift: $warmDrift"
        }
        $samples = @()
        for ($r = 0; $r -lt 10; $r++) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $d = Invoke-GuardPass -Config $cfg
            $sw.Stop()
            if ($d -ne 0) {
                throw "In-process idle run $r returned non-zero drift: $d"
            }
            $samples += $sw.Elapsed.TotalMilliseconds
        }
        return ,$samples
    } $GuardScript $sb.ConfigPath

    $minMs = [math]::Round((($inProcResult | Measure-Object -Minimum).Minimum), 2)
    $avgMs = [math]::Round((($inProcResult | Measure-Object -Average).Average), 2)
    $maxMs = [math]::Round((($inProcResult | Measure-Object -Maximum).Maximum), 2)

    # Part 2: Direct -Once script invocation benchmark (3 runs)
    $onceSamples = @()
    for ($r = 0; $r -lt 3; $r++) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $d = Invoke-GuardOnce -Sandbox $sb
        $sw.Stop()
        Assert-Equal $d 0 "Direct -Once idle run $r must return 0 drift"
        $onceSamples += $sw.Elapsed.TotalMilliseconds
    }
    $avgOnceMs = [math]::Round((($onceSamples | Measure-Object -Average).Average), 2)

    Write-Output ("    [BENCH] PS {0} warm 0-drift Invoke-GuardPass (10 runs): avg={1} ms, min={2} ms, max={3} ms | -Once avg={4} ms" -f $PsVersionLabel, $avgMs, $minMs, $maxMs, $avgOnceMs)

    # Assert fast execution targets
    Assert-True ($avgMs -lt 250) "Warm 0-drift in-process Invoke-GuardPass avg must be < 250 ms (actual: $avgMs ms)"
    Assert-True ($avgOnceMs -lt 500) "Warm 0-drift -Once invocation avg must be < 500 ms (actual: $avgOnceMs ms)"

    # Part 3: Strict ZERO-write verification across all files and guard.log
    foreach ($wf in $watchedFiles) {
        Assert-Equal (Get-FileSha256 -Path $wf) $snapHash[$wf] "Idle 0-drift pass must NOT alter SHA256 of $wf"
        Assert-Equal (Get-Item -Path $wf).LastWriteTimeUtc.Ticks $snapTicks[$wf] "Idle 0-drift pass must NOT touch LastWriteTime of $wf"
    }
    Assert-Equal (Get-Item -Path $sb.LogPath).Length $logBeforeLen "Idle 0-drift pass must NOT grow guard.log"
    Assert-Equal (Get-Item -Path $sb.LogPath).LastWriteTimeUtc.Ticks $logBeforeTicks "Idle 0-drift pass must NOT touch guard.log LastWriteTime"
}

# ---------------------------------------------------------------------------
# Final leftover check & summary
# ---------------------------------------------------------------------------
$leftoverDirs = 0
$leftoverReg = 0
foreach ($s in $Script:CreatedSandboxes) {
    if ($s.RootDir -and (Test-Path $s.RootDir)) {
        Remove-Item -Path $s.RootDir -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $s.RootDir) { $leftoverDirs++ }
    }
    if ($s.RegRoot -and (Test-Path $s.RegRoot)) {
        Remove-Item -Path $s.RegRoot -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path $s.RegRoot) { $leftoverReg++ }
    }
}

Write-Output ""
Write-Output "================================================================="
Write-Output ("  Results (PS {0}): {1} passed, {2} failed" -f $PsVersionLabel, $Script:PassedCount, $Script:FailedCount)
Write-Output ("  Cleanup check: {0} leftover temp dir(s), {1} leftover reg key(s)" -f $leftoverDirs, $leftoverReg)
Write-Output "================================================================="

if (($Script:FailedCount -gt 0) -or ($leftoverDirs -gt 0) -or ($leftoverReg -gt 0)) {
    exit 1
}
exit 0
