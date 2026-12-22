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
        Id                   = $id
        RootDir              = $rootDir
        RegRoot              = $regRoot
        InstallRoot          = $installRoot
        ConfigPath           = (Join-Path $installRoot "config.json")
        LogPath              = (Join-Path $installRoot "guard.log")
        UsersRoot            = $usersRoot
        UserProfile          = $userProfile
        UserData             = $userData
        DefaultProfile       = $defaultProfile
        Profile1             = $profile1
        UserDesktop          = $userDesktop
        UserStartMenu        = $userStartMenu
        UserTaskbar          = $userTaskbar
        SystemShortcutRoots  = @($pubDesktop, $progStartMenu)
        HostsPath            = $hostsPath
        FakeEdgeExe          = $fakeEdgeExe
        EdgePolicyKey        = $edgePolicyKey
        EdgeWowForcelistKey  = $edgeWowForcelistKey
        EdgeUpdatePolicyKey  = $edgeUpdatePolicyKey
        EdgeUpdateStateKey   = $edgeUpdateStateKey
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
        [bool]$SkipHosts = $false,
        [bool]$SkipShortcuts = $false,
        [string]$ForceEdgeRunningState = "Stopped"
    )
    $cfgObj = [ordered]@{
        Version               = "1.0.0"
        AllowlistIds          = @($AllowlistIds)
        ComponentUpdatesMode  = $ComponentUpdatesMode
        SkipHosts             = $SkipHosts
        SkipShortcuts         = $SkipShortcuts
        LogPath               = $Sandbox.LogPath
        EdgePolicyKey         = $Sandbox.EdgePolicyKey
        EdgeWowForcelistKey   = $Sandbox.EdgeWowForcelistKey
        EdgeUpdatePolicyKey   = $Sandbox.EdgeUpdatePolicyKey
        EdgeUpdateStateKey    = $Sandbox.EdgeUpdateStateKey
        HostsPath             = $Sandbox.HostsPath
        UsersRoot             = $Sandbox.UsersRoot
        SystemShortcutRoots   = @($Sandbox.SystemShortcutRoots)
        SkipFlushDns          = $true
        ForceEdgeRunningState = $ForceEdgeRunningState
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

Invoke-TestCase -Suite "A" -Name "A1: Multi-profile NTP extension auto-detection via puredge.ps1" -Body {
    param($sb)
    $idA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $idB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    $idC = "cccccccccccccccccccccccccccccccc"
    $idNonNtp = "dddddddddddddddddddddddddddddddd"

    # Default\Preferences: chrome_url_overrides.newtab (idA) + blocked_low_trust_policy_installs (idB)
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

    # Profile 1\Secure Preferences: idC has newtab override, idNonNtp does NOT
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

    # Run puredge.ps1 end-to-end against isolated sandbox
    $engineOut = & $EngineScript `
        -NoGuard `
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
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped"

    Assert-True (Test-Path $sb.ConfigPath) "config.json should be created"
    $cfg = Get-Content -Path $sb.ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $ids = @($cfg.AllowlistIds)

    Assert-True ($ids -contains $idA) "Should detect idA from Default Preferences chrome_url_overrides.newtab"
    Assert-True ($ids -contains $idB) "Should detect idB from Default Preferences blocked_low_trust_policy_installs"
    Assert-True ($ids -contains $idC) "Should detect idC from Profile 1 Secure Preferences manifest.chrome_url_overrides.newtab"
    Assert-True ($ids -notcontains $idNonNtp) "Must NOT include non-NTP extension idNonNtp"
    Assert-Equal $ids.Count 3 "Should detect exactly 3 unique NTP extension IDs"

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

    # Verify backups created
    $backupRoot = Join-Path $sb.InstallRoot "backups"
    Assert-True (Test-Path $backupRoot) "Backups directory should exist"
    $backupDirs = @(Get-ChildItem -Path $backupRoot -Directory)
    Assert-True ($backupDirs.Count -ge 1) "At least one timestamped backup directory should exist"
    Assert-True (Test-Path (Join-Path $backupDirs[0].FullName "hosts.bak")) "hosts.bak should exist in backup"
    Assert-True (Test-Path (Join-Path $backupDirs[0].FullName "Preferences.bak")) "Preferences.bak should exist in backup"
}

Invoke-TestCase -Suite "A" -Name "A2: Surgical ExtensionInstallForcelist scrubbing and Allowlist slot preservation" -Body {
    param($sb)
    $idNtp1 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $idNtp2 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    $idCorp = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    $idExistingAllow = "ffffffffffffffffffffffffffffffff"

    # Pre-seed non-contiguous Allowlist slot "2"
    $allowKey = Join-Path $sb.EdgePolicyKey "ExtensionInstallAllowlist"
    New-Item -Path $allowKey -Force | Out-Null
    New-ItemProperty -Path $allowKey -Name "2" -Value $idExistingAllow -PropertyType String -Force | Out-Null

    # Normal Forcelist: 1 NTP conflict + 1 unrelated corp extension
    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    New-Item -Path $flNormal -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp1;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "2" -Value "$idCorp;https://corp.example.com/update.xml" -PropertyType String -Force | Out-Null

    # WOW6432 Forcelist: ONLY NTP conflict -> entire key must be removed
    New-Item -Path $sb.EdgeWowForcelistKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeWowForcelistKey -Name "1" -Value "$idNtp2;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null

    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp1, $idNtp2) -SkipHosts $true -SkipShortcuts $true
    $drift = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift -gt 0) "First guard pass should detect and repair drift"

    # Normal Forcelist must still exist with ONLY corp extension preserved
    Assert-True (Test-Path $flNormal) "Normal Forcelist key must remain when unrelated entry exists"
    $flProps = Get-ItemProperty -Path $flNormal
    Assert-True (-not ($flProps.PSObject.Properties["1"])) "Conflicting NTP Forcelist entry '1' must be removed"
    Assert-True ([bool]($flProps.PSObject.Properties["2"])) "Unrelated corp Forcelist entry '2' must be preserved"
    Assert-Equal $flProps."2" "$idCorp;https://corp.example.com/update.xml" "Corp Forcelist value must be unchanged"

    # WOW6432 Forcelist must be removed completely
    Assert-True (-not (Test-Path $sb.EdgeWowForcelistKey)) "WOW6432 Forcelist key must be deleted when 0 entries remain"

    # Existing non-contiguous Allowlist slot "2" must NOT be overwritten
    $allowProps = Get-ItemProperty -Path $allowKey
    Assert-Equal $allowProps."2" $idExistingAllow "Existing Allowlist slot '2' must not be overwritten"
    $allowVals = @()
    foreach ($p in $allowProps.PSObject.Properties) {
        if ($p.Name -notlike "PS*") { $allowVals += [string]$p.Value }
    }
    Assert-True ($allowVals -contains $idNtp1) "Allowlist must contain idNtp1"
    Assert-True ($allowVals -contains $idNtp2) "Allowlist must contain idNtp2"

    # Now remove corp entry and re-inject NTP conflict into Normal Forcelist -> key should delete completely
    Remove-ItemProperty -Path $flNormal -Name "2" -Force
    New-ItemProperty -Path $flNormal -Name "1" -Value $idNtp1 -PropertyType String -Force | Out-Null
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift2 -gt 0) "Re-injected Normal Forcelist conflict should be repaired"
    Assert-True (-not (Test-Path $flNormal)) "Normal Forcelist key must be deleted when no entries remain"
}

