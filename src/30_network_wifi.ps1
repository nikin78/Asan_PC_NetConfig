[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive messages belong on the host stream.')]
param()

# ============================================================================
# 어댑터 분류 및 엄격 필터링 (블루투스/가상/VPN 완전 제외, 유선/무선 구분)
# ============================================================================
function Test-IsExcludedAdapter {
    param($Nic)
    if (-not $Nic) { return $true }
    $pm = [string]$Nic.NdisPhysicalMedium
    if ($pm -match '(?i)Bluetooth') { return $true }
    if ([string]$Nic.Name -match $ExcludedNicPattern) { return $true }
    if ([string]$Nic.InterfaceDescription -match $ExcludedNicPattern) { return $true }
    if ([string]$Nic.PnPDeviceID -match '(?i)^BTH\\|^BTHENUM\\|^ROOT\\|^SWD\\') { return $true }
    if ([string]$Nic.MediaType -match '(?i)Bluetooth') { return $true }
    return $false
}

function Get-AdapterConnectionType {
    param($Nic)
    if (-not $Nic) { return 'UNKNOWN' }
    if ([string]$Nic.NdisPhysicalMedium -eq 'Native802_11' -or [int]$Nic.InterfaceType -eq 71 -or [string]$Nic.MediaType -match '(?i)802\.11') {
        return 'WIFI'
    }
    if ([string]$Nic.Name -match '(?i)wi-?fi|wlan|무선' -or [string]$Nic.InterfaceDescription -match '(?i)wi-?fi|wireless|802\.11|wlan|무선') {
        return 'WIFI'
    }
    return 'WIRED'
}

function Get-AsanDotNetAdapter {
    try {
        $adapters = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
    } catch { return }
    foreach ($adapter in $adapters) {
        if ($adapter.NetworkInterfaceType -notin @('Ethernet', 'GigabitEthernet', 'FastEthernetFx', 'FastEthernetT', 'Ethernet3Megabit', 'Wireless80211')) { continue }
        try {
            $ipv4 = $adapter.GetIPProperties().GetIPv4Properties()
            if (-not $ipv4) { continue }
            [pscustomobject]@{
                ifIndex = $ipv4.Index
                Name = $adapter.Name
                Status = if ($adapter.OperationalStatus -eq 'Down') { 'Disconnected' } else { [string]$adapter.OperationalStatus }
                InterfaceDescription = $adapter.Description
                InterfaceType = [int]$adapter.NetworkInterfaceType
                InterfaceGuid = $adapter.Id
                MacAddress = $adapter.GetPhysicalAddress().ToString()
                DotNetAdapter = $true
            }
        } catch { Write-Verbose $_.Exception.Message }
    }
}

function Get-AsanNetAdapter {
    param([int]$InterfaceIndex)
    try {
        $nic = Get-NetAdapter -InterfaceIndex $InterfaceIndex -ErrorAction Stop
        if ($nic) { return $nic }
    } catch { Write-Verbose $_.Exception.Message }
    return @(Get-AsanDotNetAdapter | Where-Object { $_.ifIndex -eq $InterfaceIndex })[0]
}

function Get-AsanDotNetIPv4 {
    param($Nic)
    try {
        $guid = ([string]$Nic.InterfaceGuid).Trim('{}')
        if (-not $guid) { return }
        $adapter = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { $_.Id.Trim('{}') -ieq $guid })[0]
        if ($adapter) {
            $properties = $adapter.GetIPProperties()
            $ipv4 = $properties.GetIPv4Properties()
            return [pscustomobject]@{
                IsDhcp = if ($ipv4) { $ipv4.IsDhcpEnabled } else { $null }
                Addresses = @($properties.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object {
                    [pscustomobject]@{
                        IPAddress = $_.Address.ToString()
                        AddressState = $_.DuplicateAddressDetectionState
                        SubnetMask = if ($_.IPv4Mask) { $_.IPv4Mask.ToString() } else { '' }
                    }
                })
                Gateway = @($properties.GatewayAddresses.Address | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })[0]
                Dns = @($properties.DnsAddresses | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })
            }
        }
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-ValidAsanAdapter {
    param([ValidateSet('ALL','WIRED','WIFI')][string]$TypeFilter = 'ALL')

    $rawNics = @()
    try {
        $rawNics = @(Get-NetAdapter -Physical -ErrorAction Stop)
        if ($rawNics.Count -eq 0) { $rawNics = @(Get-NetAdapter -ErrorAction Stop) }
    } catch { Write-Verbose $_.Exception.Message }
    if ($rawNics.Count -eq 0) { $rawNics = @(Get-AsanDotNetAdapter) }

    $valid = @($rawNics | Where-Object { -not (Test-IsExcludedAdapter -Nic $_) })
    if ($TypeFilter -ne 'ALL') {
        $valid = @($valid | Where-Object { (Get-AdapterConnectionType -Nic $_) -eq $TypeFilter })
    }

    return @($valid | Sort-Object @{Expression={if ($_.Status -eq 'Up') {0} else {1}}}, @{Expression={if ((Get-AdapterConnectionType -Nic $_) -eq 'WIRED') {0} else {1}}}, Name)
}

