# Tests for QuMeterCore (config round-trip, task XML, status.json) and the headless engine.
#   pwsh -NoProfile -File tests/Test-QuMeterCore.ps1
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent $here
. (Join-Path $root 'QuSnmp.ps1')
. (Join-Path $root 'QuMeterCore.ps1')
$script:failed = 0; $script:passed = 0
function Assert-True($cond, $name) { if ($cond) { $script:passed++; Write-Host "  PASS  $name" } else { $script:failed++; Write-Host "  FAIL  $name" } }
function Assert-Eq($a, $e, $name) { if ("$a" -eq "$e") { $script:passed++; Write-Host "  PASS  $name" } else { $script:failed++; Write-Host "  FAIL  $name  expected=[$e] actual=[$a]" } }
$tmp = Join-Path $here 'tmp-out/core'
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
New-Item -ItemType Directory -Path $tmp -Force | Out-Null


function Get-TestPython {
    foreach ($name in @('python','py','python3')) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -and ($cmd.Source -notmatch 'WindowsApps')) { return $cmd.Source }
    }
    throw 'Python not found (need a real python on PATH, not the Windows Store stub)'
}
function Get-TestPowerShell {
    if ($env:SystemRoot) {
        $sys = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (Test-Path -LiteralPath $sys) { return $sys }
    }
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($pwsh -and $pwsh.Source -and ($pwsh.Source -notmatch 'WindowsApps')) { return $pwsh.Source }
    throw 'Windows PowerShell not found'
}
$script:TestPython = Get-TestPython
$script:TestPwsh = Get-TestPowerShell
Write-Host '=== Config round-trip ==='
$c = Get-QmDefaultConfig
$c.targets = @('10.0.0.10','10.0.1.0/24')
$c.community = 'shopro'; $c.timeoutMs = 2500; $c.retentionDays = 30; $c.eaFormat = 'advanced'
$c.outputFolder = '\\fileserver\meters'; $c.mpsDropFolder = 'D:\MPS\in'
$c.schedule.frequency = 'Monthly'; $c.schedule.dayOfMonth = 'Last'; $c.schedule.time = '05:30'; $c.schedule.runAs = 'SYSTEM'
$c['apiKey'] = 'should-not-be-saved'
$c['deploy'] = [ordered]@{ target = 'PAPERCUT01'; installPath = 'C:\ProgramData\QuMeter' }
$p = Join-Path $tmp 'config.json'
Save-QmConfig -Config $c -Path $p
$raw = Get-Content $p -Raw
Assert-True ($raw -notmatch 'should-not-be-saved') 'API key never written to config.json'
Assert-True ($raw -notmatch '"deploy"') 'deploy block never written to config.json'
$r = Read-QmConfig -Path $p
Assert-Eq (@($r.targets) -join ';') '10.0.0.10;10.0.1.0/24' 'targets round-trip'
Assert-Eq $r.community 'shopro' 'community round-trip'
Assert-Eq $r.timeoutMs 2500 'timeout round-trip'
Assert-Eq $r.retentionDays 30 'retention round-trip'
Assert-Eq $r.eaFormat 'advanced' 'eaFormat round-trip'
Assert-Eq $r.eaRemarks 'Imported by QuMeter' 'eaRemarks default when omitted'
Assert-Eq $r.excludeNoSerial $true 'excludeNoSerial default when omitted'
Assert-True (-not $r.Contains('deploy')) 'deploy key stripped on read of saved config'
$c.excludeNoSerial = $true
Save-QmConfig -Config $c -Path (Join-Path $tmp 'exclude-noserial.json')
Assert-Eq (Read-QmConfig (Join-Path $tmp 'exclude-noserial.json')).excludeNoSerial $true 'excludeNoSerial true round-trip'
$c.excludeNoSerial = $false
Save-QmConfig -Config $c -Path (Join-Path $tmp 'exclude-noserial-off.json')
Assert-Eq (Read-QmConfig (Join-Path $tmp 'exclude-noserial-off.json')).excludeNoSerial $false 'excludeNoSerial false round-trip'
$c.eaRemarks = 'Hello, "shop" meters {serial}'
Save-QmConfig -Config $c -Path (Join-Path $tmp 'remarks.json')
Assert-Eq (Read-QmConfig (Join-Path $tmp 'remarks.json')).eaRemarks 'Hello, "shop" meters {serial}' 'eaRemarks with comma and quotes round-trip'
$cBlank = Get-QmDefaultConfig; $cBlank.targets = @('10.0.0.1'); $cBlank.eaRemarks = ''
Save-QmConfig -Config $cBlank -Path (Join-Path $tmp 'remarks-blank.json')
Assert-Eq (Read-QmConfig (Join-Path $tmp 'remarks-blank.json')).eaRemarks '' 'empty eaRemarks stays blank'
Assert-Eq $r.outputFolder '\\fileserver\meters' 'network share output round-trip'
Assert-Eq $r.schedule.frequency 'Monthly' 'frequency round-trip'
Assert-Eq $r.schedule.dayOfMonth 'Last' 'dayOfMonth round-trip'
$one = Get-QmDefaultConfig; $one.targets = @('10.9.9.9'); Save-QmConfig $one (Join-Path $tmp 'one.json')
Assert-Eq (@((Read-QmConfig (Join-Path $tmp 'one.json')).targets).Count) 1 'single target stays a list'
$partial = Join-Path $tmp 'partial.json'; '{ "community": "x", "schedule": { "time": "07:15" } }' | Set-Content $partial
$pr = Read-QmConfig $partial
Assert-Eq $pr.schedule.frequency 'Daily' 'missing nested keys fall back to defaults'
Assert-Eq $pr.schedule.time '07:15' 'partial nested override kept'
Assert-True (-not $pr.Contains('deploy')) 'missing deploy stays absent (no default deploy block)'
Assert-Eq $pr.eaRemarks 'Imported by QuMeter' 'missing eaRemarks falls back to default'
Assert-Eq $pr.excludeNoSerial $true 'missing excludeNoSerial falls back to true'
Assert-Eq (Test-QmConfig -Config $r -Root $tmp).Count 0 'valid config passes validation'
$bad = Get-QmDefaultConfig; $bad.schedule.time = '25:00'; $bad.schedule.frequency = 'Weekly'; $bad.schedule.dayOfWeek = 'Funday'
$errs = Test-QmConfig -Config $bad -Root $tmp
Assert-True ($errs.Count -ge 3) 'invalid config reports problems (targets, time, weekday)'
$t = ConvertTo-QmTargetList "10.0.0.1`r`n`r`n 10.0.0.2 `n10.0.0.0/30"
Assert-Eq ($t -join ';') '10.0.0.1;10.0.0.2;10.0.0.0/30' 'target text -> list'

# Leftover deploy / secret keys in an older config.json are dropped
$legacyDeploy = Join-Path $tmp 'old-deploy.json'
@'
{ "community": "x", "targets": ["10.0.0.1"], "apiKey": "qm_shouldvanish", "deploy": { "target": "PAPERCUT01", "installPath": "C:\\ProgramData\\QuMeter", "runAfterDeploy": true } }
'@ | Set-Content $legacyDeploy
$ld = Read-QmConfig $legacyDeploy
Assert-True (-not $ld.Contains('deploy')) 'Read-QmConfig drops leftover deploy block'
Assert-True (-not $ld.Contains('apiKey')) 'Read-QmConfig drops leftover apiKey'
Save-QmConfig $ld (Join-Path $tmp 'old-deploy-resaved.json')
$resaved = Get-Content (Join-Path $tmp 'old-deploy-resaved.json') -Raw
Assert-True ($resaved -notmatch '"deploy"' -and $resaved -notmatch 'qm_shouldvanish') 'resaved config has no deploy block or apiKey'

Write-Host '=== Legacy QuMeter Auto import ==='
$leg = Join-Path $tmp 'legacy'; New-Item -ItemType Directory $leg -Force | Out-Null
'{ "community":"old", "targets":["10.1.1.1"], "targetFile":"devices.txt", "outputFolder":"output", "logFolder":"logs" }' | Set-Content (Join-Path $leg 'config.json')
"# comment`n10.1.1.2`n10.1.2.0/30 # office" | Set-Content (Join-Path $leg 'devices.txt')
$li = Import-QmLegacyConfig -LegacyDir $leg
Assert-Eq ($li.targets -join ';') '10.1.1.1;10.1.1.2;10.1.2.0/30' 'legacy targets + devices.txt merged'
Assert-True ([System.IO.Path]::IsPathRooted($li.outputFolder)) 'legacy relative output made absolute'

Write-Host '=== Status JSON ==='
$sample = [ordered]@{
    schema = 1
    run = [ordered]@{ trigger = 'manual'; success = $false; partial = $false; errorStage = 'write'; error = 'No output files could be written.'; startedAt = '2026-11-18 08:00:00'; finishedAt = '2026-11-18 08:00:01'; durationSec = 1 }
    instance = [ordered]@{ computer = 'BOX'; installDir = 'C:\Q'; user = 'shop\svc'; version = '2.1.2' }
    counts = [ordered]@{ hosts = 1; ok = 0; withSerial = 0; timeout = 1; error = 0 }
    writeErrors = @('output is not a folder')
    warnings = @()
    files = [ordered]@{ general = $null; eautomate = $null; mps = $null }
}
$plain = $sample | ConvertTo-Json -Depth 8
$st = Read-QmStatus -Json $plain
Assert-Eq $st.run.errorStage 'write' 'Read-QmStatus reads plain status.json'
$txt = ConvertTo-QmStatusText $st
Assert-True ($txt -match 'FAILED' -and $txt -match 'WRITE ERROR' -and $txt -notmatch 'Authenticity') 'status text summarises failure without signing'
# Leftover signed envelope from older versions: unwrap payload, ignore hmac
$payload = '{"run":{"success":true,"trigger":"schedule"},"counts":{"hosts":1,"ok":1}}'
$legacyEnv = '{"format":"QuMeter-signed-v1","signed":true,"alg":"HMAC-SHA256","hmac":"deadbeef","payload":' + ($payload | ConvertTo-Json) + '}'
$unwrapped = Read-QmStatus -Json $legacyEnv
Assert-Eq $unwrapped.run.success $true 'Read-QmStatus unwraps leftover signed envelope'

Write-Host '=== Task XML ==='
foreach ($case in @(
    @{ f='Daily'; expect='ScheduleByDay' },
    @{ f='Weekly'; expect='ScheduleByWeek' },
    @{ f='Monthly'; expect='ScheduleByMonth' }
)) {
    $s = (Get-QmDefaultConfig).schedule; $s.frequency = $case.f; $s.dayOfWeek = 'Friday'; $s.dayOfMonth = '15'; $s.time = '06:45'
    $x = New-QmTaskXml -Schedule $s -InstallDir 'C:\ProgramData\QuMeter' -RunAs SYSTEM -StartDate ([datetime]'2026-11-14')
    $doc = [xml]$x
    $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable); $ns.AddNamespace('t','http://schemas.microsoft.com/windows/2004/02/mit/task')
    Assert-True ($null -ne $doc.SelectSingleNode("//t:$($case.expect)", $ns)) "$($case.f) trigger element"
    Assert-Eq $doc.SelectSingleNode('//t:StartBoundary',$ns).InnerText '2026-11-14T06:45:00' "$($case.f) start boundary"
    Assert-Eq $doc.SelectSingleNode('//t:Principal/t:UserId',$ns).InnerText 'S-1-5-18' "$($case.f) runs as SYSTEM"
    if ($case.f -eq 'Weekly') { Assert-True ($null -ne $doc.SelectSingleNode('//t:DaysOfWeek/t:Friday',$ns)) 'weekly day Friday' }
    if ($case.f -eq 'Monthly') { Assert-Eq $doc.SelectSingleNode('//t:DaysOfMonth/t:Day',$ns).InnerText '15' 'monthly day 15'; Assert-Eq $doc.SelectNodes('//t:Months/*',$ns).Count 12 'all 12 months' }
    $args1 = $doc.SelectSingleNode('//t:Exec/t:Arguments',$ns).InnerText
    Assert-True ($args1 -match 'QuMeterEngine\.ps1' -and $args1 -match 'config\.json') "$($case.f) runs the engine with config"
}
$xa = [xml](New-QmTaskXml -Schedule (Get-QmDefaultConfig).schedule -InstallDir 'C:\Q' -RunAs Account -UserId 'SHOP\svc&q')
Assert-Eq $xa.Task.Principals.Principal.LogonType 'Password' 'service account uses Password logon (runs logged off)'
Assert-Eq $xa.Task.Principals.Principal.UserId 'SHOP\svc&q' 'account name XML-escaped correctly'
Assert-True (-not ((New-QmTaskXml -Schedule (Get-QmDefaultConfig).schedule -InstallDir 'C:\Q' -RunAs Account -UserId 'a\b') -match 'Password>[^<]*[^d]<')) 'no password in task XML'
Assert-Eq (Get-QmScheduleText @{ frequency='Monthly'; dayOfMonth='Last'; time='06:00' }) 'on the last day of each month at 06:00' 'schedule text'

Write-Host '=== Scripts parse ==='
foreach ($f in @('QuMeterCore.ps1','QuMeterEngine.ps1','QuMeter.ps1','QuMeterUpdate.ps1','QuSnmp.ps1','tests/Test-QuMeterCore.ps1','tests/Test-QuSnmp.ps1','tests/Test-QuMeterUpdate.ps1')) {
    $fp = Join-Path $root $f
    if (Test-Path $fp) {
        $tok = $null; $pe = $null
        [System.Management.Automation.Language.Parser]::ParseFile($fp, [ref]$tok, [ref]$pe) | Out-Null
        Assert-Eq $pe.Count 0 "$f parses"
    }
}