Invoke-TestCase -Suite "A" -Name "A3: Smart empty-stub vs real-payload detection and locked-file resilience" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $true -SkipShortcuts $true
    # Establish clean baseline policies first
    Invoke-GuardOnce -Sandbox $sb | Out-Null

    # Create benign <=128 B stubs and empty component dirs
    $seedMain = Join-Path $sb.UserData "VariationsSeedV2"
    $seedSafe = Join-Path $sb.UserData "VariationsSafeSeedV2"
    $seedRuntime = Join-Path $sb.UserData "VariationsRuntimeSeedV2"
    $eadpDir = Join-Path $sb.UserData "EADPData Component"
    $domainDir = Join-Path $sb.UserData "Domain Actions"

    Write-Utf8NoBom -Path $seedMain -Content ("x" * 59)
    Write-Utf8NoBom -Path $seedSafe -Content ("y" * 44)
    Write-Utf8NoBom -Path $seedRuntime -Content ("z" * 128)
    New-Item -ItemType Directory -Path $eadpDir -Force | Out-Null
    New-Item -ItemType Directory -Path $domainDir -Force | Out-Null

    $logLenBefore = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    $driftStubs = Invoke-GuardOnce -Sandbox $sb
    $logLenAfter = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }

    Assert-Equal $driftStubs 0 "Empty stubs (<=128 B) and empty dirs must produce 0 drift"
    Assert-Equal $logLenAfter $logLenBefore "guard.log must not grow when only empty stubs/dirs exist"
    Assert-True (Test-Path $seedMain) "59 B VariationsSeedV2 stub must be untouched"
    Assert-True (Test-Path $seedSafe) "44 B VariationsSafeSeedV2 stub must be untouched"
    Assert-True (Test-Path $seedRuntime) "128 B VariationsRuntimeSeedV2 boundary stub must be untouched"
    Assert-True (Test-Path $domainDir) "Empty Domain Actions dir must be untouched"

    # Inject real >128 B payloads and populated component files
    Write-Utf8NoBom -Path $seedMain -Content ("A" * 15360)
    Write-Utf8NoBom -Path (Join-Path $eadpDir "4.0.4.27\data.txt") -Content ("B" * 4096)
    Write-Utf8NoBom -Path (Join-Path $domainDir "domain_actions.dll") -Content ("C" * 2048)

    $driftPayloads = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftPayloads 3 "Should detect and purge 1 seed + 2 populated component dirs"
    Assert-True (-not (Test-Path $seedMain)) "15 KB VariationsSeedV2 payload must be purged"
    Assert-True (-not (Test-Path $eadpDir)) "Populated EADPData Component dir must be purged"
    Assert-True (-not (Test-Path $domainDir)) "Populated Domain Actions dir must be purged"
    Assert-True (Test-Path $seedRuntime) "128 B VariationsRuntimeSeedV2 stub must STILL remain untouched"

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

    # Once unlocked, next pass purges it immediately
    $driftUnlocked = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftUnlocked 1 "Unlocked 16 KB seed must be purged on next pass"
    Assert-True (-not (Test-Path $seedMain)) "Unlocked 16 KB seed must no longer exist"
}