function Get-TargetNetAdapter {
    param([ValidateSet('AUTO','WIRED','WIFI')][string]$PreferredType = 'AUTO')

    if ($PreferredType -eq 'WIFI') {
        $wifiNics = @(Get-ValidAsanAdapter -TypeFilter 'WIFI')
        if ($wifiNics.Count -gt 0) { return $wifiNics[0] }
        return $null
    }
    if ($PreferredType -eq 'WIRED') {
        $wiredNics = @(Get-ValidAsanAdapter -TypeFilter 'WIRED')
        if ($wiredNics.Count -gt 0) { return $wiredNics[0] }
        return $null
    }

    $validNics   = @(Get-ValidAsanAdapter -TypeFilter 'ALL')
    $validIdxSet = @($validNics | ForEach-Object { $_.ifIndex })

    $activeCfg = @()
    try {
        $activeCfg = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object {
            $null -ne $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' -and ($validIdxSet -contains $_.InterfaceIndex)
        })
    } catch {
        foreach ($candidate in $validNics) {
            if ($candidate.Status -eq 'Up' -and (Get-AsanDotNetIPv4 -Nic $candidate).Gateway) { return $candidate }
        }
    }
    if ($activeCfg.Count -gt 0) {
        $wiredActive = @($activeCfg | Where-Object { (Get-AdapterConnectionType -Nic $_.NetAdapter) -eq 'WIRED' })[0]
        $activeIndex = if ($wiredActive) { $wiredActive.InterfaceIndex } else { $activeCfg[0].InterfaceIndex }
        return @($validNics | Where-Object { $_.ifIndex -eq $activeIndex })[0]
    }

    $upNic = @($validNics | Where-Object { $_.Status -eq 'Up' })[0]
    if ($upNic) { return $upNic }

    if ($validNics.Count -gt 0) { return $validNics[0] }
    return $null
}

