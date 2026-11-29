param([string]$EmbeddedBatPath = '')

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $EmbeddedBatPath) { $EmbeddedBatPath = Join-Path $root 'dist\Asan_PC_NetConfig.bat' }
$EmbeddedBatPath = [IO.Path]::GetFullPath($EmbeddedBatPath)

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ($Actual -cne $Expected) { throw "$Name expected [$Expected], got [$Actual]." }
    Write-Host "[PASS] $Name"
}

foreach ($module in '00_config.ps1', '10_db_engine.ps1', '20_netclient6.ps1', '30_network_wifi.ps1', '40_ipv4_3062.ps1') {
    $source = [IO.File]::ReadAllText((Join-Path $root "src\$module"), [Text.Encoding]::UTF8)
    . ([scriptblock]::Create($source))
}
# Load function definitions without entering the interactive dashboard.
$tokens = $errors = $null
$source = [IO.File]::ReadAllText((Join-Path $root 'src\50_workflows.ps1'), [Text.Encoding]::UTF8)
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors) { throw ($errors -join "`n") }
foreach ($definition in $ast.EndBlock.Statements) {
    if ($definition -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($definition.Extent.Text))
    }
}

Assert-Equal (Test-AsanAssetName 'C240123H3_').Category 'RECYCLE' 'C24 H3'
Assert-Equal (Test-AsanAssetName 'C130123H3').Category 'DISPOSAL' 'C13 H3'
Assert-Equal (Test-AsanAssetName 'C140123H3').Category 'DISPOSAL' 'C14 H3'
Assert-Equal (Test-AsanAssetName 'C140123HD').Category 'DISPOSAL' 'HD'
Initialize-Nc6Win32Probe
Assert-Equal ([bool]('Nc6Win32Probe' -as [type])) $true 'NetClient6 probe compiles with C# 5.0'
if (-not [IO.File]::Exists('C:\Program Files (x86)\NetClient6\n6clientui.exe') -and
    -not (Get-Process -Name n6clientui -ErrorAction SilentlyContinue)) {
    $empty = Get-NetClient6Info
    Assert-Equal @($empty.PSObject.Properties | Where-Object Value).Count 0 'NetClient6 missing returns empty values'
    Assert-Equal @($empty.PSObject.Properties).Count 12 'NetClient6 empty result retains all fields'
}
Assert-Equal (Get-PreferredOldAssetName 'DESKTOP-TEST' 'C240123H3_') 'C240123H3' 'NetClient6 supplies a nonstandard computer name'
Assert-Equal (Get-PreferredOldAssetName 'C140123HD' 'C240123H3') 'C140123HD' 'Standard computer name takes precedence'
Assert-Equal (Import-EmbeddedAssetDB $EmbeddedBatPath) $true 'Embedded database loaded in memory'
Assert-Equal $script:AssetByOldId.Count 9846 'Embedded record count'
Assert-Equal @($script:AssetByOldId.Values | Where-Object NewID).Count 5082 'Embedded replacement count'
$duplicates = @($script:AssetByIp.GetEnumerator() | Where-Object { $_.Value.Count -gt 1 })
Assert-Equal $duplicates.Count 216 'Duplicate IP count'
$duplicate = $duplicates[0]
$match = Find-AssetRecord -IpAddress $duplicate.Key
Assert-Equal $match.Found $false 'Duplicate IP requires selection'
Assert-Equal $match.Candidates.Count $duplicate.Value.Count 'All candidates returned'
$single = @($script:AssetByIp.GetEnumerator() | Where-Object { $_.Value.Count -eq 1 })[0]
Assert-Equal (Find-AssetRecord -IpAddress $single.Key).Record.OldID $single.Value[0].OldID 'Unique IP matched automatically'
Assert-Equal (Find-AssetRecord -OldId ($duplicate.Value[0].OldID + '_') -IpAddress $duplicate.Key).Record.OldID $duplicate.Value[0].OldID 'Normalized ID takes priority over duplicate IP'

