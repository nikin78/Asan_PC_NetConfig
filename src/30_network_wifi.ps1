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
    if ($Nic.Virtual -or $Nic.HardwareInterface -eq $false) { return $true }
    if ($Nic.DotNetAdapter -and [Net.NetworkInformation.NetworkInterfaceType]$Nic.InterfaceType -notin
        'Ethernet', 'GigabitEthernet', 'FastEthernetFx', 'FastEthernetT', 'Ethernet3Megabit', 'Wireless80211') { return $true }
    return $false
}

function Get-AdapterConnectionType {
    param($Nic)
    if (-not $Nic) { return 'UNKNOWN' }
    if ([string]$Nic.NdisPhysicalMedium -match 'Native[ _]?802[._ ]?11|^9$' -or [int]$Nic.InterfaceType -eq 71 -or [string]$Nic.MediaType -match '802\.11') {
        return 'WIFI'
    }
    if ([string]$Nic.Name -match '(?i)wi-?fi|wlan|무선' -or [string]$Nic.InterfaceDescription -match '(?i)wi-?fi|wireless|802\.11|wlan|무선') {
        return 'WIFI'
    }
    return 'WIRED'
}

function Get-AsanNetworkInterface {
    try { [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() }
    catch { Write-Verbose $_.Exception.Message }
}

function Get-AsanDotNetAdapter {
    param($Interfaces = @(Get-AsanNetworkInterface))
    foreach ($adapter in $Interfaces) {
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
        if (-not $script:AsanNetAdapterUnavailable) {
            $nic = Get-NetAdapter -InterfaceIndex $InterfaceIndex -ErrorAction Stop
            if ($nic) { return $nic }
        }
    } catch {
        if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { $script:AsanNetAdapterUnavailable = $true }
        Write-Verbose $_.Exception.Message
    }
    return @(Get-AsanDotNetAdapter | Where-Object { $_.ifIndex -eq $InterfaceIndex })[0]
}

function Get-AsanDotNetIPv4 {
    param($Nic, $Interfaces = @(Get-AsanNetworkInterface))
    try {
        $guid = ([string]$Nic.InterfaceGuid).Trim('{}')
        if (-not $guid) { return }
        $adapter = @($Interfaces | Where-Object { $_.Id.Trim('{}') -ieq $guid })[0]
        if ($adapter) {
            $properties = $adapter.GetIPProperties()
            $ipv4 = $properties.GetIPv4Properties()
            $gateways = @($properties.GatewayAddresses.Address | Where-Object { $_.AddressFamily -eq 'InterNetwork' -and $_.ToString() -ne '0.0.0.0' } | ForEach-Object { $_.ToString() })
            return [pscustomobject]@{
                IsDhcp = if ($ipv4) { $ipv4.IsDhcpEnabled } else { $null }
                Addresses = @($properties.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object {
                    [pscustomobject]@{
                        IPAddress = $_.Address.ToString()
                        AddressState = $_.DuplicateAddressDetectionState
                        SubnetMask = if ($_.IPv4Mask) { $_.IPv4Mask.ToString() } else { '' }
                    }
                })
                Gateway = $gateways[0]
                Gateways = $gateways
                Dns = @($properties.DnsAddresses | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })
            }
        }
    } catch { Write-Verbose $_.Exception.Message }
}