# ============================================================================
# 무선망(Wi-Fi) 상태 감지 (CP949 명시 디코딩), 자동설정.exe 최적화 탐색 및 지정 SSID 연결
# ============================================================================
function Get-WifiConnectionInfo {
    param($Nic)
    $result = [pscustomobject]@{ Connected = $false; SSID = ''; BSSID = ''; State = '' }
    if (-not $Nic) { return $result }

    $targetGuid = ([string]$Nic.InterfaceGuid).Trim('{}').ToLowerInvariant()
    try {
        $cmdRes = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments 'wlan show interfaces'
        if ($cmdRes.ExitCode -ne 0) {
            Write-Warning "무선 상태 확인 실패 (netsh 종료 코드 $($cmdRes.ExitCode)). Windows 위치 액세스 및 WLAN 서비스를 확인하세요."
            return $result
        }
        $blocks = [Collections.Generic.List[hashtable]]::new()
        $block = @{}
        $blocks.Add($block)
        foreach ($line in $cmdRes.Lines) {
            if ($line -match '^\s*(?:Name|이름)\s*:\s*(.+)$') {
                $block = @{ Name = $matches[1].Trim() }
                $blocks.Add($block)
            } elseif ($line -match '^\s*GUID\s*:\s*\{?([0-9a-fA-F-]+)\}?\s*$') {
                if ($block.Guid) { $block = @{}; $blocks.Add($block) }
                $block.Guid = $matches[1]
            } elseif ($line -match '^\s*(?:State|상태)\s*:\s*(.+)$') {
                $block.State = $matches[1].Trim()
            } elseif ($line -match '^\s*SSID\s*:\s*(.+)$') {
                $block.SSID = $matches[1].Trim()
            } elseif ($line -match '^\s*(?:AP\s+)?BSSID\s*:\s*(.+)$') {
                $block.BSSID = $matches[1].Trim()
            }
        }
        $selected = @($blocks | Where-Object { $targetGuid -and $_.Guid -ieq $targetGuid })[0]
        if (-not $selected) {
            $selected = @($blocks | Where-Object { -not $_.Guid -and $Nic.Name -and $_.Name -ieq $Nic.Name })[0]
        }
        if ($selected) {
            $result.SSID = [string]$selected.SSID
            $result.BSSID = [string]$selected.BSSID
            $result.State = [string]$selected.State
            $result.Connected = $result.State -in 'connected', '연결됨' -or
                ($result.State -notin 'disconnected', '연결 끊김' -and $Nic.Status -eq 'Up' -and
                    $result.SSID -and $result.BSSID)
        }
    } catch { Write-Verbose $_.Exception.Message }
    return $result
}

function Find-AsanWifiSetupExe {
    $profileRoot = [Environment]::GetFolderPath('UserProfile')
    $desktop = [Environment]::GetFolderPath('Desktop')
    $systemAdmin = Join-Path $env:SystemDrive 'admin'
    $directCandidates = @(
        foreach ($root in $profileRoot, (Join-Path $desktop 'admin'), $systemAdmin) {
            if (-not $root) { continue }
            foreach ($relative in '드라이버(win10_x64)\wifi\자동설정.exe', '드라이버(win10x64)\wifi\자동설정.exe',
                    '드라이버(win11_x64)\wifi\자동설정.exe', '드라이버(win11x64)\wifi\자동설정.exe',
                    'win10x64\wifi\자동설정.exe', 'win11x64\wifi\자동설정.exe', 'wifi\자동설정.exe') {
                Join-Path $root $relative
            }
        }
    )
    foreach ($p in $directCandidates) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }

    $boundedRoots = New-Object System.Collections.Generic.List[string]
    if ($profileRoot -and (Test-Path -LiteralPath $profileRoot)) {
        $profileSubDirs = @(Get-ChildItem -LiteralPath $profileRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '(?i)드라이버|driver|win10|win11|wifi|admin'
        })
        foreach ($subdir in $profileSubDirs) { $boundedRoots.Add($subdir.FullName) }
    }

    $extraCandidates = @(
        (Join-Path $desktop 'admin'),
        (Join-Path $desktop 'wifi'),
        $systemAdmin,
        $OriginalLaunchDir
    )
    foreach ($ec in $extraCandidates) {
        if ($ec -and (Test-Path -LiteralPath $ec)) { $boundedRoots.Add($ec) }
    }

    $uniqueRoots = @($boundedRoots | Select-Object -Unique)
    foreach ($r in $uniqueRoots) {
        $hits = @(Get-ChildItem -LiteralPath $r -Filter '자동설정.exe' -File -Recurse -Depth 3 -ErrorAction SilentlyContinue)
        if ($hits.Count -gt 0) {
            $wifiHit = @($hits | Where-Object { $_.FullName -match '(?i)wifi' })[0]
            if ($wifiHit) { return $wifiHit.FullName }
            return $hits[0].FullName
        }
    }
    return $null
}