Write-Host '=== Engine end-to-end (simulator) ==='
$port = 11621
$ready = Join-Path $tmp 'ready.txt'
if (Test-Path -LiteralPath $ready) { Remove-Item -LiteralPath $ready -Force }
$sim = Start-Process -FilePath $script:TestPython -ArgumentList @((Join-Path $here 'snmp_sim.py'),'--host','127.0.0.1','--port',"$port",'--profile','default','--ready-file',$ready) -PassThru -RedirectStandardError (Join-Path $tmp 'sim.err')
try {
    $deadline = (Get-Date).AddSeconds(8); while (-not (Test-Path $ready) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 50 }
    $inst = Join-Path $tmp 'inst'; New-Item -ItemType Directory $inst -Force | Out-Null
    foreach ($f in @('QuSnmp.cs','QuSnmp.ps1','QuMeterCore.ps1','QuMeterEngine.ps1','QuMeterUpdate.ps1','e-automate.mapping.json')) { Copy-Item (Join-Path $root $f) $inst }
    $ec = Get-QmDefaultConfig
    $ec.targets = @('127.0.0.1'); $ec.port = $port; $ec.timeoutMs = 800; $ec.retries = 0
    $ec.mpsDropFolder = 'mps'; $ec.retentionDays = 30
    Save-QmConfig $ec (Join-Path $inst 'config.json')
    New-Item -ItemType Directory (Join-Path $inst 'output') -Force | Out-Null
    $old = Join-Path $inst 'output/QuMeter_20200101_000000.csv'; 'old' | Set-Content $old; (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-60)
    $prog = Join-Path $tmp 'progress.txt'
    & $script:TestPwsh -NoProfile -File (Join-Path $inst 'QuMeterEngine.ps1') -ConfigPath (Join-Path $inst 'config.json') -ProgressFile $prog -Trigger manual | Out-Null
    Assert-Eq $LASTEXITCODE 0 'engine exit code 0'
    $outs = @(Get-ChildItem (Join-Path $inst 'output') -Filter 'QuMeter_*.csv' | ForEach-Object Name)
    Assert-True (@($outs | Where-Object { $_ -match '^QuMeter_\d{8}_\d{6}\.csv$' }).Count -eq 1) 'dated general CSV written'
    Assert-True (@($outs | Where-Object { $_ -match '^QuMeter_eautomate_\d{8}_\d{6}\.csv$' }).Count -eq 1) 'dated e-automate CSV written'
    Assert-True (@(Get-ChildItem (Join-Path $inst 'mps') -Filter 'QuMeter_mps_*.csv').Count -eq 1) 'MPS drop CSV written'
    Assert-True (-not (Test-Path $old)) 'retention removed 60-day-old file'
    Assert-True (@(Get-ChildItem (Join-Path $inst 'logs') -Filter 'QuMeter_*.log').Count -eq 1) 'daily log written'
    $eaTxt = Get-Content (Get-ChildItem (Join-Path $inst 'output') -Filter 'QuMeter_eautomate_*.csv')[0].FullName -Raw
    Assert-True ($eaTxt -match 'TESTSN001' -and $eaTxt -match 'Equipment Number,Model,Serial,B\\W,Color,Total Count,Remarks,Reading Date' -and $eaTxt -match 'Imported by QuMeter') 'e-automate CSV content'
    $pt = Get-Content $prog -Raw
    Assert-True ($pt -match 'PROGRESS 1/1' -and $pt -match 'STEP ' -and $pt -match 'DONE 0') 'progress file has PROGRESS/STEP/DONE'
    $stj = Get-Content (Join-Path $inst 'logs/status.json') -Raw
    $se = Read-QmStatus -Json $stj
    Assert-True ($stj -notmatch '"payload"' -and $stj -notmatch '"hmac"') 'status.json is plain JSON (not a signed envelope)'
    Assert-Eq $se.run.success $true 'status success'
    Assert-Eq $se.counts.ok 1 'status ok count'
    Assert-Eq $se.devices[0].serial 'TESTSN001' 'status per-device serial'
    Assert-Eq $se.run.trigger 'manual' 'status trigger is manual'

    # Unreachable printer + unwritable output -> errors in status
    # Use a file path as the output folder so writes fail on Windows and Linux (/proc is Linux-only).
    $badOut = Join-Path $tmp 'not-a-directory'
    'block' | Set-Content -LiteralPath $badOut
    $ec2 = Read-QmConfig (Join-Path $inst 'config.json'); $ec2.targets = @('127.0.0.1'); $ec2.port = 1; $ec2.timeoutMs = 200
    $ec2.outputFolder = $badOut; $ec2.mpsDropFolder = ''
    Save-QmConfig $ec2 (Join-Path $inst 'config.json')
    & $script:TestPwsh -NoProfile -File (Join-Path $inst 'QuMeterEngine.ps1') -ConfigPath (Join-Path $inst 'config.json') | Out-Null
    Assert-Eq $LASTEXITCODE 1 'nothing writable -> exit 1'
    $se3 = Read-QmStatus -Json (Get-Content (Join-Path $inst 'logs/status.json') -Raw)
    Assert-Eq $se3.devices[0].status 'Timeout' 'per-device timeout in status'
    Assert-True (@($se3.writeErrors).Count -ge 2) 'write errors listed in status'
    Assert-Eq $se3.run.errorStage 'write' 'error stage = write'
    $txt = ConvertTo-QmStatusText $se3
    Assert-True ($txt -match 'FAILED' -and $txt -match 'WRITE ERROR' -and $txt -notmatch 'Authenticity') 'status text summarises failure'

    # Config error
    '{ "targets": [], "version": "v9" }' | Set-Content (Join-Path $inst 'config.json')
    & $script:TestPwsh -NoProfile -File (Join-Path $inst 'QuMeterEngine.ps1') -ConfigPath (Join-Path $inst 'config.json') | Out-Null
    Assert-Eq $LASTEXITCODE 1 'config error -> exit 1'
    $se4 = Read-QmStatus -Json (Get-Content (Join-Path $inst 'logs/status.json') -Raw)
    Assert-True ($se4.run.errorStage -eq 'config' -and $se4.run.error -match 'No printers') 'config error in status'
} finally { try { if ($sim -and -not $sim.HasExited) { Stop-Process -Id $sim.Id -Force } } catch {} }

Write-Host '=== MPS list import ==='
# All import cases are built in memory with neutral placeholders. No committed sample files.
$csvMain = @(
    'Customer code,Customer Description,Brand,Model,SerialNumber,AssetNumber,Ip Address,Contact,Sytem name,Office,Department,Last update,Days stale',
    'CODE-A,Customer A,Brand A,Model 1,SERIAL-A1,ASSET-1,192.0.2.10,,host-a,Office 1,,2026-01-15,10',
    'CODE-A,Customer A,Brand A,Model 2,SERIAL-A2,,192.0.2.11,,host-a2,Office 1,,2026-01-16,9',
    'CODE-B,Customer B,Brand B,Model 3,SERIAL-B1,ASSET-2,192.0.2.20,,,Office 1,Dept 1,2026-02-01,5',
    'CODE-B,Customer B,Brand B,Model 3,SERIAL-B2,,,,Office 1,,2026-02-01,5',
    'CODE-C,Customer C,Brand C,Model 4,SERIAL-C1,,192.0.2.30,,host-c,Office 1,Dept 2,15/03/2026,2',
    'CODE-C,Customer C,Brand C,Model 4,SERIAL-C2,,999.1.1.1,,host-bad,Office 1,,2026-03-01,1'
) -join "`n"
$imp = Import-QmMpsListFromCsvText -Text $csvMain
Assert-Eq $imp.TotalRows 6 'in-memory list imports six data rows'
Assert-Eq $imp.WithIpCount 4 'four rows have a usable IPv4 address'
Assert-Eq $imp.NoIpCount 2 'blank and invalid IPs are kept as no-IP rows'
Assert-Eq (@($imp.Customers) -join '|') 'Customer A|Customer B|Customer C' 'customer names are unique and sorted'
Assert-Eq $imp.Rows[0].SystemName 'host-a' 'Sytem name typo header maps to SystemName'
Assert-Eq $imp.Rows[0].Customer 'Customer A' 'Customer Description maps to Customer'
Assert-Eq $imp.Rows[0].CustomerCode 'CODE-A' 'Customer code is stored'
Assert-Eq $imp.Rows[0].Brand 'Brand A' 'Brand is stored'
Assert-Eq $imp.Rows[0].Serial 'SERIAL-A1' 'SerialNumber maps to Serial'
Assert-Eq $imp.Rows[0].AssetNumber 'ASSET-1' 'AssetNumber is stored'
Assert-Eq $imp.Rows[0].Ip '192.0.2.10' 'Ip Address maps to Ip'
Assert-Eq $imp.Rows[3].HasIp $false 'row with a blank IP is kept and flagged'
Assert-Eq $imp.Rows[3].Serial 'SERIAL-B2' 'no-IP row still keeps serial'
Assert-Eq $imp.Rows[5].HasIp $false 'invalid IPv4 is treated as no IP'
Assert-Eq $imp.Rows[5].IpRaw '999.1.1.1' 'invalid IP raw value is preserved'

$groupA = Get-QmMpsRowsForCustomer -Rows $imp.Rows -Customer 'Customer A'
Assert-Eq $groupA.Count 2 'customer filter returns that customer only'
Assert-Eq ((Get-QmMpsIpList $groupA) -join ',') '192.0.2.10,192.0.2.11' 'customer IP list is unique and in file order'
$allIps = Get-QmMpsIpList (Get-QmMpsRowsForCustomer -Rows $imp.Rows -Customer 'All customers')
Assert-Eq ($allIps -join ',') '192.0.2.10,192.0.2.11,192.0.2.20,192.0.2.30' 'All customers lists every usable IP once'

$csvAlt = @(
    'Report title: placeholder list',
    '',
    'IP,Customer,Serial Number,Manufacturer,Model',
    '192.0.2.40,Customer D,SERIAL-D1,Brand A,Model 5',
    '',
    '192.0.2.40,Customer D,SERIAL-D2,Brand A,Model 6',
    'not-an-ip,Customer D,SERIAL-D3,Brand A,Model 7',
    '   ,,,,'
) -join "`r`n"
$impAlt = Import-QmMpsListFromCsvText -Text $csvAlt
Assert-Eq $impAlt.HeaderIndex 2 'title and blank rows above the header are skipped'
Assert-Eq $impAlt.TotalRows 3 'blank trailing row is skipped; invalid IP is kept'
Assert-Eq $impAlt.WithIpCount 2 'alternate IP header is recognized'
Assert-Eq $impAlt.Rows[0].Brand 'Brand A' 'Manufacturer maps to Brand'
Assert-Eq $impAlt.Rows[0].Customer 'Customer D' 'Customer header maps'
Assert-Eq $impAlt.Rows[2].HasIp $false 'non-IPv4 host value is treated as no IP'
$dupIps = Get-QmMpsIpList $impAlt.Rows
Assert-Eq ($dupIps -join ',') '192.0.2.40' 'duplicate IPs appear once in the scan list'

$csvSemi = @(
    'Customer Description;Ip Address;Model;SerialNumber',
    'Customer E;192.0.2.50;Model 8;SERIAL-E1',
    'Customer E;192.0.2.51;Model 8;SERIAL-E2'
) -join "`n"
$impSemi = Import-QmMpsListFromCsvText -Text $csvSemi
Assert-Eq $impSemi.WithIpCount 2 'semicolon CSV is detected and parsed'

$xlsxHeaders = @('Customer Description','Brand','Model','SerialNumber','Ip Address','Sytem name')
$xlsxRows = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $xlsxRows $xlsxHeaders
Add-QuXlsxRow $xlsxRows @('Customer F','Brand A','Model 9','SERIAL-F1','192.0.2.60','host-f')
Add-QuXlsxRow $xlsxRows @('Customer F','Brand A','Model 9','SERIAL-F2','','')
Add-QuXlsxRow $xlsxRows @('','','','','','')
Add-QuXlsxRow $xlsxRows @('Customer G','Brand B','Model 10','SERIAL-G1','192.0.2.70','host-g')
$xlsxPath = Join-Path $tmp 'mps-import.xlsx'
Write-QuXlsx -Path $xlsxPath -Sheets @(@{ Name = 'Fleet'; Rows = $xlsxRows.ToArray() })
$impX = Import-QmMpsList -Path $xlsxPath
Assert-Eq $impX.SheetName 'Fleet' 'xlsx reader reports the sheet name'
Assert-Eq $impX.TotalRows 3 'xlsx blank row is skipped'
Assert-Eq $impX.WithIpCount 2 'xlsx IPs are read from inline strings'
Assert-Eq $impX.Rows[0].SystemName 'host-f' 'xlsx typo header Sytem name is mapped'
Assert-Eq (@($impX.Customers) -join '|') 'Customer F|Customer G' 'xlsx customers are collected'

# Multi-sheet: cover/summary first, device list later
$coverRows = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $coverRows @('Fleet summary')
Add-QuXlsxRow $coverRows @('Generated for testing')
Add-QuXlsxRow $coverRows @('Devices', '3')
$deviceRows = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $deviceRows @('Customer Description', 'Model', 'SerialNumber', 'Network Address')
Add-QuXlsxRow $deviceRows @('Customer I', 'Model 13', 'SERIAL-I1', '192.0.2.100')
Add-QuXlsxRow $deviceRows @('Customer I', 'Model 13', 'SERIAL-I2', '192.0.2.101')
$multiPath = Join-Path $tmp 'mps-multisheet.xlsx'
Write-QuXlsx -Path $multiPath -Sheets @(
    @{ Name = 'Summary'; Rows = $coverRows.ToArray() }
    @{ Name = 'Devices'; Rows = $deviceRows.ToArray() }
)
$impMulti = Import-QmMpsList -Path $multiPath
Assert-Eq $impMulti.SheetName 'Devices' 'multi-sheet workbook picks the MPS device sheet, not the cover'
Assert-Eq $impMulti.TotalRows 2 'multi-sheet import reads device rows'
Assert-Eq $impMulti.WithIpCount 2 'Network Address header maps to IP'
Assert-Eq $impMulti.Rows[0].Ip '192.0.2.100' 'Network Address values are imported'

