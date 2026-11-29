# QuMeterCore.ps1 - shared automation logic for QuMeter (GUI Automate tab, headless engine).
# Windows PowerShell 5.1 compatible. No third-party modules.
# Published by QuSpace Studios LLC
# (c) 2026 QuSpace Studios LLC
$script:QmCoreRoot = $PSScriptRoot
if (-not $script:QmCoreRoot) { $script:QmCoreRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
# Single source of truth for the app version. Bump this before tagging a GitHub release.
$script:QmVersion = '2.2.9'
$script:QmPublisher = 'QuSpace Studios LLC'
$script:QmProductName = 'QuMeter'
$script:QmCopyrightYear = '2026'
$script:QmFeedbackEmail = 'dylan@quspace.studio'
$script:QmGitHubIssuesUrl = 'https://github.com/MAX-Q00/QuMeter/issues/new'

function Get-QmVersion { $script:QmVersion }
function Get-QmPublisher { $script:QmPublisher }
function Get-QmProductName { $script:QmProductName }
function Get-QmCopyrightText {
    param([switch]$Ascii)
    if ($Ascii) { return "(c) $($script:QmCopyrightYear) $($script:QmPublisher)" }
    return ('{0} {1} {2}' -f [char]0x00A9, $script:QmCopyrightYear, $script:QmPublisher)
}
function Get-QmFeedbackMailto {
    $subject = [uri]::EscapeDataString("QuMeter feedback (v$(Get-QmVersion))")
    return "mailto:$($script:QmFeedbackEmail)?subject=$subject"
}
function Get-QmFeedbackIssuesUrl { $script:QmGitHubIssuesUrl }
function Join-QmWinPath {
    # Join for Windows paths that may not exist on this machine (drive letters on a Linux test host); Join-Path would fail.
    param([Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$Child)
    return ($Base.TrimEnd('\','/') + '\' + $Child.TrimStart('\','/'))
}

# ---------------------------------------------------------------- packaged / data dirs (MSIX)
$script:QmPackageProbeDone = $false
$script:QmIsPackagedCache = $false
if (-not ('QmPackageIdentity' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class QmPackageIdentity {
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern int GetCurrentPackageFullName(ref int length, StringBuilder name);
  public static bool IsPackaged() {
    int len = 0;
    int hr = GetCurrentPackageFullName(ref len, null);
    // APPMODEL_ERROR_NO_PACKAGE = 15700 (0x3D54) when not packaged; other codes mean packaged (buffer too small etc.)
    return hr != 15700;
  }
}
'@ -ErrorAction SilentlyContinue
}

function Get-QmAppDir {
    if ($script:QmCoreRoot) { return $script:QmCoreRoot }
    return (Get-Location).Path
}

function Test-QmAppDirWritable {
    param([string]$AppDir = (Get-QmAppDir))
    if ([string]::IsNullOrWhiteSpace($AppDir)) { return $false }
    try {
        if (-not (Test-Path -LiteralPath $AppDir)) { return $false }
        $probe = Join-Path $AppDir ('.qm-write-' + [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($probe, 'ok')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch {
        return $false
    }
}

function Test-QmIsPackaged {
    if ($env:QUMETER_FORCE_PACKAGED -eq '1') { return $true }
    if ($env:QUMETER_FORCE_PACKAGED -eq '0') { return $false }
    if ($script:QmPackageProbeDone) { return [bool]$script:QmIsPackagedCache }
    $script:QmPackageProbeDone = $true
    $script:QmIsPackagedCache = $false
    try {
        if ('QmPackageIdentity' -as [type]) {
            $script:QmIsPackagedCache = [QmPackageIdentity]::IsPackaged()
        }
    } catch {
        $script:QmIsPackagedCache = $false
    }
    return [bool]$script:QmIsPackagedCache
}

function Test-QmUseDataDir {
    if ($env:QUMETER_DATA_DIR) { return $true }
    if (Test-QmIsPackaged) { return $true }
    return -not (Test-QmAppDirWritable)
}

function Get-QmDataDir {
    if ($env:QUMETER_DATA_DIR) {
        $d = $env:QUMETER_DATA_DIR.Trim()
        if ($d) {
            if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
            return $d
        }
    }
    if (Test-QmUseDataDir) {
        $local = $env:LOCALAPPDATA
        if (-not $local) { $local = Join-Path $env:USERPROFILE 'AppData\Local' }
        $d = Join-Path $local 'QuMeter'
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        return $d
    }
    return (Get-QmAppDir)
}

function Test-QmPathUnderRoot {
    param([string]$Path, [string]$Root)
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($Root)) { return $false }
    $p = $Path.TrimEnd('\', '/')
    $r = $Root.TrimEnd('\', '/')
    if ([string]::Equals($p, $r, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = $r + '\'
    return $p.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Test-QmIsSafeDialogDirectory {
    # True only for an existing directory that is safe as a shell file-dialog starting folder.
    # Unsafe: install tree under WindowsApps, Windows system dirs, Program Files, and MSIX
    # virtualized package data (Packages\...\LocalCache or LocalState).
    param([Parameter(Mandatory = $false)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    $norm = $Path.Trim().TrimEnd('\', '/')
    if (-not $norm) { return $false }
    try {
        if (-not (Test-Path -LiteralPath $norm)) { return $false }
        $item = Get-Item -LiteralPath $norm -ErrorAction Stop
        if (-not $item.PSIsContainer) { return $false }
    } catch {
        return $false
    }
    $full = $norm
    try { $full = $item.FullName.TrimEnd('\', '/') } catch { }

    $cmp = $full.Replace('/', '\')
    # Path-component checks (case-insensitive). Component boundaries avoid false positives
    # like a user folder named "My Program Files Backup".
    if ($cmp -match '(?i)(^|\\)WindowsApps(\\|$)') { return $false }
    if ($cmp -match '(?i)(^|\\)Windows\\System32(\\|$)') { return $false }
    if ($cmp -match '(?i)(^|\\)Windows\\SysWOW64(\\|$)') { return $false }
    if ($cmp -match '(?i)(^|\\)Program Files( \(x86\))?(\\|$)') { return $false }

    $win = $env:SystemRoot
    if (-not $win) { $win = [Environment]::GetFolderPath('Windows') }
    if ($win -and (Test-QmPathUnderRoot -Path $cmp -Root $win)) { return $false }

    foreach ($pfName in @('ProgramFiles', 'ProgramFilesX86')) {
        $pf = [Environment]::GetFolderPath($pfName)
        if ($pf -and (Test-QmPathUnderRoot -Path $cmp -Root $pf)) { return $false }
    }

    if ($cmp -match '(?i)\\AppData\\Local\\Packages\\' -and ($cmp -match '(?i)\\LocalCache(\\|$)' -or $cmp -match '(?i)\\LocalState(\\|$)')) {
        return $false
    }
    return $true
}

function Get-QmSafeDialogDirectory {
    # First safe candidate among Preferred, DataDir\output, DataDir, Documents, Desktop, profile.
    param(
        [string]$Preferred,
        [string]$DataDir
    )
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Preferred)) { [void]$candidates.Add($Preferred.Trim()) }
    if (-not [string]::IsNullOrWhiteSpace($DataDir)) {
        $dd = $DataDir.Trim()
        [void]$candidates.Add((Join-Path $dd 'output'))
        [void]$candidates.Add($dd)
    }
    foreach ($special in @('MyDocuments', 'Desktop')) {
        try {
            $sp = [Environment]::GetFolderPath($special)
            if (-not [string]::IsNullOrWhiteSpace($sp)) { [void]$candidates.Add($sp) }
        } catch { }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) { [void]$candidates.Add($env:USERPROFILE) }

    foreach ($c in $candidates) {
        if (Test-QmIsSafeDialogDirectory -Path $c) { return $c.TrimEnd('\', '/') }
    }
    # Last resort: profile even if existence check failed earlier (still never return install/system paths).
    $fallback = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($fallback)) { $fallback = [Environment]::GetFolderPath('MyDocuments') }
    if ([string]::IsNullOrWhiteSpace($fallback)) { $fallback = [Environment]::GetFolderPath('Desktop') }
    return $fallback
}

function Get-QmUserDataFileNamesForMigration {
    @('settings.json', 'config.json', 'devices.txt', 'mps-import.json', 'e-automate.mapping.json', 'mps-import.mapping.json')
}

function Get-QmLegacyDataRoots {
    # Emit string paths on the pipeline so @(Get-QmLegacyDataRoots) is a flat string[].
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($p in @(
        (Join-Path $env:USERPROFILE 'QuMeter'),
        (Join-Path $env:LOCALAPPDATA 'Programs\QuMeter'),
        (Join-Path $env:USERPROFILE 'QuMeterAuto')
    )) {
        if ($p -and (Test-Path -LiteralPath $p)) { [void]$roots.Add($p) }
    }
    return $roots.ToArray()
}

function Initialize-QmDataDir {
    # Seed mapping from the install dir and migrate legacy user data into %LOCALAPPDATA%\QuMeter (non-destructive).
    param(
        [string]$AppDir = (Get-QmAppDir),
        [string]$DataDir = (Get-QmDataDir),
        [string[]]$LegacyRoots
    )
    if (-not (Test-QmUseDataDir)) { return $DataDir }
    if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }

    # Migrate legacy user data first so a customized mapping is not shadowed by the package default.
    # PS 5.1: @($null) has Count=1, so only discover when -LegacyRoots was omitted ($null).
    if ($null -eq $LegacyRoots) {
        $roots = @(Get-QmLegacyDataRoots)
    } else {
        $roots = @($LegacyRoots)
    }
    foreach ($legacy in $roots) {
        if ([string]::IsNullOrWhiteSpace($legacy)) { continue }
        if ([string]::Equals($legacy, $DataDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not (Test-Path -LiteralPath $legacy)) { continue }
        foreach ($name in (Get-QmUserDataFileNamesForMigration)) {
            $src = Join-Path $legacy $name
            $dst = Join-Path $DataDir $name
            if ((Test-Path -LiteralPath $src) -and -not (Test-Path -LiteralPath $dst)) {
                try { Copy-Item -LiteralPath $src -Destination $dst -Force } catch { }
            }
        }
        foreach ($subdir in @('output', 'logs')) {
            $srcDir = Join-Path $legacy $subdir
            $dstDir = Join-Path $DataDir $subdir
            if (-not (Test-Path -LiteralPath $srcDir)) { continue }
            if (-not (Test-Path -LiteralPath $dstDir)) {
                try { Copy-Item -LiteralPath $srcDir -Destination $dstDir -Recurse -Force } catch { }
            }
        }
    }

    $mapName = 'e-automate.mapping.json'
    $destMap = Join-Path $DataDir $mapName
    if (-not (Test-Path -LiteralPath $destMap)) {
        $srcMap = Join-Path $AppDir $mapName
        if (Test-Path -LiteralPath $srcMap) {
            Copy-Item -LiteralPath $srcMap -Destination $destMap -Force
        }
    }
    $importMap = Get-QmMpsImportMappingPath -DataDir $DataDir
    if (-not (Test-Path -LiteralPath $importMap)) {
        try { Ensure-MpsImportMappingFile -Path $importMap | Out-Null } catch { }
    }
    return $DataDir
}

function Get-QmStoreUpdateMessage {
    return 'Updates for this install are managed through the Microsoft Store.'
}

# ---------------------------------------------------------------- config
function Get-QmDefaultConfig {
    [ordered]@{
        community     = 'public'
        version       = 'v2c'
        port          = 161
        timeoutMs     = 1500
        retries       = 1
        concurrency   = 32
        targets       = @()
        targetFile    = ''
        outputFolder  = 'output'
        mpsDropFolder = ''
        logFolder     = 'logs'
        mappingFile   = 'e-automate.mapping.json'
        eaFormat      = 'basic'
        eaSource      = 'SNMP'
        eaRemarks     = 'Imported by QuMeter'
        excludeNoSerial = $true
        retentionDays = 90
        schedule      = [ordered]@{
            taskName   = 'QuMeter Auto'
            frequency  = 'Daily'
            time       = '06:00'
            dayOfWeek  = 'Monday'
            dayOfMonth = '1'
            runAs      = 'CurrentUser'   # CurrentUser | SYSTEM | Account
            runAsUser  = ''
        }
    }
}

function ConvertTo-QmHashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $h = [ordered]@{}
        foreach ($k in $InputObject.Keys) { $h[$k] = ConvertTo-QmHashtable $InputObject[$k] }
        return $h
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $InputObject.PSObject.Properties) { $h[$p.Name] = ConvertTo-QmHashtable $p.Value }
        return $h
    }
    if ($InputObject -is [string]) { return $InputObject }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $list = @()
        foreach ($i in $InputObject) { $list += ,(ConvertTo-QmHashtable $i) }
        return ,$list
    }
    return $InputObject
}

function Merge-QmConfig {
    param($Defaults, $Overrides)
    $out = [ordered]@{}
    foreach ($k in $Defaults.Keys) { $out[$k] = $Defaults[$k] }
    if ($null -eq $Overrides) { return $out }
    foreach ($k in $Overrides.Keys) {
        $d = $out[$k]; $v = $Overrides[$k]
        if ($d -is [System.Collections.IDictionary] -and $v -is [System.Collections.IDictionary]) { $out[$k] = Merge-QmConfig $d $v }
        elseif ($null -ne $v) { $out[$k] = $v }
    }
    return $out
}

function ConvertTo-QmTargetList {
    param($Value)
    $list = @()
    if ($null -eq $Value) { return ,$list }
    $items = @()
    if ($Value -is [string]) { $items = $Value -split '\r\n|\n|\r' } else { $items = @($Value) }
    foreach ($i in $items) {
        $s = "$i".Trim()
        if ($s) { $list += $s }
    }
    return ,$list
}

function Read-QmConfig {
    param([string]$Path)
    $cfg = Get-QmDefaultConfig
    if ($Path -and (Test-Path -LiteralPath $Path)) {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ($raw.Trim()) {
            $obj = ConvertTo-QmHashtable ($raw | ConvertFrom-Json)
            $cfg = Merge-QmConfig $cfg $obj
        }
    }
    $cfg.targets = ConvertTo-QmTargetList $cfg.targets
    foreach ($k in @('port','timeoutMs','retries','concurrency','retentionDays')) { $cfg[$k] = [int]$cfg[$k] }
    $cfg.schedule.dayOfMonth    = "$($cfg.schedule.dayOfMonth)"
    # never keep a secret in config.json even if someone typed one in; drop leftover deploy blocks from older versions
    foreach ($bad in @('apiKey','password','apikey','deploy')) { if ($cfg.Contains($bad)) { $cfg.Remove($bad) } }
    return $cfg
}

function Save-QmConfig {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Path)
    $copy = Merge-QmConfig ([ordered]@{}) $Config
    foreach ($bad in @('apiKey','password','apikey','deploy')) { if ($copy.Contains($bad)) { $copy.Remove($bad) } }
    $copy.targets = [string[]](ConvertTo-QmTargetList $copy.targets)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $copy | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Import-QmLegacyConfig {
    # Pull settings from an old QuMeter Auto folder (config.json + devices.txt).
    param([Parameter(Mandatory)][string]$LegacyDir)
    $cfgPath = Join-Path $LegacyDir 'config.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) { return $null }
    $cfg = Read-QmConfig $cfgPath
    $devPath = $null
    if ($cfg.targetFile) {
        $devPath = $cfg.targetFile
        if (-not [System.IO.Path]::IsPathRooted($devPath)) { $devPath = Join-Path $LegacyDir $devPath }
    }
    if ($devPath -and (Test-Path -LiteralPath $devPath)) {
        $lines = Get-Content -LiteralPath $devPath | ForEach-Object { ($_ -replace '#.*$','').Trim() } | Where-Object { $_ }
        $cfg.targets = ConvertTo-QmTargetList (@($cfg.targets) + @($lines))
    }
    $cfg.targetFile = ''
    foreach ($k in @('outputFolder','logFolder','mpsDropFolder')) {
        $v = "$($cfg[$k])"
        if ($v -and -not [System.IO.Path]::IsPathRooted($v)) { $cfg[$k] = Join-Path $LegacyDir $v }
    }
    $cfg.mappingFile = 'e-automate.mapping.json'
    return $cfg
}

function Test-QmTimeString { param([string]$Time) return ($Time -match '^([01]?\d|2[0-3]):[0-5]\d$') }

function Test-QmConfig {
    # Returns a list of human-readable problems (empty = OK).
    param([Parameter(Mandatory)]$Config, [string]$Root)
    $errs = New-Object System.Collections.Generic.List[string]
    $hasTargets = (@($Config.targets).Count -gt 0)
    if (-not $hasTargets -and $Config.targetFile) {
        $tf = $Config.targetFile
        if ($Root -and -not [System.IO.Path]::IsPathRooted($tf)) { $tf = Join-Path $Root $tf }
        $hasTargets = Test-Path -LiteralPath $tf
    }
    if (-not $hasTargets) { $errs.Add('No printers listed. Add IPs, ranges, or CIDR blocks.') }
    if (@('v1','v2c') -notcontains "$($Config.version)") { $errs.Add("SNMP version must be v1 or v2c (got '$($Config.version)').") }
    if (-not "$($Config.community)") { $errs.Add('SNMP community is empty.') }
    if ([int]$Config.port -lt 1 -or [int]$Config.port -gt 65535) { $errs.Add('Port must be 1-65535.') }
    if ([int]$Config.timeoutMs -lt 100) { $errs.Add('Timeout must be at least 100 ms.') }
    if ([int]$Config.retentionDays -lt 0) { $errs.Add('Retention days cannot be negative (0 = keep forever).') }
    if (-not "$($Config.outputFolder)") { $errs.Add('Output folder is empty.') }
    if (@('basic','advanced') -notcontains "$($Config.eaFormat)") { $errs.Add('e-automate format must be basic or advanced.') }
    $s = $Config.schedule
    if (-not (Test-QmTimeString $s.time)) { $errs.Add("Schedule time must be HH:mm (got '$($s.time)').") }
    if (@('Daily','Weekly','Monthly') -notcontains "$($s.frequency)") { $errs.Add('Frequency must be Daily, Weekly, or Monthly.') }
    if ($s.frequency -eq 'Weekly' -and @('Sunday','Monday','Tuesday','Wednesday','Thursday','Friday','Saturday') -notcontains "$($s.dayOfWeek)") { $errs.Add('Pick a day of the week.') }
    if ($s.frequency -eq 'Monthly') {
        $d = "$($s.dayOfMonth)"
        if ($d -ne 'Last' -and -not ($d -match '^\d+$' -and [int]$d -ge 1 -and [int]$d -le 28)) { $errs.Add('Day of month must be 1-28 or Last.') }
    }
    if (-not "$($s.taskName)") { $errs.Add('Task name is empty.') }
    return ,$errs
}

function Resolve-QmPath {
    param([string]$Path, [string]$Root)
    if (-not $Path) { return $null }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $Root $Path)
}

# ---------------------------------------------------------------- status (engine -> GUI)
function Read-QmStatus {
    # Parses logs\status.json. Also unwraps leftover signed envelopes from older versions (payload is the status JSON).
    param([Parameter(Mandatory)][string]$Json)
    $obj = $Json | ConvertFrom-Json
    if ($null -eq $obj) { throw 'Status file is empty.' }
    $names = @($obj.PSObject.Properties.Name)
    if ($names -contains 'payload' -and $obj.payload -and ($names -contains 'format' -or $names -contains 'hmac' -or $names -contains 'signed')) {
        return ($obj.payload | ConvertFrom-Json)
    }
    return $obj
}

function ConvertTo-QmStatusText {
    # One-paragraph human summary of a status object.
    param($Status)
    if (-not $Status) { return 'No status available.' }
    $run = $Status.run
    $lines = @()
    $state = if ($run.success) { 'SUCCESS' } elseif ($run.partial) { 'COMPLETED WITH ERRORS' } else { 'FAILED' }
    $lines += "Last run: $state  ($($run.trigger))"
    $lines += "Started: $($run.startedAt)   Finished: $($run.finishedAt)   ($($run.durationSec)s)"
    $lines += "Instance: $($Status.instance.computer)  $($Status.instance.installDir)  as $($Status.instance.user)  v$($Status.instance.version)"
    if ($Status.counts) { $lines += "Printers: $($Status.counts.hosts) queried, $($Status.counts.ok) OK ($($Status.counts.withSerial) with serial), $($Status.counts.timeout) timed out, $($Status.counts.error) errors" }
    if ($run.error) { $lines += "ERROR [$($run.errorStage)]: $($run.error)" }
    foreach ($w in @($Status.writeErrors)) { if ($w) { $lines += "WRITE ERROR: $w" } }
    foreach ($w in @($Status.warnings)) { if ($w) { $lines += "Warning: $w" } }
    if ($Status.files) {
        foreach ($p in @('general','eautomate','mps')) { if ($Status.files.$p) { $lines += "File: $($Status.files.$p)" } }
    }
    return ($lines -join "`r`n")
}

# ---------------------------------------------------------------- scheduled task XML
function ConvertTo-QmXmlText { param([string]$s) return [System.Security.SecurityElement]::Escape("$s") }

function Get-QmEngineArguments {
    param(
        [Parameter(Mandatory)][string]$InstallDir,
        [string]$DataDir
    )
    if ([string]::IsNullOrWhiteSpace($DataDir)) {
        $DataDir = if (Test-QmUseDataDir) { Get-QmDataDir } else { $InstallDir }
    }
    $cfg = Join-QmWinPath $DataDir 'config.json'
    if (Test-QmIsPackaged) {
        return "--engine --config `"$cfg`""
    }
    $engine = Join-QmWinPath $InstallDir 'QuMeterEngine.ps1'
    return "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$engine`" -ConfigPath `"$cfg`""
}

function New-QmTaskXml {
    param(
        [Parameter(Mandatory)]$Schedule,
        [Parameter(Mandatory)][string]$InstallDir,
        [string]$DataDir,
        [ValidateSet('CurrentUser','SYSTEM','Account')][string]$RunAs = 'SYSTEM',
        [string]$UserId,
        [datetime]$StartDate = [datetime]::Today
    )
    if ([string]::IsNullOrWhiteSpace($DataDir)) {
        $DataDir = if (Test-QmUseDataDir) { Get-QmDataDir } else { $InstallDir }
    }
    $t = [TimeSpan]::Parse("$($Schedule.time)")
    $start = $StartDate.Date.Add($t).ToString('yyyy-MM-ddTHH:mm:ss')
    switch ("$($Schedule.frequency)") {
        'Weekly'  { $sched = "<ScheduleByWeek><DaysOfWeek><$($Schedule.dayOfWeek) /></DaysOfWeek><WeeksInterval>1</WeeksInterval></ScheduleByWeek>" }
        'Monthly' {
            $months = (@('January','February','March','April','May','June','July','August','September','October','November','December') | ForEach-Object { "<$_ />" }) -join ''
            $sched = "<ScheduleByMonth><DaysOfMonth><Day>$(ConvertTo-QmXmlText $Schedule.dayOfMonth)</Day></DaysOfMonth><Months>$months</Months></ScheduleByMonth>"
        }
        default   { $sched = '<ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>' }
    }
    switch ($RunAs) {
        'SYSTEM'  { $principal = '<UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel>' }
        'Account' {
            if (-not $UserId) { throw 'A run-as account name is required.' }
            $principal = "<UserId>$(ConvertTo-QmXmlText $UserId)</UserId><LogonType>Password</LogonType><RunLevel>HighestAvailable</RunLevel>"
        }
        default {
            if (-not $UserId) { $UserId = "$env:USERDOMAIN\$env:USERNAME" }
            $principal = "<UserId>$(ConvertTo-QmXmlText $UserId)</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel>"
        }
    }
    $desc = "QuMeter Auto $script:QmVersion, published by $script:QmPublisher - reads printer lifetime meters over SNMP and writes dated general / e-automate / MPS CSV files. Installed in $InstallDir."
    if (Test-QmIsPackaged) {
        # App execution alias survives package version updates; working dir is the writable data dir.
        $cmd = '%LOCALAPPDATA%\Microsoft\WindowsApps\QuMeter.exe'
        $args = Get-QmEngineArguments -InstallDir $InstallDir -DataDir $DataDir
    } else {
        $cmd = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'
        $args = Get-QmEngineArguments -InstallDir $InstallDir -DataDir $DataDir
    }
    return @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Author>QuSpace Studios LLC</Author>
    <Description>$(ConvertTo-QmXmlText $desc)</Description>
  </RegistrationInfo>
  <Triggers>
    <CalendarTrigger>
      <StartBoundary>$start</StartBoundary>
      <Enabled>true</Enabled>
      $sched
    </CalendarTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">$principal</Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT2H</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$(ConvertTo-QmXmlText $cmd)</Command>
      <Arguments>$(ConvertTo-QmXmlText $args)</Arguments>
      <WorkingDirectory>$(ConvertTo-QmXmlText $DataDir)</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@
}

function Get-QmScheduleText {
    param($Schedule)
    switch ("$($Schedule.frequency)") {
        'Weekly'  { "every $($Schedule.dayOfWeek) at $($Schedule.time)" }
        'Monthly' { if ("$($Schedule.dayOfMonth)" -eq 'Last') { "on the last day of each month at $($Schedule.time)" } else { "on day $($Schedule.dayOfMonth) of each month at $($Schedule.time)" } }
        default   { "daily at $($Schedule.time)" }
    }
}

# ---------------------------------------------------------------- local task (this PC)
function Install-QmLocalTask {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$AppDir, [pscredential]$RunAsCredential)
    $s = $Config.schedule
    $user = $null
    if ($s.runAs -eq 'Account') {
        if (-not $RunAsCredential) { throw 'Run-as account credentials are required.' }
        $user = $RunAsCredential.UserName
    } elseif ($s.runAs -eq 'CurrentUser') { $user = "$env:USERDOMAIN\$env:USERNAME" }
    $dataDir = if (Test-QmUseDataDir) { Get-QmDataDir } else { $AppDir }
    $xml = New-QmTaskXml -Schedule $s -InstallDir $AppDir -DataDir $dataDir -RunAs $s.runAs -UserId $user
    if ($s.runAs -eq 'Account') {
        Register-ScheduledTask -Xml $xml -TaskName $s.taskName -User $user -Password $RunAsCredential.GetNetworkCredential().Password -Force | Out-Null
    } else {
        Register-ScheduledTask -Xml $xml -TaskName $s.taskName -Force | Out-Null
    }
    return Get-QmLocalTaskStatus -TaskName $s.taskName
}

function Remove-QmLocalTask {
    param([Parameter(Mandatory)][string]$TaskName)
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        return $true
    }
    return $false
}

function Format-QmTaskResult {
    param($Code)
    if ($null -eq $Code -or "$Code" -eq '') { return '' }
    $n = [int64]0
    if (-not [int64]::TryParse("$Code", [ref]$n)) { return "$Code" }
    $u = [uint32]($n -band 0xFFFFFFFF)
    $known = @{ 0 = 'success'; 1 = 'engine error (see status/log)'; 2 = 'completed with errors (see status)'; 267009 = 'currently running'; 267011 = 'has not run yet'; 267014 = 'terminated by user'; 2147750687 = 'already running'; 2147942402 = 'file not found' }
    $txt = $known[[int64]$u]
    return ('0x{0:X} {1}' -f $u, $txt).Trim()
}

function Get-QmLocalTaskStatus {
    param([Parameter(Mandatory)][string]$TaskName)
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $t) { return [pscustomobject]@{ Exists = $false; State = 'Not installed'; LastRunTime = $null; LastResult = ''; NextRunTime = $null; RunAs = '' } }
    $i = $t | Get-ScheduledTaskInfo
    return [pscustomobject]@{ Exists = $true; State = "$($t.State)"; LastRunTime = $i.LastRunTime; LastResult = (Format-QmTaskResult $i.LastTaskResult); NextRunTime = $i.NextRunTime; RunAs = "$($t.Principal.UserId)" }
}

# --- MPS fleet-list import (xlsx/csv) ---

function ConvertTo-QmMpsHeaderKey {
    param([string]$Header)
    if ($null -eq $Header) { return '' }
    $s = $Header.Trim().ToLowerInvariant()
    $s = $s -replace '[_\-]+', ' '
    $s = $s -replace '[^a-z0-9 ]', ''
    $s = $s -replace '\s+', ' '
    $s = $s.Trim()
    $s = $s -replace '\s+ipv4$', ''
    $s = $s -replace '\s+v4$', ''
    return $s.Trim()
}

function Get-QmMpsBuiltinFieldAliases {
    # Fresh table each call so callers cannot mutate the built-in alias lists.
    return @{
        CustomerCode = @(
            'customer code', 'customercode', 'cust code', 'account code', 'customer id',
            'account id', 'cust id', 'customer no', 'customer number', 'account number'
        )
        Customer = @(
            'customer description', 'customer', 'customer name', 'customer desc',
            'account', 'account name', 'customername', 'company', 'company name',
            'client', 'client name', 'site customer'
        )
        Brand = @('brand', 'manufacturer', 'make', 'vendor', 'mfr', 'mfg')
        Model = @('model', 'model name', 'modelname', 'product', 'product name', 'productname')
        Serial = @(
            'serialnumber', 'serial number', 'serial', 'serial no', 'serialno',
            'serial num', 'serialnum', 's n', 'sn'
        )
        AssetNumber = @(
            'assetnumber', 'asset number', 'asset', 'asset no', 'assetno',
            'equipment number', 'equipment no', 'equip no', 'equipmentnumber', 'equip number'
        )
        Ip = @(
            'ip address', 'ipaddress', 'ip', 'ip addr', 'ipv4', 'host ip',
            'printer ip', 'ipaddressv4', 'tcp ip address', 'tcpip address',
            'network address', 'networkaddress', 'device ip', 'deviceip',
            'host address', 'hostaddress', 'i p address', 'i p',
            'printer address', 'printeraddress', 'lan ip', 'lanip',
            'device address', 'deviceaddress', 'printer ip address',
            'ip address v4', 'network ip', 'networkip'
        )
        Contact = @('contact', 'contact name', 'contactname')
        SystemName = @(
            'sytem name', 'system name', 'systemname', 'hostname', 'host name',
            'sysname', 'device name', 'devicename', 'dns name', 'computer name', 'host'
        )
        Office = @('office', 'location', 'site', 'branch', 'office name')
        Department = @('department', 'dept', 'department name')
        LastUpdate = @(
            'last update', 'last updated', 'lastupdated', 'last seen', 'lastseen',
            'updated', 'date updated', 'last meter date'
        )
        DaysStale = @('days stale', 'daysstale', 'stale days', 'days since update', 'days since last update')
        Total = @('total count', 'totalcount', 'total pages', 'totalpages', 'total', 'lifetime', 'lifetime total')
        Mono = @('mono count', 'monocount', 'mono pages', 'monopages', 'mono', 'bw', 'b w', 'black', 'black white')
        Color = @('color count', 'colorcount', 'color pages', 'colorpages', 'color', 'colour', 'colour count')
        ConnectionType = @(
            'connection', 'connection type', 'connectivity', 'interface', 'port', 'port type', 'connected via'
        )
        ConnectionStatus = @('connection status', 'status', 'device status', 'state')
    }
}

function Get-QmMpsImportMappingNotes {
    return 'Header aliases for Import list (MPS). Aliases listed under a field are added to QuMeter''s built-in aliases for that field; they do not replace the built-ins, so removing a default name cannot turn off USB or IP detection. Matching ignores case and extra spaces. Unknown field names are ignored. Example: add "Printer Network Id" under Ip. Save this file, then re-import the fleet report.'
}

function Get-DefaultMpsImportMapping {
    $src = Get-QmMpsBuiltinFieldAliases
    $fields = @{}
    foreach ($field in @($src.Keys)) {
        $fields[$field] = @(ConvertTo-QmMpsAliasList $src[$field])
    }
    return @{
        notes  = (Get-QmMpsImportMappingNotes)
        fields = $fields
    }
}

function Get-QmMpsImportMappingPath {
    param([string]$DataDir)
    if ([string]::IsNullOrWhiteSpace($DataDir)) { $DataDir = Get-QmDataDir }
    return (Join-Path $DataDir 'mps-import.mapping.json')
}

function Get-QmMpsImportMappingWarning {
    return [string]$script:QmMpsImportMappingWarning
}

function ConvertTo-QmMpsAliasList {
    param($Value)
    $list = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) {
        $t = $Value.Trim()
        if ($t) { $list.Add($t) }
        return @($list.ToArray())
    }
    foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        if ($item -is [string]) {
            $t = $item.Trim()
            if ($t) { $list.Add($t) }
            continue
        }
        if (($item -is [System.Collections.IEnumerable]) -and -not ($item -is [string])) {
            foreach ($inner in @($item)) {
                if ($null -eq $inner) { continue }
                $t = "$inner".Trim()
                if ($t) { $list.Add($t) }
            }
            continue
        }
        $t = "$item".Trim()
        if ($t) { $list.Add($t) }
    }
    return @($list.ToArray())
}

function ConvertTo-QmJsonString {
    param([string]$Value)
    if ($null -eq $Value) { $Value = '' }
    $s = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
    return '"' + $s + '"'
}

function Save-MpsImportMapping {
    param([hashtable]$Mapping, [string]$Path)
    if (-not $Mapping) { $Mapping = Get-DefaultMpsImportMapping }
    $known = @((Get-QmMpsBuiltinFieldAliases).Keys | Sort-Object)
    $srcFields = $Mapping['fields']
    $fieldLines = New-Object System.Collections.Generic.List[string]
    foreach ($field in $known) {
        $raw = $null
        if ($srcFields -and ($srcFields.ContainsKey($field))) { $raw = $srcFields[$field] }
        $aliases = @(ConvertTo-QmMpsAliasList $raw)
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($alias in $aliases) { [void]$parts.Add((ConvertTo-QmJsonString $alias)) }
        [void]$fieldLines.Add(('    ' + (ConvertTo-QmJsonString $field) + ': [' + ($parts -join ', ') + ']'))
    }
    $notes = ''
    if ($Mapping.ContainsKey('notes')) { $notes = [string]$Mapping['notes'] }
    $json = "{`r`n  `"notes`": $(ConvertTo-QmJsonString $notes),`r`n  `"fields`": {`r`n" + ($fieldLines -join ",`r`n") + "`r`n  }`r`n}`r`n"
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $utf8 = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($Path, $json, $utf8)
}

function Ensure-MpsImportMappingFile {
    param([string]$Path)
    if (-not $Path) { return $null }
    if (Test-Path -LiteralPath $Path) { return $Path }
    Save-MpsImportMapping -Mapping (Get-DefaultMpsImportMapping) -Path $Path
    return $Path
}

function Read-MpsImportMapping {
    param([string]$Path)
    $script:QmMpsImportMappingWarning = $null
    $fallback = Get-DefaultMpsImportMapping
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $fallback }
    $warn = "Import mapping file could not be used and was ignored: $Path"
    try {
        $text = [System.IO.File]::ReadAllText($Path)
        if ([string]::IsNullOrWhiteSpace($text)) {
            $script:QmMpsImportMappingWarning = $warn
            return $fallback
        }
        $raw = $text | ConvertFrom-Json
    } catch {
        $script:QmMpsImportMappingWarning = $warn
        return $fallback
    }
    if ($null -eq $raw -or $raw -isnot [System.Management.Automation.PSCustomObject]) {
        $script:QmMpsImportMappingWarning = $warn
        return $fallback
    }
    $propNames = @($raw.PSObject.Properties | ForEach-Object { [string]$_.Name })
    if ($propNames.Count -eq 0) {
        $script:QmMpsImportMappingWarning = $warn
        return $fallback
    }
    $map = @{
        notes  = [string]$fallback.notes
        fields = @{}
    }
    foreach ($field in @($fallback.fields.Keys)) {
        $map.fields[$field] = @(ConvertTo-QmMpsAliasList $fallback.fields[$field])
    }
    if ($propNames -contains 'notes') { $map.notes = [string]$raw.notes }
    if ($propNames -contains 'fields' -and $null -ne $raw.fields -and $raw.fields -is [System.Management.Automation.PSCustomObject]) {
        foreach ($prop in @($raw.fields.PSObject.Properties)) {
            if (-not $fallback.fields.ContainsKey([string]$prop.Name)) { continue }
            $map.fields[$prop.Name] = @(ConvertTo-QmMpsAliasList $prop.Value)
        }
    } elseif ($propNames -contains 'fields' -and $null -ne $raw.fields) {
        $script:QmMpsImportMappingWarning = $warn
        return $fallback
    }
    return $map
}

function Get-QmMpsFieldMap {
    param([hashtable]$Mapping)
    $builtin = Get-QmMpsBuiltinFieldAliases
    $map = @{}
    foreach ($field in $builtin.Keys) {
        foreach ($alias in $builtin[$field]) { $map[$alias] = $field }
    }
    if (-not $Mapping -or -not $Mapping['fields']) { return $map }
    $custom = $Mapping['fields']
    foreach ($field in @($custom.Keys)) {
        if (-not $builtin.ContainsKey([string]$field)) { continue }
        $canon = $null
        foreach ($builtAlias in @($builtin[$field])) {
            if ($map.ContainsKey($builtAlias)) { $canon = $map[$builtAlias]; break }
        }
        if (-not $canon) { $canon = [string]$field }
        foreach ($alias in @(ConvertTo-QmMpsAliasList $custom[$field])) {
            $key = ConvertTo-QmMpsHeaderKey ([string]$alias)
            if ($key -and -not $map.ContainsKey($key)) { $map[$key] = $canon }
        }
    }
    return $map
}

function Resolve-QmMpsImportFieldMap {
    param([hashtable]$FieldMap, [hashtable]$Mapping, [string]$MappingPath)
    if ($FieldMap) { return $FieldMap }
    if ($MappingPath -and -not $Mapping) {
        $Mapping = Read-MpsImportMapping -Path $MappingPath
        return (Get-QmMpsFieldMap -Mapping $Mapping)
    }
    if ($Mapping) { return (Get-QmMpsFieldMap -Mapping $Mapping) }
    return (Get-QmMpsFieldMap)
}

function ConvertTo-QmMpsColumnIndex {
    param(
        [string[]]$Headers,
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    $map = Resolve-QmMpsImportFieldMap -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    $index = @{}
    for ($i = 0; $i -lt $Headers.Count; $i++) {
        $key = ConvertTo-QmMpsHeaderKey $Headers[$i]
        if (-not $key) { continue }
        if ($map.ContainsKey($key) -and -not $index.ContainsKey($map[$key])) {
            $index[$map[$key]] = $i
        }
    }
    return $index
}

function Test-QmMpsHeaderRow {
    param($ColumnIndex)
    if (-not $ColumnIndex) { return $false }
    if ($ColumnIndex.ContainsKey('Ip')) { return $true }
    $hasCustomer = $ColumnIndex.ContainsKey('Customer') -or $ColumnIndex.ContainsKey('CustomerCode')
    $hasDevice = $ColumnIndex.ContainsKey('Serial') -or $ColumnIndex.ContainsKey('Model')
    return [bool]($hasCustomer -and $hasDevice)
}

function Find-QmMpsHeaderRow {
    param(
        [object[]]$Rows,
        [int]$MaxScan = 80,
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    $resolved = Resolve-QmMpsImportFieldMap -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    $limit = [math]::Min($Rows.Count, $MaxScan)
    $best = $null
    $bestScore = -1
    for ($i = 0; $i -lt $limit; $i++) {
        $headers = @($Rows[$i] | ForEach-Object { "$_" })
        $idx = ConvertTo-QmMpsColumnIndex -Headers $headers -FieldMap $resolved
        if (-not (Test-QmMpsHeaderRow $idx)) { continue }
        $score = $idx.Keys.Count
        if ($idx.ContainsKey('Ip')) { $score += 10 }
        if ($score -gt $bestScore) {
            $bestScore = $score
            $best = [pscustomobject]@{ Index = $i; Headers = $headers; Columns = $idx }
        }
    }
    return $best
}

function Test-QmIpv4Address {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $t = $Value.Trim()
    if ($t -match '^(.+):(\d+)$') { $t = $Matches[1] }
    if ($t -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $false }
    foreach ($p in $t.Split('.')) {
        $n = 0
        if (-not [int]::TryParse($p, [ref]$n)) { return $false }
        if ($n -lt 0 -or $n -gt 255) { return $false }
    }
    return $true
}

function Test-QmMpsUsbMarker {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $t = $Value.Trim()
    return [bool]($t -match '(?i)\bUSB\b' -or $t -match '(?i)^USB\d*$')
}

function Test-QmMpsUsbNotConnected {
    param([string]$IpRaw)
    return (Test-QmMpsUsbMarker $IpRaw)
}

function Test-QmMpsUsbConnectedStatus {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return [bool]($Value.Trim() -match '(?i)\b(connected|online|ready|active|ok)\b')
}

function Get-QmMpsNoIpStatus { return 'No IP' }
function Get-QmMpsUsbStatus { return 'USB' }

function New-QmMpsRowId {
    return ([guid]::NewGuid().ToString('N'))
}

function Get-QmMpsRowKey {
    param($Row)
    if ($null -eq $Row) { return '' }
    if ($Row.PSObject.Properties.Name -contains 'RowId' -and -not [string]::IsNullOrWhiteSpace([string]$Row.RowId)) {
        return [string]$Row.RowId
    }
    $parts = @(
        [string]$Row.Customer
        [string]$Row.Serial
        [string]$Row.AssetNumber
        [string]$Row.Ip
        [string]$Row.IpRaw
        [string]$Row.Model
        [string]$Row.SystemName
    )
    return ($parts -join '|').ToLowerInvariant()
}

function Set-QmMpsRowUsbFlags {
    param($Row)
    if ($null -eq $Row) { return $null }
    $ipRaw = ''
    if ($Row.PSObject.Properties.Name -contains 'IpRaw') { $ipRaw = [string]$Row.IpRaw }
    $connType = ''
    if ($Row.PSObject.Properties.Name -contains 'ConnectionType') { $connType = [string]$Row.ConnectionType }
    $connStatus = ''
    if ($Row.PSObject.Properties.Name -contains 'ConnectionStatus') { $connStatus = [string]$Row.ConnectionStatus }
    $isUsb = (Test-QmMpsUsbMarker $ipRaw) -or (Test-QmMpsUsbMarker $connType)
    $usbConnected = $false
    if ($isUsb) { $usbConnected = Test-QmMpsUsbConnectedStatus $connStatus }
    $hasIp = $false
    if ($Row.PSObject.Properties.Name -contains 'HasIp') { $hasIp = [bool]$Row.HasIp }
    elseif ($Row.PSObject.Properties.Name -contains 'Ip') {
        $hasIp = -not [string]::IsNullOrWhiteSpace((ConvertTo-QmIpv4Address ([string]$Row.Ip)))
    }
    $classification = ''
    if ($isUsb -and -not $usbConnected) { $classification = 'usb' }
    elseif (-not $hasIp -and -not $isUsb) { $classification = 'noip' }
    $Row | Add-Member -NotePropertyName IsUsb -NotePropertyValue $isUsb -Force
    $Row | Add-Member -NotePropertyName UsbConnected -NotePropertyValue $usbConnected -Force
    $Row | Add-Member -NotePropertyName Classification -NotePropertyValue $classification -Force
    return $Row
}

function Get-QmMpsRowClassification {
    param($Row)
    if ($null -eq $Row) { return '' }
    if ($Row.PSObject.Properties.Name -contains 'Status') {
        $kind = Get-QmImportHighlightKind $Row
        if ($kind) { return $kind }
        if ($Row.PSObject.Properties.Name -contains 'Classification' -and [string]$Row.Classification) {
            return [string]$Row.Classification
        }
        return ''
    }
    if ($Row.PSObject.Properties.Name -contains 'IsUsb' -and $Row.PSObject.Properties.Name -contains 'Classification') {
        return [string]$Row.Classification
    }
    $fresh = Set-QmMpsRowUsbFlags $Row
    return [string]$fresh.Classification
}

function Get-QmMpsAttentionRank {
    param($Row)
    switch (Get-QmMpsRowClassification $Row) {
        'usb'  { return 0 }
        'noip' { return 1 }
        default { return 2 }
    }
}

function Sort-QmMpsRowsByAttention {
    param($Rows)
    $list = ConvertTo-QmObjectList $Rows
    if ($list.Count -le 1) {
        $only = New-Object System.Collections.Generic.List[object]
        foreach ($item in $list) { $only.Add($item) }
        return ,$only
    }
    $indexed = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $list.Count; $i++) {
        $indexed.Add([pscustomobject]@{
            Index = $i
            Rank  = (Get-QmMpsAttentionRank $list[$i])
            Row   = $list[$i]
        })
    }
    $sorted = New-Object System.Collections.Generic.List[object]
    foreach ($item in ($indexed | Sort-Object Rank, Index)) {
        $sorted.Add($item.Row)
    }
    return ,$sorted
}

function Get-QmMpsAttentionCounts {
    param($Rows)
    $list = ConvertTo-QmObjectList $Rows
    $noIp = 0
    $usbSetup = 0
    $usbNotConnected = 0
    foreach ($r in $list) {
        $flags = Set-QmMpsRowUsbFlags $r
        if ($flags.IsUsb) {
            $usbSetup++
            if (-not $flags.UsbConnected) { $usbNotConnected++ }
        }
        $cls = [string]$flags.Classification
        if ($cls -eq 'noip') { $noIp++ }
    }
    return [pscustomobject]@{
        Total            = $list.Count
        NoIp             = $noIp
        UsbSetup         = $usbSetup
        UsbNotConnected  = $usbNotConnected
    }
}

function Get-QmMpsSummaryStripText {
    param($Rows)
    $c = Get-QmMpsAttentionCounts $Rows
    return ("Imported: {0} items | No IP: {1} | USB setup: {2} ({3} not connected)" -f $c.Total, $c.NoIp, $c.UsbSetup, $c.UsbNotConnected)
}

function Get-QmMpsLegendText {
    return [pscustomobject]@{
        NoIp = 'No IP address'
        Usb  = 'USB printer not connected'
    }
}

function Test-QmMpsImportRowUsb {
    param($Row)
    if ($null -eq $Row) { return $false }
    $flags = Set-QmMpsRowUsbFlags $Row
    return [bool]$flags.IsUsb
}

function Test-QmMpsImportRowUsbAttention {
    param($Row)
    if ($null -eq $Row) { return $false }
    return ((Get-QmMpsRowClassification $Row) -eq 'usb')
}

function Test-QmEditedIpValid {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) {
        return [pscustomobject]@{ Ok = $true; Normalized = ''; Kind = 'empty'; Message = '' }
    }
    $t = $Value.Trim()
    if (Test-QmMpsUsbMarker $t) {
        return [pscustomobject]@{ Ok = $true; Normalized = $t; Kind = 'usb'; Message = '' }
    }
    if (Test-QmIpv4Address $t) {
        $ip = ConvertTo-QmIpv4Address $t
        return [pscustomobject]@{ Ok = $true; Normalized = $ip; Kind = 'ip'; Message = '' }
    }
    return [pscustomobject]@{
        Ok = $false
        Normalized = $t
        Kind = 'invalid'
        Message = 'IP must be blank, a valid IPv4 address, or a USB marker (for example USB).'
    }
}

function Update-QmMpsImportRow {
    param(
        $Import,
        [string]$RowKey,
        [hashtable]$Fields
    )
    if (-not $Import -or -not $Import.Rows) { return $null }
    $rows = New-Object System.Collections.Generic.List[object]
    $updated = $null
    foreach ($r in (ConvertTo-QmObjectList $Import.Rows)) {
        $key = Get-QmMpsRowKey $r
        if ($key -ne $RowKey) {
            $rows.Add($r)
            continue
        }
        $copy = [pscustomobject]@{
            RowId             = $(if ($r.PSObject.Properties.Name -contains 'RowId' -and $r.RowId) { [string]$r.RowId } else { New-QmMpsRowId })
            Customer          = [string]$r.Customer
            CustomerCode      = [string]$r.CustomerCode
            Brand             = [string]$r.Brand
            Model             = [string]$r.Model
            Serial            = [string]$r.Serial
            AssetNumber       = [string]$r.AssetNumber
            Ip                = [string]$r.Ip
            IpRaw             = [string]$r.IpRaw
            HasIp             = [bool]$r.HasIp
            Contact           = [string]$r.Contact
            SystemName        = [string]$r.SystemName
            Office            = [string]$r.Office
            Department        = [string]$r.Department
            LastUpdate        = [string]$r.LastUpdate
            DaysStale         = [string]$r.DaysStale
            Total             = [string]$r.Total
            Mono              = [string]$r.Mono
            Color             = [string]$r.Color
            ConnectionType    = $(if ($r.PSObject.Properties.Name -contains 'ConnectionType') { [string]$r.ConnectionType } else { '' })
            ConnectionStatus  = $(if ($r.PSObject.Properties.Name -contains 'ConnectionStatus') { [string]$r.ConnectionStatus } else { '' })
        }
        if ($Fields.ContainsKey('Ip')) {
            $check = Test-QmEditedIpValid ([string]$Fields['Ip'])
            if (-not $check.Ok) { return [pscustomobject]@{ Ok = $false; Import = $Import; Row = $null; Message = $check.Message } }
            if ($check.Kind -eq 'empty') {
                $copy.Ip = ''
                $copy.IpRaw = ''
                $copy.HasIp = $false
            } elseif ($check.Kind -eq 'usb') {
                $copy.Ip = ''
                $copy.IpRaw = $check.Normalized
                $copy.HasIp = $false
                if (-not $copy.ConnectionType) { $copy.ConnectionType = 'USB' }
            } else {
                $copy.Ip = $check.Normalized
                $copy.IpRaw = $check.Normalized
                $copy.HasIp = $true
            }
        }
        foreach ($name in @('Customer','Brand','Model','Serial','AssetNumber','SystemName','ConnectionType','ConnectionStatus')) {
            if ($Fields.ContainsKey($name)) { $copy.$name = ([string]$Fields[$name]).Trim() }
        }
        if ([string]::IsNullOrWhiteSpace($copy.Customer)) { $copy.Customer = 'Unnamed customer' }
        [void](Set-QmMpsRowUsbFlags $copy)
        $updated = $copy
        $rows.Add($copy)
    }
    if (-not $updated) {
        return [pscustomobject]@{ Ok = $false; Import = $Import; Row = $null; Message = 'That entry was not found in the imported list.' }
    }
    $sorted = Sort-QmMpsRowsByAttention $rows
    $withIp = 0; $usb = 0; $noIp = 0
    foreach ($r in $sorted) {
        if ($r.HasIp) { $withIp++ }
        elseif ($r.IsUsb) { $usb++ }
        else { $noIp++ }
    }
    $rowArr = $sorted.ToArray()
    $newImport = [pscustomobject]@{
        SourceName       = [string]$Import.SourceName
        SheetName        = [string]$Import.SheetName
        SelectedCustomer = $(if ($Import.PSObject.Properties.Name -contains 'SelectedCustomer') { [string]$Import.SelectedCustomer } else { '' })
        Rows             = $rowArr
        Customers        = @(Get-QmMpsCustomerNames $rowArr)
        SkippedBlank     = [int]$Import.SkippedBlank
        WithIpCount      = $withIp
        UsbCount         = $usb
        NoIpCount        = $noIp
        TotalRows        = $rowArr.Length
        HeaderIndex      = $(if ($Import.PSObject.Properties.Name -contains 'HeaderIndex') { $Import.HeaderIndex } else { 0 })
        Headers          = $(if ($Import.PSObject.Properties.Name -contains 'Headers') { @($Import.Headers) } else { @() })
    }
    return [pscustomobject]@{ Ok = $true; Import = $newImport; Row = $updated; Message = '' }
}

function ConvertTo-QmIpv4Address {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $candidates = New-Object System.Collections.Generic.List[string]
    $t = $Value.Trim()
    $candidates.Add($t)
    if ($t -match '^(.+):(\d+)$') { $candidates.Add($Matches[1].Trim()) }
    foreach ($m in [regex]::Matches($t, '(?<!\d)(\d{1,3}(?:\.\d{1,3}){3})(?!\d)')) {
        $candidates.Add($m.Groups[1].Value)
    }
    foreach ($c in $candidates) {
        if (-not (Test-QmIpv4Address $c)) { continue }
        $x = $c.Trim()
        if ($x -match '^(.+):(\d+)$') { $x = $Matches[1].Trim() }
        $parts = $x.Split('.') | ForEach-Object { [int]$_ }
        return ($parts -join '.')
    }
    return ''
}

function ConvertFrom-QmExcelDayNumber {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $t = $Value.Trim()
    if ($t -notmatch '^\d+(\.\d+)?$') { return $t }
    $n = 0.0
    if (-not [double]::TryParse($t, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $t }
    if ($n -lt 20000 -or $n -gt 80000) { return $t }
    try {
        return ([DateTime]::FromOADate($n)).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    } catch { return $t }
}

function Get-QmMpsCell {
    param($Row, $Columns, [string]$Field)
    if (-not $Columns -or -not $Columns.ContainsKey($Field)) { return '' }
    $i = [int]$Columns[$Field]
    if ($i -lt 0 -or $i -ge $Row.Count) { return '' }
    return ([string]$Row[$i]).Trim()
}

function New-QmMpsImportRow {
    param($Row, $Columns)
    $ipRaw = Get-QmMpsCell $Row $Columns 'Ip'
    $ip = ConvertTo-QmIpv4Address $ipRaw
    $customer = Get-QmMpsCell $Row $Columns 'Customer'
    $code = Get-QmMpsCell $Row $Columns 'CustomerCode'
    if ([string]::IsNullOrWhiteSpace($customer)) { $customer = $code }
    if ([string]::IsNullOrWhiteSpace($customer)) { $customer = 'Unnamed customer' }
    $last = Get-QmMpsCell $Row $Columns 'LastUpdate'
    if ($last) { $last = ConvertFrom-QmExcelDayNumber $last }
    $obj = [pscustomobject]@{
        RowId             = New-QmMpsRowId
        Customer          = $customer
        CustomerCode      = $code
        Brand             = Get-QmMpsCell $Row $Columns 'Brand'
        Model             = Get-QmMpsCell $Row $Columns 'Model'
        Serial            = Get-QmMpsCell $Row $Columns 'Serial'
        AssetNumber       = Get-QmMpsCell $Row $Columns 'AssetNumber'
        Ip                = $ip
        IpRaw             = $ipRaw
        HasIp             = -not [string]::IsNullOrWhiteSpace($ip)
        Contact           = Get-QmMpsCell $Row $Columns 'Contact'
        SystemName        = Get-QmMpsCell $Row $Columns 'SystemName'
        Office            = Get-QmMpsCell $Row $Columns 'Office'
        Department        = Get-QmMpsCell $Row $Columns 'Department'
        LastUpdate        = $last
        DaysStale         = Get-QmMpsCell $Row $Columns 'DaysStale'
        Total             = Get-QmMpsCell $Row $Columns 'Total'
        Mono              = Get-QmMpsCell $Row $Columns 'Mono'
        Color             = Get-QmMpsCell $Row $Columns 'Color'
        ConnectionType    = Get-QmMpsCell $Row $Columns 'ConnectionType'
        ConnectionStatus  = Get-QmMpsCell $Row $Columns 'ConnectionStatus'
    }
    return (Set-QmMpsRowUsbFlags $obj)
}

function Test-QmMpsRowEmpty {
    param($Row)
    foreach ($v in @($Row)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$v)) { return $false }
    }
    return $true
}

function ConvertTo-QmMpsImportRows {
    param(
        [object[]]$TableRows,
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    $found = Find-QmMpsHeaderRow -Rows $TableRows -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    if (-not $found) {
        throw 'This file does not look like an MPS list. A header row with an IP column (or customer plus model/serial) was not found.'
    }
    if (-not $found.Columns.ContainsKey('Ip')) {
        throw 'This file has no IP address column, so QuMeter cannot build a scan list from it.'
    }
    $rows = New-Object System.Collections.Generic.List[object]
    $skippedBlank = 0
    $dataStart = [int]$found.Index + 1
    for ($i = $dataStart; $i -lt $TableRows.Count; $i++) {
        $line = @($TableRows[$i])
        if (Test-QmMpsRowEmpty $line) { $skippedBlank++; continue }
        $row = New-QmMpsImportRow $line $found.Columns
        $hasAny = $row.HasIp -or $row.Serial -or $row.Model -or ($row.Customer -and $row.Customer -ne 'Unnamed customer') -or $row.CustomerCode -or $row.AssetNumber -or $row.IsUsb
        if (-not $hasAny) { $skippedBlank++; continue }
        $rows.Add($row)
    }
    $withIp = 0; $usb = 0; $noIp = 0
    foreach ($r in $rows) {
        if ($r.HasIp) { $withIp++ }
        elseif ($r.IsUsb) { $usb++ }
        else { $noIp++ }
    }
    return [pscustomobject]@{
        Rows          = $rows.ToArray()
        HeaderIndex   = [int]$found.Index
        Headers       = @($found.Headers)
        SkippedBlank  = $skippedBlank
        WithIpCount   = $withIp
        NoIpCount     = $noIp
        UsbCount      = $usb
    }
}

function ConvertTo-QmObjectList {
    param($Value)
    $list = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Value) { return ,$list }
    if ($Value -is [string] -or $Value -is [System.Collections.IDictionary]) {
        $list.Add($Value)
        return ,$list
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $list.Add($Value)
        return ,$list
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        foreach ($item in $Value) { $list.Add($item) }
        return ,$list
    }
    $list.Add($Value)
    return ,$list
}

function Get-QmMpsIpSearchLabel { return 'IP Search/No Customer' }
function Get-QmMpsAllCustomersLabel { return 'All customers' }

function Test-QmMpsIpSearchMode {
    param([string]$Customer)
    return [string]$Customer -eq (Get-QmMpsIpSearchLabel)
}

function Test-QmMpsAllCustomersMode {
    param([string]$Customer)
    return [string]::IsNullOrWhiteSpace($Customer) -or $Customer -eq (Get-QmMpsAllCustomersLabel)
}

function Test-QmPlaceholderTargetText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    $t = $Text.Trim()
    return [bool]($t -match '^(System\.(String|Object)\[\]|System\.\w+(\[\])+)$')
}

function ConvertTo-QmFlatList {
    param($Value)
    $out = New-Object System.Collections.Generic.List[object]
    function Add-QmFlatItem {
        param($Item)
        if ($null -eq $Item) { return }
        if ($Item -is [string]) {
            if (Test-QmPlaceholderTargetText $Item) { return }
            $out.Add($Item)
            return
        }
        if ($Item -is [System.Management.Automation.PSCustomObject] -or $Item -is [System.Collections.IDictionary]) {
            $out.Add($Item)
            return
        }
        if ($Item.GetType().FullName -eq 'QuMeterSnmp.PrinterReading') {
            $out.Add($Item)
            return
        }
        if ($Item -is [System.Collections.IEnumerable]) {
            foreach ($child in $Item) { Add-QmFlatItem $child }
            return
        }
        $out.Add($Item)
    }
    Add-QmFlatItem $Value
    return ,$out
}

function ConvertTo-QmMultilineText {
    param($Value)
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($item in (ConvertTo-QmFlatList $Value)) {
        $s = [string]$item
        if ([string]::IsNullOrWhiteSpace($s)) { continue }
        if (Test-QmPlaceholderTargetText $s) { continue }
        $lines.Add($s)
    }
    if ($lines.Count -eq 0) { return '' }
    return [string]::Join("`r`n", $lines.ToArray())
}

function Repair-QmTargetText {
    param($Text)
    if ($null -eq $Text) { return '' }
    if ($Text -isnot [string]) { return (ConvertTo-QmMultilineText $Text) }
    if (Test-QmPlaceholderTargetText $Text) { return '' }
    return [string]$Text
}

function Get-QmMpsCustomerFilterItems {
    param($Rows)
    $items = New-Object System.Collections.Generic.List[string]
    [void]$items.Add((Get-QmMpsIpSearchLabel))
    $rowList = ConvertTo-QmObjectList $Rows
    if ($rowList.Count -eq 0) { return ,$items }
    [void]$items.Add((Get-QmMpsAllCustomersLabel))
    foreach ($name in (ConvertTo-QmFlatList (Get-QmMpsCustomerNames $Rows))) {
        $s = [string]$name
        if (-not [string]::IsNullOrWhiteSpace($s)) { [void]$items.Add($s) }
    }
    return ,$items
}

function Get-QmMpsDefaultCustomer {
    param([bool]$HasImport)
    if ($HasImport) { return (Get-QmMpsAllCustomersLabel) }
    return (Get-QmMpsIpSearchLabel)
}

function Test-QmMpsShouldSwitchToIpSearch {
    param([string]$CurrentCustomer, [string]$TargetText, [bool]$HasImport, [bool]$Programmatic = $false, [bool]$OnFocus = $false)
    if ($Programmatic) { return $false }
    if (-not $HasImport) { return $false }
    if (Test-QmMpsIpSearchMode $CurrentCustomer) { return $false }
    if ($OnFocus) { return $true }
    $text = Repair-QmTargetText $TargetText
    return -not [string]::IsNullOrWhiteSpace($text)
}

function Get-QmManualScanTargetText {
    param([string]$TargetText, $Import, [string]$Customer)
    $text = Repair-QmTargetText $TargetText
    if (-not [string]::IsNullOrWhiteSpace($text)) { return [string]$text }
    if (-not $Import -or -not $Import.Rows -or (Test-QmMpsIpSearchMode $Customer)) { return '' }
    return (Get-QmMpsIpText (Get-QmMpsRowsForCustomer -Rows $Import.Rows -Customer $Customer))
}

function Test-QmMpsShouldMergeScan {
    param([string]$Customer, $Import)
    if (-not $Import -or -not $Import.Rows) { return $false }
    return -not (Test-QmMpsIpSearchMode $Customer)
}

function Add-QmReadingsToList {
    param($List, $Items)
    if ($null -eq $List) { throw 'Reading list is missing.' }
    foreach ($r in (ConvertTo-QmFlatList $Items)) {
        if ($null -eq $r) { continue }
        [void]$List.Add($r)
    }
}

function Get-QmMpsCustomerNames {

    param($Rows)
    $names = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($r in (ConvertTo-QmObjectList $Rows)) {
        $name = [string]$r.Customer
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $key = $name.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $names.Add($name)
    }
    return @($names | Sort-Object)
}

function Get-QmMpsRowsForCustomer {
    param($Rows, [string]$Customer)
    $list = ConvertTo-QmObjectList $Rows
    if (Test-QmMpsIpSearchMode $Customer) { return ,(New-Object System.Collections.Generic.List[object]) }
    if (Test-QmMpsAllCustomersMode $Customer) { return ,$list }
    $want = $Customer.Trim()
    $filtered = New-Object System.Collections.Generic.List[object]
    foreach ($r in $list) {
        if ([string]::Equals([string]$r.Customer, $want, [StringComparison]::OrdinalIgnoreCase)) { $filtered.Add($r) }
    }
    return ,$filtered
}

function Get-QmMpsIpList {
    param($Rows)
    $ips = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($r in (ConvertTo-QmObjectList $Rows)) {
        if (-not $r.HasIp) { continue }
        $ip = [string]$r.Ip
        if ($seen.ContainsKey($ip)) { continue }
        $seen[$ip] = $true
        $ips.Add($ip)
    }
    return ,$ips
}

function Get-QmMpsIpText {
    param($Rows)
    return (ConvertTo-QmMultilineText (Get-QmMpsIpList $Rows))
}

function ConvertTo-QmImportedReading {
    param($Row)
    $flags = Set-QmMpsRowUsbFlags $Row
    $r = New-Object QuMeterSnmp.PrinterReading
    $r.Ip = [string]$Row.Ip
    $r.Model = [string]$Row.Model
    $r.Serial = [string]$Row.Serial
    $r.Total = [string]$Row.Total
    $r.Mono = [string]$Row.Mono
    $r.Color = [string]$Row.Color
    $ipRaw = [string]$Row.IpRaw
    $cls = [string]$flags.Classification
    if ($Row.HasIp) {
        $r.Status = 'Imported'
    } elseif ($cls -eq 'usb') {
        $r.Status = (Get-QmMpsUsbStatus)
    } elseif ($flags.IsUsb -and $flags.UsbConnected) {
        $r.Status = 'Imported'
    } else {
        $r.Status = (Get-QmMpsNoIpStatus)
    }
    $r.SysDescr = [string]$Row.SystemName
    if ($cls -eq 'usb') {
        $label = $ipRaw
        if (-not $label -and $flags.ConnectionType) { $label = [string]$Row.ConnectionType }
        if ($label -and $label.Trim() -ine 'USB') {
            $r.ErrorMessage = "USB not connected ($label)"
        } else {
            $r.ErrorMessage = 'USB not connected'
        }
    } elseif (-not $Row.HasIp -and -not ($flags.IsUsb -and $flags.UsbConnected) -and $ipRaw) {
        $r.ErrorMessage = "No usable IP ($ipRaw)"
    } elseif (-not $Row.HasIp -and -not ($flags.IsUsb -and $flags.UsbConnected)) {
        $r.ErrorMessage = 'No IP in the imported list'
    }
    if ($r.PSObject.Properties.Name -contains 'Customer' -or ($r | Get-Member -Name Customer -ErrorAction SilentlyContinue)) {
        $r.Customer = [string]$Row.Customer
        $r.CustomerCode = [string]$Row.CustomerCode
        $r.Brand = [string]$Row.Brand
        $r.AssetNumber = [string]$Row.AssetNumber
        $r.SystemName = [string]$Row.SystemName
        $r.Office = [string]$Row.Office
        $r.Department = [string]$Row.Department
        $r.Contact = [string]$Row.Contact
        $r.LastUpdate = [string]$Row.LastUpdate
        $r.DaysStale = [string]$Row.DaysStale
    }
    $r | Add-Member -NotePropertyName RowId -NotePropertyValue $(if ($Row.PSObject.Properties.Name -contains 'RowId') { [string]$Row.RowId } else { '' }) -Force
    $r | Add-Member -NotePropertyName IpRaw -NotePropertyValue $ipRaw -Force
    $r | Add-Member -NotePropertyName ConnectionType -NotePropertyValue $(if ($Row.PSObject.Properties.Name -contains 'ConnectionType') { [string]$Row.ConnectionType } else { '' }) -Force
    $r | Add-Member -NotePropertyName ConnectionStatus -NotePropertyValue $(if ($Row.PSObject.Properties.Name -contains 'ConnectionStatus') { [string]$Row.ConnectionStatus } else { '' }) -Force
    $r | Add-Member -NotePropertyName IsUsb -NotePropertyValue ([bool]$flags.IsUsb) -Force
    $r | Add-Member -NotePropertyName UsbConnected -NotePropertyValue ([bool]$flags.UsbConnected) -Force
    $r | Add-Member -NotePropertyName Classification -NotePropertyValue $cls -Force
    return $r
}

function Get-QmImportHighlightKind {
    param($Reading)
    if ($null -eq $Reading) { return '' }
    if ($Reading.PSObject.Properties.Name -contains 'Classification' -and [string]$Reading.Classification) {
        return [string]$Reading.Classification
    }
    $status = [string]$Reading.Status
    if ($status -eq (Get-QmMpsUsbStatus)) { return 'usb' }
    if ($status -eq (Get-QmMpsNoIpStatus)) { return 'noip' }
    return ''
}

function Get-QmImportHighlightBackColorArgb {
    param([string]$Kind)
    switch ($Kind) {
        'usb'  { return ,@(255, 205, 210) }
        'noip' { return ,@(255, 249, 196) }
        default { return ,@() }
    }
}

function Get-QmImportHighlightForeColorArgb {
    # Dark text on the soft yellow / soft red highlights for WCAG AA contrast.
    return ,@(33, 37, 41)
}

function Get-QmImportIpDisplayText {
    param($Reading)
    if ($null -eq $Reading) { return '' }
    $kind = Get-QmImportHighlightKind $Reading
    if ($kind -eq 'usb') { return 'USB' }
    if ($Reading.PSObject.Properties.Name -contains 'IsUsb' -and $Reading.IsUsb -and [string]::IsNullOrWhiteSpace([string]$Reading.Ip)) {
        return 'USB'
    }
    if ([string]::IsNullOrWhiteSpace([string]$Reading.Ip)) { return 'no IP' }
    return [string]$Reading.Ip
}

function Copy-QmMpsFieldsToReading {
    param($Reading, $Row, [switch]$PreferExisting)
    if ($null -eq $Reading -or $null -eq $Row) { return $Reading }
    $setIf = {
        param($name, $value, $prefer)
        if ([string]::IsNullOrWhiteSpace([string]$value)) { return }
        $cur = [string]$Reading.$name
        if ($prefer -and -not [string]::IsNullOrWhiteSpace($cur)) { return }
        $Reading.$name = [string]$value
    }
    & $setIf 'Customer' $Row.Customer $false
    & $setIf 'CustomerCode' $Row.CustomerCode $false
    & $setIf 'Brand' $Row.Brand $false
    & $setIf 'AssetNumber' $Row.AssetNumber $false
    & $setIf 'SystemName' $Row.SystemName $false
    & $setIf 'Office' $Row.Office $false
    & $setIf 'Department' $Row.Department $false
    & $setIf 'Contact' $Row.Contact $false
    & $setIf 'LastUpdate' $Row.LastUpdate $false
    & $setIf 'DaysStale' $Row.DaysStale $false
    & $setIf 'Model' $Row.Model $PreferExisting
    & $setIf 'Serial' $Row.Serial $PreferExisting
    if ([string]::IsNullOrWhiteSpace([string]$Reading.SysDescr) -and $Row.SystemName) { $Reading.SysDescr = [string]$Row.SystemName }
    if ($PreferExisting) {
        if ([string]::IsNullOrWhiteSpace([string]$Reading.Total) -and $Row.Total) { $Reading.Total = [string]$Row.Total }
        if ([string]::IsNullOrWhiteSpace([string]$Reading.Mono) -and $Row.Mono) { $Reading.Mono = [string]$Row.Mono }
        if ([string]::IsNullOrWhiteSpace([string]$Reading.Color) -and $Row.Color) { $Reading.Color = [string]$Row.Color }
    }
    return $Reading
}

function Merge-QmImportedReadings {
    param($ScanReadings, $ImportRows)
    $byIp = @{}
    foreach ($row in (ConvertTo-QmObjectList $ImportRows)) {
        if ($row.HasIp -and -not $byIp.ContainsKey([string]$row.Ip)) { $byIp[[string]$row.Ip] = $row }
    }
    $merged = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($r in (ConvertTo-QmObjectList $ScanReadings)) {
        if ($null -eq $r) { continue }
        $ip = [string]$r.Ip
        if ($ip -and $byIp.ContainsKey($ip)) {
            [void](Copy-QmMpsFieldsToReading -Reading $r -Row $byIp[$ip] -PreferExisting)
            $seen[$ip] = $true
        }
        $merged.Add($r)
    }
    foreach ($row in (ConvertTo-QmObjectList $ImportRows)) {
        if ($row.HasIp) {
            $ip = [string]$row.Ip
            if ($seen.ContainsKey($ip)) { continue }
        }
        $merged.Add((ConvertTo-QmImportedReading $row))
    }
    return ,(Sort-QmMpsRowsByAttention $merged)
}

function New-QmMpsImportResult {
    param(
        [object[]]$TableRows,
        [string]$SourceName = '',
        [string]$SheetName = '',
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    $parsed = ConvertTo-QmMpsImportRows -TableRows $TableRows -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    $customers = @(Get-QmMpsCustomerNames $parsed.Rows)
    return [pscustomobject]@{
        SourceName   = $SourceName
        SheetName    = $SheetName
        Rows         = @($parsed.Rows)
        Customers    = $customers
        HeaderIndex  = $parsed.HeaderIndex
        Headers      = @($parsed.Headers)
        SkippedBlank = [int]$parsed.SkippedBlank
        WithIpCount  = [int]$parsed.WithIpCount
        NoIpCount    = [int]$parsed.NoIpCount
        UsbCount     = [int]$parsed.UsbCount
        TotalRows    = @($parsed.Rows).Count
    }
}

function Import-QmMpsListFromCsvText {
    param(
        [Parameter(Mandatory)][string]$Text,
        [string]$SourceName = 'memory.csv',
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    if (-not $FieldMap) { $script:QmMpsImportMappingWarning = $null }
    if (-not $FieldMap) {
        $FieldMap = Resolve-QmMpsImportFieldMap -Mapping $Mapping -MappingPath $MappingPath
    }
    $csv = ConvertFrom-QmCsvText -Text $Text
    return (New-QmMpsImportResult -TableRows $csv.Rows -SourceName $SourceName -FieldMap $FieldMap)
}

function Get-QmMpsSheetHeaderScore {
    param(
        [object[]]$Rows,
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    $found = Find-QmMpsHeaderRow -Rows $Rows -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    if (-not $found) { return -1 }
    $score = @($found.Columns.Keys).Count
    if ($found.Columns.ContainsKey('Ip')) { $score += 10 }
    return $score
}

function Import-QmMpsList {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$SheetName = '',
        [hashtable]$FieldMap,
        [hashtable]$Mapping,
        [string]$MappingPath
    )
    if (-not (Test-Path -LiteralPath $Path)) { throw "File not found: $Path" }
    $ext = [System.IO.Path]::GetExtension($Path)
    if ($ext -and $ext.Equals('.xls', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Excel 97-2003 .xls files are not supported. Save the list as .xlsx or .csv and import that.'
    }
    if (Test-QuOleCompoundFile -Path $Path) {
        throw 'Excel 97-2003 .xls files are not supported. Save the list as .xlsx or .csv and import that.'
    }
    $sourceName = [System.IO.Path]::GetFileName($Path)
    if (-not $FieldMap) { $script:QmMpsImportMappingWarning = $null }
    $FieldMap = Resolve-QmMpsImportFieldMap -FieldMap $FieldMap -Mapping $Mapping -MappingPath $MappingPath
    $isWorkbook = $ext -and (
        $ext.Equals('.xlsx', [StringComparison]::OrdinalIgnoreCase) -or
        $ext.Equals('.xlsm', [StringComparison]::OrdinalIgnoreCase)
    )
    if ($isWorkbook) {
        try {
            $sheets = @(Read-QuXlsxWorkbookSheets -Path $Path)
        } catch {
            throw $_.Exception.Message
        }
        if ($SheetName) {
            $chosen = @($sheets | Where-Object { [string]::Equals([string]$_.Name, $SheetName, [StringComparison]::OrdinalIgnoreCase) })[0]
            if (-not $chosen) {
                $names = @($sheets | ForEach-Object { $_.Name }) -join ', '
                throw "Sheet not found: $SheetName. Available sheets: $names"
            }
            return (New-QmMpsImportResult -TableRows $chosen.Rows -SourceName $sourceName -SheetName ([string]$chosen.Name) -FieldMap $FieldMap)
        }
        $best = $null
        $bestScore = -1
        $tried = New-Object System.Collections.Generic.List[string]
        foreach ($sh in $sheets) {
            $tried.Add([string]$sh.Name)
            $score = Get-QmMpsSheetHeaderScore -Rows @($sh.Rows) -FieldMap $FieldMap
            if ($score -gt $bestScore) {
                $bestScore = $score
                $best = $sh
            }
        }
        if (-not $best -or $bestScore -lt 0) {
            $names = ($tried.ToArray() -join ', ')
            throw "No MPS device list sheet was found. Sheets tried: $names. A sheet needs an IP column (or customer plus model/serial)."
        }
        return (New-QmMpsImportResult -TableRows $best.Rows -SourceName $sourceName -SheetName ([string]$best.Name) -FieldMap $FieldMap)
    }
    try {
        $text = [System.IO.File]::ReadAllText($Path)
    } catch [System.IO.IOException] {
        throw 'Could not read the file (it may be locked by another program). Close it if it is open, then try again.'
    }
    return (Import-QmMpsListFromCsvText -Text $text -SourceName $sourceName -FieldMap $FieldMap)
}

function Get-QmMpsImportPath {
    param([string]$AppDir)
    $root = $AppDir
    if ([string]::IsNullOrWhiteSpace($root)) { $root = Get-QmDataDir }
    return (Join-Path $root 'mps-import.json')
}

function Save-QmMpsImport {
    param($Import, [string]$Path, [string]$SelectedCustomer = '')
    $copy = [ordered]@{
        version          = 1
        sourceName       = [string]$Import.SourceName
        sheetName        = [string]$Import.SheetName
        selectedCustomer = [string]$SelectedCustomer
        skippedBlank     = [int]$Import.SkippedBlank
        withIpCount      = [int]$Import.WithIpCount
        noIpCount        = [int]$Import.NoIpCount
        usbCount         = [int]$Import.UsbCount
        rows             = $( $tmpRows = ConvertTo-QmObjectList $Import.Rows; $tmpRows.ToArray() )
    }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    ($copy | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $Path -Encoding UTF8
}

function Read-QmMpsImport {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $obj = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { return $null }
    if (-not $obj -or -not $obj.rows) { return $null }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in (ConvertTo-QmObjectList $obj.rows)) {
        $ip = ConvertTo-QmIpv4Address ([string]$r.Ip)
        $customer = [string]$r.Customer
        if ([string]::IsNullOrWhiteSpace($customer)) { $customer = [string]$r.CustomerCode }
        if ([string]::IsNullOrWhiteSpace($customer)) { $customer = 'Unnamed customer' }
        $rowId = ''
        if ($r.PSObject.Properties.Name -contains 'RowId') { $rowId = [string]$r.RowId }
        if (-not $rowId) { $rowId = New-QmMpsRowId }
        $ipRaw = [string]$r.IpRaw
        if ([string]::IsNullOrWhiteSpace($ipRaw) -and $ip) { $ipRaw = $ip }
        $connType = ''
        if ($r.PSObject.Properties.Name -contains 'ConnectionType') { $connType = [string]$r.ConnectionType }
        $connStatus = ''
        if ($r.PSObject.Properties.Name -contains 'ConnectionStatus') { $connStatus = [string]$r.ConnectionStatus }
        $built = [pscustomobject]@{
            RowId             = $rowId
            Customer          = $customer
            CustomerCode      = [string]$r.CustomerCode
            Brand             = [string]$r.Brand
            Model             = [string]$r.Model
            Serial            = [string]$r.Serial
            AssetNumber       = [string]$r.AssetNumber
            Ip                = $ip
            IpRaw             = $ipRaw
            HasIp             = [bool](-not [string]::IsNullOrWhiteSpace($ip))
            Contact           = [string]$r.Contact
            SystemName        = [string]$r.SystemName
            Office            = [string]$r.Office
            Department        = [string]$r.Department
            LastUpdate        = [string]$r.LastUpdate
            DaysStale         = [string]$r.DaysStale
            Total             = [string]$r.Total
            Mono              = [string]$r.Mono
            Color             = [string]$r.Color
            ConnectionType    = $connType
            ConnectionStatus  = $connStatus
        }
        [void](Set-QmMpsRowUsbFlags $built)
        $rows.Add($built)
    }
    $withIp = 0; $usb = 0; $noIp = 0
    foreach ($r in $rows) {
        if ($r.HasIp) { $withIp++ }
        elseif ($r.IsUsb) { $usb++ }
        else { $noIp++ }
    }
    $rowArr = $rows.ToArray()
    return [pscustomobject]@{
        SourceName       = [string]$obj.sourceName
        SheetName        = [string]$obj.sheetName
        SelectedCustomer = [string]$obj.selectedCustomer
        Rows             = $rowArr
        Customers        = @(Get-QmMpsCustomerNames $rowArr)
        SkippedBlank     = [int]$obj.skippedBlank
        WithIpCount      = $withIp
        UsbCount         = $usb
        NoIpCount        = $noIp
        TotalRows        = $rowArr.Length
    }
}

function Clear-QmMpsImport {
    param([string]$Path)
    if ($Path -and (Test-Path -LiteralPath $Path)) { Remove-Item -LiteralPath $Path -Force }
}

function Test-QmScannedStatus {
    param([string]$Status)
    return @('OK', 'Error', 'No data', 'Timeout', 'Cancelled') -contains $Status
}

function Test-QmRespondedStatus {
    param([string]$Status)
    return @('OK', 'Error', 'No data') -contains $Status
}

# --- UI / copy helpers (testable without WinForms)
function Get-QmAutomateTabText { return 'Automate (Experimental)' }
function Get-QmAutomateExperimentalBanner { return 'The Automate Tab is Experimental and requires further testing' }
function Get-QmAutomateExperimentalArgb { return @(0xB0, 0x00, 0x20) }
function Get-QmPrimaryButtonArgb { return @(25, 135, 84) }
function Get-QmImportMpsButtonText { return 'Import list (MPS)...' }
function Get-QmEditExportMappingButtonText { return 'Edit Export Mapping...' }
function Get-QmEditImportMappingButtonText { return 'Edit Import Mapping...' }
function Get-QmScanProgressText([int]$Done, [int]$Total) {
    return ('{0} / {1} IPs' -f [math]::Max(0, [int]$Done), [math]::Max(0, [int]$Total))
}
function Test-QmFilterChangeCanRun([bool]$Busy) { return -not [bool]$Busy }
function Save-QmTextAtomic {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $tmp = $Path + ".$PID.tmp"
    $utf8 = New-Object System.Text.UTF8Encoding $true
    [System.IO.File]::WriteAllText($tmp, $Text, $utf8)
    if (Test-Path -LiteralPath $Path) {
        try {
            [System.IO.File]::Replace($tmp, $Path, $null)
        } catch {
            [System.IO.File]::Copy($tmp, $Path, $true)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    } else {
        Move-Item -LiteralPath $tmp -Destination $Path -Force
    }
}
function Get-QmAboutDescription { return 'Reads lifetime meter counts over SNMP for e-automate and MPS imports.' }
function Get-QmRunOnceEmptyCaption { return 'Add printers and save settings to run.' }
function Get-QmTipsAutoCollapseWidth { return 1100 }
function Get-QmManualGridColumnOrder {
    return @('IP','Status','Serial','Model','Total','Mono','Color','Customer','Brand','Asset','System','SysDescr','Error')
}
function Get-QmContrastRatio {
    param([int]$R1, [int]$G1, [int]$B1, [int]$R2, [int]$G2, [int]$B2)
    function Get-Lin([double]$c) {
        $s = $c / 255.0
        if ($s -le 0.04045) { return $s / 12.92 }
        return [math]::Pow((($s + 0.055) / 1.055), 2.4)
    }
    function Get-Lum([int]$r, [int]$g, [int]$b) {
        return (0.2126 * (Get-Lin $r)) + (0.7152 * (Get-Lin $g)) + (0.0722 * (Get-Lin $b))
    }
    $l1 = Get-Lum $R1 $G1 $B1
    $l2 = Get-Lum $R2 $G2 $B2
    if ($l1 -lt $l2) { $tmp = $l1; $l1 = $l2; $l2 = $tmp }
    return [math]::Round((($l1 + 0.05) / ($l2 + 0.05)), 2)
}
function Test-QmRunOnceCanRun {
    param($SavedTargets, [bool]$Running = $false)
    if ($Running) { return $false }
    return (@($SavedTargets | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }).Count -gt 0)
}
function Test-QmExportButtonsShouldEnable {
    param([bool]$Scanning, [int]$Total, [int]$Responded, [int]$OkSerial, [string]$Kind = 'general')
    if ($Scanning) { return $false }
    if ($Total -le 0 -or $Responded -le 0) { return $false }
    if ($Kind -eq 'ea' -or $Kind -eq 'mps') { return ($OkSerial -gt 0) }
    return $true
}
function Get-QmDefaultHideTips {
    param($Saved)
    if ($Saved -and ($Saved.PSObject.Properties.Name -contains 'hideTips')) { return [bool]$Saved.hideTips }
    if ($Saved -and ($Saved.PSObject.Properties.Name -contains 'tipsSeen') -and $Saved.tipsSeen) { return $true }
    return $false
}
function Test-QmTipsShouldCollapse {
    param([int]$Width, [bool]$HidePref, [bool]$PinnedOpen, [int]$Threshold = 1100)
    if ($PinnedOpen) { return $false }
    if ($HidePref) { return $true }
    return ($Width -lt $Threshold)
}

# Update helpers (GitHub Releases check / install). Safe to load in the headless engine; nothing runs on import.
$script:QmUpdatePath = Join-Path $script:QmCoreRoot 'QuMeterUpdate.ps1'
if (Test-Path -LiteralPath $script:QmUpdatePath) { . $script:QmUpdatePath }