function Initialize-AsanWifiAdapter {
    param($WifiNic)
    try { Start-Service -Name 'WlanSvc' -ErrorAction SilentlyContinue } catch { Write-Verbose $_.Exception.Message }
    if ($WifiNic.Status -eq 'Disabled') {
        Write-Host "무선 어댑터 $($WifiNic.Name) 활성화 중"
        try {
            Set-AsanAdapterEnabled -Nic $WifiNic -Enabled $true
            Start-Sleep -Seconds 2
            return (Get-AsanNetAdapter -InterfaceIndex $WifiNic.ifIndex)
        } catch {
            Write-Warning $_.Exception.Message
        }
    }
    return $WifiNic
}

function Connect-AsanWifiProfile {
    param([string]$AdapterName)
    if (@(Get-AsanMissingSiteSetting -Feature 'Wifi').Count -gt 0) {
        Write-Warning '무선 연결에 필요한 ASAN_WIFI_SSID 설정이 없습니다.'
        return
    }
    [void](Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments "wlan connect name=`"$TargetWifiSSID`" ssid=`"$TargetWifiSSID`" interface=`"$AdapterName`"")
}

function Invoke-AsanWifiPreparation {
    param($WifiNic)

    if (@(Get-AsanMissingSiteSetting -Feature 'Wifi').Count -gt 0) {
        Write-Warning '무선망 연결을 진행하려면 ASAN_WIFI_SSID 환경변수 또는 site.local.json 설정이 필요합니다.'
        return $false
    }

    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '       [무선망(Wi-Fi) 감지] 필수 프로그램 설치 및 지정 SSID 와이파이 연결      ' -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host ''
    Write-Host '  복원 대상이 [무선(Wi-Fi)] 연결로 감지되었습니다.' -ForegroundColor Yellow
    Write-Host '  고정 IP를 복원하기 전에 아래 순서대로 아산병원 무선망 연결을 완료해야 합니다:' -ForegroundColor White
    Write-Host '   1) wifi\자동설정.exe 실행 (아산병원 무선 인증 프로파일/필수 프로그램 설치)' -ForegroundColor Cyan
    Write-Host "   2) Wi-Fi 목록에서 [$TargetWifiSSID] 선택 후 병원 사번과 비밀번호 입력" -ForegroundColor Green
    Write-Host "   3) [$TargetWifiSSID] 정상 연결 확인 후 자동으로 고정 IPv4/DNS 복원 진행" -ForegroundColor Yellow
    Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan

    $WifiNic = Initialize-AsanWifiAdapter -WifiNic $WifiNic
    if (-not $WifiNic) { Write-Warning '무선 어댑터를 다시 찾을 수 없습니다.'; return $false }
    $wifiIndex = $WifiNic.ifIndex

    $preWifi = Get-WifiConnectionInfo -Nic $WifiNic
    if ($preWifi.Connected -and ($preWifi.SSID -ieq $TargetWifiSSID)) {
        Write-Host "  [확인 완료] 이미 [$($preWifi.SSID)] 와이파이에 정상 연결되어 있습니다!" -ForegroundColor Green
        $skipAns = ([string](Read-Host '  필수 프로그램 설치 단계를 건너뛰고 바로 고정 IP 복원으로 진행할까요? (Enter/Y=진행 / N=자동설정.exe 실행)')).Trim()
        if ([string]::IsNullOrWhiteSpace($skipAns) -or $skipAns -ieq 'Y') {
            return $true
        }
    }

    Write-Host ''
    Write-Host '  [Wi-Fi 1단계] 필수 무선 설정 프로그램(자동설정.exe) 탐색 중...' -ForegroundColor Yellow
    $setupExe = Find-AsanWifiSetupExe

    if (-not $setupExe) {
        Write-Host '  [경고] 지정된 드라이버/wifi 폴더 내에서 자동설정.exe를 자동으로 찾지 못했습니다.' -ForegroundColor Red
        $manualExe = ([string](Read-Host '  자동설정.exe 전체 경로를 직접 입력하거나, 이미 설치됐으면 Enter로 건너뛰세요')).Trim().Trim('"')
        if ($manualExe -and [IO.Path]::GetFileName($manualExe) -eq '자동설정.exe' -and [IO.File]::Exists($manualExe)) {
            $setupExe = $manualExe
        }
    }

    if ($setupExe) {
        Write-Host "  -> 발견된 파일: $setupExe" -ForegroundColor Green
        Write-Host '  -> [자동설정.exe] 를 실행합니다. 설치 창이 뜨면 완료될 때까지 기다려 주세요...' -ForegroundColor Cyan
        try {
            Start-Process -FilePath $setupExe -Wait -ErrorAction Stop
            Write-Host '  -> [자동설정.exe] 실행 완료!' -ForegroundColor Green
        } catch {
            Write-Host "  -> [경고] 자동설정.exe 실행 중 오류: $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    Write-Host ''
    Write-Host "  [Wi-Fi 2단계] [$TargetWifiSSID] 와이파이 접속을 시도합니다..." -ForegroundColor Yellow
    $nicName = if ($WifiNic) { [string]$WifiNic.Name } else { 'Wi-Fi' }

    $profRes = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments 'wlan show profiles'
    if ($TargetWifiSSID -and $profRes.RawText -imatch ('(?m):\s*' + [regex]::Escape($TargetWifiSSID) + '\s*$')) {
        Connect-AsanWifiProfile -AdapterName $nicName
    }
    try { Start-Process 'ms-availablenetworks:' -ErrorAction SilentlyContinue } catch { Write-Verbose $_.Exception.Message }

    Write-Host ''
    Write-Host '  ========================================================================' -ForegroundColor Magenta
    Write-Host "   [사용자 입력 대기] Wi-Fi 목록에서 [$TargetWifiSSID]을 선택하고," -ForegroundColor Yellow
    Write-Host '   새로 뜨는 로그인 창에 [병원 사번 / 비밀번호]를 입력해 연결을 완료하세요.' -ForegroundColor White
    Write-Host '  ========================================================================' -ForegroundColor Magenta

    while ($true) {
        Start-Sleep -Seconds 2
        $WifiNic = Get-AsanNetAdapter -InterfaceIndex $wifiIndex
        $wInfo   = Get-WifiConnectionInfo -Nic $WifiNic

        if ($wInfo.Connected -and ($wInfo.SSID -ieq $TargetWifiSSID)) {
            Write-Host ''
            Write-Host "  [정상 연결 확인!] 현재 연결된 Wi-Fi SSID: [$($wInfo.SSID)] (상태: $($WifiNic.Status))" -ForegroundColor Green
            Write-Host '  -> 이제 고정 IPv4 및 DNS 복원 단계로 진입합니다.' -ForegroundColor Cyan
            Start-Sleep -Seconds 1.5
            return $true
        }

        Write-Host ''
        if ($wInfo.Connected -and $wInfo.SSID) {
            Write-Host "  [경고!] 현재 [$TargetWifiSSID] 이(가) 아닌 다른 Wi-Fi [$($wInfo.SSID)] 에 연결되어 있습니다!" -ForegroundColor Red
            Write-Host "          승인된 [$TargetWifiSSID] 와이파이에 연결해 주세요." -ForegroundColor Yellow
        } else {
            Write-Host "  [대기 중] 아직 [$TargetWifiSSID] 와이파이에 연결되지 않았습니다. (링크: $($WifiNic.Status) / WLAN: $($wInfo.State))" -ForegroundColor Yellow
        }

        Write-Host '   [Enter] 로그인 완료 -> 지정 SSID 연결 상태 다시 확인' -ForegroundColor Green
        Write-Host "   [W]     Wi-Fi 목록 창 다시 열기 ($TargetWifiSSID 선택 및 로그인)" -ForegroundColor Cyan
        Write-Host '   [A]     지정 SSID 프로파일 재접속 명령 다시 보내기' -ForegroundColor Yellow
        Write-Host '   [S]     자동설정.exe 다시 실행' -ForegroundColor Magenta
        Write-Host '   [Q]     무선 연결 취소하고 복원 중단' -ForegroundColor Red

        $wAct = ([string](Read-Host '  선택 (Enter=연결 확인 / W / A / S / Q)')).Trim()
        if ($wAct -ieq 'Q') {
            return $false
        } elseif ($wAct -ieq 'W') {
            try { Start-Process 'ms-availablenetworks:' -ErrorAction SilentlyContinue } catch { Write-Verbose $_.Exception.Message }
        } elseif ($wAct -ieq 'A') {
            Connect-AsanWifiProfile -AdapterName $nicName
        } elseif ($wAct -ieq 'S') {
            if ($setupExe -and (Test-Path -LiteralPath $setupExe)) {
                Start-Process -FilePath $setupExe -Wait -ErrorAction SilentlyContinue
            }
        }
    }
}

# ============================================================================
# 레지스트리 및 현재 시스템 네트워크 상태 조회 (IsDHCP / ActualSubnetMask 포함)
# ============================================================================
function Get-AdapterRegistryIPv4 {
    param($Nic)
    $guid = [guid]::Empty
    if (-not $Nic -or -not [guid]::TryParse([string]$Nic.InterfaceGuid, [ref]$guid)) { return $null }
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($guid.ToString('B'))"
    try {
        $p = Get-ItemProperty -LiteralPath $regPath -ErrorAction Stop
    } catch { return $null }
    $ipVal  = @($p.IPAddress | Where-Object { $_ })[0]
    $subVal = @($p.SubnetMask | Where-Object { $_ })[0]
    $gwVal  = @($p.DefaultGateway | Where-Object { $_ })[0]
    $dnsVal = [string]$p.NameServer
    return [pscustomobject]@{
        RegPath    = $regPath
        EnableDHCP = $p.EnableDHCP
        IP         = [string]$ipVal
        Subnet     = [string]$subVal
        Gateway    = [string]$gwVal
        DNS        = $dnsVal
    }
}

function Get-PendingComputerName {
    try {
        $p = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -Name 'ComputerName' -ErrorAction SilentlyContinue
        if ($p -and $p.ComputerName -and ($p.ComputerName -ine $env:COMPUTERNAME)) {
            return [string]$p.ComputerName
        }
    } catch { Write-Verbose $_.Exception.Message }
    return ''
}

function Get-AsanLocalWorkgroup {
    try {
        if (-not ('AsanLocalJoinInfo' -as [type])) {
            $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
            $compiler.CompilerOptions = '/langversion:5'
            Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class AsanLocalJoinInfo
{
    [DllImport("Netapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int NetGetJoinInformation(string server, out IntPtr name, out int status);

    [DllImport("Netapi32.dll")]
    private static extern int NetApiBufferFree(IntPtr buffer);

    public static string ReadWorkgroup()
    {
        IntPtr name = IntPtr.Zero;
        int status;
        try
        {
            int result = NetGetJoinInformation(null, out name, out status);
            return result == 0 && status == 2 ? Marshal.PtrToStringUni(name) : null;
        }
        finally
        {
            if (name != IntPtr.Zero) NetApiBufferFree(name);
        }
    }
}
'@
        }
        return [AsanLocalJoinInfo]::ReadWorkgroup()
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-AsanWorkgroup {
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        if ($cs.Workgroup) { return [string]$cs.Workgroup }
        if ($cs.PartOfDomain) { return '' }
    } catch { Write-Verbose $_.Exception.Message }
    $localGroup = Get-AsanLocalWorkgroup
    if ($localGroup) { return $localGroup }
    try {
        $settings = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters' -Name Workgroup -ErrorAction Stop
        return ([string]$settings.Workgroup).Trim()
    } catch { Write-Verbose $_.Exception.Message }
    return ''
}

function Get-CurrentSystemNetInfo {
    param($CustomNic = $null, [switch]$UseConfiguredGatewayOnly)
    $workgroup = Get-AsanWorkgroup
    if (-not $workgroup) { $workgroup = 'WORKGROUP' }

    $nic = if ($CustomNic) { $CustomNic } else { Get-TargetNetAdapter -PreferredType 'AUTO' }
    $connType  = if ($nic) { Get-AdapterConnectionType -Nic $nic } else { 'UNKNOWN' }
    $wifiSsid  = ''
    $ip        = '0.0.0.0'
    $gw        = '0.0.0.0'
    $actualSub = $FixedSubnetMask
    $isDhcp    = $false
    $status    = if ($nic) { [string]$nic.Status } else { 'None' }
    $adapterName = if ($nic) { "$($nic.Name) [$status]" } else { '유효한 유선/무선 어댑터 없음' }

    if ($nic) {
        if ($connType -eq 'WIFI') {
            $wi = Get-WifiConnectionInfo -Nic $nic
            if ($wi.SSID) { $wifiSsid = $wi.SSID }
        }

        $ipIf = $ipObj = $netCfg = $null
        try {
            $ipIf = Get-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction Stop
        } catch { Write-Verbose $_.Exception.Message }
        try {
            $ipObj = @(Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^169\.254\.' })[0]
        } catch { Write-Verbose $_.Exception.Message }
        try {
            $netCfg = Get-NetIPConfiguration -InterfaceIndex $nic.ifIndex -ErrorAction Stop
        } catch { Write-Verbose $_.Exception.Message }
        $dotNetIp = $null
        if (-not $ipIf -or -not $ipObj -or -not $netCfg.IPv4DefaultGateway) { $dotNetIp = Get-AsanDotNetIPv4 -Nic $nic }
        if (-not $ipObj -and $dotNetIp) {
            $ipObj = @($dotNetIp.Addresses | Where-Object { $_.IPAddress -notmatch '^169\.254\.' })[0]
        }
        if ($ipIf) {
            $isDhcp = ([string]$ipIf.Dhcp -ieq 'Enabled')
        } elseif ($dotNetIp -and $null -ne $dotNetIp.IsDhcp) {
            $isDhcp = $dotNetIp.IsDhcp
        }

        if ($ipObj) {
            $ip = [string]$ipObj.IPAddress
            if ($ipObj.SubnetMask) {
                $actualSub = $ipObj.SubnetMask
            } elseif ($null -ne $ipObj.PrefixLength) {
                $actualSub = Convert-PrefixToSubnetMask -PrefixLength ([int]$ipObj.PrefixLength)
            }
        }

        if ($netCfg -and $netCfg.IPv4DefaultGateway) {
            $gw = [string](@($netCfg.IPv4DefaultGateway)[0].NextHop)
        } elseif ($dotNetIp -and $dotNetIp.Gateway) {
            $gw = $dotNetIp.Gateway
        }

        $regInfo = Get-AdapterRegistryIPv4 -Nic $nic
        if ($regInfo) {
            if (-not $ipIf -and $null -eq $dotNetIp.IsDhcp) {
                $isDhcp = ($regInfo.EnableDHCP -eq 1)
            }
            if ($gw -eq '0.0.0.0' -and $regInfo.EnableDHCP -eq 0 -and (Test-ValidIPv4 -Ip $regInfo.Gateway)) {
                $gw = $regInfo.Gateway
            }
            if ($ip -eq '0.0.0.0' -and $regInfo.EnableDHCP -eq 0 -and (Test-ValidIPv4 -Ip $regInfo.IP)) {
                $ip = $regInfo.IP
                if (Test-ValidIPv4 -Ip $regInfo.Subnet)  { $actualSub = $regInfo.Subnet }
            }
        }

        if (-not $UseConfiguredGatewayOnly -and $gw -eq '0.0.0.0' -and $ip -ne '0.0.0.0' -and $ip -match '^(\d+\.\d+\.\d+)\.\d+$') {
            $gw = "$($matches[1]).1"
        }
    }

    return [pscustomobject]@{
        ComputerName     = [string]$env:COMPUTERNAME
        PendingName      = Get-PendingComputerName
        Workgroup        = $workgroup
        ConnectionType   = $connType
        WifiSSID         = $wifiSsid
        LinkStatus       = $status
        IsCableUnplugged = ($connType -eq 'WIRED' -and $status -ne 'Up')
        IsDHCP           = $isDhcp
        IPAddress        = $ip
        SubnetMask       = $FixedSubnetMask
        ActualSubnetMask = $actualSub
        Gateway          = $gw
        DnsPrimary       = $FixedDnsPrimary
        DnsSecondary     = $FixedDnsSecond
        AdapterName      = $adapterName
        MacAddress       = if ($nic) { [string]$nic.MacAddress } else { '' }
    }
}