# Restrict search paths to isolated fixtures so machine CSVs do not affect precedence tests.
& {
    $fixture = Join-Path $PSScriptRoot ('test-db-' + [guid]::NewGuid().ToString('N'))
    $override = Join-Path $fixture 'Asan_AssetDB.csv'
    $raw = Join-Path $fixture 'sample-작업대상목록.csv'
    $StageDir = $fixture
    $OriginalLaunchDir = ''
    $SelfBatPath = $EmbeddedBatPath

    function Test-Path {
        param([string]$LiteralPath, [string]$PathType = 'Any')
        return ($LiteralPath.StartsWith($fixture, [StringComparison]::OrdinalIgnoreCase) -and
            (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType))
    }
    [void][IO.Directory]::CreateDirectory($fixture)
    try {
        [IO.File]::WriteAllText($raw, "관리번호,IP`r`nC130123H3,192.0.2.5", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($override, "OldID,NewID,Dept,Location,DB_IP`r`nC240123H3,,A,1,192.0.2.4`r`nC140123HD,C260123D8,B,2,192.0.2.4", [Text.Encoding]::UTF8)
        Load-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'EXTERNAL_CSV' 'External override has priority'
        & {
            function Read-Host { '2' }
            $selected = Select-AssetDbMatch -IpAddress '192.0.2.4'
            Assert-Equal $selected.Record.OldID 'C140123HD' 'Explicit duplicate candidate selected'
        }
        [IO.File]::Delete($override)
        Load-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'EMBEDDED_DB' 'Embedded database precedes raw fallback'
        $SelfBatPath = ''
        Load-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'RAW_CSV' 'Raw CSV fallback loaded'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.5').Record.OldID 'C130123H3' 'Raw IP indexed'
    } finally {
        [IO.File]::Delete($override)
        [IO.File]::Delete($raw)
        [IO.Directory]::Delete($fixture)
    }
}

# Exercise sparse, two-row XLSX headers, shared strings and both replacement columns.
& {
    Add-Type -AssemblyName System.IO.Compression
    $xlsx = Join-Path ([IO.Path]::GetTempPath()) ('AsanDbTest-' + [guid]::NewGuid().ToString('N') + '.xlsx')
    $base = Join-Path $PSScriptRoot ('test-batch-' + [guid]::NewGuid().ToString('N'))
    $bat = "$base.bat"
    $backup = $null
    $desktopBat = "$base-desktop.bat"
    $csvPath = "$base-야간.csv"
    $office = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
    $main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
    $package = 'http://schemas.openxmlformats.org/package/2006/relationships'
    $contentTypes = 'http://schemas.openxmlformats.org/package/2006/content-types'
    $sheetType = 'application/vnd.openxmlformats-officedocument.spreadsheetml'
    $inline = '<c r="{0}" t="inlineStr"><is><t>{1}</t></is></c>'
    $day = @(
        '<row r="1"><c r="A1" t="s"><v>0</v></c></row>'
        '<row r="2">' + ($inline -f 'B2', '신규 관리번호') + ($inline -f 'C2', '사용부서(소)') +
            ($inline -f 'D2', '설치장소') + ($inline -f 'E2', 'IP') + '</row>'
        '<row r="3">' + ($inline -f 'A3', 'C240123H3_') + ($inline -f 'B3', '26.07.22') +
            ($inline -f 'C3', '주간 부서') + ($inline -f 'AN3', 'C260123D8_') + '</row>'
        '<row r="4">' + ($inline -f 'A4', 'C140123H3') + ($inline -f 'B4', '2026-08-19') +
            ($inline -f 'E4', '확인불가') + '</row>'
    ) -join ''
    $night = @(
        '<row r="1">' + ($inline -f 'E1', '교체작업필요사항') + '</row>'
        '<row r="2">' + ($inline -f 'A2', '관리번호') + ($inline -f 'B2', '신규 관리번호') +
            ($inline -f 'C2', '설치장소') + ($inline -f 'D2', 'IP') + ($inline -f 'F2', '신규 관리번호') + '</row>'
        '<row r="3">' + ($inline -f 'A3', 'C240123H3') + ($inline -f 'C3', '야간 위치, 2층') +
            ($inline -f 'D3', '192.0.2.5') + '</row>'
        '<row r="4">' + ($inline -f 'A4', 'C130123HD') + '<c r="B4"><v>46253</v></c>' +
            ($inline -f 'D4', '192.0.2.5') + ($inline -f 'F4', 'C260321D8_') + '</row>'
    ) -join ''
    try {
        $file = [IO.File]::Open($xlsx, [IO.FileMode]::CreateNew)
        try {
            $zip = [IO.Compression.ZipArchive]::new($file, [IO.Compression.ZipArchiveMode]::Create, $true)
            try {
                $entries = @{
                    '[Content_Types].xml' = "<Types xmlns='$contentTypes'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Default Extension='xml' ContentType='application/xml'/><Override PartName='/xl/workbook.xml' ContentType='$sheetType.sheet.main+xml'/><Override PartName='/xl/worksheets/day.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/worksheets/night.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/worksheets/excluded.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/sharedStrings.xml' ContentType='$sheetType.sharedStrings+xml'/></Types>"
                    '_rels/.rels' = "<Relationships xmlns='$package'><Relationship Id='workbook' Type='$office/officeDocument' Target='xl/workbook.xml'/></Relationships>"
                    'xl/workbook.xml' = "<workbook xmlns='$main' xmlns:r='$office'><sheets><sheet name='야간 작업대상목록' sheetId='2' r:id='night'/><sheet name='주간 작업대상목록' sheetId='1' r:id='day'/><sheet name='주간 작업대상목록 XXXX사용안함XXXX' sheetId='3' r:id='excluded'/></sheets></workbook>"
                    'xl/_rels/workbook.xml.rels' = "<Relationships xmlns='$package'><Relationship Id='day' Type='$office/worksheet' Target='worksheets/day.xml'/><Relationship Id='night' Type='$office/worksheet' Target='/xl/worksheets/night.xml'/><Relationship Id='excluded' Type='$office/worksheet' Target='worksheets/excluded.xml'/><Relationship Id='strings' Type='$office/sharedStrings' Target='sharedStrings.xml'/></Relationships>"
                    'xl/worksheets/day.xml' = "<worksheet xmlns='$main'><sheetData>$day</sheetData></worksheet>"
                    'xl/worksheets/night.xml' = "<worksheet xmlns='$main'><sheetData>$night</sheetData></worksheet>"
                    'xl/worksheets/excluded.xml' = "<worksheet xmlns='$main'><sheetData>$($day.Replace('C240123H3','C240999H3'))</sheetData></worksheet>"
                    'xl/sharedStrings.xml' = "<sst xmlns='$main'><si><r><t>관리</t></r><r><t>번호</t></r></si></sst>"
                }
                foreach ($part in $entries.GetEnumerator()) {
                    $writer = [IO.StreamWriter]::new($zip.CreateEntry($part.Key).Open())
                    try { $writer.Write($part.Value) } finally { $writer.Dispose() }
                }
            } finally { $zip.Dispose() }
        } finally { $file.Dispose() }

        $records = Import-AssetDbUpdateFiles -Paths $xlsx
        Assert-Equal $records.Count 3 'XLSX merges shifts and skips disabled sheet'
        Assert-Equal $records['C240123H3'].NewID 'C260123D8' 'XLSX day alternate column and underscore'
        Assert-Equal $records['C240123H3'].ReissuedFlag $true 'XLSX replacement underscore sets reissue'
        Assert-Equal $records['C240123H3'].Dept '주간 부서' 'XLSX merge preserves day department'
        Assert-Equal $records['C240123H3'].Location '야간 위치, 2층' 'XLSX merge fills night location'
        Assert-Equal $records['C240123H3'].DB_IP '192.0.2.5' 'XLSX merge fills night IP'
        Assert-Equal $records['C140123H3'].NewID '' 'XLSX date text removed'
        Assert-Equal $records['C140123H3'].DB_IP '' 'XLSX invalid IP removed'
        Assert-Equal $records['C130123HD'].NewID 'C260321D8' 'XLSX numeric date replaced by night auxiliary column'

        [IO.File]::WriteAllText($csvPath, "관리번호,교체작업필요사항/신규 관리번호`r`nC140123HD_,C260101D8_", [Text.Encoding]::GetEncoding(949))
        Assert-Equal (Import-AssetDbUpdateFiles -Paths $csvPath)['C140123HD'].NewID 'C260101D8' 'CP949 raw CSV uses the auxiliary column'
        [IO.File]::WriteAllText($csvPath, "OldID,NewID,Dept`r`nC240123H3_,C260200D8_,`"외래, 진료`"", [Text.Encoding]::UTF8)
        Assert-Equal (Import-AssetDbUpdateFiles -Paths $csvPath)['C240123H3'].Dept '외래, 진료' 'Clean CSV preserves quoted department'

        $marker = '##__POWERSHELL_' + 'PAYLOAD__'
        $template = "@echo off`r`n$marker`r`nWrite-Host test`r`n"
        [IO.File]::WriteAllText($bat, $template, [Text.UTF8Encoding]::new($false))
        $OriginalSelfPath = $bat
        $result = Save-AssetDbUpdate -Records $records
        $backup = $result.BackupPath
        Assert-Equal $result.Path $bat 'Fixed original is updated in place'
        Assert-Equal ([IO.File]::ReadAllText($backup)) $template 'Atomic replacement backs up original batch'
        Write-AssetDbBatch -SourcePath $bat -TargetPath $desktopBat -Records $records
        Write-AssetDbBatch -SourcePath $bat -TargetPath $desktopBat -Records $records
        Set-AsanAssetDbRecords @{}
        Assert-Equal (Import-EmbeddedAssetDB -BatPath $desktopBat) $true 'Updated batch DB reloads from RAM'
        Assert-Equal $script:AssetByOldId['C240123H3'].Location '야간 위치, 2층' 'Updated batch preserves quoted CSV fields'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.5').Candidates.Count 2 'Updated batch retains duplicate IP choices'

        & {
            $OriginalSelfPath = '\\test.invalid\share\original.bat'
            $SelfBatPath = $bat
            function Test-FixedAssetDbPath { param($Path) return $Path -notlike '\\*' }
            function Write-AssetDbBatch {
                param($SourcePath, $TargetPath, $BackupPath, $Records)
                Assert-Equal $SourcePath $bat 'Network original uses local staged batch'
                Assert-Equal (Split-Path -Leaf $TargetPath) "Asan_PC_NetConfig_Updated_$(Get-Date -Format 'yyyyMMdd').bat" 'Network original exports dated desktop batch'
                Assert-Equal $BackupPath '' 'Desktop export has no original backup'
            }
            $null = Save-AssetDbUpdate -Records $records
        }

        & {
            [IO.File]::WriteAllText($xlsx, 'invalid ZIP signature')
            function Read-AssetWorkbookWithExcel { param($Path) return @{ Invoked = $Path } }
            Assert-Equal (Read-AssetDbWorkbook -Path $xlsx).Invoked $xlsx 'Invalid ZIP dispatches to Excel fallback'
        }
    } finally {
        foreach ($path in $xlsx, $bat, $backup, $desktopBat, $csvPath) { if ($path) { [IO.File]::Delete($path) } }
    }
}

# Replace every network operation exercised below with a local mock.
function netsh.exe {}
function Set-NetIPInterface {}
function Get-NetIPAddress { [pscustomobject]@{ IPAddress = $testIp; AddressState = $script:addressStates.Dequeue() } }
function Remove-NetIPAddress {}
function Get-NetRoute {}
function Remove-NetRoute {}
function New-NetIPAddress {}
function Set-DnsClientServerAddress {}
function Get-CimInstance {}
function Set-ItemProperty {}
function Get-AsanNetAdapter { $testNic }
function Get-NetIPConfiguration { [pscustomobject]@{ IPv4DefaultGateway = [pscustomobject]@{ NextHop = $testGw } } }
function Get-DnsClientServerAddress { [pscustomobject]@{ ServerAddresses = @($FixedDnsPrimary, $FixedDnsSecond) } }
function Get-AdapterRegistryIPv4 {
    [pscustomobject]@{ EnableDHCP = 0; IP = $testIp; Subnet = $FixedSubnetMask; Gateway = $testGw; DNS = "$FixedDnsPrimary,$FixedDnsSecond" }
}
function Get-WifiConnectionInfo { [pscustomobject]@{ SSID = $TargetWifiSSID; Connected = $true } }
function Invoke-NativeCommandCP949 { throw 'Unexpected native command.' }
function Disable-NetAdapter { $script:steps.Add('Disable') }
function Enable-NetAdapter { $script:steps.Add('Enable') }
function Start-Sleep { param([int]$Milliseconds, [int]$Seconds) $script:steps.Add("Wait:$Milliseconds/$Seconds") }
function Read-Host { $script:answers.Dequeue() }

$testNic = [pscustomobject]@{ ifIndex = 42; Name = 'Test Ethernet'; Status = 'Up' }
$testIp = '192.0.2.42'
$testGw = '192.0.2.1'
$script:steps = New-Object System.Collections.Generic.List[string]
$script:addressStates = New-Object System.Collections.Generic.Queue[string]
foreach ($state in 'Preferred', 'Preferred', 'Preferred', 'Tentative', 'Duplicate') {
    $script:addressStates.Enqueue($state)
}
Assert-Equal (Apply-And-Verify-IPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -IsWifi $true) $false 'Tentative address is polled and duplicate IP fails verification'

$script:steps.Clear()
$script:answers = New-Object System.Collections.Generic.Queue[string]
$script:answers.Enqueue('B')
function New-Object {
    param([string]$TypeName)
    if ($TypeName -ne 'System.Net.NetworkInformation.Ping') { throw "Unexpected object $TypeName" }
    $ping = [pscustomobject]@{}
    $ping | Add-Member ScriptMethod Send {
        param($Address, $Timeout)
        $script:steps.Add("Ping:$Address/$Timeout")
        $status = if ($script:steps.Contains('Enable')) { 'Success' } else { 'TimedOut' }
        [pscustomobject]@{ Status = $status }
    }
    $ping | Add-Member ScriptMethod Dispose {}
    return $ping
}
function Show-Asan3062Card { $script:steps.Add('Card') }
Assert-Equal (Invoke-AsanActivationCheck -Nic $testNic -IpAddress $testIp -Gateway $testGw) $true 'B retries after ping failure'
$pings = "Ping:$testGw/1000,Ping:$FixedDnsPrimary/1000,Ping:$BackupServerIp/1000"
Assert-Equal ($script:steps -join ',') "$pings,Card,Disable,Wait:1500/0,Enable,Wait:0/4,$pings" 'One 1000 ms ping per target before and after reset'
$script:steps.Clear()
$script:steps.Add('Enable')
Assert-Equal (Invoke-AsanActivationCheck -Nic $testNic -IpAddress $testIp -Gateway $testGw) $true 'Successful activation continues immediately'
Assert-Equal ($script:steps -join ',') "Enable,$pings" 'Successful pings skip card and reset'
