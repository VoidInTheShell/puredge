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

    $errors = @()
    foreach ($url in $urls) {
        try {
            Write-Output "[INFO] Downloading $RelativePath from $url"
            Invoke-WebRequest -Uri $url -OutFile $DestinationPath -UseBasicParsing -TimeoutSec 30
            if (-not (Test-Path $DestinationPath)) {
                $errors += "$url -> file was not written to disk"
                Write-Warning "[WARN] Download produced no file from $url; trying next source..."
                continue
            }
            $fileLen = (Get-Item $DestinationPath).Length
            if ($fileLen -le 0) {
                $errors += "$url -> empty response (0 bytes)"
                Write-Warning "[WARN] Empty response (0 bytes) from $url; trying next source..."
                continue
            }
            $head = [System.IO.File]::ReadAllText($DestinationPath, [System.Text.Encoding]::UTF8)
            $headTrim = $head.TrimStart()
            if (($headTrim -match "^(?i)<!DOCTYPE\s+html") -or ($headTrim -match "^(?i)<html\b")) {
                Remove-Item -Path $DestinationPath -Force -ErrorAction SilentlyContinue
                $errors += "$url -> received HTML instead of PowerShell script (possible captive portal or proxy block)"
                Write-Warning "[WARN] Received HTML instead of a PowerShell script from $url (possible proxy/captive portal); trying next source..."
                continue
            }
            return $true
        }
        catch {
            $errMsg = $_.Exception.Message
            $category = "Network/Download error"
            if ($errMsg -match "(?i)timed?\s*out") {
                $category = "Connection timeout"
            } elseif ($errMsg -match "(?i)could not be resolved|No such host|name resolution|DNS") {
                $category = "DNS resolution failed"
            } elseif ($errMsg -match "(?i)404|Not Found") {
                $category = "HTTP 404 Not Found"
            } elseif ($errMsg -match "(?i)403|Forbidden") {
                $category = "HTTP 403 Forbidden (rate-limited or blocked)"
            } elseif ($errMsg -match "(?i)SSL|TLS|certificate|secure channel") {
                $category = "TLS/SSL handshake error"
            }
            $errors += "$url -> [$category] $errMsg"
            Write-Warning "[WARN] $category from $url : $errMsg"
        }
    }

    $altSource = if ($PreferredSource -eq "raw") { "cdn" } else { "raw" }
    Write-Output ""
    Write-Output "[ERROR] Failed to download $RelativePath from all remote sources:"
    foreach ($e in $errors) {
        Write-Output "        - $e"
    }
    Write-Output "[HINT]  Check your network/proxy settings, retry with '-Source $altSource', or clone the repository locally and run .\install.ps1."
    return $false
}

Write-Output ""
Write-Output "=================================================="
Write-Output "  puredge - Microsoft Edge Anti-Cloud-Config Tool"
Write-Output "=================================================="
Write-Output ""

# Validate CLI parameter combinations before doing any work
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
if ($AllowlistIds -and ($AllowlistIds.Count -gt 0)) {
    foreach ($rawId in $AllowlistIds) {
        if (-not $rawId) { continue }
        foreach ($part in ($rawId -split ",")) {
            $trimmed = $part.Trim()
            if ($trimmed -and ($trimmed -notmatch "^[a-p]{32}$")) {
                Write-Output "[WARN]  Ignored invalid extension ID '$trimmed' (expected 32 lowercase letters a-p)."
            }
        }
    }
}

# Detect local repository vs remote (irm | iex / ScriptBlock) execution safely under StrictMode
$ScriptPath = ""
try {
    if ((Test-Path variable:PSCommandPath) -and $PSCommandPath) {
        $ScriptPath = [string]$PSCommandPath
    } elseif ($MyInvocation -and $MyInvocation.MyCommand) {
        $pathProp = $MyInvocation.MyCommand.PSObject.Properties["Path"]
        if ($pathProp -and $pathProp.Value) {
            $ScriptPath = [string]$pathProp.Value
        }
    }
}
catch {
    $ScriptPath = ""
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
$StageDir = ""
if ($LocalEngine) {
    Write-Output "[INFO] Running from local repository: $LocalEngine"
    $EnginePath = $LocalEngine
} else {
    $StageDir = Join-Path $env:TEMP "puredge-setup"
    $StageScripts = Join-Path $StageDir "scripts"
    try {
        if (-not (Test-Path $StageScripts)) {
            New-Item -ItemType Directory -Path $StageScripts -Force | Out-Null
        }
    }
    catch {
        Write-Output "[ERROR] Unable to create staging directory '$StageScripts': $($_.Exception.Message)"
        Write-Output "[HINT]  Check write permissions to %TEMP% ($env:TEMP) or antivirus folder protection."
        exit 1
    }
    $EnginePath = Join-Path $StageScripts "puredge.ps1"
    $GuardPath = Join-Path $StageScripts "puredge-guard.ps1"

    $okEngine = Download-PureEdgeFile -RelativePath "scripts/puredge.ps1" -DestinationPath $EnginePath -PreferredSource $Source
    if (-not $okEngine) { exit 1 }
    $okGuard = Download-PureEdgeFile -RelativePath "scripts/puredge-guard.ps1" -DestinationPath $GuardPath -PreferredSource $Source
    if (-not $okGuard) { exit 1 }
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
    $exitCode = 1
    try {
        $proc = Start-Process -FilePath $ShellExe -ArgumentList $ArgList -Verb RunAs -Wait -PassThru -ErrorAction Stop
        $exitCode = $proc.ExitCode
    }
    catch {
        $errMsg = $_.Exception.Message
        $nativeCode = 0
        if (($_.Exception.PSObject.Properties["NativeErrorCode"]) -and ($null -ne $_.Exception.NativeErrorCode)) {
            $nativeCode = [int]$_.Exception.NativeErrorCode
        } elseif ($_.Exception.InnerException -and ($_.Exception.InnerException.PSObject.Properties["NativeErrorCode"])) {
            $nativeCode = [int]$_.Exception.InnerException.NativeErrorCode
        }
        if (($nativeCode -eq 1223) -or ($errMsg -match "(?i)cancel")) {
            Write-Output "[ERROR] Administrator elevation (UAC) was cancelled by the user."
            Write-Output "[HINT]  Click 'Yes' on the UAC prompt, or open PowerShell as Administrator and re-run."
            exit 1223
        }
        Write-Output "[ERROR] Failed to launch elevated PowerShell ($ShellExe): $errMsg"
        Write-Output "[HINT]  Open an Administrator PowerShell window manually and re-run the command."
        exit 1
    }
    if ($Uninstall -and $StageDir -and (Test-Path $StageDir)) {
        Remove-Item -Path $StageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($exitCode -ne 0) {
        Write-Output "[ERROR] puredge finished with exit code $exitCode. Review the messages above for details."
    }
    exit $exitCode
}

& $EnginePath @ForwardMap
$exitCode = if (Test-Path variable:LASTEXITCODE) { $LASTEXITCODE } else { 0 }
if ($Uninstall -and $StageDir -and (Test-Path $StageDir)) {
    Remove-Item -Path $StageDir -Recurse -Force -ErrorAction SilentlyContinue
}
if ($exitCode -ne 0) {
    Write-Output "[ERROR] puredge finished with exit code $exitCode. Review the messages above for details."
}
exit $exitCode