Invoke-TestCase -Suite "A" -Name "A4: Preferences surgical cleanup and Secure Preferences SHA256 immutability" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"

    $prefsData = [ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        custom_user_setting = "preserve-this-value"
        entsec_defaults_protection = [ordered]@{ enabled = $true; ntp_disabled = $true }
        edge_ux_config = [ordered]@{ campaign_id = "cn_hijack_test" }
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
    Assert-True ($drift -gt 0) "Guard should clean hijacking keys when Edge is stopped"

    $prefsAfter = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not ($prefsAfter.PSObject.Properties["entsec_defaults_protection"])) "entsec_defaults_protection must be removed"
    Assert-True (-not ($prefsAfter.PSObject.Properties["edge_ux_config"])) "edge_ux_config must be removed"
    Assert-True (-not ($prefsAfter.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) "extensions.blocked_low_trust_policy_installs must be removed"

    Assert-Equal $prefsAfter.bookmark_bar.show_on_all_tabs $true "bookmark_bar.show_on_all_tabs must be preserved"
    Assert-Equal $prefsAfter.custom_user_setting "preserve-this-value" "custom_user_setting must be preserved"
    Assert-True ([bool]($prefsAfter.extensions.PSObject.Properties["chrome_url_overrides"])) "extensions.chrome_url_overrides must be preserved"
    Assert-Equal $prefsAfter.extensions.chrome_url_overrides.newtab[0].entry "chrome-extension://$idNtp/index.html" "newtab override entry must be preserved"

    $spHashAfter = Get-FileSha256 -Path $spPath
    Assert-Equal $spHashAfter $spHashBefore "Secure Preferences SHA256 must be 100% unchanged"
}