function Get-AsanActiveIPv4 {
    param($Nic, $Interfaces = @(Get-AsanNetworkInterface))
    $active = Get-AsanDotNetIPv4 -Nic $Nic -Interfaces $Interfaces
    if ($active -and $null -ne $active.IsDhcp) { return $active }
    if (-not $script:AsanNetTcpIpUnavailable) {
        try {
            $index = [int]$Nic.ifIndex
            $ipInterface = Get-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop
            $config = Get-NetIPConfiguration -InterfaceIndex $index -ErrorAction Stop
            if ($ipInterface -and $config) {
                $gateways = @($config.IPv4DefaultGateway | ForEach-Object { $_.NextHop } | Where-Object { $_ })
                return [pscustomobject]@{
                    IsDhcp = ([string]$ipInterface.Dhcp -ieq 'Enabled')
                    Addresses = @(Get-NetIPAddress -InterfaceIndex $index -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop)
                    Gateway = [string]$gateways[0]
                    Gateways = $gateways
                    Dns = @((Get-DnsClientServerAddress -InterfaceIndex $index -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses)
                }
            }
        } catch {
            if ($_.CategoryInfo.Category -ne 'ObjectNotFound') { $script:AsanNetTcpIpUnavailable = $true }
            Write-Verbose $_.Exception.Message
        }
    }
    return $active
}

function Get-AsanAdapterInventory {
    param([switch]$IncludeIPv4)
    $raw = @()
    $interfaces = @()
    if (-not $script:AsanNetAdapterUnavailable) {
        try { $raw = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop) }
        catch { $script:AsanNetAdapterUnavailable = $true; Write-Verbose $_.Exception.Message }
    }
    if ($IncludeIPv4 -or -not $raw.Count) { $interfaces = @(Get-AsanNetworkInterface) }
    if (-not $raw.Count) { $raw = @(Get-AsanDotNetAdapter -Interfaces $interfaces) }

    $valid = [Collections.Generic.List[object]]::new()
    $excluded = [ordered]@{ Bluetooth = @(); Virtual = @(); VPN = @(); Other = @() }
    foreach ($nic in $raw) {
        if ($nic.Status -match '^Not ?Present$') { continue }
        if (-not (Test-IsExcludedAdapter $nic)) {
            $valid.Add($nic)
            continue
        }
        $description = "$($nic.Name) $($nic.InterfaceDescription) $($nic.NdisPhysicalMedium) $($nic.MediaType) $($nic.PnPDeviceID)"
        $category = if ($description -match 'Bluetooth|블루투스|Personal Area Network|BTH') { 'Bluetooth' }
            elseif ($description -match 'VPN|TAP|Wintun|WireGuard|AnyConnect|Fortinet|Pulse|Juniper|Check Point|WAN Miniport') { 'VPN' }
            elseif ($nic.Virtual -or $nic.HardwareInterface -eq $false -or $description -match 'Virtual|vEthernet|VMware|Hyper-V|Wi-Fi Direct|Loopback|Teredo|ISATAP|6to4|Npcap') { 'Virtual' }
            else { 'Other' }
        $excluded[$category] += [string]$nic.Name
    }
    $devices = @($valid | Sort-Object @{ Expression = { $_.Status -ne 'Up' } },
        @{ Expression = { (Get-AdapterConnectionType $_) -ne 'WIRED' } }, Name)
    $active = @{}
    if ($IncludeIPv4) {
        foreach ($nic in $devices) {
            $active[[int]$nic.ifIndex] = Get-AsanActiveIPv4 -Nic $nic -Interfaces $interfaces
        }
    }
    [pscustomobject]@{
        Devices = $devices
        Active = $active
        Excluded = [pscustomobject]@{
            Bluetooth = [pscustomobject]@{ Count = $excluded.Bluetooth.Count; Names = $excluded.Bluetooth }
            Virtual = [pscustomobject]@{ Count = $excluded.Virtual.Count; Names = $excluded.Virtual }
            VPN = [pscustomobject]@{ Count = $excluded.VPN.Count; Names = $excluded.VPN }
            Other = [pscustomobject]@{ Count = $excluded.Other.Count; Names = $excluded.Other }
        }
    }
}

function Get-ValidAsanAdapter {
    param([ValidateSet('ALL','WIRED','WIFI')][string]$TypeFilter = 'ALL')
    $devices = (Get-AsanAdapterInventory).Devices
    if ($TypeFilter -eq 'ALL') { return $devices }
    $devices | Where-Object { (Get-AdapterConnectionType $_) -eq $TypeFilter }
}

function Get-TargetNetAdapter {
    param([ValidateSet('AUTO','WIRED','WIFI')][string]$PreferredType = 'AUTO', $Inventory)
    if (-not $Inventory) { $Inventory = Get-AsanAdapterInventory -IncludeIPv4:($PreferredType -eq 'AUTO') }
    if ($PreferredType -ne 'AUTO') {
        return @($Inventory.Devices | Where-Object { (Get-AdapterConnectionType $_) -eq $PreferredType })[0]
    }
    foreach ($nic in $Inventory.Devices) {
        if ($nic.Status -eq 'Up' -and $Inventory.Active[[int]$nic.ifIndex].Gateway) { return $nic }
    }
    return @($Inventory.Devices)[0]
}

