# puredge-guard.ps1
# Boot-time and periodic drift guard daemon for Microsoft Edge cloud-config suppression,
# ad/script component purging, and post-close background process/telemetry blocking.
# Typically installed as Scheduled Task \PureEdge\PureEdgeGuard running as SYSTEM.

param(
    [switch]$Once,
    [switch]$Watch,
    [int]$IntervalSeconds = 300,
    [string]$ConfigPath = "C:\ProgramData\PureEdge\config.json",
    [switch]$PassThru,
    [switch]$EmitSummary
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
$DefaultEdgeUpdateState64Key = "HKLM:\SOFTWARE\Microsoft\EdgeUpdate"
$DefaultLegacyEdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\MicrosoftEdge"
$DefaultEdgeUpdateClientStateKeys = @(
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState",
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientStateMedium",
    "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\ClientState"
)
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
    if (-not $LogFile) { return }
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $Message"
    try {
        $parentDir = Split-Path -Parent $LogFile
        if ($parentDir -and (-not [System.IO.Directory]::Exists($parentDir))) {
            New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
        }
        if ([System.IO.File]::Exists($LogFile)) {
            $logItem = New-Object System.IO.FileInfo($LogFile)
            if ($logItem.Length -gt 524288) {
                $oldLog = "$LogFile.old"
                Move-Item -Path $LogFile -Destination $oldLog -Force -ErrorAction SilentlyContinue
            }
        }
        [System.IO.File]::AppendAllText($LogFile, ($line + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch {
        # Never fail daemon run due to log IO
    }
}

function Load-GuardConfig {
    param([string]$Path)
    $defaultRollbackPath = Join-Path $InstallRoot "rollback-state.json"
    if ($Path) {
        $cfgParent = Split-Path -Parent $Path
        if ($cfgParent) {
            $defaultRollbackPath = Join-Path $cfgParent "rollback-state.json"
        }
    }
    $defaults = @{
        AllowlistIds               = @()
        ComponentUpdatesMode       = 2
        KeepStartupBoost           = $false
        KeepSidebar                = $false
        KeepCopilot                = $false
        SkipHosts                  = $false
        SkipShortcuts              = $false
        SkipBackgroundTaskGuard    = $false
        SkipProcessKill            = $false
        LogPath                    = $DefaultLogPath
        RollbackStatePath          = $defaultRollbackPath
        EdgePolicyKey              = $DefaultEdgePolicyKey
        EdgeWowForcelistKey        = $DefaultEdgeWowForcelistKey
        EdgeUpdatePolicyKey        = $DefaultEdgeUpdatePolicyKey
        EdgeUpdateStateKey         = $DefaultEdgeUpdateStateKey
        EdgeUpdateState64Key       = $DefaultEdgeUpdateState64Key
        EdgeUpdateClientStateKeys  = $DefaultEdgeUpdateClientStateKeys
        LegacyEdgePolicyKey        = $DefaultLegacyEdgePolicyKey
        AutoLaunchRunKeys          = "Auto"
        HostsPath                  = $DefaultHostsPath
        UsersRoot                  = $DefaultUsersRoot
        SystemShortcutRoots        = $DefaultSystemShortcutRoots
        SkipFlushDns               = $false
        ForceEdgeRunningState      = "Auto"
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
    if ($raw.PSObject.Properties["KeepStartupBoost"]) {
        $defaults.KeepStartupBoost = [bool]$raw.KeepStartupBoost
    }
    if ($raw.PSObject.Properties["KeepSidebar"]) {
        $defaults.KeepSidebar = [bool]$raw.KeepSidebar
    }
    if ($raw.PSObject.Properties["KeepCopilot"]) {
        $defaults.KeepCopilot = [bool]$raw.KeepCopilot
    }
    if ($raw.PSObject.Properties["SkipHosts"]) {
        $defaults.SkipHosts = [bool]$raw.SkipHosts
    }
    if ($raw.PSObject.Properties["SkipShortcuts"]) {
        $defaults.SkipShortcuts = [bool]$raw.SkipShortcuts
    }
    if ($raw.PSObject.Properties["SkipBackgroundTaskGuard"]) {
        $defaults.SkipBackgroundTaskGuard = [bool]$raw.SkipBackgroundTaskGuard
    }
    if ($raw.PSObject.Properties["SkipProcessKill"]) {
        $defaults.SkipProcessKill = [bool]$raw.SkipProcessKill
    }
    if (($raw.PSObject.Properties["LogPath"]) -and $raw.LogPath) {
        $defaults.LogPath = [string]$raw.LogPath
    }
    if (($raw.PSObject.Properties["RollbackStatePath"]) -and $raw.RollbackStatePath) {
        $defaults.RollbackStatePath = [string]$raw.RollbackStatePath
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
    if ($raw.PSObject.Properties["EdgeUpdateState64Key"]) {
        $defaults.EdgeUpdateState64Key = [string]$raw.EdgeUpdateState64Key
    }
    if (($raw.PSObject.Properties["EdgeUpdateClientStateKeys"]) -and ($null -ne $raw.EdgeUpdateClientStateKeys)) {
        $defaults.EdgeUpdateClientStateKeys = @($raw.EdgeUpdateClientStateKeys)
    }
    if (($raw.PSObject.Properties["LegacyEdgePolicyKey"]) -and $raw.LegacyEdgePolicyKey) {
        $defaults.LegacyEdgePolicyKey = [string]$raw.LegacyEdgePolicyKey
    }
    if (($raw.PSObject.Properties["AutoLaunchRunKeys"]) -and ($null -ne $raw.AutoLaunchRunKeys)) {
        if ($raw.AutoLaunchRunKeys -is [string]) {
            $defaults.AutoLaunchRunKeys = [string]$raw.AutoLaunchRunKeys
        } else {
            $defaults.AutoLaunchRunKeys = @($raw.AutoLaunchRunKeys)
        }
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

function New-EmptyRollbackState {
    return @{
        Version        = 1
        CreatedKeys    = @()
        RegistryValues = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
        DisabledTasks  = @()
        Shortcuts      = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
        Hosts          = $null
        JsonRemovals   = (New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase))
    }
}

function Load-RollbackState {
    param([string]$StatePath)
    $state = New-EmptyRollbackState
    if ((-not $StatePath) -or (-not [System.IO.File]::Exists($StatePath))) {
        return $state
    }
    try {
        $rawText = [System.IO.File]::ReadAllText($StatePath, [System.Text.Encoding]::UTF8)
        if (-not $rawText) { return $state }
        $raw = $rawText | ConvertFrom-Json
        if ((-not $raw) -or (-not ($raw -is [PSCustomObject]))) { return $state }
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
    }
    catch {
        # Start fresh if rollback file is corrupted
    }
    return $state
}

function Save-RollbackState {
    param(
        [hashtable]$Context,
        [string]$LogFile
    )
    if ((-not $Context) -or (-not $Context.Dirty) -or (-not $Context.Path) -or (-not $Context.State)) {
        return
    }
    try {
        $parentDir = Split-Path -Parent $Context.Path
        if ($parentDir -and (-not [System.IO.Directory]::Exists($parentDir))) {
            New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
        }
        $payload = [ordered]@{
            Version        = 1
            CreatedKeys    = @($Context.State.CreatedKeys)
            RegistryValues = $Context.State.RegistryValues
            DisabledTasks  = @($Context.State.DisabledTasks)
            Shortcuts      = $Context.State.Shortcuts
            Hosts          = $Context.State.Hosts
            JsonRemovals   = $Context.State.JsonRemovals
        }
        $jsonText = $payload | ConvertTo-Json -Depth 100
        Write-TextFileAtomic -Path $Context.Path -Content $jsonText
        $Context.Dirty = $false
    }
    catch {
        Write-GuardLog -Message "[WARN] Failed saving rollback state to $($Context.Path): $_" -LogFile $LogFile
    }
}

function Ensure-RollbackStateLoaded {
    param([hashtable]$Context)
    if ((-not $Context) -or (-not $Context.Path)) {
        return $false
    }
    if (-not $Context.Loaded) {
        $Context.State = Load-RollbackState -StatePath $Context.Path
        $Context.Loaded = $true
    }
    return $true
}

function Record-CreatedRegistryKeyAncestors {
    param(
        [hashtable]$Context,
        [string]$RegKeyPath
    )
    if ((-not $RegKeyPath) -or (-not (Ensure-RollbackStateLoaded -Context $Context))) {
        return
    }
    $missing = @()
    $cur = $RegKeyPath.TrimEnd("\")
    while ($cur) {
        if (($cur -match "^[A-Za-z]+:$") -or ($cur -eq "Registry::") -or ($cur -eq "Registry::HKEY_USERS") -or ($cur -eq "Registry::HKEY_LOCAL_MACHINE") -or ($cur -eq "Registry::HKEY_CURRENT_USER")) {
            break
        }
        if (Test-Path -LiteralPath $cur) {
            break
        }
        $missing += $cur
        $parent = Split-Path -Parent $cur
        if ((-not $parent) -or ($parent -eq $cur)) {
            break
        }
        $cur = $parent.TrimEnd("\")
    }
    if ($missing.Count -eq 0) {
        return
    }
    # Add from shallowest to deepest
    [array]::Reverse($missing)
    foreach ($mk in $missing) {
        $already = $false
        foreach ($ek in $Context.State.CreatedKeys) {
            if ([string]::Equals([string]$ek, $mk, [System.StringComparison]::OrdinalIgnoreCase)) {
                $already = $true
                break
            }
        }
        if (-not $already) {
            $Context.State.CreatedKeys += $mk
            $Context.Dirty = $true
        }
    }
}

function Record-RegistryValueBaseline {
    param(
        [hashtable]$Context,
        [string]$RegKeyPath,
        [string]$ValueName
    )
    if ((-not $RegKeyPath) -or ($null -eq $ValueName) -or (-not (Ensure-RollbackStateLoaded -Context $Context))) {
        return
    }
    $normKeyPath = $RegKeyPath.TrimEnd("\")
    $entryKey = "$normKeyPath||$ValueName"
    if ($Context.State.RegistryValues.ContainsKey($entryKey)) {
        return
    }

    $rk = $null
    try {
        if (Test-Path -LiteralPath $normKeyPath) {
            $rk = Get-Item -LiteralPath $normKeyPath -ErrorAction SilentlyContinue
        }
        $matchedName = $null
        if ($rk) {
            foreach ($vn in $rk.GetValueNames()) {
                if ([string]::Equals($vn, $ValueName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $matchedName = $vn
                    break
                }
            }
        }
        if ($null -ne $matchedName) {
            $kind = $rk.GetValueKind($matchedName).ToString()
            $rawVal = $rk.GetValue($matchedName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $storedVal = $rawVal
            if ($kind -eq "Binary") {
                if ($rawVal -is [byte[]]) {
                    $storedVal = [Convert]::ToBase64String($rawVal)
                } else {
                    $storedVal = ""
                }
            } elseif ($kind -eq "MultiString") {
                $storedVal = @($rawVal | ForEach-Object { [string]$_ })
            } elseif ($kind -eq "DWord") {
                $storedVal = [int]$rawVal
            } elseif ($kind -eq "QWord") {
                $storedVal = [long]$rawVal
            } else {
                $storedVal = [string]$rawVal
            }
            $Context.State.RegistryValues[$entryKey] = [ordered]@{
                KeyPath = $normKeyPath
                Name    = $matchedName
                Existed = $true
                Kind    = $kind
                Value   = $storedVal
            }
        } else {
            $Context.State.RegistryValues[$entryKey] = [ordered]@{
                KeyPath = $normKeyPath
                Name    = $ValueName
                Existed = $false
            }
        }
        $Context.Dirty = $true
    }
    catch {
        # Best effort baseline capture
    }
    finally {
        if ($rk) {
            try { $rk.Close() } catch {}
        }
    }
}

function Record-DisabledScheduledTask {
    param(
        [hashtable]$Context,
        [string]$TaskPath,
        [string]$TaskName
    )
    if ((-not $TaskName) -or (-not (Ensure-RollbackStateLoaded -Context $Context))) {
        return
    }
    $sig = "$TaskPath$TaskName"
    foreach ($existing in $Context.State.DisabledTasks) {
        if ($existing) {
            $ePath = if ($existing -is [System.Collections.IDictionary]) { [string]$existing["TaskPath"] } else { [string]$existing.TaskPath }
            $eName = if ($existing -is [System.Collections.IDictionary]) { [string]$existing["TaskName"] } else { [string]$existing.TaskName }
            if ([string]::Equals("$ePath$eName", $sig, [System.StringComparison]::OrdinalIgnoreCase)) {
                return
            }
        }
    }
    $Context.State.DisabledTasks += [ordered]@{
        TaskPath = $TaskPath
        TaskName = $TaskName
    }
    $Context.Dirty = $true
}

function Record-ShortcutBaseline {
    param(
        [hashtable]$Context,
        [string]$ShortcutPath,
        [string]$OriginalArguments
    )
    if ((-not $ShortcutPath) -or (-not (Ensure-RollbackStateLoaded -Context $Context))) {
        return
    }
    $fullPath = [System.IO.Path]::GetFullPath($ShortcutPath)
    if ($Context.State.Shortcuts.ContainsKey($fullPath)) {
        return
    }
    $Context.State.Shortcuts[$fullPath] = [ordered]@{
        Path              = $fullPath
        OriginalArguments = [string]$OriginalArguments
    }
    $Context.Dirty = $true
}

function Record-HostsBaseline {
    param(
        [hashtable]$Context,
        [bool]$Existed,
        [bool]$AddedLeadingBlankLine
    )
    if (-not (Ensure-RollbackStateLoaded -Context $Context)) {
        return
    }
    if ($null -ne $Context.State.Hosts) {
        return
    }
    $Context.State.Hosts = [ordered]@{
        Existed               = $Existed
        ManagedByMarker       = $true
        AddedLeadingBlankLine = $AddedLeadingBlankLine
    }
    $Context.Dirty = $true
}

function Record-JsonRemoval {
    param(
        [hashtable]$Context,
        [string]$FilePath,
        [string]$Section,
        [string]$KeyName,
        $Value
    )
    if ((-not $FilePath) -or (-not $KeyName) -or (-not (Ensure-RollbackStateLoaded -Context $Context))) {
        return
    }
    $fullPath = [System.IO.Path]::GetFullPath($FilePath)
    if (-not $Context.State.JsonRemovals.ContainsKey($fullPath)) {
        $Context.State.JsonRemovals[$fullPath] = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    }
    $fileMap = $Context.State.JsonRemovals[$fullPath]
    $keyId = if ($Section) { "$Section.$KeyName" } else { $KeyName }
    if ($fileMap.ContainsKey($keyId)) {
        return
    }
    try {
        $wrappedJson = ([ordered]@{ v = $Value } | ConvertTo-Json -Depth 100 -Compress)
        $fileMap[$keyId] = [ordered]@{
            Section   = $Section
            Key       = $KeyName
            ValueJson = $wrappedJson
        }
        $Context.Dirty = $true
    }
    catch {
        # Best effort JSON value capture
    }
}

function Add-GuardWarning {
    param(
        [hashtable]$SummaryOut,
        [string]$Message,
        [string]$LogFile
    )
    Write-GuardLog -Message $Message -LogFile $LogFile
    if ($null -ne $SummaryOut) {
        $SummaryOut.WarningCount = [int]$SummaryOut.WarningCount + 1
        $SummaryOut.Warnings += $Message
    }
}

function Set-DWordPolicyIfDrifted {
    param(
        [string]$RegKeyPath,
        [string]$ValueName,
        [int]$TargetValue,
        [string]$LogLabel,
        [string]$LogFile,
        [object]$CurrentProps = $null,
        [bool]$KeyExistsKnown = $false,
        [hashtable]$RollbackContext = $null,
        [hashtable]$SummaryOut = $null
    )
    $props = $CurrentProps
    if (-not $KeyExistsKnown) {
        if (-not (Test-Path $RegKeyPath)) {
            if ($RollbackContext) {
                Record-CreatedRegistryKeyAncestors -Context $RollbackContext -RegKeyPath $RegKeyPath
            }
            try {
                New-Item -Path $RegKeyPath -Force -ErrorAction Stop | Out-Null
            }
            catch {
                Add-GuardWarning -SummaryOut $SummaryOut -Message "[ERROR] Failed to create registry key $RegKeyPath (Access Denied or protected by security software): $($_.Exception.Message)" -LogFile $LogFile
                return 0
            }
            $props = $null
        } elseif ($null -eq $props) {
            $props = Get-ItemProperty -Path $RegKeyPath -ErrorAction SilentlyContinue
        }
    }
    $needsSet = $true
    if ($props) {
        $propObj = $props.PSObject.Properties[$ValueName]
        if ($propObj -and ($propObj.Value -is [int]) -and ($propObj.Value -eq $TargetValue)) {
            $needsSet = $false
        }
    }
    if ($needsSet) {
        if ($RollbackContext) {
            Record-RegistryValueBaseline -Context $RollbackContext -RegKeyPath $RegKeyPath -ValueName $ValueName
        }
        try {
            New-ItemProperty -Path $RegKeyPath -Name $ValueName -Value $TargetValue -PropertyType DWord -Force -ErrorAction Stop | Out-Null
            Write-GuardLog -Message "[DRIFT] Restored policy $LogLabel=$TargetValue" -LogFile $LogFile
            return 1
        }
        catch {
            Add-GuardWarning -SummaryOut $SummaryOut -Message "[ERROR] Failed to write policy $LogLabel=$TargetValue at $RegKeyPath (check Administrator privileges or registry protection): $($_.Exception.Message)" -LogFile $LogFile
            return 0
        }
    }
    return 0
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

function Test-ShortcutNeedsGuard {
    param(
        [string]$LnkPath
    )
    $fi = New-Object System.IO.FileInfo($LnkPath)
    if ((-not $fi.Exists) -or ($fi.Length -le 0)) {
        return $false
    }
    if ($fi.Length -gt 262144) {
        return $true
    }
    $bytes = [System.IO.File]::ReadAllBytes($LnkPath)
    if ((-not $bytes) -or ($bytes.Length -eq 0)) {
        return $false
    }
    $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
    $hasEdge = ($ascii.IndexOf("msedge.exe", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
    $u0 = $null
    $u1 = $null
    if ((-not $hasEdge) -and ($bytes.Length -ge 2)) {
        $evenLen = $bytes.Length - ($bytes.Length % 2)
        $u0 = [System.Text.Encoding]::Unicode.GetString($bytes, 0, $evenLen)
        $hasEdge = ($u0.IndexOf("msedge.exe", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
        if ((-not $hasEdge) -and ($bytes.Length -ge 3)) {
            $oddLen = ($bytes.Length - 1) - (($bytes.Length - 1) % 2)
            $u1 = [System.Text.Encoding]::Unicode.GetString($bytes, 1, $oddLen)
            $hasEdge = ($u1.IndexOf("msedge.exe", [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
        }
    }
    if (-not $hasEdge) {
        return $false
    }

    if ($ascii.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $false
    }
    if ($bytes.Length -ge 2) {
        if ($null -eq $u0) {
            $evenLen = $bytes.Length - ($bytes.Length % 2)
            $u0 = [System.Text.Encoding]::Unicode.GetString($bytes, 0, $evenLen)
        }
        if ($u0.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $false
        }
        if ($bytes.Length -ge 3) {
            if ($null -eq $u1) {
                $oddLen = ($bytes.Length - 1) - (($bytes.Length - 1) % 2)
                $u1 = [System.Text.Encoding]::Unicode.GetString($bytes, 1, $oddLen)
            }
            if ($u1.IndexOf("msPreventTabUpdateNTPHijack", [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                return $false
            }
        }
    }
    return $true
}

function Remove-PopulatedDirectory {
    param(
        [string]$DirPath,
        [string]$Label,
        [string]$LogFile
    )
    if (-not [System.IO.Directory]::Exists($DirPath)) {
        return 0
    }
    try {
        if ([System.IO.Directory]::GetFileSystemEntries($DirPath).Length -eq 0) {
            return 0
        }
    }
    catch {
        # Fallback to Get-ChildItem below
    }
    $payloadFiles = @(Get-ChildItem -Path $DirPath -File -Recurse -ErrorAction SilentlyContinue)
    if ($payloadFiles.Count -eq 0) {
        return 0
    }
    Remove-Item -Path $DirPath -Recurse -Force -ErrorAction SilentlyContinue
    if ([System.IO.Directory]::Exists($DirPath)) {
        $leftovers = @(Get-ChildItem -Path $DirPath -File -Recurse -ErrorAction SilentlyContinue)
        foreach ($lf in $leftovers) {
            Remove-Item -LiteralPath $lf.FullName -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -Path $DirPath -Recurse -Force -ErrorAction SilentlyContinue
    }
    $remainingFiles = @()
    if ([System.IO.Directory]::Exists($DirPath)) {
        $remainingFiles = @(Get-ChildItem -Path $DirPath -File -Recurse -ErrorAction SilentlyContinue)
    }
    if (-not [System.IO.Directory]::Exists($DirPath)) {
        Write-GuardLog -Message "[DRIFT] Purged populated $Label ($($payloadFiles.Count) files): $DirPath" -LogFile $LogFile
        return 1
    } elseif ($remainingFiles.Count -lt $payloadFiles.Count) {
        $purgedCount = $payloadFiles.Count - $remainingFiles.Count
        Write-GuardLog -Message "[DRIFT] Partially purged $Label ($purgedCount/$($payloadFiles.Count) files; $($remainingFiles.Count) locked): $DirPath" -LogFile $LogFile
        return 1
    } else {
        Write-GuardLog -Message "[WARN] $Label locked (will retry): $DirPath" -LogFile $LogFile
        return 0
    }
}

function Invoke-GuardPass {
    param(
        [hashtable]$Config,
        [hashtable]$SummaryOut = $null
    )

    $logFile = $Config.LogPath
    $edgePolicyKey = $Config.EdgePolicyKey
    $edgeWowForcelistKey = $Config.EdgeWowForcelistKey
    $edgeUpdatePolicyKey = $Config.EdgeUpdatePolicyKey
    $edgeUpdateStateKey = $Config.EdgeUpdateStateKey
    $edgeUpdateState64Key = $Config.EdgeUpdateState64Key
    $edgeUpdateClientStateKeys = @($Config.EdgeUpdateClientStateKeys)
    $legacyEdgePolicyKey = $Config.LegacyEdgePolicyKey
    $autoLaunchRunKeys = $Config.AutoLaunchRunKeys
    $hostsFilePath = $Config.HostsPath
    $usersRoot = $Config.UsersRoot
    $systemShortcutRoots = @($Config.SystemShortcutRoots)
    $skipFlushDns = [bool]$Config.SkipFlushDns
    $forceEdgeState = [string]$Config.ForceEdgeRunningState
    $keepStartupBoost = [bool]$Config.KeepStartupBoost
    $keepSidebar = [bool]$Config.KeepSidebar
    $keepCopilot = [bool]$Config.KeepCopilot
    $skipBgTaskGuard = [bool]$Config.SkipBackgroundTaskGuard
    $skipProcessKill = [bool]$Config.SkipProcessKill

    $driftCount = 0
    $rollbackStatePath = if ($Config.ContainsKey("RollbackStatePath") -and $Config.RollbackStatePath) {
        [string]$Config.RollbackStatePath
    } elseif ($logFile) {
        Join-Path (Split-Path -Parent $logFile) "rollback-state.json"
    } else {
        Join-Path $InstallRoot "rollback-state.json"
    }
    $rbCtx = @{
        Path   = $rollbackStatePath
        Loaded = $false
        Dirty  = $false
        State  = $null
    }

    # -----------------------------------------------------------------------
    # 1. Enforce Edge, EdgeUpdate & Legacy Prelaunch registry policies
    # -----------------------------------------------------------------------
    $compMode = [int]$Config.ComponentUpdatesMode
    $compEnabled = if ($compMode -eq 2) { 0 } else { 1 }

    $expectedPolicies = [ordered]@{
        # Cloud config, ECS, Finch variations, components & cloud management
        "ExperimentationAndConfigurationServiceControl"        = 0
        "UpdaterExperimentationAndConfigurationServiceControl" = 0
        "ChromeVariations"                                     = 2
        "ComponentUpdatesMode"                                 = $compMode
        "ComponentUpdatesEnabled"                              = $compEnabled
        "AutoLaunchProtocolsComponentEnabled"                  = 0
        "EdgeAssetDeliveryServiceEnabled"                      = 0
        "EdgeManagementEnabled"                                = 0

        # Extension protection (prevent cloud revocation, unpublished disable, MV2 kill)
        "ExtensionUnpublishedAvailability"                     = 0
        "ExtensionManifestV2Availability"                      = 2
        "ExtensionInstallCloudPolicyChecksEnabled"             = 0

        # Anti-ads, shopping JS injection, rewards, sponsored NTP, PDF ads & nurturing nags
        "PromotionalTabsEnabled"                               = 0
        "ShowRecommendationsEnabled"                           = 0
        "SpotlightExperiencesAndRecommendationsEnabled"        = 0
        "DefaultBrowserSettingsCampaignEnabled"                = 0
        "EdgeShoppingAssistantEnabled"                         = 0
        "ShowMicrosoftRewards"                                 = 0
        "NewTabPageContentEnabled"                             = 0
        "NewTabPageHideDefaultTopSites"                        = 1
        "NewTabPageAppLauncherEnabled"                         = 0
        "NewTabPagePrerenderEnabled"                           = 0
        "AddressBarTrendingSuggestEnabled"                     = 0
        "ShowAcrobatSubscriptionButton"                        = 0
        "ShowPDFDefaultRecommendationsEnabled"                 = 0
        "HideFirstRunExperience"                               = 1
        "UserFeedbackAllowed"                                  = 0

        # Anti-telemetry, anti-page-injection & cloud input forwarding
        "DiagnosticData"                                       = 0
        "MetricsReportingEnabled"                              = 0
        "PersonalizationReportingEnabled"                      = 0
        "Edge3PSerpTelemetryEnabled"                           = 0
        "UrlDiagnosticDataEnabled"                             = 0
        "VisualSearchEnabled"                                  = 0
        "QuickSearchShowMiniMenu"                              = 0
        "TextPredictionEnabled"                                = 0
        "AlternateErrorPagesEnabled"                           = 0
        "ResolveNavigationErrorsUseWebService"                 = 0

        # Anti-stealth desktop widgets & silent cross-browser data harvesting
        "SearchbarAllowed"                                     = 0
        "SearchbarIsEnabledOnStartup"                          = 0
        "ImportOnEachLaunch"                                   = 0
        "AutoImportAtFirstRun"                                 = 4

        # Security noise suppression & CLI flag banner suppression
        "SmartScreenPuaEnabled"                                = 0
        "ScarewareBlockerProtectionEnabled"                    = 0
        "TyposquattingCheckerEnabled"                          = 0
        "CommandLineFlagSecurityWarningsEnabled"               = 0
    }

    if (-not $keepStartupBoost) {
        $expectedPolicies["StartupBoostEnabled"] = 0
        $expectedPolicies["BackgroundModeEnabled"] = 0
    }

    if (-not $keepSidebar) {
        $expectedPolicies["HubsSidebarEnabled"] = 0
        $expectedPolicies["StandaloneHubsSidebarEnabled"] = 0
        $expectedPolicies["SearchInSidebarEnabled"] = 2
        $expectedPolicies["EdgeOpenInSidebarEnabled"] = 0
        $expectedPolicies["EdgeSidebarCustomizeEnabled"] = 0
        $expectedPolicies["PersonalizeTopSitesInCustomizeSidebarEnabled"] = 0
        $expectedPolicies["EdgeEDropEnabled"] = 0
    }

    if (-not $keepCopilot) {
        $expectedPolicies["GenAILocalFoundationalModelSettings"] = 1
        $expectedPolicies["BuiltInAIAPIsEnabled"] = 0
        $expectedPolicies["AIGenThemesEnabled"] = 0
        $expectedPolicies["ComposeInlineEnabled"] = 0
        $expectedPolicies["EdgeHistoryAISearchEnabled"] = 0
        $expectedPolicies["Microsoft365CopilotChatIconEnabled"] = 0
        $expectedPolicies["CopilotPageContext"] = 0
        $expectedPolicies["EdgeEntraCopilotPageContext"] = 0
        $expectedPolicies["CopilotAddressBarSuggestionsEnabled"] = 0
        $expectedPolicies["NewTabPageBingChatEnabled"] = 0
        $expectedPolicies["CopilotNewTabPageEnabled"] = 0
    }

    if (-not (Test-Path $edgePolicyKey)) {
        Record-CreatedRegistryKeyAncestors -Context $rbCtx -RegKeyPath $edgePolicyKey
        try {
            New-Item -Path $edgePolicyKey -Force -ErrorAction Stop | Out-Null
            $driftCount++
            Write-GuardLog -Message "[DRIFT] Recreated missing key $edgePolicyKey" -LogFile $logFile
        }
        catch {
            Add-GuardWarning -SummaryOut $SummaryOut -Message "[ERROR] Failed to create Edge policy key $edgePolicyKey (Access Denied or registry protection): $($_.Exception.Message)" -LogFile $logFile
        }
    }

    $currentProps = Get-ItemProperty -Path $edgePolicyKey -ErrorAction SilentlyContinue
    foreach ($name in $expectedPolicies.Keys) {
        $targetVal = [int]$expectedPolicies[$name]
        $needsSet = $true
        if ($currentProps) {
            $propObj = $currentProps.PSObject.Properties[$name]
            if ($propObj -and ($propObj.Value -is [int]) -and ($propObj.Value -eq $targetVal)) {
                $needsSet = $false
            }
        }
        if ($needsSet) {
            Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $edgePolicyKey -ValueName $name
            try {
                New-ItemProperty -Path $edgePolicyKey -Name $name -Value $targetVal -PropertyType DWord -Force -ErrorAction Stop | Out-Null
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Restored policy $name=$targetVal" -LogFile $logFile
            }
            catch {
                Add-GuardWarning -SummaryOut $SummaryOut -Message "[ERROR] Failed to write Edge policy $name=$targetVal (check Administrator privileges or registry protection): $($_.Exception.Message)" -LogFile $logFile
            }
        }
    }

    # Enforce EdgeUpdate policies (ECS block + prevent recreating unpatched desktop shortcuts)
    $edgeUpdateExpected = [ordered]@{
        "UpdaterExperimentationAndConfigurationServiceControl" = 0
        "CreateDesktopShortcutDefault"                         = 0
        "CreateDesktopShortcut{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}" = 0
    }
    if (-not (Test-Path $edgeUpdatePolicyKey)) {
        Record-CreatedRegistryKeyAncestors -Context $rbCtx -RegKeyPath $edgeUpdatePolicyKey
        try {
            New-Item -Path $edgeUpdatePolicyKey -Force -ErrorAction Stop | Out-Null
        }
        catch {
            Add-GuardWarning -SummaryOut $SummaryOut -Message "[ERROR] Failed to create EdgeUpdate policy key $edgeUpdatePolicyKey : $($_.Exception.Message)" -LogFile $logFile
        }
        $euCurrentProps = $null
    } else {
        $euCurrentProps = Get-ItemProperty -Path $edgeUpdatePolicyKey -ErrorAction SilentlyContinue
    }
    foreach ($euName in $edgeUpdateExpected.Keys) {
        $driftCount += Set-DWordPolicyIfDrifted `
            -RegKeyPath $edgeUpdatePolicyKey `
            -ValueName $euName `
            -TargetValue $edgeUpdateExpected[$euName] `
            -LogLabel "EdgeUpdate.$euName" `
            -LogFile $logFile `
            -CurrentProps $euCurrentProps `
            -KeyExistsKnown $true `
            -RollbackContext $rbCtx `
            -SummaryOut $SummaryOut
    }

    # Enforce Legacy/OS Edge Prelaunch & Tab Preloader blocks unless KeepStartupBoost
    if ((-not $keepStartupBoost) -and $legacyEdgePolicyKey) {
        $driftCount += Set-DWordPolicyIfDrifted `
            -RegKeyPath (Join-Path $legacyEdgePolicyKey "Main") `
            -ValueName "AllowPrelaunch" `
            -TargetValue 0 `
            -LogLabel "MicrosoftEdge.Main.AllowPrelaunch" `
            -LogFile $logFile `
            -RollbackContext $rbCtx `
            -SummaryOut $SummaryOut
        $driftCount += Set-DWordPolicyIfDrifted `
            -RegKeyPath (Join-Path $legacyEdgePolicyKey "TabPreloader") `
            -ValueName "AllowTabPreloading" `
            -TargetValue 0 `
            -LogLabel "MicrosoftEdge.TabPreloader.AllowTabPreloading" `
            -LogFile $logFile `
            -RollbackContext $rbCtx `
            -SummaryOut $SummaryOut
    }

    # Clear cached ECS state in EdgeUpdate (both WOW6432 and 64-bit) if regenerated
    $euStateKeys = @()
    if ($edgeUpdateStateKey) { $euStateKeys += $edgeUpdateStateKey }
    if ($edgeUpdateState64Key -and ($edgeUpdateState64Key -ne $edgeUpdateStateKey)) {
        $euStateKeys += $edgeUpdateState64Key
    }
    foreach ($stKey in $euStateKeys) {
        if (-not (Test-Path $stKey)) { continue }
        $stateProps = Get-ItemProperty -Path $stKey -ErrorAction SilentlyContinue
        foreach ($prop in @("LastECSETag", "ECSExpiryConfig", "ECSExpiryTime")) {
            if ($stateProps -and ($stateProps.PSObject.Properties[$prop])) {
                Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $stKey -ValueName $prop
                Remove-ItemProperty -Path $stKey -Name $prop -ErrorAction SilentlyContinue
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Cleared EdgeUpdate ECS cache property: $prop ($stKey)" -LogFile $logFile
            }
        }
    }

    # Enforce EdgeUpdate ClientState / ClientStateMedium usagestats = 0 (stops background updater telemetry pings)
    foreach ($csRoot in $edgeUpdateClientStateKeys) {
        if ((-not $csRoot) -or (-not (Test-Path $csRoot))) { continue }
        $isMedium = ($csRoot -like "*ClientStateMedium")
        $subKeys = @(Get-ChildItem -Path $csRoot -ErrorAction SilentlyContinue)
        foreach ($sk in $subKeys) {
            $skPath = Join-Path $csRoot $sk.PSChildName
            $skProps = Get-ItemProperty -Path $skPath -ErrorAction SilentlyContinue
            $uProp = if ($skProps) { $skProps.PSObject.Properties["usagestats"] } else { $null }
            $needsZero = $false
            if ($uProp) {
                if ((-not ($uProp.Value -is [int])) -or ($uProp.Value -ne 0)) {
                    $needsZero = $true
                }
            } elseif ($isMedium) {
                $needsZero = $true
            }
            if ($needsZero) {
                Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $skPath -ValueName "usagestats"
                New-ItemProperty -Path $skPath -Name "usagestats" -Value 0 -PropertyType DWord -Force | Out-Null
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Disabled EdgeUpdate background telemetry usagestats=0 on $($sk.PSChildName)" -LogFile $logFile
            }
        }
    }

    # Enforce ExtensionInstallAllowlist and scrub conflicting ExtensionInstallForcelist entries
    $allowIds = @($Config.AllowlistIds | Where-Object { $_ -and ($_.Trim() -ne "") } | Select-Object -Unique)
    if ($allowIds.Count -gt 0) {
        $allowKey = Join-Path $edgePolicyKey "ExtensionInstallAllowlist"
        if (-not (Test-Path $allowKey)) {
            Record-CreatedRegistryKeyAncestors -Context $rbCtx -RegKeyPath $allowKey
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
                Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $allowKey -ValueName $slotName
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
                    Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $flKey -ValueName $p.Name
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
    # 2. Neutralize post-close stealth persistence (Run keys, tasks, ghost procs)
    # -----------------------------------------------------------------------
    # 2a. Scrub MicrosoftEdgeAutoLaunch_* from user Run keys
    if (-not $keepStartupBoost) {
        $runKeyPaths = @()
        $isAutoRunKeys = (($autoLaunchRunKeys -is [string]) -and ($autoLaunchRunKeys -eq "Auto")) -or (
            ($autoLaunchRunKeys -is [array]) -and ($autoLaunchRunKeys.Count -eq 1) -and ([string]$autoLaunchRunKeys[0] -eq "Auto")
        )
        if ($isAutoRunKeys) {
            $runKeyPaths += "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
            try {
                $hkuHives = @(Get-ChildItem -Path "Registry::HKEY_USERS" -ErrorAction SilentlyContinue)
                foreach ($hive in $hkuHives) {
                    $hName = $hive.PSChildName
                    if ((-not $hName) -or ($hName -eq ".DEFAULT") -or ($hName -like "*_Classes")) { continue }
                    $candidateRun = "Registry::HKEY_USERS\$hName\Software\Microsoft\Windows\CurrentVersion\Run"
                    if (Test-Path $candidateRun) {
                        $runKeyPaths += $candidateRun
                    }
                }
            }
            catch {
                # Ignore HKU enumeration errors in restricted environments
            }
        } elseif ($autoLaunchRunKeys) {
            $runKeyPaths = @($autoLaunchRunKeys)
        }

        $runKeyPaths = @($runKeyPaths | Where-Object { $_ } | Select-Object -Unique)
        foreach ($rk in $runKeyPaths) {
            if (-not (Test-Path $rk)) { continue }
            $rkProps = Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue
            if (-not $rkProps) { continue }
            foreach ($p in $rkProps.PSObject.Properties) {
                if ($p.Name -like "PS*") { continue }
                $valStr = [string]$p.Value
                $isAutoLaunch = ($p.Name -like "MicrosoftEdgeAutoLaunch_*") -or (
                    ($valStr -like "*msedge.exe*") -and (
                        ($valStr -like "*--no-startup-window*") -or ($valStr -like "*--win-session-start*")
                    )
                )
                if ($isAutoLaunch) {
                    Record-RegistryValueBaseline -Context $rbCtx -RegKeyPath $rk -ValueName $p.Name
                    Remove-ItemProperty -Path $rk -Name $p.Name -ErrorAction SilentlyContinue
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Removed stealth Edge auto-launch Run entry: $($p.Name) from $rk" -LogFile $logFile
                }
            }
        }
    }

    # 2b. Disable stealth PlatformExperiencesHelper scheduled tasks (Daily / OnUnlock campaigns)
    if (-not $skipBgTaskGuard) {
        try {
            $allTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
            foreach ($t in $allTasks) {
                if (-not $t) { continue }
                if ($t.TaskPath -eq "\PureEdge\") { continue }
                if ($t.State -eq "Disabled") { continue }
                $isStealthTask = ($t.TaskName -like "*PlatformExperiencesHelper*")
                if ((-not $isStealthTask) -and $t.Actions) {
                    foreach ($act in $t.Actions) {
                        if (($act.PSObject.Properties["Execute"]) -and $act.Execute -and ([string]$act.Execute -like "*platform_experiences_helper.exe*")) {
                            $isStealthTask = $true
                            break
                        }
                    }
                }
                if ($isStealthTask) {
                    Record-DisabledScheduledTask -Context $rbCtx -TaskPath $t.TaskPath -TaskName $t.TaskName
                    Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Disabled stealth Edge scheduled task: $($t.TaskPath)$($t.TaskName)" -LogFile $logFile
                }
            }
        }
        catch {
            # Ignore CIM/TaskScheduler errors in restricted environments
        }
    }

    # 2c. Terminate stealth background processes (platform_experiences_helper + stale headless msedge)
    if (($forceEdgeState -eq "Auto") -and (-not $skipProcessKill)) {
        $pehProcs = @(Get-Process -Name "platform_experiences_helper" -ErrorAction SilentlyContinue)
        foreach ($pp in $pehProcs) {
            try {
                Stop-Process -Id $pp.Id -Force -ErrorAction Stop
                $driftCount++
                Write-GuardLog -Message "[DRIFT] Terminated stealth background process: platform_experiences_helper (PID $($pp.Id))" -LogFile $logFile
            }
            catch {
                Write-GuardLog -Message "[WARN] Could not terminate platform_experiences_helper (PID $($pp.Id)): $_" -LogFile $logFile
            }
        }

        if (-not $keepStartupBoost) {
            $edgeProcsNow = @(Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
            if ($edgeProcsNow.Count -gt 0) {
                $hasVisibleWindow = $false
                foreach ($ep in $edgeProcsNow) {
                    if (($ep.MainWindowHandle -ne [IntPtr]::Zero) -or ($ep.MainWindowTitle -and ($ep.MainWindowTitle.Trim() -ne ""))) {
                        $hasVisibleWindow = $true
                        break
                    }
                }
                if (-not $hasVisibleWindow) {
                    try {
                        $cimEdges = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue)
                        $staleGhostRoot = $false
                        $cutoff = (Get-Date).AddSeconds(-30)
                        foreach ($ce in $cimEdges) {
                            $cmd = if ($ce.CommandLine) { [string]$ce.CommandLine } else { "" }
                            if (($cmd -notmatch "--type=") -and ($cmd -match "--no-startup-window")) {
                                if ($ce.CreationDate -and ($ce.CreationDate -lt $cutoff)) {
                                    $staleGhostRoot = $true
                                    break
                                }
                            }
                        }
                        if ($staleGhostRoot) {
                            Stop-Process -Name "msedge" -Force -ErrorAction SilentlyContinue
                            Start-Sleep -Milliseconds 500
                            $driftCount++
                            Write-GuardLog -Message "[DRIFT] Terminated post-close headless msedge background process (--no-startup-window)" -LogFile $logFile
                        }
                    }
                    catch {
                        # Ignore CIM errors
                    }
                }
            }
        }
    }

    # -----------------------------------------------------------------------
    # 3. Purge regenerated local cloud-config, ad/JS script & metrics caches
    # -----------------------------------------------------------------------
    $edgeRunning = $false
    if ($forceEdgeState -eq "Running") {
        $edgeRunning = $true
    } elseif ($forceEdgeState -eq "Stopped") {
        $edgeRunning = $false
    } else {
        $edgeRunning = [bool](Get-Process -Name "msedge" -ErrorAction SilentlyContinue)
    }

    $userDirPaths = @()
    if ($usersRoot -and [System.IO.Directory]::Exists($usersRoot)) {
        try {
            $userDirPaths = @([System.IO.Directory]::GetDirectories($usersRoot))
        }
        catch {
            $userDirPaths = @(Get-ChildItem -Path $usersRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        }
    }

    $seedFiles = @("VariationsSeedV2", "VariationsRuntimeSeedV2", "VariationsSafeSeedV2", "Variations")
    $cloudDirs = @(
        # Cloud config, ECS & extension hijacking/revocation components
        "EADPData Component",
        "Domain Actions",
        "EdgeArbitration",
        "Edge Signal Triggers",
        "Edge3pSerp",
        "Edge Data Protection Lists",
        # Silently pushed JS injection, shopping/wallet/ad/entity-scraping & nurturing components
        "Edge Shopping",
        "Edge Wallet",
        "Edge Entity Extraction",
        "Edge Notifications",
        "Nurturing",
        "PlatformExperiencesHelper",
        "AutoLaunchProtocolsComponent",
        "Edge Theme",
        "Edge Themes Resources",
        # On-disk background telemetry metrics queues
        "BrowserMetrics",
        "DeferredBrowserMetrics",
        "NotificationHelperMetrics",
        "PlatformExperiencesHelperMetrics"
    )
    if (-not $keepSidebar) {
        $cloudDirs += "Edge Sidebar"
    }
    if (-not $keepCopilot) {
        $cloudDirs += "EdgeOptimizationGuideModelsManifest"
    }

    $profileBloatDirs = @(
        "AdPlatform",
        "Asset Store",
        "EdgeCoupons",
        "PriceComparison",
        "Nurturing",
        "EntityExtraction",
        "discounts_db",
        "discount_infos_db",
        "commerce_subscription_db",
        "parcel_tracking_db"
    )
    if (-not $keepSidebar) {
        $profileBloatDirs += "EdgeHubAppUsage"
    }

    $localStateCloudKeys = @(
        "variations_compressed_seed",
        "variations_seed_signature",
        "variations_safe_compressed_seed",
        "variations_safe_seed_signature",
        "variations_permanent_consistency_country",
        "variations_country",
        "edge_ecs"
    )
    $localStateQuotedKeys = @(
        '"variations_compressed_seed"',
        '"variations_seed_signature"',
        '"variations_safe_compressed_seed"',
        '"variations_safe_seed_signature"',
        '"variations_permanent_consistency_country"',
        '"variations_country"',
        '"edge_ecs"'
    )
    $prefsQuotedKeys = @(
        '"entsec_defaults_protection"',
        '"edge_ux_config"',
        '"nurturing"',
        '"edge_nurturing"',
        '"ad_platform"',
        '"blocked_low_trust_policy_installs"'
    )

    foreach ($uDirPath in $userDirPaths) {
        $ud = [System.IO.Path]::Combine($uDirPath, "AppData\Local\Microsoft\Edge\User Data")
        if (-not [System.IO.Directory]::Exists($ud)) { continue }

        foreach ($sf in $seedFiles) {
            $fp = [System.IO.Path]::Combine($ud, $sf)
            if ([System.IO.File]::Exists($fp)) {
                $fItem = New-Object System.IO.FileInfo($fp)
                if ($fItem.Length -gt 128) {
                    try {
                        Remove-Item -LiteralPath $fp -Force -ErrorAction Stop
                    }
                    catch {
                        Write-GuardLog -Message "[WARN] Could not purge locked cloud seed (will retry): $fp" -LogFile $logFile
                    }
                    if (-not [System.IO.File]::Exists($fp)) {
                        $driftCount++
                        Write-GuardLog -Message "[DRIFT] Purged non-empty cloud seed: $fp" -LogFile $logFile
                    }
                }
            }
        }

        foreach ($cd in $cloudDirs) {
            $dp = [System.IO.Path]::Combine($ud, $cd)
            if ([System.IO.Directory]::Exists($dp)) {
                $driftCount += Remove-PopulatedDirectory -DirPath $dp -Label "cloud component" -LogFile $logFile
            }
        }

        # Clean Local State, spare telemetry PMA, profile ad/shopping DBs & Preferences ONLY when Edge is stopped
        if ($edgeRunning) {
            if ($null -ne $SummaryOut) {
                $SummaryOut.DeferredEdgeRunningCount = [int]$SummaryOut.DeferredEdgeRunningCount + 1
            }
        } else {
            $sparePma = [System.IO.Path]::Combine($ud, "BrowserMetrics-spare.pma")
            if ([System.IO.File]::Exists($sparePma)) {
                try {
                    Remove-Item -LiteralPath $sparePma -Force -ErrorAction Stop
                    $driftCount++
                    Write-GuardLog -Message "[DRIFT] Purged spare telemetry metrics file: $sparePma" -LogFile $logFile
                }
                catch {
                    Write-GuardLog -Message "[WARN] Could not purge $sparePma : $_" -LogFile $logFile
                }
            }

            # Surgical Local State cloud/variations key cleanup (preserves os_crypt, profile, etc.)
            $localStatePath = [System.IO.Path]::Combine($ud, "Local State")
            if ([System.IO.File]::Exists($localStatePath)) {
                try {
                    $lsRaw = [System.IO.File]::ReadAllText($localStatePath, [System.Text.Encoding]::UTF8)
                    $lsMaybeDirty = $false
                    if ($lsRaw) {
                        foreach ($qk in $localStateQuotedKeys) {
                            if ($lsRaw.IndexOf($qk, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                                $lsMaybeDirty = $true
                                break
                            }
                        }
                    }
                    if ($lsMaybeDirty) {
                        $lsObj = $lsRaw | ConvertFrom-Json
                        if ($lsObj -and ($lsObj -is [PSCustomObject])) {
                            $lsModified = $false
                            foreach ($lsKey in $localStateCloudKeys) {
                                if ($lsObj.PSObject.Properties[$lsKey]) {
                                    Record-JsonRemoval -Context $rbCtx -FilePath $localStatePath -Section "" -KeyName $lsKey -Value $lsObj.PSObject.Properties[$lsKey].Value
                                    $lsObj.PSObject.Properties.Remove($lsKey)
                                    $lsModified = $true
                                }
                            }
                            if ($lsModified) {
                                $lsJsonOut = $lsObj | ConvertTo-Json -Depth 100 -Compress
                                if ($lsJsonOut -and ($lsJsonOut.Length -ge 2)) {
                                    Write-TextFileAtomic -Path $localStatePath -Content $lsJsonOut
                                    $driftCount++
                                    Write-GuardLog -Message "[DRIFT] Cleaned cloud/variations keys from $localStatePath" -LogFile $logFile
                                }
                            }
                        }
                    }
                }
                catch {
                    Write-GuardLog -Message "[WARN] Failed cleaning $localStatePath : $_" -LogFile $logFile
                }
            }

            $profileDirPaths = @()
            try {
                foreach ($subPath in [System.IO.Directory]::GetDirectories($ud)) {
                    $subName = [System.IO.Path]::GetFileName($subPath)
                    if (($subName -eq "Default") -or ($subName -like "Profile *")) {
                        $profileDirPaths += $subPath
                    }
                }
            }
            catch {
                $profileDirPaths = @(Get-ChildItem -Path $ud -Directory -ErrorAction SilentlyContinue | Where-Object {
                    ($_.Name -eq "Default") -or ($_.Name -like "Profile *")
                } | ForEach-Object { $_.FullName })
            }

            foreach ($pDirPath in $profileDirPaths) {
                foreach ($pbDir in $profileBloatDirs) {
                    $pbPath = [System.IO.Path]::Combine($pDirPath, $pbDir)
                    if ([System.IO.Directory]::Exists($pbPath)) {
                        $driftCount += Remove-PopulatedDirectory -DirPath $pbPath -Label "profile ad/shopping cache" -LogFile $logFile
                    }
                }

                # Clean non-MAC-protected cloud/nurturing/hijacking keys from Preferences (never touch Secure Preferences)
                $prefsPath = [System.IO.Path]::Combine($pDirPath, "Preferences")
                if (-not [System.IO.File]::Exists($prefsPath)) { continue }
                try {
                    $prefsRaw = [System.IO.File]::ReadAllText($prefsPath, [System.Text.Encoding]::UTF8)
                    if (-not $prefsRaw) { continue }
                    $prefsMaybeDirty = $false
                    foreach ($qk in $prefsQuotedKeys) {
                        if ($prefsRaw.IndexOf($qk, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                            $prefsMaybeDirty = $true
                            break
                        }
                    }
                    if (-not $prefsMaybeDirty) { continue }
                    $prefsObj = $prefsRaw | ConvertFrom-Json
                    if ((-not $prefsObj) -or (-not ($prefsObj -is [PSCustomObject]))) { continue }
                    $modified = $false
                    foreach ($pKey in @("entsec_defaults_protection", "edge_ux_config", "nurturing", "edge_nurturing", "ad_platform")) {
                        if ($prefsObj.PSObject.Properties[$pKey]) {
                            Record-JsonRemoval -Context $rbCtx -FilePath $prefsPath -Section "" -KeyName $pKey -Value $prefsObj.PSObject.Properties[$pKey].Value
                            $prefsObj.PSObject.Properties.Remove($pKey)
                            $modified = $true
                        }
                    }
                    if (($prefsObj.PSObject.Properties["extensions"]) -and ($prefsObj.extensions -is [PSCustomObject]) -and ($prefsObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"])) {
                        Record-JsonRemoval -Context $rbCtx -FilePath $prefsPath -Section "extensions" -KeyName "blocked_low_trust_policy_installs" -Value $prefsObj.extensions.PSObject.Properties["blocked_low_trust_policy_installs"].Value
                        $prefsObj.extensions.PSObject.Properties.Remove("blocked_low_trust_policy_installs")
                        $modified = $true
                    }
                    if ($modified) {
                        $jsonOut = $prefsObj | ConvertTo-Json -Depth 100 -Compress
                        if ($jsonOut -and ($jsonOut.Length -ge 2)) {
                            Write-TextFileAtomic -Path $prefsPath -Content $jsonOut
                            $driftCount++
                            Write-GuardLog -Message "[DRIFT] Cleaned hijacking/cloud keys from $prefsPath" -LogFile $logFile
                        }
                    }
                }
                catch {
                    Write-GuardLog -Message "[WARN] Failed cleaning $prefsPath : $_" -LogFile $logFile
                }
            }
        }
    }

    # -----------------------------------------------------------------------
    # 4. Enforce hosts entries (keeps edge.microsoft.com intact for Add-ons Store)
    # -----------------------------------------------------------------------
    if (-not $Config.SkipHosts) {
        $requiredHosts = @(
            "0.0.0.0 config.edge.skype.com",
            "0.0.0.0 edgeassetservice.azureedge.net",
            "0.0.0.0 browser.events.data.microsoft.com",
            "0.0.0.0 functional.events.data.microsoft.com",
            "0.0.0.0 self.events.data.microsoft.com",
            "0.0.0.0 ris.api.iris.microsoft.com",
            "0.0.0.0 arc.msn.com",
            "0.0.0.0 ntp.msn.com",
            "0.0.0.0 shopping.microsoft.com"
        )
        $hostsText = ""
        if ([System.IO.File]::Exists($hostsFilePath)) {
            $rawHosts = [System.IO.File]::ReadAllText($hostsFilePath, [System.Text.Encoding]::UTF8)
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

                $hostsExistedBefore = [System.IO.File]::Exists($hostsFilePath)
                $outLines = @()
                $addedLeadingBlank = $false
                if ($keptLines.Count -gt 0) {
                    $outLines += $keptLines
                    if ($outLines[$outLines.Count - 1].Trim() -ne "") {
                        $outLines += ""
                        $addedLeadingBlank = $true
                    }
                }
                if ($entriesToAdd.Count -gt 0) {
                    $outLines += $HostsMarkerStart
                    $outLines += $entriesToAdd
                    $outLines += $HostsMarkerEnd
                }

                Record-HostsBaseline -Context $rbCtx -Existed $hostsExistedBefore -AddedLeadingBlankLine $addedLeadingBlank
                if ([System.IO.File]::Exists($hostsFilePath)) {
                    $attrs = [System.IO.File]::GetAttributes($hostsFilePath)
                    if (($attrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                        [System.IO.File]::SetAttributes($hostsFilePath, ($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
                        Write-GuardLog -Message "[INFO] Cleared ReadOnly attribute on $hostsFilePath before update" -LogFile $logFile
                    }
                }
                [System.IO.File]::WriteAllLines($hostsFilePath, [string[]]$outLines, (New-Object System.Text.UTF8Encoding($false)))
                if (-not $skipFlushDns) {
                    & ipconfig.exe /flushdns 2>$null | Out-Null
                }
                $driftCount++
                Write-GuardLog -Message ("[DRIFT] Restored hosts entries: " + ($missingHosts -join ", ")) -LogFile $logFile
            }
            catch {
                $hErr = $_.Exception.Message
                if ($_.Exception -is [System.UnauthorizedAccessException]) {
                    Add-GuardWarning -SummaryOut $SummaryOut -Message "[WARN] Cannot modify hosts file ($hostsFilePath): Access Denied (often caused by antivirus hosts protection). Use -SkipHosts to bypass." -LogFile $logFile
                } elseif ($_.Exception -is [System.IO.IOException]) {
                    Add-GuardWarning -SummaryOut $SummaryOut -Message "[WARN] Cannot modify hosts file ($hostsFilePath): File is locked by another process ($hErr). Will retry." -LogFile $logFile
                } else {
                    Add-GuardWarning -SummaryOut $SummaryOut -Message "[WARN] Failed updating hosts file at $hostsFilePath : $hErr" -LogFile $logFile
                }
            }
        }
    }

    # -----------------------------------------------------------------------
    # 5. Enforce Edge shortcuts (Edge updates frequently overwrite .lnk files)
    # -----------------------------------------------------------------------
    if (-not $Config.SkipShortcuts) {
        $shortcutDirs = @()
        if ($systemShortcutRoots -and ($systemShortcutRoots.Count -gt 0)) {
            $shortcutDirs += $systemShortcutRoots
        }
        foreach ($uDirPath in $userDirPaths) {
            $shortcutDirs += [System.IO.Path]::Combine($uDirPath, "Desktop")
            $shortcutDirs += [System.IO.Path]::Combine($uDirPath, "AppData\Roaming\Microsoft\Windows\Start Menu")
            $shortcutDirs += [System.IO.Path]::Combine($uDirPath, "AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar")
        }

        $wsh = $null
        try {
            foreach ($dir in $shortcutDirs) {
                if ((-not $dir) -or (-not [System.IO.Directory]::Exists($dir))) { continue }
                $lnkPaths = @()
                try {
                    $lnkPaths = @([System.IO.Directory]::GetFiles($dir, "*.lnk", [System.IO.SearchOption]::AllDirectories))
                }
                catch {
                    $lnkPaths = @(Get-ChildItem -Path $dir -Recurse -Filter "*.lnk" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
                }
                foreach ($lnkPath in $lnkPaths) {
                    try {
                        if (-not (Test-ShortcutNeedsGuard -LnkPath $lnkPath)) {
                            continue
                        }
                        if ($null -eq $wsh) {
                            try {
                                $wsh = New-Object -ComObject WScript.Shell
                            }
                            catch {
                                Add-GuardWarning -SummaryOut $SummaryOut -Message "[WARN] WScript.Shell COM unavailable; skipped Edge shortcut hardening ($($_.Exception.Message))." -LogFile $logFile
                                break
                            }
                        }
                        $sc = $wsh.CreateShortcut($lnkPath)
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

                            Record-ShortcutBaseline -Context $rbCtx -ShortcutPath $lnkPath -OriginalArguments ([string]$curArgs)
                            $sc.Arguments = $newArgs
                            $sc.Save()
                            $driftCount++
                            Write-GuardLog -Message "[DRIFT] Re-patched Edge shortcut: $lnkPath" -LogFile $logFile
                        }
                    }
                    catch {
                        Add-GuardWarning -SummaryOut $SummaryOut -Message "[WARN] Could not update Edge shortcut $lnkPath : $($_.Exception.Message)" -LogFile $logFile
                    }
                }
            }
        }
        catch {
            Write-GuardLog -Message "[WARN] Shortcut guard error: $_" -LogFile $logFile
        }
        finally {
            if ($null -ne $wsh) {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wsh)
            }
        }
    }

    if ($rbCtx.Dirty) {
        Save-RollbackState -Context $rbCtx -LogFile $logFile
    }

    if ($driftCount -gt 0) {
        Write-GuardLog -Message "[OK] Guard pass finished. Repaired $driftCount drift item(s)." -LogFile $logFile
    }
    return $driftCount
}

# Entry point (skipped when dot-sourced for in-process testing/benchmarking)
if ($MyInvocation.InvocationName -ne '.') {
    $cfg = Load-GuardConfig -Path $ConfigPath

    if ($Watch) {
        Write-GuardLog -Message "[INFO] PureEdgeGuard started in continuous watch mode (interval=${IntervalSeconds}s)." -LogFile $cfg.LogPath
        while ($true) {
            $cfg = Load-GuardConfig -Path $ConfigPath
            Invoke-GuardPass -Config $cfg | Out-Null
            Start-Sleep -Seconds $IntervalSeconds
        }
    } else {
        $summaryObj = $null
        if ($EmitSummary) {
            $summaryObj = @{
                WarningCount             = 0
                DeferredEdgeRunningCount = 0
                Warnings                 = @()
            }
        }
        $repaired = Invoke-GuardPass -Config $cfg -SummaryOut $summaryObj
        if ($EmitSummary) {
            foreach ($w in $summaryObj.Warnings) {
                Write-Output $w
            }
            if (($repaired -eq 0) -and ($summaryObj.WarningCount -eq 0) -and ($summaryObj.DeferredEdgeRunningCount -eq 0)) {
                Write-Output "[OK] Already hardened: 0 drift detected (all policies, hosts, shortcuts, and caches are already in the desired state)."
            } elseif (($repaired -eq 0) -and ($summaryObj.DeferredEdgeRunningCount -gt 0) -and ($summaryObj.WarningCount -eq 0)) {
                Write-Output "[INFO] Policies, hosts, and shortcuts are already hardened (0 drift); Edge is running so profile/Local State cleanup was deferred (close Edge or re-run with -CloseEdge)."
            } elseif (($repaired -gt 0) -and ($summaryObj.DeferredEdgeRunningCount -gt 0)) {
                Write-Output "[OK] Applied $repaired hardening item(s). Edge is running, so profile/Local State cleanup was deferred until Edge exits (or re-run with -CloseEdge)."
            } elseif ($repaired -gt 0) {
                Write-Output "[OK] Applied $repaired hardening item(s)."
            }
            if ($summaryObj.WarningCount -gt 0) {
                Write-Output "[WARN] Enforcement finished with $($summaryObj.WarningCount) warning(s). Check $($cfg.LogPath) for details."
            }
        }
        if ($PassThru) {
            Write-Output $repaired
        }
        exit 0
    }
}