Invoke-TestCase -Suite "A" -Name "A5: hosts precision, partial tampering repair, idempotency, and Store preservation" -Body {
    param($sb)
    Write-SandboxGuardConfig -Sandbox $sb -SkipHosts $false -SkipShortcuts $true
    $drift1 = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($drift1 -gt 0) "First pass should write hosts block"

    $hostsText1 = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsText1 "# >>> puredge cloud-config block >>>" "Start marker should be present"
    Assert-Contains $hostsText1 "0.0.0.0 config.edge.skype.com" "config.edge.skype.com should be blocked"
    Assert-Contains $hostsText1 "0.0.0.0 edgeassetservice.azureedge.net" "edgeassetservice.azureedge.net should be blocked"
    Assert-Contains $hostsText1 "# <<< puredge cloud-config block <<<" "End marker should be present"
    Assert-Contains $hostsText1 "127.0.0.1 localhost" "Unrelated localhost entry must be preserved"
    Assert-Contains $hostsText1 "10.0.0.5 internal.corp.local" "Unrelated custom host entry must be preserved"
    Assert-NotContains $hostsText1 "edge.microsoft.com" "edge.microsoft.com must NEVER be blocked"

    # Second pass must be idempotent (0 drift, exact same bytes)
    $hostsHash1 = Get-FileSha256 -Path $sb.HostsPath
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    $hostsHash2 = Get-FileSha256 -Path $sb.HostsPath
    Assert-Equal $drift2 0 "Second pass on intact hosts must produce 0 drift"
    Assert-Equal $hostsHash2 $hostsHash1 "hosts file bytes must not change on idempotent pass"

    # Partial tampering: delete only config.edge.skype.com inside marker block
    $tampered = $hostsText1 -replace "(?m)^0\.0\.0\.0 config\.edge\.skype\.com\r?\n?", ""
    Write-Utf8NoBom -Path $sb.HostsPath -Content $tampered
    $drift3 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift3 1 "Partial hosts tampering must be detected as 1 drift item"

    $hostsText3 = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsText3 "0.0.0.0 config.edge.skype.com" "Removed entry must be restored"
    Assert-Contains $hostsText3 "0.0.0.0 edgeassetservice.azureedge.net" "Remaining entry must still be present"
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

    # Re-run must be idempotent
    $drift2 = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $drift2 0 "Second pass on patched shortcuts must produce 0 drift"
}

# ===========================================================================
# SUITE B - Continuous Cloud-Config Blocking During Live Edge Lifecycle
# ===========================================================================