# Title / banner rows above the header in xlsx
$titleRows = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $titleRows @('MPS fleet export')
Add-QuXlsxRow $titleRows @('Confidential placeholder')
Add-QuXlsxRow $titleRows @('')
Add-QuXlsxRow $titleRows @('Customer Description', 'Model', 'SerialNumber', 'Device IP')
Add-QuXlsxRow $titleRows @('Customer J', 'Model 14', 'SERIAL-J1', '192.0.2.110')
$titlePath = Join-Path $tmp 'mps-title-rows.xlsx'
Write-QuXlsx -Path $titlePath -Sheets @(@{ Name = 'List'; Rows = $titleRows.ToArray() })
$impTitle = Import-QmMpsList -Path $titlePath
Assert-Eq $impTitle.HeaderIndex 3 'xlsx title rows above the header are skipped'
Assert-Eq $impTitle.WithIpCount 1 'Device IP header alias is recognized'
Assert-Eq $impTitle.Rows[0].Ip '192.0.2.110' 'Device IP value is imported'

# Shared-lock open (Excel-like FileShare.ReadWrite) still imports
$lockPath = Join-Path $tmp 'mps-locked.xlsx'
Write-QuXlsx -Path $lockPath -Sheets @(@{ Name = 'Fleet'; Rows = $xlsxRows.ToArray() })
$lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    $impLock = Import-QmMpsList -Path $lockPath
    Assert-Eq $impLock.WithIpCount 2 'workbook open with ReadWrite share still imports'
} finally { $lockStream.Dispose() }

# .xlsm extension (same OOXML zip) imports like .xlsx
$xlsmPath = Join-Path $tmp 'mps-import.xlsm'
Copy-Item -LiteralPath $xlsxPath -Destination $xlsmPath -Force
$impXlsm = Import-QmMpsList -Path $xlsmPath
Assert-Eq $impXlsm.WithIpCount 2 'xlsm workbook imports like xlsx'
Assert-Eq $impXlsm.Rows[0].Ip '192.0.2.60' 'xlsm IP values are read'

# Merged header cell (value only in top-left of merge) + IP with surrounding text
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$mergePath = Join-Path $tmp 'mps-merged-header.xlsx'
if (Test-Path $mergePath) { Remove-Item $mergePath -Force }
$mergeZip = [System.IO.Compression.ZipFile]::Open($mergePath, 'Create')
function Add-ZipTextMerge($Zip, $Name, $Text) {
    $e = $Zip.CreateEntry($Name)
    $st = $e.Open(); $bw = New-Object System.IO.StreamWriter($st, [Text.UTF8Encoding]::new($false))
    $bw.Write($Text); $bw.Dispose(); $st.Dispose()
}
$mergeSheet = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1" t="inlineStr"><is><t>Customer Description</t></is></c><c r="B1" t="inlineStr"><is><t>Model</t></is></c><c r="C1" t="inlineStr"><is><t>SerialNumber</t></is></c><c r="D1" t="inlineStr"><is><t>Ip Address</t></is></c></row>
    <row r="2"><c r="A2" t="inlineStr"><is><t>Customer K</t></is></c><c r="B2" t="inlineStr"><is><t>Model 15</t></is></c><c r="C2" t="inlineStr"><is><t>SERIAL-K1</t></is></c><c r="D2" t="inlineStr"><is><t>192.0.2.120 (primary)</t></is></c></row>
  </sheetData>
  <mergeCells count="1"><mergeCell ref="D1:E1"/></mergeCells>
</worksheet>
'@
$mergeWb = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Merged" sheetId="1" r:id="rId1"/></sheets></workbook>'
$mergeWbRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
$mergeTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>'
$mergeRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'
Add-ZipTextMerge $mergeZip '[Content_Types].xml' $mergeTypes
Add-ZipTextMerge $mergeZip '_rels/.rels' $mergeRels
Add-ZipTextMerge $mergeZip 'xl/workbook.xml' $mergeWb
Add-ZipTextMerge $mergeZip 'xl/_rels/workbook.xml.rels' $mergeWbRels
Add-ZipTextMerge $mergeZip 'xl/worksheets/sheet1.xml' $mergeSheet
$mergeZip.Dispose()
$impMerge = Import-QmMpsList -Path $mergePath
Assert-Eq $impMerge.WithIpCount 1 'merged Ip Address header is recognized'
Assert-Eq $impMerge.Rows[0].Ip '192.0.2.120' 'IP with surrounding text still yields IPv4'
Assert-Eq $impMerge.Rows[0].Customer 'Customer K' 'merged-header workbook imports customer'

# Namespaced r:id only (no r: prefix on GetAttribute) still resolves the sheet part
$nsPath = Join-Path $tmp 'mps-ns-rid.xlsx'
if (Test-Path $nsPath) { Remove-Item $nsPath -Force }
$nsZip = [System.IO.Compression.ZipFile]::Open($nsPath, 'Create')
$nsSheet = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1" t="inlineStr"><is><t>Customer Description</t></is></c><c r="B1" t="inlineStr"><is><t>Ip Address</t></is></c></row>
    <row r="2"><c r="A2" t="inlineStr"><is><t>Customer L</t></is></c><c r="B2" t="inlineStr"><is><t>192.0.2.130</t></is></c></row>
  </sheetData>
</worksheet>
'@
# Relationship target is sheet9.xml (not sheet1) to prove we follow workbook rels, not a hardcoded path
$nsWb = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="RelSheet" sheetId="1" r:id="rId9"/></sheets></workbook>'
$nsWbRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId9" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet9.xml"/></Relationships>'
$nsTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet9.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>'
$nsRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'
Add-ZipTextMerge $nsZip '[Content_Types].xml' $nsTypes
Add-ZipTextMerge $nsZip '_rels/.rels' $nsRels
Add-ZipTextMerge $nsZip 'xl/workbook.xml' $nsWb
Add-ZipTextMerge $nsZip 'xl/_rels/workbook.xml.rels' $nsWbRels
Add-ZipTextMerge $nsZip 'xl/worksheets/sheet9.xml' $nsSheet
$nsZip.Dispose()
$impNs = Import-QmMpsList -Path $nsPath
Assert-Eq $impNs.SheetName 'RelSheet' 'workbook relationship id resolves non-sheet1 part'
Assert-Eq $impNs.Rows[0].Ip '192.0.2.130' 'relationship-target sheet rows import'

# Misnamed OLE .xls bytes with .xlsx extension are rejected
$oleXlsx = Join-Path $tmp 'fake-ole.xlsx'
[System.IO.File]::WriteAllBytes($oleXlsx, [byte[]]@(0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00))
$threwOle = $false
try { Import-QmMpsList -Path $oleXlsx | Out-Null } catch { $threwOle = $true; Assert-True ($_.Exception.Message -match '\.xls|97-2003|Save') 'OLE compound misnamed as xlsx explains save-as' }
Assert-True $threwOle 'OLE compound with xlsx extension is rejected'

$store = Join-Path $tmp 'mps-import.json'
Save-QmMpsImport -Import $impX -Path $store -SelectedCustomer 'Customer F'
$round = Read-QmMpsImport -Path $store
Assert-Eq $round.TotalRows 3 'saved import round-trips row count'
Assert-Eq $round.SelectedCustomer 'Customer F' 'selected customer is persisted'
Assert-Eq $round.Rows[0].Ip '192.0.2.60' 'saved IPs round-trip'
Assert-Eq $round.Rows[1].HasIp $false 'saved no-IP flag round-trips'
Assert-Eq $round.Rows[0].Customer 'Customer F' 'saved customer name round-trips'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$ssPath = Join-Path $tmp 'mps-shared.xlsx'
if (Test-Path $ssPath) { Remove-Item $ssPath -Force }
$ssZip = [System.IO.Compression.ZipFile]::Open($ssPath, 'Create')
function Add-ZipText($Zip, $Name, $Text) {
    $e = $Zip.CreateEntry($Name)
    $st = $e.Open(); $bw = New-Object System.IO.StreamWriter($st, [Text.UTF8Encoding]::new($false))
    $bw.Write($Text); $bw.Dispose(); $st.Dispose()
}
$shared = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="10" uniqueCount="10">
  <si><t>Customer Description</t></si>
  <si><t>Ip Address</t></si>
  <si><t>Model</t></si>
  <si><t>SerialNumber</t></si>
  <si><t>Customer H</t></si>
  <si><t>192.0.2.80</t></si>
  <si><t>Model 11</t></si>
  <si><t>SERIAL-H1</t></si>
  <si><t>Customer H</t></si>
  <si><t>SERIAL-H2</t></si>
</sst>
'@
$sheet = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c></row>
    <row r="2"><c r="A2" t="s"><v>4</v></c><c r="B2" t="s"><v>5</v></c><c r="C2" t="s"><v>6</v></c><c r="D2" t="s"><v>7</v></c></row>
    <row r="3"><c r="A3" t="s"><v>8</v></c><c r="C3" t="s"><v>6</v></c><c r="D3" t="s"><v>9</v></c></row>
  </sheetData>
</worksheet>
'@
$wb = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="List" sheetId="1" r:id="rId1"/></sheets></workbook>'
$wbRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
$types = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>'
$rels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'
Add-ZipText $ssZip '[Content_Types].xml' $types
Add-ZipText $ssZip '_rels/.rels' $rels
Add-ZipText $ssZip 'xl/workbook.xml' $wb
Add-ZipText $ssZip 'xl/_rels/workbook.xml.rels' $wbRels
Add-ZipText $ssZip 'xl/worksheets/sheet1.xml' $sheet
Add-ZipText $ssZip 'xl/sharedStrings.xml' $shared
$ssZip.Dispose()
$impSs = Import-QmMpsList -Path $ssPath
Assert-Eq $impSs.TotalRows 2 'shared-string xlsx imports both rows'
Assert-Eq $impSs.WithIpCount 1 'shared-string row with a skipped IP cell is no-IP'
Assert-Eq $impSs.Rows[0].Customer 'Customer H' 'shared strings resolve customer text'
Assert-Eq $impSs.Rows[0].Ip '192.0.2.80' 'shared strings resolve IP text'
Assert-Eq $impSs.Rows[1].HasIp $false 'omitted IP cell is treated as no IP'

$scan = New-Object QuMeterSnmp.PrinterReading
$scan.Ip = '192.0.2.60'; $scan.Model = 'Live Model'; $scan.Serial = 'LIVE-SN'; $scan.Total = '12345'; $scan.Status = 'OK'
$merged = Merge-QmImportedReadings -ScanReadings @($scan) -ImportRows $impX.Rows
Assert-Eq $merged.Count 3 'merge keeps no-IP import rows and the other customer'
$mergedScan = @($merged | Where-Object { $_.Ip -eq '192.0.2.60' -and $_.Status -eq 'OK' })[0]
Assert-Eq $mergedScan.Customer 'Customer F' 'merge copies customer onto the scan result'
Assert-Eq $mergedScan.Model 'Live Model' 'scan model wins when present'
Assert-Eq $mergedScan.Total '12345' 'scan meters are kept'
Assert-Eq $mergedScan.SystemName 'host-f' 'imported system name is copied'
$noScan = @($merged | Where-Object { $_.Status -eq 'Imported' -or $_.Status -eq 'No IP' })
Assert-Eq $noScan.Count 2 'unscanned import rows stay in the merged list'
Assert-Eq (Get-QmMpsRowClassification $merged[0]) 'noip' 'merged list is attention-sorted (no-IP before scanned OK when no USB)'

$reading = ConvertTo-QmImportedReading $imp.Rows[0]
Assert-Eq $reading.Status 'Imported' 'imported row with an IP is marked Imported'
Assert-Eq $reading.Customer 'Customer A' 'imported reading carries customer'
$readingNo = ConvertTo-QmImportedReading $imp.Rows[3]
Assert-Eq $readingNo.Status 'No IP' 'imported row without an IP is marked No IP'
Assert-Eq (Get-QmImportHighlightKind $readingNo) 'noip' 'blank IP row highlights as noip'
Assert-Eq ((Get-QmImportHighlightBackColorArgb 'noip') -join ',') '255,249,196' 'no-IP highlight is soft yellow'
Assert-True (-not (Test-QmRespondedStatus 'Imported')) 'Imported does not count as a scan response'
Assert-True (-not (Test-QmRespondedStatus 'No IP')) 'No IP does not count as a scan response'
Assert-True (Test-QmRespondedStatus 'OK') 'OK still counts as a scan response'
$ipText = Get-QuMeterRespondedIpText -Readings @($reading, $readingNo, $scan)
Assert-Eq $ipText '192.0.2.60' 'Responding IPs ignores Imported and No IP rows'

Assert-True (Test-QmMpsUsbNotConnected 'USB') 'USB alone is USB-not-connected'
Assert-True (Test-QmMpsUsbNotConnected 'USB Not Connected') 'USB Not Connected phrase is detected'
Assert-True (Test-QmMpsUsbNotConnected 'usb printer') 'USB token is case-insensitive'
Assert-True (Test-QmMpsUsbMarker 'USB2') 'USB2 matches USB marker pattern'
Assert-True (-not (Test-QmMpsUsbNotConnected '')) 'blank IP raw is not USB'
Assert-True (-not (Test-QmMpsUsbNotConnected '192.0.2.10')) 'IPv4 is not USB'
Assert-True (-not (Test-QmMpsUsbNotConnected 'bus')) 'bus alone is not USB'
Assert-True (Test-QmMpsUsbConnectedStatus 'Connected') 'Connected status is treated as connected'
Assert-True (Test-QmMpsUsbConnectedStatus 'online') 'online status is treated as connected'
Assert-True (-not (Test-QmMpsUsbConnectedStatus '')) 'blank connection status is not connected'
Assert-True (-not (Test-QmMpsUsbConnectedStatus 'offline')) 'offline is not a connected status'