function Get-AsanBackupAdapterRecommendation {
    param($Devices, [string]$ConnectionType, [string]$Model)
    $eligible = @($Devices | Where-Object { -not (Test-IsExcludedAdapter $_) })
    $sameType = @($eligible | Where-Object { (Get-AdapterConnectionType $_) -eq $ConnectionType })
    if ($Model) {
        $exact = @($sameType | Where-Object { ([string]$_.InterfaceDescription).Trim() -ieq $Model.Trim() })[0]
        if ($exact) { return $exact }
    }
    if ($sameType.Count) { return $sameType[0] }
    return $eligible[0]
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
    param([switch]$AllowProfile)
    $profileRoot = $env:USERPROFILE
    if (-not $profileRoot) { $profileRoot = [Environment]::GetFolderPath('UserProfile') }
    $desktop = [Environment]::GetFolderPath('Desktop')
    $admin = 'C:\Users\admin'
    $legacyAdmin = Join-Path $env:SystemDrive 'admin'
    $desktopAdmin = if ($desktop) { Join-Path $desktop 'admin' }
    $fieldPackage = 'WiFi(ASAN)_자동설정\WiFi(ASAN)_자동설정.exe'
    $direct = @(
        (Join-Path $admin "드라이버(win10_x64)\$fieldPackage")
        (Join-Path $profileRoot "드라이버(win10_x64)\$fieldPackage")
        (Join-Path $admin "드라이버(win11_x64)\$fieldPackage")
        (Join-Path $profileRoot "드라이버(win11_x64)\$fieldPackage")
        foreach ($root in @($admin, $profileRoot, $desktopAdmin, $legacyAdmin, $OriginalLaunchDir) | Where-Object { $_ } | Select-Object -Unique) {
            foreach ($relative in '드라이버(win10_x64)\wifi\자동설정.exe', '드라이버(win10x64)\wifi\자동설정.exe',
                    '드라이버(win11_x64)\wifi\자동설정.exe', '드라이버(win11x64)\wifi\자동설정.exe',
                    'win10x64\wifi\자동설정.exe', 'win11x64\wifi\자동설정.exe', 'wifi\자동설정.exe') {
                Join-Path $root $relative
            }
        }
    )
    foreach ($file in $direct) {
        if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
    }

    $roots = @(foreach ($parent in @($admin, $profileRoot, $OriginalLaunchDir, $desktop) | Where-Object { $_ } | Select-Object -Unique) {
        Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^(드라이버|driver|win10|win11|wifi|admin)' -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            Select-Object -ExpandProperty FullName
    })
    $roots += @($desktopAdmin, $legacyAdmin | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container) })
    $roots = @($roots | Select-Object -Unique)
    foreach ($filter in '자동설정.exe', '*자동설정*.exe') {
        foreach ($root in $roots) {
            $hits = @(Get-ChildItem -LiteralPath $root -Filter $filter -File -Recurse -Depth 3 -ErrorAction SilentlyContinue)
            $preferred = @($hits | Where-Object FullName -match '(?i)wifi' | Select-Object -First 1)[0]
            if ($preferred) { return $preferred.FullName }
            if ($hits.Count) { return $hits[0].FullName }
        }
    }
    if ($AllowProfile) {
        foreach ($file in $direct) {
            $xml = Join-Path ([IO.Path]::GetDirectoryName($file)) 'Wi-Fi-ASAN.xml'
            if (Test-Path -LiteralPath $xml -PathType Leaf) { return $xml }
        }
        foreach ($root in $roots) {
            $xml = Get-ChildItem -LiteralPath $root -Filter 'Wi-Fi-ASAN.xml' -File -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($xml) { return $xml.FullName }
        }
    }
}