Invoke-TestCase -Suite "B" -Name "B1+B2: Running Edge blocks all drift except Preferences; Stopped Edge cleans Preferences" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"
    $edgeLnk = Join-Path $sb.UserTaskbar "Microsoft Edge.lnk"

    # Initial clean setup
    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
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

    # --- Simulate Edge & EdgeUpdate tampering WHILE Edge is RUNNING ---
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExperimentationAndConfigurationServiceControl" -Value 2 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ComponentUpdatesMode" -Value 0 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeAssetDeliveryServiceEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
    Remove-ItemProperty -Path $sb.EdgePolicyKey -Name "ChromeVariations" -Force
    New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExtensionManifestV2Availability" -Value "corrupted-string" -PropertyType String -Force | Out-Null

    New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "etag-live-1" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "ECSExpiryConfig" -Value "expiry-cfg" -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "ECSExpiryTime" -Value "999999" -PropertyType String -Force | Out-Null

    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"
    New-Item -Path $flNormal -Force | Out-Null
    New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null

    # Wipe hosts puredge entries
    Write-Utf8NoBom -Path $sb.HostsPath -Content "127.0.0.1 localhost`r`n"

    # Overwrite Edge shortcut (simulating Edge auto-update)
    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments "--source-shortcut-location=2"

    # Regenerate non-empty cloud seed & EADPData Component payload
    $seedPath = Join-Path $sb.UserData "VariationsSeedV2"
    $eadpPath = Join-Path $sb.UserData "EADPData Component"
    Write-Utf8NoBom -Path $seedPath -Content ("S" * 16384)
    Write-Utf8NoBom -Path (Join-Path $eadpPath "4.0.4.27\data.txt") -Content ("E" * 8192)

    # Inject hijacking keys into Preferences while Edge is running
    Write-JsonFile -Path $prefsPath -Object ([ordered]@{
        bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
        entsec_defaults_protection = [ordered]@{ triggered = $true }
        edge_ux_config = [ordered]@{ payload = "cloud" }
        extensions   = [ordered]@{
            chrome_url_overrides = [ordered]@{
                newtab = @([ordered]@{ active = $true; entry = "chrome-extension://$idNtp/index.html" })
            }
            blocked_low_trust_policy_installs = [ordered]@{ $idNtp = $true }
        }
    })
    $prefsHashWhileRunning = Get-FileSha256 -Path $prefsPath

    # Run guard pass while Edge is RUNNING
    $driftRunning = Invoke-GuardOnce -Sandbox $sb
    Assert-True ($driftRunning -ge 10) "Guard must detect and repair all live drift items while Edge is running"

    # Verify ALL non-Preferences defenses were immediately repaired
    $ep = Get-ItemProperty -Path $sb.EdgePolicyKey
    Assert-Equal ([int]$ep.ExperimentationAndConfigurationServiceControl) 0 "ECS policy must be restored to 0"
    Assert-Equal ([int]$ep.ComponentUpdatesMode) 2 "ComponentUpdatesMode must be restored to 2"
    Assert-Equal ([int]$ep.EdgeAssetDeliveryServiceEnabled) 0 "EdgeAssetDeliveryServiceEnabled must be restored to 0"
    Assert-Equal ([int]$ep.ChromeVariations) 2 "ChromeVariations must be restored to 2"
    Assert-Equal ([int]$ep.ExtensionManifestV2Availability) 2 "Corrupted string policy must be repaired to DWord 2"

    $euState = Get-ItemProperty -Path $sb.EdgeUpdateStateKey -ErrorAction SilentlyContinue
    $hasEtag = $euState -and ($euState.PSObject.Properties["LastECSETag"])
    $hasExpiryCfg = $euState -and ($euState.PSObject.Properties["ECSExpiryConfig"])
    $hasExpiryTime = $euState -and ($euState.PSObject.Properties["ECSExpiryTime"])
    Assert-True (-not $hasEtag) "LastECSETag must be cleared"
    Assert-True (-not $hasExpiryCfg) "ECSExpiryConfig must be cleared"
    Assert-True (-not $hasExpiryTime) "ECSExpiryTime must be cleared"

    Assert-True (-not (Test-Path $flNormal)) "Re-injected Forcelist must be removed"

    $hostsNow = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-Contains $hostsNow "0.0.0.0 config.edge.skype.com" "hosts config.edge.skype.com must be restored"
    Assert-Contains $hostsNow "0.0.0.0 edgeassetservice.azureedge.net" "hosts edgeassetservice.azureedge.net must be restored"

    $lnkArgsNow = Get-ShortcutArguments -ShortcutPath $edgeLnk
    Assert-Contains $lnkArgsNow "msPreventTabUpdateNTPHijack" "Overwritten Edge shortcut must be re-patched"
    Assert-NotContains $lnkArgsNow "--source-shortcut-location" "--source-shortcut-location must be stripped"

    Assert-True (-not (Test-Path $seedPath)) "Regenerated 16 KB VariationsSeedV2 must be purged while Edge runs"
    Assert-True (-not (Test-Path $eadpPath)) "Regenerated EADPData Component must be purged while Edge runs"

    # CRITICAL: Preferences MUST NOT be edited while Edge is running!
    $prefsHashAfterRunning = Get-FileSha256 -Path $prefsPath
    Assert-Equal $prefsHashAfterRunning $prefsHashWhileRunning "Preferences must NOT be modified while Edge is running"
    Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences must remain unchanged"

    # --- B2: Edge transitions Running -> Stopped ---
    Write-SandboxGuardConfig -Sandbox $sb -AllowlistIds @($idNtp) -ForceEdgeRunningState "Stopped"
    $driftStopped = Invoke-GuardOnce -Sandbox $sb
    Assert-Equal $driftStopped 1 "Stopped pass should clean Preferences (1 drift item)"

    $prefsCleaned = Get-Content -Path $prefsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not ($prefsCleaned.PSObject.Properties["entsec_defaults_protection"])) "entsec_defaults_protection must be cleaned after Edge stops"
    Assert-True (-not ($prefsCleaned.PSObject.Properties["edge_ux_config"])) "edge_ux_config must be cleaned after Edge stops"
    Assert-True (-not ($prefsCleaned.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) "blocked_low_trust_policy_installs must be cleaned after Edge stops"
    Assert-Equal $prefsCleaned.bookmark_bar.show_on_all_tabs $true "Unrelated Preferences key must remain intact"
    Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences must STILL be 100% unchanged"
}