# Classification variants
$rowNoIp = [pscustomobject]@{ RowId = 'r1'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = ''; ConnectionStatus = ''; Serial = 'SN0001'; Model = 'A' }
[void](Set-QmMpsRowUsbFlags $rowNoIp)
Assert-Eq (Get-QmMpsRowClassification $rowNoIp) 'noip' 'blank IP classifies as noip'
$rowUsbNoStatus = [pscustomobject]@{ RowId = 'r2'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = 'USB'; HasIp = $false; ConnectionType = ''; ConnectionStatus = ''; Serial = 'SN0002'; Model = 'B' }
[void](Set-QmMpsRowUsbFlags $rowUsbNoStatus)
Assert-Eq (Get-QmMpsRowClassification $rowUsbNoStatus) 'usb' 'USB with no status classifies as usb'
Assert-True $rowUsbNoStatus.IsUsb 'USB IpRaw sets IsUsb'
Assert-True (-not $rowUsbNoStatus.UsbConnected) 'USB with no status is not connected'
$rowUsbConnected = [pscustomobject]@{ RowId = 'r3'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = 'USB'; ConnectionStatus = 'Connected'; Serial = 'SN0003'; Model = 'C' }
[void](Set-QmMpsRowUsbFlags $rowUsbConnected)
Assert-Eq (Get-QmMpsRowClassification $rowUsbConnected) '' 'connected USB is not highlighted'
Assert-True $rowUsbConnected.IsUsb 'ConnectionType USB sets IsUsb'
Assert-True $rowUsbConnected.UsbConnected 'Connected status sets UsbConnected'
$rowUsbNoIp = [pscustomobject]@{ RowId = 'r4'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = 'USB'; ConnectionStatus = ''; Serial = 'SN0004'; Model = 'D' }
[void](Set-QmMpsRowUsbFlags $rowUsbNoIp)
Assert-Eq (Get-QmMpsRowClassification $rowUsbNoIp) 'usb' 'USB with no IP and no status is red (usb), not yellow'
$rowNormal = [pscustomobject]@{ RowId = 'r5'; Customer = 'Sample Customer A'; Ip = '192.0.2.10'; IpRaw = '192.0.2.10'; HasIp = $true; ConnectionType = ''; ConnectionStatus = ''; Serial = 'SN0005'; Model = 'E' }
[void](Set-QmMpsRowUsbFlags $rowNormal)
Assert-Eq (Get-QmMpsRowClassification $rowNormal) '' 'normal IP row has empty classification'

# Stable sort: red, yellow, rest; original order inside each group
$sortRows = @(
    [pscustomobject]@{ RowId = 's1'; Customer = 'Sample Customer A'; Ip = '192.0.2.1'; IpRaw = '192.0.2.1'; HasIp = $true; ConnectionType = ''; ConnectionStatus = ''; Serial = 'N1'; Model = 'net1' }
    [pscustomobject]@{ RowId = 's2'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = ''; ConnectionStatus = ''; Serial = 'Y1'; Model = 'yellow1' }
    [pscustomobject]@{ RowId = 's3'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = 'USB'; HasIp = $false; ConnectionType = ''; ConnectionStatus = ''; Serial = 'R1'; Model = 'red1' }
    [pscustomobject]@{ RowId = 's4'; Customer = 'Sample Customer A'; Ip = '192.0.2.2'; IpRaw = '192.0.2.2'; HasIp = $true; ConnectionType = ''; ConnectionStatus = ''; Serial = 'N2'; Model = 'net2' }
    [pscustomobject]@{ RowId = 's5'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = ''; ConnectionStatus = ''; Serial = 'Y2'; Model = 'yellow2' }
    [pscustomobject]@{ RowId = 's6'; Customer = 'Sample Customer A'; Ip = ''; IpRaw = ''; HasIp = $false; ConnectionType = 'USB'; ConnectionStatus = ''; Serial = 'R2'; Model = 'red2' }
)
foreach ($sr in $sortRows) { [void](Set-QmMpsRowUsbFlags $sr) }
$sorted = (Sort-QmMpsRowsByAttention $sortRows).ToArray()
Assert-Eq (($sorted | ForEach-Object { $_.Serial }) -join ',') 'R1,R2,Y1,Y2,N1,N2' 'stable attention sort is red, yellow, then rest'
Assert-Eq $sorted[0].Serial 'R1' 'first red keeps original relative order'
Assert-Eq $sorted[1].Serial 'R2' 'second red keeps original relative order'
Assert-Eq $sorted[2].Serial 'Y1' 'first yellow keeps original relative order'

$counts = Get-QmMpsAttentionCounts $sortRows
Assert-Eq $counts.Total 6 'attention counts total'
Assert-Eq $counts.NoIp 2 'attention counts no-IP (non-USB)'
Assert-Eq $counts.UsbSetup 2 'attention counts USB setup'
Assert-Eq $counts.UsbNotConnected 2 'attention counts USB not connected'
Assert-Eq (Get-QmMpsSummaryStripText $sortRows) 'Imported: 6 items | No IP: 2 | USB setup: 2 (2 not connected)' 'summary strip text'
$legend = Get-QmMpsLegendText
Assert-Eq $legend.NoIp 'No IP address' 'legend no-IP text'
Assert-Eq $legend.Usb 'USB printer not connected' 'legend USB text'

$fore = Get-QmImportHighlightForeColorArgb
$usbBg = Get-QmImportHighlightBackColorArgb 'usb'
$noIpBg = Get-QmImportHighlightBackColorArgb 'noip'
$usbContrast = Get-QmContrastRatio $fore[0] $fore[1] $fore[2] $usbBg[0] $usbBg[1] $usbBg[2]
$noIpContrast = Get-QmContrastRatio $fore[0] $fore[1] $fore[2] $noIpBg[0] $noIpBg[1] $noIpBg[2]
Assert-True ($usbContrast -ge 4.5) "dark text on USB red meets 4.5:1 (got $usbContrast)"
Assert-True ($noIpContrast -ge 4.5) "dark text on no-IP yellow meets 4.5:1 (got $noIpContrast)"

$csvUsb = @(
    'Customer Description,Model,SerialNumber,Ip Address',
    'Sample Customer A,Model USB,SN0001,USB',
    'Sample Customer A,Model USB,SN0002,USB Not Connected',
    'Sample Customer A,Model Net,SN0003,192.0.2.100',
    'Sample Customer A,Model Bad,SN0004,not-an-ip',
    'Sample Customer A,Model Blank,,'
) -join "`n"
$impUsb = Import-QmMpsListFromCsvText -Text $csvUsb
Assert-Eq $impUsb.WithIpCount 1 'USB and invalid host rows do not count as usable IPs'
Assert-Eq $impUsb.UsbCount 2 'USB IP cells are counted separately'
Assert-Eq $impUsb.NoIpCount 2 'blank and invalid host rows stay as no-IP (not USB)'
Assert-True ($impUsb.Rows[0].RowId) 'imported rows get a RowId'
$usbBySn = @($impUsb.Rows | Where-Object { $_.Serial -eq 'SN0001' })[0]
$usbReading = ConvertTo-QmImportedReading $usbBySn
Assert-Eq $usbReading.Status (Get-QmMpsUsbStatus) 'USB IP cell becomes status USB'
Assert-Eq (Get-QmImportHighlightKind $usbReading) 'usb' 'USB row highlights as usb'
Assert-Eq (Get-QmImportIpDisplayText $usbReading) 'USB' 'USB row displays USB in the IP column'
Assert-Eq ((Get-QmImportHighlightBackColorArgb 'usb') -join ',') '255,205,210' 'USB highlight is soft red'
Assert-Eq $usbReading.ErrorMessage 'USB not connected' 'bare USB cell uses short error text'
$usbBySn2 = @($impUsb.Rows | Where-Object { $_.Serial -eq 'SN0002' })[0]
$usbReading2 = ConvertTo-QmImportedReading $usbBySn2
Assert-Eq $usbReading2.Status (Get-QmMpsUsbStatus) 'USB Not Connected phrase becomes status USB'
Assert-True ($usbReading2.ErrorMessage -match 'USB Not Connected') 'USB Not Connected keeps the raw phrase in the error'
$badHost = ConvertTo-QmImportedReading (@($impUsb.Rows | Where-Object { $_.Serial -eq 'SN0004' })[0])
Assert-Eq $badHost.Status (Get-QmMpsNoIpStatus) 'non-USB invalid host stays No IP'
Assert-Eq (Get-QmImportHighlightKind $badHost) 'noip' 'non-USB invalid host highlights as noip'
Assert-Eq (Get-QmImportIpDisplayText $badHost) 'no IP' 'no-IP row displays no IP in the IP column'
Assert-True (-not (Test-QmRespondedStatus (Get-QmMpsUsbStatus))) 'USB does not count as a scan response'
Assert-Eq (Get-QmImportHighlightKind $reading) '' 'imported IP row has no special highlight'
$usbSorted = (Sort-QmMpsRowsByAttention $impUsb.Rows).ToArray()
Assert-Eq (Get-QmMpsRowClassification $usbSorted[0]) 'usb' 'attention sort starts with USB rows'
Assert-Eq (Get-QmMpsRowClassification $usbSorted[1]) 'usb' 'second attention-sorted row is also USB'
Assert-Eq (Get-QmMpsRowClassification $usbSorted[2]) 'noip' 'no-IP rows follow USB after attention sort'

$csvConn = @(
    'Customer Description,Model,SerialNumber,Ip Address,Connection Type,Connection Status',
    'Sample Customer A,Model USB,SN0101,,USB,',
    'Sample Customer A,Model USB,SN0102,,USB,Connected',
    'Sample Customer A,Model Net,SN0103,192.0.2.55,Ethernet,Online'
) -join "`n"
$impConn = Import-QmMpsListFromCsvText -Text $csvConn
Assert-Eq $impConn.UsbCount 2 'Connection Type column marks USB setup rows'
Assert-Eq ((Get-QmMpsRowClassification (@($impConn.Rows | Where-Object { $_.Serial -eq 'SN0101' })[0]))) 'usb' 'USB type with no status is usb attention'
Assert-Eq ((Get-QmMpsRowClassification (@($impConn.Rows | Where-Object { $_.Serial -eq 'SN0102' })[0]))) '' 'USB type with Connected is not highlighted'
$connReading = ConvertTo-QmImportedReading (@($impConn.Rows | Where-Object { $_.Serial -eq 'SN0102' })[0])
Assert-Eq $connReading.Status 'Imported' 'connected USB reading is not status USB'
Assert-Eq (Get-QmImportHighlightKind $connReading) '' 'connected USB reading has no highlight'

$usbStore = Join-Path $tmp 'mps-import-usb.json'
Save-QmMpsImport -Import $impUsb -Path $usbStore -SelectedCustomer 'Sample Customer A'
$usbRound = Read-QmMpsImport -Path $usbStore
Assert-Eq $usbRound.UsbCount 2 'saved USB count round-trips'
Assert-Eq $usbRound.NoIpCount 2 'saved no-IP count excludes USB after reload'
Assert-True ($usbRound.Rows[0].RowId) 'reloaded rows keep or receive a RowId'
Assert-Eq ((ConvertTo-QmImportedReading (@($usbRound.Rows | Where-Object { $_.Serial -eq 'SN0001' })[0])).Status) (Get-QmMpsUsbStatus) 'reloaded USB IpRaw still becomes status USB'

# Old saved import without RowId / IsUsb / Connection* still loads and recomputes
$oldStore = Join-Path $tmp 'mps-import-old.json'
@'
{"version":1,"sourceName":"old.csv","sheetName":"","selectedCustomer":"Sample Customer A","skippedBlank":0,"withIpCount":1,"noIpCount":1,"usbCount":1,"rows":[{"Customer":"Sample Customer A","CustomerCode":"","Brand":"","Model":"Old USB","Serial":"SNOLD1","AssetNumber":"","Ip":"","IpRaw":"USB","HasIp":false,"Contact":"","SystemName":"","Office":"","Department":"","LastUpdate":"","DaysStale":"","Total":"","Mono":"","Color":""},{"Customer":"Sample Customer A","CustomerCode":"","Brand":"","Model":"Old Net","Serial":"SNOLD2","AssetNumber":"","Ip":"192.0.2.77","IpRaw":"192.0.2.77","HasIp":true,"Contact":"","SystemName":"","Office":"","Department":"","LastUpdate":"","DaysStale":"","Total":"","Mono":"","Color":""},{"Customer":"Sample Customer A","CustomerCode":"","Brand":"","Model":"Old Blank","Serial":"SNOLD3","AssetNumber":"","Ip":"","IpRaw":"","HasIp":false,"Contact":"","SystemName":"","Office":"","Department":"","LastUpdate":"","DaysStale":"","Total":"","Mono":"","Color":""}]}
'@ | Set-Content -LiteralPath $oldStore -Encoding UTF8
$oldRound = Read-QmMpsImport -Path $oldStore
Assert-Eq $oldRound.TotalRows 3 'old saved import still loads'
Assert-True ($oldRound.Rows[0].RowId) 'old import rows get a RowId on read'
Assert-Eq $oldRound.UsbCount 1 'old import recomputes USB count'
Assert-Eq (Get-QmMpsRowClassification (@($oldRound.Rows | Where-Object { $_.Serial -eq 'SNOLD1' })[0])) 'usb' 'old USB IpRaw recomputes classification'
Assert-Eq (Get-QmMpsRowClassification (@($oldRound.Rows | Where-Object { $_.Serial -eq 'SNOLD3' })[0])) 'noip' 'old blank IP recomputes as noip'