function Invoke-AsanWifiSetup {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Path)
    $name = [IO.Path]::GetFileName($Path)
    if ($name -ine 'Wi-Fi-ASAN.xml' -and $name -notlike '*자동설정*.exe') {
        throw '무선 자동설정 실행 파일 또는 Wi-Fi-ASAN.xml을 선택하세요.'
    }
    $folder = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path))
    if (-not $PSCmdlet.ShouldProcess($folder, 'Install the Wi-Fi profile')) { return }
    $failure = '자동설정 실행 파일을 찾을 수 없습니다.'
    if ($name -like '*.exe' -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        try {
            $process = Start-Process -FilePath $Path -WorkingDirectory $folder -Wait -PassThru -ErrorAction Stop
            try {
                if ($process.ExitCode -eq 0) { return }
                $failure = "자동설정 종료 코드 $($process.ExitCode)"
            } finally { $process.Dispose() }
        } catch { $failure = $_.Exception.Message }
    }
    $profilePath = Join-Path $folder 'Wi-Fi-ASAN.xml'
    if (-not (Test-Path -LiteralPath $profilePath -PathType Leaf)) { throw $failure }
    $result = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments ('wlan add profile filename="{0}"' -f $profilePath)
    if ($result.ExitCode -ne 0) { throw "$failure Wi-Fi 프로파일 등록 실패 (종료 코드 $($result.ExitCode))" }
}

