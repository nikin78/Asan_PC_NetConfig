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

foreach ($module in '00_config.ps1', '10_db_engine.ps1', '30_network_wifi.ps1', '40_ipv4_3062.ps1') {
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