$scanUsb = New-Object QuMeterSnmp.PrinterReading
$scanUsb.Ip = '192.0.2.100'; $scanUsb.Status = 'OK'; $scanUsb.Serial = 'SN0003'; $scanUsb.Model = 'Model Net'; $scanUsb.Total = '9'
$mergedUsb = Merge-QmImportedReadings -ScanReadings @($scanUsb) -ImportRows $impUsb.Rows
$usbKept = @($mergedUsb | Where-Object { $_.Status -eq (Get-QmMpsUsbStatus) })
Assert-Eq $usbKept.Count 2 'USB rows stay in the list after a scan merge'
$noIpKept = @($mergedUsb | Where-Object { $_.Status -eq (Get-QmMpsNoIpStatus) })
Assert-Eq $noIpKept.Count 2 'no-IP rows stay in the list after a scan merge'
Assert-Eq (Get-QmMpsRowClassification $mergedUsb[0]) 'usb' 'merged list is sorted with USB attention first'
$usbNoSerial = New-Object QuMeterSnmp.PrinterReading
$usbNoSerial.Status = (Get-QmMpsUsbStatus); $usbNoSerial.Serial = ''; $usbNoSerial.Model = 'USB local'
$noIpNoSerial = New-Object QuMeterSnmp.PrinterReading
$noIpNoSerial.Status = (Get-QmMpsNoIpStatus); $noIpNoSerial.Serial = ''; $noIpNoSerial.Model = 'Missing IP'
$okSerial = New-Object QuMeterSnmp.PrinterReading
$okSerial.Ip = '192.0.2.200'; $okSerial.Status = 'OK'; $okSerial.Serial = 'SN0099'; $okSerial.Model = 'Online'
$visImport = Get-QuMeterVisibleReadings -Readings @($usbNoSerial, $noIpNoSerial, $okSerial) -ExcludeTimedOut $false -ExcludeNoSerial $true
Assert-Eq $visImport.Count 3 'exclude-no-serial still keeps No IP and USB import rows without a serial'

# Edit helpers
Assert-True ((Test-QmEditedIpValid '').Ok) 'blank edited IP is allowed'
Assert-True ((Test-QmEditedIpValid 'USB').Ok) 'USB edited IP is allowed'
Assert-True ((Test-QmEditedIpValid '192.0.2.40').Ok) 'valid edited IP is allowed'
Assert-True (-not (Test-QmEditedIpValid 'not-an-ip').Ok) 'invalid edited IP is rejected'
$editImp = Import-QmMpsListFromCsvText -Text (@(
    'Customer Description,Model,SerialNumber,Ip Address',
    'Sample Customer A,Model Y,SNEDIT1,',
    'Sample Customer A,Model N,SNEDIT2,192.0.2.41',
    'Sample Customer A,Model U,SNEDIT3,USB'
) -join "`n")
$yellowKey = Get-QmMpsRowKey (@($editImp.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0])
$beforeYellow = Get-QmMpsAttentionCounts $editImp.Rows
$editOk = Update-QmMpsImportRow -Import $editImp -RowKey $yellowKey -Fields @{ Ip = '192.0.2.42'; Customer = 'Sample Customer A'; Brand = ''; Model = 'Model Y'; Serial = 'SNEDIT1'; AssetNumber = ''; SystemName = ''; ConnectionType = ''; ConnectionStatus = '' }
Assert-True $editOk.Ok 'valid IP edit succeeds'
Assert-Eq $editOk.Row.HasIp $true 'edited yellow row now has an IP'
Assert-Eq (Get-QmMpsRowClassification $editOk.Row) '' 'edited yellow row becomes normal'
Assert-Eq (Get-QmMpsRowClassification (@($editOk.Import.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0])) '' 'edited yellow row is normal in the updated import'
$afterIpSort = (Sort-QmMpsRowsByAttention $editOk.Import.Rows).ToArray()
Assert-True ((Get-QmMpsRowClassification $afterIpSort[0]) -eq 'usb') 'after IP edit, USB rows still lead the sorted list'
Assert-True ((($afterIpSort | Where-Object { (Get-QmMpsRowClassification $_) -eq '' }).Serial) -contains 'SNEDIT1') 'edited row leaves the yellow group'
$editImp = $editOk.Import
$clearKey = Get-QmMpsRowKey (@($editImp.Rows | Where-Object { $_.Serial -eq 'SNEDIT2' })[0])
$editClear = Update-QmMpsImportRow -Import $editImp -RowKey $clearKey -Fields @{ Ip = ''; Customer = 'Sample Customer A'; Brand = ''; Model = 'Model N'; Serial = 'SNEDIT2'; AssetNumber = ''; SystemName = ''; ConnectionType = ''; ConnectionStatus = '' }
Assert-True $editClear.Ok 'clearing IP succeeds'
Assert-Eq (Get-QmMpsRowClassification $editClear.Row) 'noip' 'cleared IP becomes yellow'
$clearSorted = (Sort-QmMpsRowsByAttention $editClear.Import.Rows).ToArray()
$yellowSerials = @($clearSorted | Where-Object { (Get-QmMpsRowClassification $_) -eq 'noip' } | ForEach-Object { $_.Serial })
Assert-True ($yellowSerials -contains 'SNEDIT2') 'cleared IP moves into the yellow group'
Assert-True ((Get-QmMpsAttentionRank (@($clearSorted | Where-Object { $_.Serial -eq 'SNEDIT2' })[0])) -lt (Get-QmMpsAttentionRank (@($clearSorted | Where-Object { $_.Serial -eq 'SNEDIT1' })[0]))) 'cleared IP sorts above normal rows'
$editImp = $editClear.Import
$usbEditKey = Get-QmMpsRowKey (@($editImp.Rows | Where-Object { $_.Serial -eq 'SNEDIT2' })[0])
$editUsb = Update-QmMpsImportRow -Import $editImp -RowKey $usbEditKey -Fields @{ Ip = 'USB'; Customer = 'Sample Customer A'; Brand = ''; Model = 'Model N'; Serial = 'SNEDIT2'; AssetNumber = ''; SystemName = ''; ConnectionType = ''; ConnectionStatus = '' }
Assert-True $editUsb.Ok 'setting USB succeeds'
Assert-Eq (Get-QmMpsRowClassification $editUsb.Row) 'usb' 'setting USB makes the row red'
$usbEditSorted = (Sort-QmMpsRowsByAttention $editUsb.Import.Rows).ToArray()
$redSerials = @($usbEditSorted | Where-Object { (Get-QmMpsRowClassification $_) -eq 'usb' } | ForEach-Object { $_.Serial })
Assert-True ($redSerials -contains 'SNEDIT2') 'USB edit moves the row into the red group at the top'
Assert-Eq (Get-QmMpsRowClassification $usbEditSorted[0]) 'usb' 'sorted list starts with a red USB row after the edit'
$editImp = $editUsb.Import
$badKey = Get-QmMpsRowKey (@($editImp.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0])
$beforeBad = (@($editImp.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0]).Ip
$editBad = Update-QmMpsImportRow -Import $editImp -RowKey $badKey -Fields @{ Ip = 'bad-ip'; Customer = 'Sample Customer A'; Brand = ''; Model = 'Model Y'; Serial = 'SNEDIT1'; AssetNumber = ''; SystemName = ''; ConnectionType = ''; ConnectionStatus = '' }
Assert-True (-not $editBad.Ok) 'invalid IP edit is rejected'
Assert-Eq (@($editBad.Import.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0]).Ip $beforeBad 'rejected edit leaves data unchanged'
$afterCounts = Get-QmMpsAttentionCounts $editUsb.Import.Rows
Assert-True ($afterCounts.UsbNotConnected -ge 2) 'counts update after USB edit'
Assert-True ($afterCounts.UsbNotConnected -gt $beforeYellow.UsbNotConnected -or $afterCounts.NoIp -ne $beforeYellow.NoIp) 'attention counts change after edits'
$editStore = Join-Path $tmp 'mps-import-edit.json'
Save-QmMpsImport -Import $editUsb.Import -Path $editStore -SelectedCustomer 'Sample Customer A'
$editRound = Read-QmMpsImport -Path $editStore
Assert-Eq ((Get-QmMpsRowClassification (@($editRound.Rows | Where-Object { $_.Serial -eq 'SNEDIT2' })[0]))) 'usb' 'edited USB row persists through Save/Read'
Assert-Eq ((@($editRound.Rows | Where-Object { $_.Serial -eq 'SNEDIT1' })[0]).Ip) '192.0.2.42' 'edited IP persists through Save/Read'

$threw = $false
try { Import-QmMpsListFromCsvText -Text "Customer,Model,SerialNumber`nCustomer D,Model 5,SERIAL-D1" | Out-Null } catch { $threw = $true; Assert-True ($_.Exception.Message -match 'no IP address column') 'missing IP column explains the error' }
Assert-True $threw 'missing IP column fails the import'

$xls = Join-Path $tmp 'old.xls'
'placeholder' | Set-Content $xls
$threwXls = $false
try { Import-QmMpsList -Path $xls | Out-Null } catch { $threwXls = $true; Assert-True ($_.Exception.Message -match '\.xls') '.xls files are rejected with a save-as hint' }
Assert-True $threwXls '.xls import throws'

$csvUn = @(
    'Customer code,Customer Description,Model,SerialNumber,Ip Address',
    'CODE-Z,,Model 12,SERIAL-Z1,192.0.2.90'
) -join "`n"
$impUn = Import-QmMpsListFromCsvText -Text $csvUn
Assert-Eq $impUn.Rows[0].Customer 'CODE-Z' 'blank customer description falls back to customer code'

$impNone = Import-QmMpsListFromCsvText -Text "Customer Description,Ip Address`n, "
Assert-Eq $impNone.TotalRows 0 'rows with no useful fields are skipped'

# --- Flattened IP text, placeholder repair, and IP Search/No Customer
$arr = [string[]]@('192.0.2.10', '192.0.2.11')
$wrapped = ,$arr
Assert-Eq (ConvertTo-QmMultilineText $wrapped) "192.0.2.10`r`n192.0.2.11" 'unary-comma string arrays flatten to real IP text'
Assert-True ((ConvertTo-QmMultilineText $wrapped) -notmatch 'System\.') 'flattened IP text never shows System.String[]'
$uiWrap = ,@(Get-QmMpsIpList $imp.Rows)
Assert-Eq (ConvertTo-QmMultilineText $uiWrap) (Get-QmMpsIpText $imp.Rows) 'Get-QmMpsIpList wrapped in @() still flattens'
Assert-Eq (Repair-QmTargetText 'System.String[]') '' 'saved System.String[] is cleared'
Assert-Eq (Repair-QmTargetText 'System.Object[]') '' 'saved System.Object[] is cleared'
Assert-Eq (Repair-QmTargetText "192.0.2.10`r`n192.0.2.11") "192.0.2.10`r`n192.0.2.11" 'real IP text is kept'
Assert-Eq (Repair-QmTargetText $wrapped) "192.0.2.10`r`n192.0.2.11" 'array settings values flatten to IP text'
Assert-True (Test-QmPlaceholderTargetText 'System.String[]') 'System.String[] is a placeholder'
Assert-True (-not (Test-QmPlaceholderTargetText '192.0.2.10')) 'a real IP is not a placeholder'
$ipText = Get-QmMpsIpText $imp.Rows
Assert-True ($ipText -match '192\.0\.2\.10') 'imported IP text includes the first address'
Assert-True ($ipText -notmatch 'System\.') 'Get-QmMpsIpText never emits a type name'
Assert-Eq (Get-QmMpsIpText $groupA) "192.0.2.10`r`n192.0.2.11" 'customer IP text is one address per line'

$noneItems = Get-QmMpsCustomerFilterItems $null
Assert-Eq $noneItems.Count 1 'with no import the drop-down has one item'
Assert-Eq $noneItems[0] (Get-QmMpsIpSearchLabel) 'IP Search/No Customer is the only item without an import'
$withItems = Get-QmMpsCustomerFilterItems $imp.Rows
Assert-Eq $withItems[0] (Get-QmMpsIpSearchLabel) 'IP Search/No Customer stays at the top after import'
Assert-Eq $withItems[1] (Get-QmMpsAllCustomersLabel) 'All customers sits under IP Search'
Assert-Eq $withItems[2] 'Customer A' 'customer names follow All customers'
Assert-Eq (Get-QmMpsDefaultCustomer -HasImport $false) (Get-QmMpsIpSearchLabel) 'default without an import is IP Search'
Assert-Eq (Get-QmMpsDefaultCustomer -HasImport $true) (Get-QmMpsAllCustomersLabel) 'default after an import is All customers'
$searchRows = Get-QmMpsRowsForCustomer -Rows $imp.Rows -Customer (Get-QmMpsIpSearchLabel)
Assert-Eq $searchRows.Count 0 'IP Search mode does not pull imported rows'

Assert-True (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '192.0.2.10' -HasImport $true) 'typing an IP with a customer selected switches to IP Search'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '192.0.2.10' -HasImport $true -Programmatic $true)) 'programmatic IP fills do not switch the drop-down'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '' -HasImport $true)) 'an empty IP box does not switch on typing alone'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer (Get-QmMpsIpSearchLabel) -TargetText '192.0.2.10' -HasImport $true)) 'already on IP Search stays there'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText 'System.String[]' -HasImport $true)) 'placeholder text does not switch to IP Search'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'All customers' -TargetText '10.0.0.1' -HasImport $false)) 'no import means no switch'
Assert-True (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '' -HasImport $true -OnFocus $true) 'focusing the IP box switches even when it is empty'
Assert-True (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'All customers' -TargetText "192.0.2.10" -HasImport $true -OnFocus $true) 'focusing the IP box switches when a customer is selected'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer (Get-QmMpsIpSearchLabel) -TargetText '' -HasImport $true -OnFocus $true)) 'focusing the box does nothing when already on IP Search'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '' -HasImport $true -OnFocus $true -Programmatic $true)) 'programmatic focus-like updates do not switch'
Assert-True (-not (Test-QmMpsShouldSwitchToIpSearch -CurrentCustomer 'Customer A' -TargetText '' -HasImport $false -OnFocus $true)) 'focus does not switch when no list is imported'

