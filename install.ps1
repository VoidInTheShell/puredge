# puredge one-click bootstrapper
# Usage (PowerShell):
#   irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1 | iex
#   irm https://raw.githubusercontent.com/VoidInTheShell/puredge/main/install.ps1 | iex
#
# Usage with parameters:
#   & ([scriptblock]::Create((irm https://cdn.jsdelivr.net/gh/VoidInTheShell/puredge@main/install.ps1))) -InstallGuard -CloseEdge

param(
    [ValidateSet("cdn", "raw")]
    [string]$Source = "cdn",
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
    [switch]$Status,
    [switch]$Uninstall,
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Ensure TLS 1.2 for Windows PowerShell 5.1 compatibility
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}
catch {
    # Ignore if already configured by OS
}

$RepoOwner = "VoidInTheShell"
$RepoName = "puredge"
$Branch = "main"

$CdnBase = "https://cdn.jsdelivr.net/gh/$RepoOwner/$RepoName@$Branch"
$RawBase = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$Branch"

function Download-PureEdgeFile {
    param(
        [string]$RelativePath,
        [string]$DestinationPath,
        [string]$PreferredSource
    )

    $urls = @()
    if ($PreferredSource -eq "raw") {
        $urls = @("$RawBase/$RelativePath", "$CdnBase/$RelativePath")
    } else {
        $urls = @("$CdnBase/$RelativePath", "$RawBase/$RelativePath")
    }

    $lastError = $null
    foreach ($url in $urls) {
        try {
            Write-Output "[INFO] Downloading $RelativePath from $url"
            Invoke-WebRequest -Uri $url -OutFile $DestinationPath -UseBasicParsing -TimeoutSec 30
            if ((Test-Path $DestinationPath) -and ((Get-Item $DestinationPath).Length -gt 0)) {
                return $true
            }
        }
        catch {
            $lastError = $_
            Write-Warning "[WARN] Failed from $url : $_"
        }
    }

    throw "Unable to download $RelativePath from any source. Last error: $lastError"
}

Write-Output ""
Write-Output "=================================================="
Write-Output "  puredge - Microsoft Edge Anti-Cloud-Config Tool"
Write-Output "=================================================="
Write-Output ""

# Detect local repository vs remote (irm | iex) execution
$ScriptPath = ""
if ($MyInvocation -and $MyInvocation.MyCommand -and ($MyInvocation.MyCommand.PSObject.Properties["Path"])) {
    $ScriptPath = $MyInvocation.MyCommand.Path
}
$LocalEngine = ""
if ($ScriptPath) {
    $ScriptDir = Split-Path -Parent $ScriptPath
    $Candidate = Join-Path $ScriptDir "scripts\puredge.ps1"
    if (Test-Path $Candidate) {
        $LocalEngine = $Candidate
    }
}

$EnginePath = ""
if ($LocalEngine) {
    Write-Output "[INFO] Running from local repository: $LocalEngine"
    $EnginePath = $LocalEngine
} else {
    $StageDir = Join-Path $env:TEMP "puredge-setup"
    $StageScripts = Join-Path $StageDir "scripts"
    if (-not (Test-Path $StageScripts)) {
        New-Item -ItemType Directory -Path $StageScripts -Force | Out-Null
    }
    $EnginePath = Join-Path $StageScripts "puredge.ps1"
    $GuardPath = Join-Path $StageScripts "puredge-guard.ps1"

    Download-PureEdgeFile -RelativePath "scripts/puredge.ps1" -DestinationPath $EnginePath -PreferredSource $Source | Out-Null
    Download-PureEdgeFile -RelativePath "scripts/puredge-guard.ps1" -DestinationPath $GuardPath -PreferredSource $Source | Out-Null
}

# Build pass-through arguments (Hashtable for direct splatting, Array for Start-Process)
$ForwardMap = @{
    TargetUserProfile = $env:USERPROFILE
}
$QuotedUserProfile = "`"$env:USERPROFILE`""
$ForwardCliArgs = @("-TargetUserProfile", $QuotedUserProfile)

if ($InstallGuard) { $ForwardMap["InstallGuard"] = $true; $ForwardCliArgs += "-InstallGuard" }
if ($NoGuard) { $ForwardMap["NoGuard"] = $true; $ForwardCliArgs += "-NoGuard" }
if ($CloseEdge) { $ForwardMap["CloseEdge"] = $true; $ForwardCliArgs += "-CloseEdge" }
if ($KeepComponentUpdates) { $ForwardMap["KeepComponentUpdates"] = $true; $ForwardCliArgs += "-KeepComponentUpdates" }
if ($KeepStartupBoost) { $ForwardMap["KeepStartupBoost"] = $true; $ForwardCliArgs += "-KeepStartupBoost" }
if ($KeepSidebar) { $ForwardMap["KeepSidebar"] = $true; $ForwardCliArgs += "-KeepSidebar" }
if ($KeepCopilot) { $ForwardMap["KeepCopilot"] = $true; $ForwardCliArgs += "-KeepCopilot" }
if ($SkipHosts) { $ForwardMap["SkipHosts"] = $true; $ForwardCliArgs += "-SkipHosts" }
if ($SkipShortcuts) { $ForwardMap["SkipShortcuts"] = $true; $ForwardCliArgs += "-SkipShortcuts" }
if ($Status) { $ForwardMap["Status"] = $true; $ForwardCliArgs += "-Status" }
if ($Uninstall) { $ForwardMap["Uninstall"] = $true; $ForwardCliArgs += "-Uninstall" }
if ($NonInteractive) { $ForwardMap["NonInteractive"] = $true; $ForwardCliArgs += "-NonInteractive" }
if ($GuardIntervalMinutes -ne 15) {
    $ForwardMap["GuardIntervalMinutes"] = $GuardIntervalMinutes
    $ForwardCliArgs += "-GuardIntervalMinutes"
    $ForwardCliArgs += $GuardIntervalMinutes.ToString()
}
if ($AllowlistIds -and ($AllowlistIds.Count -gt 0)) {
    $ForwardMap["AllowlistIds"] = $AllowlistIds
    $ForwardCliArgs += "-AllowlistIds"
    $ForwardCliArgs += ($AllowlistIds -join ",")
}

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if ($Status) {
    & $EnginePath @ForwardMap
    if (Test-Path variable:LASTEXITCODE) { exit $LASTEXITCODE }
    exit 0
}

if (-not $IsAdmin) {
    Write-Output "[INFO] Administrator privileges required. Requesting UAC elevation..."
    $QuotedEnginePath = "`"$EnginePath`""
    $ArgList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $QuotedEnginePath) + $ForwardCliArgs
    if (-not $NonInteractive) {
        $ArgList += "-PauseOnExit"
    }
    $ShellExe = "powershell.exe"
    if (Get-Command "pwsh.exe" -ErrorAction SilentlyContinue) {
        $ShellExe = "pwsh.exe"
    }
    $proc = Start-Process -FilePath $ShellExe -ArgumentList $ArgList -Verb RunAs -Wait -PassThru
    exit $proc.ExitCode
}

& $EnginePath @ForwardMap
if (Test-Path variable:LASTEXITCODE) { exit $LASTEXITCODE }
exit 0