Invoke-TestCase -Suite "B" -Name "B3: Live -Watch continuous daemon neutralizes 3 successive attack waves" -Body {
    param($sb)
    $idNtp = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    $prefsPath = Join-Path $sb.DefaultProfile "Preferences"
    $spPath = Join-Path $sb.DefaultProfile "Secure Preferences"
    $edgeLnk = Join-Path $sb.UserDesktop "Microsoft Edge.lnk"
    $seedPath = Join-Path $sb.UserData "VariationsSeedV2"
    $eadpPath = Join-Path $sb.UserData "EADPData Component"
    $flNormal = Join-Path $sb.EdgePolicyKey "ExtensionInstallForcelist"

    New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments '--profile-directory="Default"'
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

    # Establish initial baseline and start watcher in Running state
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

        # Wait for watcher startup log
        $started = Wait-Until -TimeoutSeconds 10 -Condition {
            if (-not (Test-Path $sb.LogPath)) { return $false }
            $txt = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            return ($txt -and ($txt -like "*started in continuous watch mode*"))
        }
        Assert-True $started "Watcher daemon must start and log startup message"
        Assert-True (-not $proc.HasExited) "Watcher daemon process must remain alive"

        # ---- WAVE 1: Policy revert + 16 KB VariationsSeedV2 + EADPData payload ----
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "ExperimentationAndConfigurationServiceControl" -Value 2 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "ComponentUpdatesMode" -Value 0 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $sb.EdgePolicyKey -Name "EdgeAssetDeliveryServiceEnabled" -Value 1 -PropertyType DWord -Force | Out-Null
        Write-Utf8NoBom -Path $seedPath -Content ("W" * 16384)
        Write-Utf8NoBom -Path (Join-Path $eadpPath "4.0.4.28\data.txt") -Content ("P" * 4096)

        $wave1Ok = Wait-Until -TimeoutSeconds 10 -Condition {
            $ep = Get-ItemProperty -Path $sb.EdgePolicyKey -ErrorAction SilentlyContinue
            if (-not $ep) { return $false }
            $pOk = ([int]$ep.ExperimentationAndConfigurationServiceControl -eq 0) -and
                   ([int]$ep.ComponentUpdatesMode -eq 2) -and
                   ([int]$ep.EdgeAssetDeliveryServiceEnabled -eq 0)
            $cOk = (-not (Test-Path $seedPath)) -and (-not (Test-Path $eadpPath))
            return ($pOk -and $cOk)
        }
        Assert-True $wave1Ok "Wave 1 (policy revert + 16KB VariationsSeedV2 + EADPData) must be neutralized by live watcher"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 1"

        # ---- WAVE 2: Shortcut overwrite + hosts wipe + Forcelist re-injection + EdgeUpdate ECS keys ----
        New-TestShortcut -ShortcutPath $edgeLnk -TargetPath $sb.FakeEdgeExe -Arguments "--source-shortcut-location=3"
        Write-Utf8NoBom -Path $sb.HostsPath -Content "127.0.0.1 localhost`r`n"
        New-Item -Path $flNormal -Force | Out-Null
        New-ItemProperty -Path $flNormal -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
        New-Item -Path $sb.EdgeWowForcelistKey -Force | Out-Null
        New-ItemProperty -Path $sb.EdgeWowForcelistKey -Name "1" -Value "$idNtp;https://edge.microsoft.com/extensionwebstorebase/v1/crx" -PropertyType String -Force | Out-Null
        New-Item -Path $sb.EdgeUpdateStateKey -Force | Out-Null
        New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "LastECSETag" -Value "wave2-etag" -PropertyType String -Force | Out-Null
        New-ItemProperty -Path $sb.EdgeUpdateStateKey -Name "ECSExpiryConfig" -Value "wave2-exp" -PropertyType String -Force | Out-Null

        $wave2Ok = Wait-Until -TimeoutSeconds 10 -Condition {
            $lnkNow = Get-ShortcutArguments -ShortcutPath $edgeLnk
            $lnkOk = ($lnkNow -like "*msPreventTabUpdateNTPHijack*") -and ($lnkNow -notlike "*--source-shortcut-location*")
            $hTxt = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            $hOk = $hTxt -and ($hTxt -like "*0.0.0.0 config.edge.skype.com*") -and ($hTxt -like "*0.0.0.0 edgeassetservice.azureedge.net*")
            $flOk = (-not (Test-Path $flNormal)) -and (-not (Test-Path $sb.EdgeWowForcelistKey))
            $euProps = Get-ItemProperty -Path $sb.EdgeUpdateStateKey -ErrorAction SilentlyContinue
            $euOk = (-not ($euProps -and ($euProps.PSObject.Properties["LastECSETag"]))) -and
                    (-not ($euProps -and ($euProps.PSObject.Properties["ECSExpiryConfig"])))
            return ($lnkOk -and $hOk -and $flOk -and $euOk)
        }
        Assert-True $wave2Ok "Wave 2 (shortcut + hosts + Forcelist + EdgeUpdate ECS) must be neutralized by live watcher"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 2"

        # ---- WAVE 3: Switch ForceEdgeRunningState -> Stopped + inject Preferences hijacking keys ----
        Write-JsonFile -Path $prefsPath -Object ([ordered]@{
            bookmark_bar = [ordered]@{ show_on_all_tabs = $true }
            entsec_defaults_protection = [ordered]@{ wave = 3 }
            edge_ux_config = [ordered]@{ wave = 3 }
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
            if (-not $pRaw) { return $false }
            $pObj = $pRaw | ConvertFrom-Json
            if (-not $pObj) { return $false }
            $noEntsec = -not ($pObj.PSObject.Properties["entsec_defaults_protection"])
            $noUx = -not ($pObj.PSObject.Properties["edge_ux_config"])
            $noBlt = -not (($pObj.PSObject.Properties["extensions"]) -and ($pObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"]))
            return ($noEntsec -and $noUx -and $noBlt)
        }
        Assert-True $wave3Ok "Wave 3 (Preferences cleanup on Edge stop) must be neutralized by live watcher"
        Assert-True (-not $proc.HasExited) "Watcher must remain alive after Wave 3"
        Assert-Equal (Get-FileSha256 -Path $spPath) $spHashInitial "Secure Preferences SHA256 must remain 100% unchanged through all 3 waves"

        # Verify guard.log recorded drift events across all waves
        $logContent = Get-Content -Path $sb.LogPath -Raw -Encoding UTF8
        Assert-Contains $logContent "[DRIFT] Restored policy ExperimentationAndConfigurationServiceControl=0" "guard.log should record policy repair"
        Assert-Contains $logContent "[DRIFT] Purged non-empty cloud seed" "guard.log should record seed purge"
        Assert-Contains $logContent "[DRIFT] Purged populated cloud component" "guard.log should record EADPData purge"
        Assert-Contains $logContent "[DRIFT] Re-patched Edge shortcut" "guard.log should record shortcut re-patch"
        Assert-Contains $logContent "[DRIFT] Restored hosts entries" "guard.log should record hosts repair"
        Assert-Contains $logContent "[DRIFT] Removed conflicting ExtensionInstallForcelist" "guard.log should record Forcelist scrub"
        Assert-Contains $logContent "[DRIFT] Cleared EdgeUpdate ECS cache property" "guard.log should record EdgeUpdate ECS clear"
        Assert-Contains $logContent "[DRIFT] Cleaned hijacking/cloud keys" "guard.log should record Preferences cleanup"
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

    # Install via puredge.ps1 into sandbox
    & $EngineScript `
        -NoGuard `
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
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots `
        -ForceEdgeRunningState "Stopped" | Out-Null

    # Second guard pass must produce 0 drift and 0 new log bytes
    $logSizeBefore = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    $driftSecond = Invoke-GuardOnce -Sandbox $sb
    $logSizeAfter = if (Test-Path $sb.LogPath) { (Get-Item $sb.LogPath).Length } else { 0 }
    Assert-Equal $driftSecond 0 "Idempotent second pass must return 0 drift"
    Assert-Equal $logSizeAfter $logSizeBefore "Idempotent second pass must not write spurious log lines"

    # Verify -Status output
    $statusLines = & $EngineScript `
        -Status `
        -SkipScheduledTask `
        -TargetUserProfile $sb.UserProfile `
        -InstallRoot $sb.InstallRoot `
        -HostsPath $sb.HostsPath `
        -EdgePolicyKey $sb.EdgePolicyKey `
        -EdgeWowForcelistKey $sb.EdgeWowForcelistKey
    $statusText = ($statusLines -join "`n")
    Assert-Contains $statusText "[OK]   ExperimentationAndConfigurationServiceControl = 0" "-Status should report active ECS policy"
    Assert-Contains $statusText "[BLOCKED] config.edge.skype.com" "-Status should report blocked hosts domain"
    Assert-Contains $statusText "[CLEAN]   VariationsSeedV2" "-Status should report clean seed"

    # Verify -Uninstall cleanly reverses changes and preserves backups + unrelated data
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
        -UsersRoot $sb.UsersRoot `
        -SystemShortcutRoots $sb.SystemShortcutRoots | Out-Null

    $epAfter = Get-ItemProperty -Path $sb.EdgePolicyKey -ErrorAction SilentlyContinue
    Assert-True (-not ($epAfter -and ($epAfter.PSObject.Properties["ExperimentationAndConfigurationServiceControl"]))) "ECS policy must be removed on uninstall"
    Assert-True (-not ($epAfter -and ($epAfter.PSObject.Properties["ComponentUpdatesMode"]))) "ComponentUpdatesMode must be removed on uninstall"

    $euAfter = Get-ItemProperty -Path $sb.EdgeUpdatePolicyKey -ErrorAction SilentlyContinue
    Assert-True (-not ($euAfter -and ($euAfter.PSObject.Properties["UpdaterExperimentationAndConfigurationServiceControl"]))) "EdgeUpdate ECS policy must be removed on uninstall"

    $hostsAfter = Get-Content -Path $sb.HostsPath -Raw -Encoding UTF8
    Assert-NotContains $hostsAfter "config.edge.skype.com" "puredge hosts block must be removed on uninstall"
    Assert-NotContains $hostsAfter "edgeassetservice.azureedge.net" "puredge hosts block must be removed on uninstall"
    Assert-Contains $hostsAfter "127.0.0.1 localhost" "Unrelated hosts entry must remain after uninstall"
    Assert-Contains $hostsAfter "10.0.0.5 internal.corp.local" "Unrelated custom host must remain after uninstall"

    $lnkRestored = Get-ShortcutArguments -ShortcutPath $edgeLnk
    Assert-NotContains $lnkRestored "msPreventTabUpdateNTPHijack" "--disable-features must be stripped on uninstall"
    Assert-Contains $lnkRestored '--profile-directory="Default"' "Original profile arg must be preserved on uninstall"

    Assert-True (-not (Test-Path $sb.ConfigPath)) "config.json must be removed on uninstall"
    Assert-True (-not (Test-Path (Join-Path $sb.InstallRoot "puredge-guard.ps1"))) "Staged guard script must be removed on uninstall"
    Assert-True (Test-Path (Join-Path $sb.InstallRoot "backups")) "Backups directory must be preserved on uninstall"
}

Invoke-TestCase -Suite "C" -Name "C2: ASCII-only (0 non-ASCII bytes) and PS 5.1 + PS 7 parser syntax check on all .ps1 files" -Body {
    param($sb)
    $psFiles = @(Get-ChildItem -Path $RepoRoot -Recurse -Filter "*.ps1" | Select-Object -ExpandProperty FullName)
    Assert-True ($psFiles.Count -ge 4) "Expected at least 4 .ps1 files (install, puredge, puredge-guard, Run-Tests)"

    # 1. Strict ASCII-only byte check (every byte must be <= 127)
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

    # 2. Parse all .ps1 files in the current PowerShell runtime
    foreach ($f in $psFiles) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errors) | Out-Null
        $errCount = if ($errors) { $errors.Count } else { 0 }
        Assert-Equal $errCount 0 ("Parse error(s) in $f under PS ${PsVersionLabel}: " + ($errors -join "; "))
    }

    # 3. Also verify parsing under both powershell.exe (5.1) and pwsh.exe (7+) when present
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

    # 4. Verify install.ps1 handles StrictMode iex-style execution (no direct unguarded $MyInvocation.MyCommand.Path)
    $installText = Get-Content -Path $InstallScript -Raw -Encoding UTF8
    Assert-Contains $installText 'PSObject.Properties["Path"]' "install.ps1 must guard MyInvocation.MyCommand.Path for irm | iex under StrictMode"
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