function Initialize-AsanWifiAdapter {
    param($WifiNic)
    try { Start-Service -Name 'WlanSvc' -ErrorAction SilentlyContinue } catch { Write-Verbose $_.Exception.Message }
    if ($WifiNic.Status -eq 'Disabled' -or ($WifiNic.DotNetAdapter -and $WifiNic.Status -ne 'Up')) {
        Write-Host "무선 어댑터 $($WifiNic.Name) 활성화 중"
        try {
            Set-AsanAdapterEnabled -Nic $WifiNic -Enabled $true
            return (Wait-AsanAdapterLink -Nic $WifiNic -State Enabled -TimeoutMs 2000).Nic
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
    $setupExe = Find-AsanWifiSetupExe -AllowProfile

    if (-not $setupExe) {
        Write-Host '  [경고] 지정된 드라이버/wifi 폴더 내에서 자동설정.exe를 자동으로 찾지 못했습니다.' -ForegroundColor Red
        $manualExe = ([string](Read-Host '  자동설정.exe 전체 경로를 직접 입력하거나, 이미 설치됐으면 Enter로 건너뛰세요')).Trim().Trim('"')
        if ($manualExe -and ([IO.Path]::GetFileName($manualExe) -like '*자동설정*.exe' -or [IO.Path]::GetFileName($manualExe) -ieq 'Wi-Fi-ASAN.xml') -and [IO.File]::Exists($manualExe)) {
            $setupExe = $manualExe
        }
    }

    if ($setupExe) {
        Write-Host "  -> 발견된 파일: $setupExe" -ForegroundColor Green
        Write-Host '  -> [자동설정.exe] 를 실행합니다. 설치 창이 뜨면 완료될 때까지 기다려 주세요...' -ForegroundColor Cyan
        try {
            Invoke-AsanWifiSetup -Path $setupExe -Confirm:$false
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
            if ($setupExe) {
                try { Invoke-AsanWifiSetup -Path $setupExe -Confirm:$false }
                catch { Write-Warning $_.Exception.Message }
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
    $addresses = @($p.IPAddress | Where-Object { $_ })
    $subnets = @($p.SubnetMask | Where-Object { $_ })
    $gateways = @($p.DefaultGateway | Where-Object { $_ })
    $dnsVal = [string]$p.NameServer
    return [pscustomobject]@{
        RegPath    = $regPath
        EnableDHCP = $p.EnableDHCP
        IP         = [string]$addresses[0]
        Subnet     = [string]$subnets[0]
        Gateway    = [string]$gateways[0]
        IPAddresses = $addresses
        Subnets = $subnets
        Gateways = $gateways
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
    if (-not $script:AsanComputerSystemUnavailable) {
        try {
            $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
            if ($cs.Workgroup) { return [string]$cs.Workgroup }
            if ($cs.PartOfDomain) { return '' }
        } catch { $script:AsanComputerSystemUnavailable = $true; Write-Verbose $_.Exception.Message }
    }
    $localGroup = Get-AsanLocalWorkgroup
    if ($localGroup) { return $localGroup }
    try {
        $settings = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters' -Name Workgroup -ErrorAction Stop
        return ([string]$settings.Workgroup).Trim()
    } catch { Write-Verbose $_.Exception.Message }
    return ''
}

function Get-CurrentSystemNetInfo {
    param($CustomNic, [switch]$UseConfiguredGatewayOnly, $Inventory, $WifiStatus, $ComputerInfo)
    if (-not $Inventory -and -not $CustomNic) { $Inventory = Get-AsanAdapterInventory -IncludeIPv4 }
    $nic = if ($CustomNic) { $CustomNic } else { Get-TargetNetAdapter -Inventory $Inventory }
    $workgroup = if ($ComputerInfo) { $ComputerInfo.Workgroup } else { Get-AsanWorkgroup }
    if (-not $workgroup) { $workgroup = 'WORKGROUP' }

    $connType = Get-AdapterConnectionType $nic
    $status = if ($nic) { [string]$nic.Status } else { 'None' }
    $wifiSsid = ''
    $ip = $gw = '0.0.0.0'
    $actualSub = $FixedSubnetMask
    $isDhcp = $false
    $activeDns = @()
    if ($nic) {
        if ($connType -eq 'WIFI') {
            if (-not $WifiStatus) { $WifiStatus = Get-WifiConnectionInfo -Nic $nic }
            $wifiSsid = [string]$WifiStatus.SSID
        }

        $active = if ($Inventory) { $Inventory.Active[[int]$nic.ifIndex] } else { Get-AsanActiveIPv4 -Nic $nic }
        $addresses = @($active.Addresses | Where-Object { $_.IPAddress -and $_.IPAddress -notmatch '^169\.254\.' })
        $ipObj = @($addresses | Where-Object AddressState -eq 'Preferred')[0]
        if (-not $ipObj) { $ipObj = $addresses[0] }
        if ($ipObj) {
            $ip = [string]$ipObj.IPAddress
            if ($ipObj.SubnetMask) { $actualSub = $ipObj.SubnetMask }
            elseif ($null -ne $ipObj.PrefixLength) { $actualSub = Convert-PrefixToSubnetMask -PrefixLength $ipObj.PrefixLength }
        }
        if ($active.Gateway) { $gw = $active.Gateway }
        if ($null -ne $active.IsDhcp) { $isDhcp = $active.IsDhcp }
        $activeDns = @($active.Dns | Where-Object { $_ })

        if (-not $ipObj -or -not $active.Gateway -or $null -eq $active.IsDhcp) {
            $regInfo = Get-AdapterRegistryIPv4 -Nic $nic
            if ($regInfo) {
                if ($null -eq $active.IsDhcp) { $isDhcp = ($regInfo.EnableDHCP -eq 1) }
                if ($regInfo.EnableDHCP -eq 0) {
                    if (-not $active.Gateway -and (Test-ValidIPv4 $regInfo.Gateway)) { $gw = $regInfo.Gateway }
                    if (-not $ipObj -and (Test-ValidIPv4 $regInfo.IP)) {
                        $ip = $regInfo.IP
                        if (Test-ValidIPv4 $regInfo.Subnet) { $actualSub = $regInfo.Subnet }
                    }
                }
            }
        }
        if (-not $UseConfiguredGatewayOnly -and $gw -eq '0.0.0.0' -and $ip -ne '0.0.0.0') { $gw = Get-GatewayFromIP $ip }
    }

    [pscustomobject]@{
        ComputerName = [string]$env:COMPUTERNAME
        PendingName = if ($ComputerInfo) { $ComputerInfo.PendingName } else { Get-PendingComputerName }
        Workgroup = $workgroup
        ConnectionType = $connType
        WifiSSID = $wifiSsid
        LinkStatus = $status
        IsCableUnplugged = ($connType -eq 'WIRED' -and $status -ne 'Up')
        IsDHCP = $isDhcp
        IPAddress = $ip
        SubnetMask = $FixedSubnetMask
        ActualSubnetMask = $actualSub
        Gateway = $gw
        DnsPrimary = $FixedDnsPrimary
        DnsSecondary = $FixedDnsSecond
        ActiveDns = $activeDns
        AdapterName = if ($nic) { "$($nic.Name) [$status]" } else { '유효한 유선/무선 어댑터 없음' }
        AdapterGuid = [string]$nic.InterfaceGuid
        AdapterIndex = [int]$nic.ifIndex
        AdapterModel = [string]$nic.InterfaceDescription
        MacAddress = [string]$nic.MacAddress
    }
}