Assert-Eq (Get-QmManualScanTargetText -TargetText '' -Import $imp -Customer 'All customers') (Get-QmMpsIpText $imp.Rows) 'empty box + All customers scans every imported IP'
Assert-Eq (Get-QmManualScanTargetText -TargetText 'System.String[]' -Import $imp -Customer 'Customer A') (Get-QmMpsIpText $groupA) 'placeholder box + a customer scans that customer'
Assert-Eq (Get-QmManualScanTargetText -TargetText "10.0.0.1`r`n10.0.0.2" -Import $imp -Customer 'Customer A') "10.0.0.1`r`n10.0.0.2" 'typed IPs win over the imported list'
Assert-Eq (Get-QmManualScanTargetText -TargetText '' -Import $imp -Customer (Get-QmMpsIpSearchLabel)) '' 'IP Search with an empty box has nothing to scan'
Assert-Eq (Get-QmManualScanTargetText -TargetText '10.0.0.9' -Import $imp -Customer (Get-QmMpsIpSearchLabel)) '10.0.0.9' 'IP Search uses the typed address'
Assert-Eq (Get-QmManualScanTargetText -TargetText '' -Import $null -Customer (Get-QmMpsIpSearchLabel)) '' 'no import and an empty box stays empty'
Assert-True (Test-QmMpsShouldMergeScan -Customer 'All customers' -Import $imp) 'customer selections merge scan results with imported fields'
Assert-True (Test-QmMpsShouldMergeScan -Customer 'Customer A' -Import $imp) 'a single customer still merges imported fields'
Assert-True (-not (Test-QmMpsShouldMergeScan -Customer (Get-QmMpsIpSearchLabel) -Import $imp)) 'IP Search does not filter or merge by customer'
Assert-True (-not (Test-QmMpsShouldMergeScan -Customer 'All customers' -Import $null)) 'no import means no merge'

$readingList = New-Object 'System.Collections.Generic.List[QuMeterSnmp.PrinterReading]'
$scanOk = New-Object QuMeterSnmp.PrinterReading
$scanOk.Ip = '192.0.2.10'; $scanOk.Model = 'Live A'; $scanOk.Serial = 'LIVE-A'; $scanOk.Total = '50'; $scanOk.Status = 'OK'
$mergedList = Merge-QmImportedReadings -ScanReadings @($scanOk) -ImportRows $imp.Rows
$wrappedMerge = ,$mergedList.ToArray()
$addThrew = $false
try { Add-QmReadingsToList -List $readingList -Items $wrappedMerge } catch { $addThrew = $true }
Assert-True (-not $addThrew) 'adding a wrapped merge result to List[PrinterReading] does not throw'
Assert-True ($readingList.Count -ge 3) 'flattened merge still includes imported rows'
$keptScan = @($readingList | Where-Object { $_.Ip -eq '192.0.2.10' -and $_.Status -eq 'OK' })[0]
Assert-Eq $keptScan.Customer 'Customer A' 'merged customer field survives the list add'
Assert-Eq $keptScan.Total '50' 'scanned meters survive the list add'


# --- 2.2.3 layout / copy helpers
Assert-Eq (Get-QmAutomateTabText) 'Automate (Experimental)' 'Automate tab title includes (Experimental)'
Assert-Eq (Get-QmAutomateExperimentalBanner) 'The Automate Tab is Experimental and requires further testing' 'experimental banner wording is exact'
$banner = Get-QmAutomateExperimentalArgb
Assert-True (($banner[0] -eq 0xB0) -and ($banner[1] -eq 0x00) -and ($banner[2] -eq 0x20)) 'experimental banner color is #B00020'
$bannerContrast = Get-QmContrastRatio $banner[0] $banner[1] $banner[2] 255 255 255
Assert-True ($bannerContrast -ge 4.5) "experimental red on white meets 4.5:1 contrast (got $bannerContrast)"
$primary = Get-QmPrimaryButtonArgb
$scanContrast = Get-QmContrastRatio 255 255 255 $primary[0] $primary[1] $primary[2]
Assert-True ($scanContrast -ge 4.5) "Scan / Run once now white on #198754 meets 4.5:1 (got $scanContrast)"
Assert-Eq (Get-QmImportMpsButtonText) 'Import list (MPS)...' 'Import list (MPS)... uses sentence-case List and an ellipsis'
Assert-Eq (Get-QmAboutDescription) 'Reads lifetime meter counts over SNMP for e-automate and MPS imports.' 'About description avoids jargon'
Assert-Eq (Get-QmRunOnceEmptyCaption) 'Add printers and save settings to run.' 'Run once now empty caption'
Assert-Eq (Get-QmTipsAutoCollapseWidth) '1100' 'tips auto-collapse below about 1100px'
$cols = Get-QmManualGridColumnOrder
Assert-Eq ($cols -join ',') 'IP,Status,Serial,Model,Total,Mono,Color,Customer,Brand,Asset,System,SysDescr,Error' 'grid column order leads with IP, Status, Serial, Model, counts'
Assert-True ($cols[0] -eq 'IP' -and $cols[1] -eq 'Status' -and $cols[-2] -eq 'SysDescr' -and $cols[-1] -eq 'Error') 'SysDescr and Error are last'
Assert-True (-not (Test-QmRunOnceCanRun -SavedTargets @() -Running:$false)) 'Run once now stays off with no saved printers'
Assert-True (-not (Test-QmRunOnceCanRun -SavedTargets @('10.0.0.1') -Running:$true)) 'Run once now stays off while a run is in progress'
Assert-True (Test-QmRunOnceCanRun -SavedTargets @('10.0.0.1') -Running:$false) 'Run once now is on when saved printers exist'
Assert-True (-not (Test-QmRunOnceCanRun -SavedTargets @('  ') -Running:$false)) 'whitespace-only printer lists do not enable Run once now'
Assert-True (-not (Test-QmExportButtonsShouldEnable -Scanning $true -Total 10 -Responded 4 -OkSerial 3 -Kind 'general')) 'exports stay off during a scan'
Assert-True (-not (Test-QmExportButtonsShouldEnable -Scanning $false -Total 10 -Responded 0 -OkSerial 0 -Kind 'general')) 'exports stay off when nothing responded'
Assert-True (Test-QmExportButtonsShouldEnable -Scanning $false -Total 10 -Responded 4 -OkSerial 3 -Kind 'general') 'general exports turn on after a successful scan'
Assert-True (Test-QmExportButtonsShouldEnable -Scanning $false -Total 10 -Responded 4 -OkSerial 3 -Kind 'ea') 'e-automate export needs a serial'
Assert-True (-not (Test-QmExportButtonsShouldEnable -Scanning $false -Total 10 -Responded 4 -OkSerial 0 -Kind 'ea')) 'e-automate export stays off without a serial'
Assert-True (-not (Test-QmExportButtonsShouldEnable -Scanning $false -Total 10 -Responded 4 -OkSerial 0 -Kind 'mps')) 'MPS export stays off without a serial'
$fresh = [pscustomobject]@{}
Assert-True (-not (Get-QmDefaultHideTips $fresh)) 'first run shows tips'
$afterFirst = [pscustomobject]@{ tipsSeen = $true }
Assert-True (Get-QmDefaultHideTips $afterFirst) 'after the first run, tips default to hidden'
$kept = [pscustomobject]@{ tipsSeen = $true; hideTips = $false }
Assert-True (-not (Get-QmDefaultHideTips $kept)) 'a saved Show-tips choice is remembered'
$hidden = [pscustomobject]@{ hideTips = $true }
Assert-True (Get-QmDefaultHideTips $hidden) 'a saved Hide-tips choice is remembered'
Assert-True (Test-QmTipsShouldCollapse -Width 900 -HidePref $false -PinnedOpen $false) 'tips auto-collapse below 1100px'
Assert-True (-not (Test-QmTipsShouldCollapse -Width 1200 -HidePref $false -PinnedOpen $false)) 'tips can show on a wide window when the user has not hidden them'
Assert-True (Test-QmTipsShouldCollapse -Width 1200 -HidePref $true -PinnedOpen $false) 'the hidden preference still applies on a wide window'
Assert-True (-not (Test-QmTipsShouldCollapse -Width 900 -HidePref $true -PinnedOpen $true)) 'clicking Tips pins the pane open even on a narrow window'

Assert-True (Test-QmFilterChangeCanRun $false) 'filter checkbox changes run when no refresh is in progress'
Assert-True (-not (Test-QmFilterChangeCanRun $true)) 'filter checkbox changes are ignored while a refresh is running'
Assert-Eq (Get-QmScanProgressText 12 40) '12 / 40 IPs' 'scan progress shows the IP count on the bar'
Assert-Eq (Get-QmScanProgressText 0 1) '0 / 1 IPs' 'scan progress starts at 0 / total IPs'
Assert-Eq (Get-QmEditExportMappingButtonText) 'Edit Export Mapping...' 'Manual mapping button is Edit Export Mapping...'
$atomicDir = Join-Path ([IO.Path]::GetTempPath()) ('qm-atomic-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $atomicDir -Force | Out-Null
$atomicPath = Join-Path $atomicDir 'settings.json'
Save-QmTextAtomic -Path $atomicPath -Text '{"excludeTimedOut":true}'
Save-QmTextAtomic -Path $atomicPath -Text '{"excludeTimedOut":false,"excludeNoSerial":true}'
$atomicRead = Get-Content -LiteralPath $atomicPath -Raw -Encoding UTF8
Assert-True ($atomicRead -match 'excludeNoSerial') 'atomic settings save overwrites in place and stays readable'
Remove-Item -LiteralPath $atomicDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host '=== Data dir / packaged helpers ==='
$dataTmp = Join-Path $tmp 'datadir'
New-Item -ItemType Directory -Path $dataTmp -Force | Out-Null
$prevData = $env:QUMETER_DATA_DIR
$prevForce = $env:QUMETER_FORCE_PACKAGED
try {
    $env:QUMETER_DATA_DIR = $dataTmp
    $env:QUMETER_FORCE_PACKAGED = '0'
    $script:QmPackageProbeDone = $false
    Assert-Eq (Get-QmDataDir) $dataTmp 'QUMETER_DATA_DIR override'
    Assert-True (Test-QmUseDataDir) 'data dir forced by env'
    Assert-True (-not (Test-QmIsPackaged)) 'force unpackaged'

    $legacy = Join-Path $tmp 'legacy-user'
    New-Item -ItemType Directory -Path $legacy -Force | Out-Null
    '{"community":"legacy"}' | Set-Content (Join-Path $legacy 'settings.json') -Encoding UTF8
    '{"targets":["10.0.0.1"]}' | Set-Content (Join-Path $legacy 'config.json') -Encoding UTF8
    '{"format":"advanced","source":"CUSTOM-LEGACY"}' | Set-Content (Join-Path $legacy 'e-automate.mapping.json') -Encoding UTF8
    $migData = Join-Path $tmp 'mig-data'
    if (Test-Path $migData) { Remove-Item $migData -Recurse -Force }
    New-Item -ItemType Directory -Path $migData -Force | Out-Null
    $env:QUMETER_DATA_DIR = $migData
    $seedApp = Join-Path $tmp 'seed-app'
    New-Item -ItemType Directory -Path $seedApp -Force | Out-Null
    '{"format":"basic","source":"PACKAGE-DEFAULT"}' | Set-Content (Join-Path $seedApp 'e-automate.mapping.json') -Encoding UTF8
    $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $migData -LegacyRoots @($legacy)
    Assert-True (Test-Path (Join-Path $migData 'e-automate.mapping.json')) 'mapping exists in data dir after init'
    Assert-True ((Get-Content (Join-Path $migData 'e-automate.mapping.json') -Raw -Encoding UTF8) -match 'CUSTOM-LEGACY') 'preserves legacy customized mapping over package default'
    Assert-True ((Get-Content (Join-Path $migData 'e-automate.mapping.json') -Raw -Encoding UTF8) -notmatch 'PACKAGE-DEFAULT') 'package default mapping does not shadow legacy mapping'
    Assert-True ((Get-Content (Join-Path $migData 'settings.json') -Raw -Encoding UTF8) -match 'legacy') 'migrated settings'
    'already' | Set-Content (Join-Path $migData 'settings.json') -Encoding UTF8
    $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $migData -LegacyRoots @($legacy)
    Assert-True ((Get-Content (Join-Path $migData 'settings.json') -Raw -Encoding UTF8) -match 'already') 'migration does not overwrite existing data files'

    # No legacy mapping: seed package default
    $migData2 = Join-Path $tmp 'mig-data-seed'
    if (Test-Path $migData2) { Remove-Item $migData2 -Recurse -Force }
    New-Item -ItemType Directory -Path $migData2 -Force | Out-Null
    $legacyEmpty = Join-Path $tmp 'legacy-empty'
    New-Item -ItemType Directory -Path $legacyEmpty -Force | Out-Null
    $env:QUMETER_DATA_DIR = $migData2
    $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $migData2 -LegacyRoots @($legacyEmpty)
    Assert-True ((Get-Content (Join-Path $migData2 'e-automate.mapping.json') -Raw -Encoding UTF8) -match 'PACKAGE-DEFAULT') 'seeds package mapping when no legacy mapping exists'

    # Omitting -LegacyRoots must discover roots as individual string paths (not a nested List).
    $discovered = @(Get-QmLegacyDataRoots)
    foreach ($dr in $discovered) {
        Assert-True ($dr -is [string]) 'Get-QmLegacyDataRoots yields string paths'
        Assert-True ([System.IO.Path]::IsPathRooted($dr)) 'discovered legacy root is rooted'
    }
    $autoMig = Join-Path $tmp 'auto-mig-data'
    if (Test-Path $autoMig) { Remove-Item $autoMig -Recurse -Force }
    New-Item -ItemType Directory -Path $autoMig -Force | Out-Null
    $discoveredLegacy = Join-Path $env:USERPROFILE 'QuMeterAuto'
    $createdDiscovered = $false
    $wroteDiscoveredMarker = $false
    $prevDiscoveredMarker = $null
    $markerName = 'mps-import.json'
    try {
        if (-not (Test-Path -LiteralPath $discoveredLegacy)) {
            New-Item -ItemType Directory -Path $discoveredLegacy -Force | Out-Null
            $createdDiscovered = $true
        }
        # Use mps-import.json so an existing %USERPROFILE%\QuMeter\settings.json cannot shadow this marker.
        $discMarker = Join-Path $discoveredLegacy $markerName
        if (Test-Path -LiteralPath $discMarker) {
            $prevDiscoveredMarker = Get-Content -LiteralPath $discMarker -Raw -Encoding UTF8
        } else {
            $wroteDiscoveredMarker = $true
        }
        '{"marker":"auto-legacy-mps"}' | Set-Content -LiteralPath $discMarker -Encoding UTF8
        $env:QUMETER_DATA_DIR = $autoMig
        # Intentionally omit -LegacyRoots so Initialize must call Get-QmLegacyDataRoots.
        $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $autoMig
        Assert-True (Test-Path (Join-Path $autoMig $markerName)) 'omitted LegacyRoots still migrates via discovery'
        Assert-True ((Get-Content (Join-Path $autoMig $markerName) -Raw -Encoding UTF8) -match 'auto-legacy-mps') 'discovered legacy marker migrated'
    } finally {
        $discMarker = Join-Path $discoveredLegacy $markerName
        if ($wroteDiscoveredMarker -and (Test-Path -LiteralPath $discMarker)) {
            Remove-Item -LiteralPath $discMarker -Force -ErrorAction SilentlyContinue
        } elseif ($null -ne $prevDiscoveredMarker) {
            Set-Content -LiteralPath $discMarker -Value $prevDiscoveredMarker -Encoding UTF8
        }
        if ($createdDiscovered -and (Test-Path -LiteralPath $discoveredLegacy)) {
            Remove-Item -LiteralPath $discoveredLegacy -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $env:QUMETER_FORCE_PACKAGED = '0'
    $script:QmPackageProbeDone = $false
    $roData = Join-Path $tmp 'ro-data'
    New-Item -ItemType Directory -Path $roData -Force | Out-Null
    $env:QUMETER_DATA_DIR = $roData
    $roArgs = Get-QmEngineArguments -InstallDir 'C:\Program Files\QuMeter' -DataDir $roData
    Assert-True ($roArgs -match [regex]::Escape((Join-QmWinPath $roData 'config.json'))) 'read-only install engine args use data-dir config'
    Assert-True ($roArgs -match 'QuMeterEngine\.ps1') 'read-only install still invokes engine script'
    $roXml = [xml](New-QmTaskXml -Schedule (Get-QmDefaultConfig).schedule -InstallDir 'C:\Program Files\QuMeter' -DataDir $roData -RunAs CurrentUser -StartDate ([datetime]'2026-11-14'))
    $nsRo = New-Object System.Xml.XmlNamespaceManager($roXml.NameTable); $nsRo.AddNamespace('t','http://schemas.microsoft.com/windows/2004/02/mit/task')
    Assert-Eq $roXml.SelectSingleNode('//t:WorkingDirectory',$nsRo).InnerText $roData 'read-only task working directory is data dir'

    $env:QUMETER_FORCE_PACKAGED = '1'
    $script:QmPackageProbeDone = $false
    Assert-True (Test-QmIsPackaged) 'force packaged flag'
    $pkgData = Join-Path $tmp 'pkg-data'
    New-Item -ItemType Directory -Path $pkgData -Force | Out-Null
    $env:QUMETER_DATA_DIR = $pkgData
    $tx = New-QmTaskXml -Schedule (Get-QmDefaultConfig).schedule -InstallDir 'C:\Packaged\QuMeter' -DataDir $pkgData -RunAs CurrentUser -StartDate ([datetime]'2026-11-14')
    $docPkg = [xml]$tx
    $nsPkg = New-Object System.Xml.XmlNamespaceManager($docPkg.NameTable); $nsPkg.AddNamespace('t','http://schemas.microsoft.com/windows/2004/02/mit/task')
    Assert-Eq $docPkg.SelectSingleNode('//t:Command',$nsPkg).InnerText '%LOCALAPPDATA%\Microsoft\WindowsApps\QuMeter.exe' 'packaged task uses app execution alias'
    Assert-True ($tx -match '--engine') 'packaged task uses --engine'
    Assert-True ($docPkg.SelectSingleNode('//t:Arguments',$nsPkg).InnerText -match [regex]::Escape((Join-QmWinPath $pkgData 'config.json'))) 'packaged task passes data-dir config'
    Assert-Eq $docPkg.SelectSingleNode('//t:WorkingDirectory',$nsPkg).InnerText $pkgData 'packaged task working directory is data dir'
    Assert-True ($tx -notmatch 'powershell\.exe') 'packaged task does not use powershell.exe'
} finally {
    if ($null -eq $prevData -or $prevData -eq '') { Remove-Item Env:\QUMETER_DATA_DIR -ErrorAction SilentlyContinue } else { $env:QUMETER_DATA_DIR = $prevData }
    if ($null -eq $prevForce -or $prevForce -eq '') { Remove-Item Env:\QUMETER_FORCE_PACKAGED -ErrorAction SilentlyContinue } else { $env:QUMETER_FORCE_PACKAGED = $prevForce }
    $script:QmPackageProbeDone = $false
}

Write-Host '=== Safe file-dialog directories ==='
$dlgRoot = Join-Path $tmp 'dlg-safe'
if (Test-Path -LiteralPath $dlgRoot) { Remove-Item -LiteralPath $dlgRoot -Recurse -Force }
New-Item -ItemType Directory -Path $dlgRoot -Force | Out-Null
$safeDir = Join-Path $dlgRoot 'safe-user-folder'
New-Item -ItemType Directory -Path $safeDir -Force | Out-Null
$safeFile = Join-Path $safeDir 'not-a-dir.txt'
'skip' | Set-Content -LiteralPath $safeFile -Encoding UTF8
$missingDir = Join-Path $dlgRoot 'does-not-exist'
$fakeWinApps = Join-Path $dlgRoot 'WindowsApps\FakePkg'
New-Item -ItemType Directory -Path $fakeWinApps -Force | Out-Null
$fakeSys32 = Join-Path $dlgRoot 'Windows\System32'
New-Item -ItemType Directory -Path $fakeSys32 -Force | Out-Null
$fakePf = Join-Path $dlgRoot 'Program Files\QuMeter'
New-Item -ItemType Directory -Path $fakePf -Force | Out-Null
# Real Program Files / Windows roots are also unsafe when they exist on this machine.
$realSys32 = $null
if ($env:SystemRoot) { $realSys32 = Join-Path $env:SystemRoot 'System32' }
$realPf = [Environment]::GetFolderPath('ProgramFiles')
$fakePkgCache = Join-Path $dlgRoot 'AppData\Local\Packages\Fake.Pkg_123\LocalCache\Local\QuMeter'
New-Item -ItemType Directory -Path $fakePkgCache -Force | Out-Null
$fakePkgCacheSlash = $fakePkgCache + '\'

Assert-True (-not (Test-QmIsSafeDialogDirectory -Path '')) 'empty path is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $null)) 'null path is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $missingDir)) 'missing folder is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $safeFile)) 'file path is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $fakeWinApps)) 'WindowsApps path is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path ($fakeWinApps + '\'))) 'WindowsApps path with trailing slash is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $fakeSys32)) 'fake System32-style path is unsafe'
if ($realSys32 -and (Test-Path -LiteralPath $realSys32)) {
    Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $realSys32)) 'real System32 is unsafe'
}
if ($realPf -and (Test-Path -LiteralPath $realPf)) {
    Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $realPf)) 'Program Files is unsafe'
}
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $fakePkgCache)) 'Packages LocalCache path is unsafe'
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $fakePkgCacheSlash)) 'Packages LocalCache trailing slash is unsafe'
Assert-True (Test-QmIsSafeDialogDirectory -Path $safeDir) 'normal temp folder is safe'
Assert-True (Test-QmIsSafeDialogDirectory -Path ($safeDir + '\')) 'safe folder with trailing slash stays safe'

$docs = [Environment]::GetFolderPath('MyDocuments')
$desk = [Environment]::GetFolderPath('Desktop')
$fallbackUnsafe = Get-QmSafeDialogDirectory -Preferred $fakeWinApps
Assert-True (Test-QmIsSafeDialogDirectory -Path $fallbackUnsafe) 'unsafe Preferred yields a safe fallback'
Assert-True ($fallbackUnsafe -ne $fakeWinApps) 'unsafe Preferred is not returned'
Assert-True (
    [string]::Equals($fallbackUnsafe, $docs, [StringComparison]::OrdinalIgnoreCase) -or
    [string]::Equals($fallbackUnsafe, $desk, [StringComparison]::OrdinalIgnoreCase) -or
    [string]::Equals($fallbackUnsafe, $env:USERPROFILE, [StringComparison]::OrdinalIgnoreCase)
) 'unsafe Preferred falls back to Documents, Desktop, or profile'

$fallbackCache = Get-QmSafeDialogDirectory -Preferred $fakePkgCache
Assert-True ($fallbackCache -ne $fakePkgCache) 'LocalCache Preferred is never returned'
Assert-True (Test-QmIsSafeDialogDirectory -Path $fallbackCache) 'LocalCache Preferred fallback is safe'

Assert-Eq (Get-QmSafeDialogDirectory -Preferred $safeDir) $safeDir 'safe Preferred is returned'

$safeData = Join-Path $dlgRoot 'QuMeter'
$safeOut = Join-Path $safeData 'output'
New-Item -ItemType Directory -Path $safeOut -Force | Out-Null
Assert-Eq (Get-QmSafeDialogDirectory -DataDir $safeData) $safeOut 'DataDir with output subfolder returns output'

$pkgDataOnly = Get-QmSafeDialogDirectory -DataDir $fakePkgCache
Assert-True ($pkgDataOnly -ne $fakePkgCache) 'unsafe DataDir is not returned'
Assert-True (-not ($pkgDataOnly -like '*LocalCache*')) 'unsafe DataDir fallback avoids LocalCache'
Assert-True (Test-QmIsSafeDialogDirectory -Path $pkgDataOnly) 'unsafe DataDir fallback is safe'

# Remember-ExportPath only persists when Test-QmIsSafeDialogDirectory accepts the folder.
Assert-True (-not (Test-QmIsSafeDialogDirectory -Path $fakePkgCache)) 'Remember-ExportPath helper rejects unsafe dirs'
Assert-True (Test-QmIsSafeDialogDirectory -Path $safeDir) 'Remember-ExportPath helper accepts safe dirs'

Remove-Item -LiteralPath $dlgRoot -Recurse -Force -ErrorAction SilentlyContinue

Write-Host '=== MPS import mapping ==='
Assert-Eq (Get-QmEditImportMappingButtonText) 'Edit Import Mapping...' 'import mapping button text'
$builtinMap = Get-QmMpsFieldMap
$defaultMapping = Get-DefaultMpsImportMapping
$defaultMap = Get-QmMpsFieldMap -Mapping $defaultMapping
$builtinPairs = New-Object System.Collections.Generic.List[string]
$defaultPairs = New-Object System.Collections.Generic.List[string]
foreach ($k in @($builtinMap.Keys | Sort-Object)) { [void]$builtinPairs.Add("$k=$($builtinMap[$k])") }
foreach ($k in @($defaultMap.Keys | Sort-Object)) { [void]$defaultPairs.Add("$k=$($defaultMap[$k])") }
Assert-Eq ($defaultPairs -join "`n") ($builtinPairs -join "`n") 'default mapping equals built-in map'
Assert-True ($defaultMapping.fields.ContainsKey('ConnectionType') -and $defaultMapping.fields.ContainsKey('ConnectionStatus')) 'default mapping includes connection fields'
Assert-True (@($defaultMapping.fields.Ip) -contains 'network address') 'default mapping includes extended IP aliases'
Assert-True ($defaultMapping.notes -match 'built-in' -and $defaultMapping.notes -match 'Printer Network Id') 'default notes explain additive aliases and give an example'
$mapNames = @(Get-QmUserDataFileNamesForMigration)
Assert-True ($mapNames -contains 'mps-import.mapping.json') 'import mapping file is in the user-data migration list'

$mapRoot = Join-Path $tmp 'import-mapping'
New-Item -ItemType Directory -Path $mapRoot -Force | Out-Null
$mapData = Join-Path $mapRoot 'data'
New-Item -ItemType Directory -Path $mapData -Force | Out-Null
$prevMapData = $env:QUMETER_DATA_DIR
try {
    $env:QUMETER_DATA_DIR = $mapData
    Assert-Eq (Get-QmMpsImportMappingPath) (Join-Path $mapData 'mps-import.mapping.json') 'mapping path resolves under the data dir'
} finally {
    if ($null -eq $prevMapData -or $prevMapData -eq '') { Remove-Item Env:\QUMETER_DATA_DIR -ErrorAction SilentlyContinue } else { $env:QUMETER_DATA_DIR = $prevMapData }
}
Assert-Eq (Get-QmMpsImportMappingPath -DataDir $mapData) (Join-Path $mapData 'mps-import.mapping.json') 'mapping path uses the data dir argument'

$ensured = Ensure-MpsImportMappingFile -Path (Join-Path $mapData 'mps-import.mapping.json')
Assert-True (Test-Path -LiteralPath $ensured) 'Ensure file creates a mapping when missing'
$ensuredObj = Get-Content -LiteralPath $ensured -Raw -Encoding UTF8 | ConvertFrom-Json
Assert-True ($null -ne $ensuredObj.fields.Ip -and $ensuredObj.notes) 'Ensure file writes valid JSON with notes and Ip aliases'
$ensuredRead = Read-MpsImportMapping -Path $ensured
$aliasMismatch = $false
foreach ($field in @($defaultMapping.fields.Keys)) {
    $want = (@(ConvertTo-QmMpsAliasList $defaultMapping.fields[$field]) -join '|')
    $got = (@(ConvertTo-QmMpsAliasList $ensuredRead.fields[$field]) -join '|')
    if ($want -ne $got) { $aliasMismatch = $true }
}
Assert-True (-not $aliasMismatch) 'Ensure file round-trips the built-in aliases'
'{"notes":"keep-me","fields":{"Ip":["Printer Network Id"]}}' | Set-Content -LiteralPath $ensured -Encoding UTF8
Ensure-MpsImportMappingFile -Path $ensured | Out-Null
Assert-True ((Get-Content -LiteralPath $ensured -Raw -Encoding UTF8) -match 'keep-me') 'Ensure does not overwrite an existing mapping file'

$customOnly = @{ notes = 'custom'; fields = @{ Ip = @('Printer Network Id') } }
$csvCustom = "Printer Network Id,Serial Number,Customer`n192.0.2.15,SN0001,Sample Customer A"
$csvBuiltin = "IP Address,Serial Number,Customer`n192.0.2.16,SN0001,Sample Customer A"
$missingAlias = $false
try { Import-QmMpsListFromCsvText -Text $csvCustom | Out-Null } catch { $missingAlias = $true; Assert-True ($_.Exception.Message -match 'no IP address column') 'without the custom alias the header is not an IP column' }
Assert-True $missingAlias 'custom header is not recognized from built-ins alone'
$impCustom = Import-QmMpsListFromCsvText -Text $csvCustom -Mapping $customOnly
Assert-Eq $impCustom.Rows[0].Ip '192.0.2.15' 'custom Ip alias imports the address'
Assert-Eq $impCustom.Rows[0].Serial 'SN0001' 'custom Ip alias still reads serial'
Assert-Eq $impCustom.Rows[0].Customer 'Sample Customer A' 'custom Ip alias still reads customer'
$impStillBuiltin = Import-QmMpsListFromCsvText -Text $csvBuiltin -Mapping $customOnly
Assert-Eq $impStillBuiltin.Rows[0].Ip '192.0.2.16' 'custom alias is additive and built-in ip address still works'
$spaced = @{ notes = 'case'; fields = @{ Ip = @('  Printer   Network Id  ') } }
$csvCase = "printer network id,Serial Number,Customer`n192.0.2.17,SN0001,Sample Customer A"
$impCase = Import-QmMpsListFromCsvText -Text $csvCase -Mapping $spaced
Assert-Eq $impCase.Rows[0].Ip '192.0.2.17' 'alias match ignores case and extra spaces'

$unknownPath = Join-Path $mapRoot 'unknown.json'
@'
{
  "notes": "extra",
  "fields": {
    "Ip": ["Printer Network Id"],
    "NotARealField": ["mystery header"]
  }
}
'@ | Set-Content -LiteralPath $unknownPath -Encoding UTF8
$unknownRead = Read-MpsImportMapping -Path $unknownPath
Assert-True (-not $unknownRead.fields.ContainsKey('NotARealField')) 'unknown field is ignored'
Assert-Eq (@(ConvertTo-QmMpsAliasList $unknownRead.fields.Ip) -join '|') 'Printer Network Id' 'known field aliases are kept when an unknown field is present'
$csvUnknown = "mystery header,Serial Number,Customer`n192.0.2.18,SN0001,Sample Customer A"
$unknownThrew = $false
try { Import-QmMpsListFromCsvText -Text $csvUnknown -MappingPath $unknownPath | Out-Null } catch { $unknownThrew = $true; Assert-True ($_.Exception.Message -match 'no IP address column') 'unknown field is not used as an IP column' }
Assert-True $unknownThrew 'unknown header does not satisfy the IP column requirement'
$impUnknownOk = Import-QmMpsListFromCsvText -Text $csvCustom -MappingPath $unknownPath
Assert-Eq $impUnknownOk.Rows[0].Ip '192.0.2.15' 'known custom alias still works beside an unknown field'
Assert-Eq (Get-QmMpsImportMappingWarning) '' 'a valid mapping file does not warn'

$badPath = Join-Path $mapRoot 'bad.json'
'not json {' | Set-Content -LiteralPath $badPath -Encoding UTF8
$badThrew = $false
$impBad = $null
try { $impBad = Import-QmMpsListFromCsvText -Text $csvBuiltin -MappingPath $badPath } catch { $badThrew = $true }
Assert-True (-not $badThrew) 'malformed JSON falls back to defaults without throwing'
Assert-Eq $impBad.Rows[0].Ip '192.0.2.16' 'malformed JSON still imports with built-in aliases'
$badWarn = Get-QmMpsImportMappingWarning
Assert-True ($badWarn -and ($badWarn -match [regex]::Escape($badPath)) -and ($badWarn -notmatch "`n")) 'malformed JSON warning names the file on one line'
$emptyPath = Join-Path $mapRoot 'empty.json'
[System.IO.File]::WriteAllText($emptyPath, '   ')
$emptyThrew = $false
try { Import-QmMpsListFromCsvText -Text $csvBuiltin -MappingPath $emptyPath | Out-Null } catch { $emptyThrew = $true }
Assert-True (-not $emptyThrew) 'empty mapping file falls back without throwing'
Assert-True ((Get-QmMpsImportMappingWarning) -match [regex]::Escape($emptyPath)) 'empty mapping file warning names the file'
$blankObj = Join-Path $mapRoot 'blank-object.json'
'{}' | Set-Content -LiteralPath $blankObj -Encoding UTF8
$blankThrew = $false
try { Import-QmMpsListFromCsvText -Text $csvBuiltin -MappingPath $blankObj | Out-Null } catch { $blankThrew = $true }
Assert-True (-not $blankThrew) 'empty JSON object falls back without throwing'
Assert-True ((Get-QmMpsImportMappingWarning) -match [regex]::Escape($blankObj)) 'empty JSON object warning names the file'

$quoteMap = Get-DefaultMpsImportMapping
$quoteMap.fields.Ip = @('Printer "Network" Id')
$quotePath = Join-Path $mapRoot 'quote.json'
Save-MpsImportMapping -Mapping $quoteMap -Path $quotePath
$quoteRead = Read-MpsImportMapping -Path $quotePath
Assert-True ((@(ConvertTo-QmMpsAliasList $quoteRead.fields.Ip) -contains 'Printer "Network" Id')) 'Save then Read keeps an alias that contains quotes'

$rng = New-Object System.Random 2288
$knownFields = @($defaultMapping.fields.Keys | Sort-Object)
$roundOk = $true
$roundDetail = ''
for ($trial = 1; $trial -le 25; $trial++) {
    $mapping = Get-DefaultMpsImportMapping
    $mapping.notes = "trial $trial"
    foreach ($field in $knownFields) {
        $n = 1 + $rng.Next(0, 4)
        $aliases = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $n; $i++) {
            $wordCount = 1 + $rng.Next(0, 3)
            $words = @()
            for ($w = 0; $w -lt $wordCount; $w++) {
                $len = 2 + $rng.Next(0, 6)
                $chars = New-Object System.Text.StringBuilder
                for ($c = 0; $c -lt $len; $c++) { [void]$chars.Append([char](97 + $rng.Next(0, 26))) }
                $words += $chars.ToString()
            }
            [void]$aliases.Add(($words -join ' '))
        }
        $mapping.fields[$field] = @($aliases.ToArray())
    }
    $roundPath = Join-Path $mapRoot ("round-{0}.json" -f $trial)
    Save-MpsImportMapping -Mapping $mapping -Path $roundPath
    $loaded = Read-MpsImportMapping -Path $roundPath
    $again = Read-MpsImportMapping -Path $roundPath
    if ([string]$loaded.notes -ne [string]$mapping.notes) { $roundOk = $false; $roundDetail = "trial $trial notes"; break }
    foreach ($field in $knownFields) {
        $want = (@(ConvertTo-QmMpsAliasList $mapping.fields[$field]) -join '|')
        $got = (@(ConvertTo-QmMpsAliasList $loaded.fields[$field]) -join '|')
        $gotAgain = (@(ConvertTo-QmMpsAliasList $again.fields[$field]) -join '|')
        if ($want -ne $got -or $got -ne $gotAgain) { $roundOk = $false; $roundDetail = "trial $trial $field"; break }
    }
    if (-not $roundOk) { break }
}
Assert-True $roundOk "Save then Read keeps random alias lists for 25 seeded trials ($roundDetail)"

$usbCsv = "IP Address,Customer,Serial Number,Connection Type,Connection Status`n192.0.2.21,Sample Customer A,SN0001,USB,`n"
$usbMap = Get-DefaultMpsImportMapping
$usbMap.fields.Ip = @(@(ConvertTo-QmMpsAliasList $usbMap.fields.Ip) + @('Printer Network Id'))
$impUsbMap = Import-QmMpsListFromCsvText -Text $usbCsv -Mapping $usbMap
Assert-Eq $impUsbMap.Rows[0].Ip '192.0.2.21' 'custom mapping still reads a built-in IP column'
Assert-Eq $impUsbMap.Rows[0].ConnectionType 'USB' 'custom mapping does not disturb Connection type'
Assert-True ($impUsbMap.Rows[0].IsUsb) 'custom mapping still flags a USB connection'
Assert-Eq (Get-QmMpsRowClassification $impUsbMap.Rows[0]) 'usb' 'custom mapping still classifies USB rows'
$usbKey = Get-QmMpsRowKey $impUsbMap.Rows[0]
$usbEdit = Update-QmMpsImportRow -Import $impUsbMap -RowKey $usbKey -Fields @{ Ip = '192.0.2.22'; Customer = 'Sample Customer A'; Brand = 'Brand A'; Model = 'Model A'; Serial = 'SN0001'; AssetNumber = 'A1'; SystemName = 'host-a'; ConnectionType = 'USB'; ConnectionStatus = '' }
Assert-True $usbEdit.Ok 'edit-dialog helper still accepts a row imported with a custom mapping'
Assert-Eq $usbEdit.Row.Ip '192.0.2.22' 'edit-dialog helper updates IP'
Assert-Eq $usbEdit.Row.ConnectionType 'USB' 'edit-dialog helper keeps Connection type'
Assert-Eq $usbEdit.Row.ConnectionStatus '' 'edit-dialog helper keeps Connection status'
Assert-True $usbEdit.Row.IsUsb 'edit-dialog helper still sets the USB flag'

$xlsxMapRows = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $xlsxMapRows @('Title')
Add-QuXlsxRow $xlsxMapRows @('Printer Network Id','Serial Number','Customer','Connection Type','Connection Status')
Add-QuXlsxRow $xlsxMapRows @('192.0.2.40','SN0001','Sample Customer A','Network','Connected')
$xlsxNotes = New-Object System.Collections.Generic.List[object]
Add-QuXlsxRow $xlsxNotes @('Notes')
Add-QuXlsxRow $xlsxNotes @('nothing to import')
$xlsxMapPath = Join-Path $mapRoot 'custom-header.xlsx'
Write-QuXlsx -Path $xlsxMapPath -Sheets @(
    @{ Name = 'Notes'; Rows = $xlsxNotes.ToArray() }
    @{ Name = 'Fleet'; Rows = $xlsxMapRows.ToArray() }
)
$xlsxMap = @{ notes = 'xlsx'; fields = @{ Ip = @('Printer Network Id') } }
$impXlsxMap = Import-QmMpsList -Path $xlsxMapPath -Mapping $xlsxMap
Assert-Eq $impXlsxMap.SheetName 'Fleet' 'xlsx import uses the sheet that matches the custom alias'
Assert-Eq $impXlsxMap.Rows[0].Ip '192.0.2.40' 'xlsx import reads an IP from the custom alias'
Assert-Eq $impXlsxMap.Rows[0].ConnectionType 'Network' 'xlsx import still reads Connection type'
Assert-Eq $impXlsxMap.Rows[0].ConnectionStatus 'Connected' 'xlsx import still reads Connection status'
Assert-True (-not $impXlsxMap.Rows[0].IsUsb) 'a network connection is not marked USB'

$seedLegacy = Join-Path $mapRoot 'legacy'
$seedData = Join-Path $mapRoot 'seed-data'
$seedApp = Join-Path $mapRoot 'seed-app'
New-Item -ItemType Directory -Path $seedLegacy -Force | Out-Null
New-Item -ItemType Directory -Path $seedData -Force | Out-Null
New-Item -ItemType Directory -Path $seedApp -Force | Out-Null
'{"notes":"legacy-import","fields":{"Ip":["Printer Network Id"]}}' | Set-Content (Join-Path $seedLegacy 'mps-import.mapping.json') -Encoding UTF8
$prevSeed = $env:QUMETER_DATA_DIR
try {
    $env:QUMETER_DATA_DIR = $seedData
    $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $seedData -LegacyRoots @($seedLegacy)
    $migrated = Get-Content (Join-Path $seedData 'mps-import.mapping.json') -Raw -Encoding UTF8
    Assert-True ($migrated -match 'legacy-import') 'legacy import mapping is migrated and not replaced by the generated default'
    $freshData = Join-Path $mapRoot 'fresh-data'
    New-Item -ItemType Directory -Path $freshData -Force | Out-Null
    $env:QUMETER_DATA_DIR = $freshData
    $null = Initialize-QmDataDir -AppDir $seedApp -DataDir $freshData -LegacyRoots @()
    $freshFile = Join-Path $freshData 'mps-import.mapping.json'
    Assert-True (Test-Path -LiteralPath $freshFile) 'data dir init creates an import mapping file when none exists'
    $freshObj = Get-Content -LiteralPath $freshFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($freshObj.notes -match 'built-in') 'generated import mapping documents built-in aliases'
} finally {
    if ($null -eq $prevSeed -or $prevSeed -eq '') { Remove-Item Env:\QUMETER_DATA_DIR -ErrorAction SilentlyContinue } else { $env:QUMETER_DATA_DIR = $prevSeed }
}

Write-Host ''
Write-Host "Results: $($script:passed) passed, $($script:failed) failed"
if ($script:failed -gt 0) { exit 1 }
