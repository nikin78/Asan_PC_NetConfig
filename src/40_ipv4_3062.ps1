# ============================================================================
# IPv4 4중 강화 적용 엔진 (Numeric InterfaceIndex + NIC 리셋 + 2중 실시간 검증)
# 향후 Step 2 구현 대상:
#   - AddressState = Duplicate (IP 충돌) 감지 추가
#   - 게이트웨이 / DNS(10.71.1.5) / 백업서버(172.25.152.232) Ping 개통 점검
#   - 차단 시 내선 3062 보고 카드 (IP / MAC / 구->신 관리번호) 출력
#   - [B] 유선 어댑터 원클릭 리셋 및 Ping 재검증 함수 추가
# ============================================================================

function Test-RegistryMatchesTarget {
    param($RegObj, [string]$TargetIp, [string]$TargetGw)
    if (-not $RegObj) { return $false }
    $dnsOk = ($RegObj.DNS -match [regex]::Escape($FixedDnsPrimary)) -and ($RegObj.DNS -match [regex]::Escape($FixedDnsSecond))
    return ($RegObj.EnableDHCP -eq 0 -and $RegObj.IP -eq $TargetIp -and $RegObj.Subnet -eq $FixedSubnetMask -and $RegObj.Gateway -eq $TargetGw -and $dnsOk)
}

function Apply-And-Verify-IPv4 {
    param(
        $Nic,
        [string]$TargetIp,
        [string]$TargetGw,
        [bool]$IsWifi = $false
    )

    if (-not $Nic) {
        Write-Host '  [오류] 적용할 네트워크 어댑터를 찾을 수 없습니다.' -ForegroundColor Red
        return $false
    }

    $ifIdx   = [int]$Nic.ifIndex
    $nicName = [string]$Nic.Name

    Write-Host "  -> [1단계] 어댑터 [$nicName (Index=$ifIdx)] 기존 DHCP 및 Active/Persistent 설정 초기화..." -ForegroundColor Yellow
    Set-NetIPInterface -InterfaceIndex $ifIdx -AddressFamily IPv4 -Dhcp Disabled -PolicyStore ActiveStore -ErrorAction SilentlyContinue
    Set-NetIPInterface -InterfaceIndex $ifIdx -AddressFamily IPv4 -Dhcp Disabled -PolicyStore PersistentStore -ErrorAction SilentlyContinue

    Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -PolicyStore PersistentStore -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceIndex $ifIdx -DestinationPrefix '0.0.0.0/0' -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    Get-NetRoute -InterfaceIndex $ifIdx -DestinationPrefix '0.0.0.0/0' -PolicyStore PersistentStore -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    Write-Host "  -> [2단계] 4중 엔진 교차 적용 (Netsh[Index] -> NetTCPIP -> WMI -> Registry 보정)..." -ForegroundColor Yellow

    # 엔진 1: Netsh (숫자 인터페이스 인덱스로 전달해 한글 어댑터명 인코딩 충돌 차단)
    & netsh.exe interface ipv4 set address name=$ifIdx source=static address=$TargetIp mask=$FixedSubnetMask gateway=$TargetGw gwmetric=1 store=persistent 2>&1 | Out-Null
    & netsh.exe interface ipv4 set address name=$ifIdx source=static address=$TargetIp mask=$FixedSubnetMask gateway=$TargetGw gwmetric=1 2>&1 | Out-Null
    & netsh.exe interface ipv4 set dnsservers name=$ifIdx source=static address=$FixedDnsPrimary register=primary validate=no 2>&1 | Out-Null
    & netsh.exe interface ipv4 add dnsservers name=$ifIdx address=$FixedDnsSecond index=2 validate=no 2>&1 | Out-Null

    # 엔진 2: NetTCPIP (ActiveStore/PersistentStore 보강)
    $hasActIp = @(Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $TargetIp }).Count -gt 0
    if (-not $hasActIp) {
        try { New-NetIPAddress -InterfaceIndex $ifIdx -IPAddress $TargetIp -PrefixLength $FixedPrefixLen -DefaultGateway $TargetGw -ErrorAction SilentlyContinue | Out-Null } catch {}
    }
    try { Set-DnsClientServerAddress -InterfaceIndex $ifIdx -ServerAddresses @($FixedDnsPrimary, $FixedDnsSecond) -ErrorAction SilentlyContinue } catch {}

    # 엔진 3: 레지스트리 중간 확인 후 미흡 시 WMI CIM 보강
    $regMid = Get-AdapterRegistryIPv4 -Nic $Nic
    if (-not (Test-RegistryMatchesTarget -RegObj $regMid -TargetIp $TargetIp -TargetGw $TargetGw)) {
        try {
            $wmiNic = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex=$ifIdx" -ErrorAction SilentlyContinue
            if ($wmiNic) {
                Invoke-CimMethod -InputObject $wmiNic -MethodName EnableStatic -Arguments @{ IPAddress = [string[]]@($TargetIp); SubnetMask = [string[]]@($FixedSubnetMask) } -ErrorAction SilentlyContinue | Out-Null
                Invoke-CimMethod -InputObject $wmiNic -MethodName SetGateways  -Arguments @{ DefaultIPGateway = [string[]]@($TargetGw); GatewayCostMetric = [uint16[]]@(1) } -ErrorAction SilentlyContinue | Out-Null
                Invoke-CimMethod -InputObject $wmiNic -MethodName SetDNSServerSearchOrder -Arguments @{ DNSServerSearchOrder = [string[]]@($FixedDnsPrimary, $FixedDnsSecond) } -ErrorAction SilentlyContinue | Out-Null
            }
        } catch {}
    }

    # 엔진 4: 앞선 3개 엔진이 레지스트리 영구 기록에 실패한 경우에만 직접 보정
    $regMid2 = Get-AdapterRegistryIPv4 -Nic $Nic
    if ($regMid2 -and -not (Test-RegistryMatchesTarget -RegObj $regMid2 -TargetIp $TargetIp -TargetGw $TargetGw)) {
        try {
            Set-ItemProperty -LiteralPath $regMid2.RegPath -Name 'EnableDHCP'     -Value 0 -Type DWord -ErrorAction SilentlyContinue
            Set-ItemProperty -LiteralPath $regMid2.RegPath -Name 'IPAddress'      -Value ([string[]]@($TargetIp)) -Type MultiString -ErrorAction SilentlyContinue
            Set-ItemProperty -LiteralPath $regMid2.RegPath -Name 'SubnetMask'     -Value ([string[]]@($FixedSubnetMask)) -Type MultiString -ErrorAction SilentlyContinue
            Set-ItemProperty -LiteralPath $regMid2.RegPath -Name 'DefaultGateway' -Value ([string[]]@($TargetGw)) -Type MultiString -ErrorAction SilentlyContinue
            Set-ItemProperty -LiteralPath $regMid2.RegPath -Name 'NameServer'     -Value "$FixedDnsPrimary,$FixedDnsSecond" -Type String -ErrorAction SilentlyContinue
        } catch {}
    }

    # 3단계: 유선은 어댑터 강제 리셋, 무선은 802.1X ASAN 인증 세션 유지 우선
    if (-not $IsWifi) {
        Write-Host "  -> [3단계] 유선 어댑터 [$nicName] 재시작(사용 안 함 -> 사용) 및 활성화 대기 중..." -ForegroundColor Yellow
        try {
            Get-NetAdapter -InterfaceIndex $ifIdx -ErrorAction Stop | Disable-NetAdapter -Confirm:$false -ErrorAction Stop
            Start-Sleep -Milliseconds 1500
            Get-NetAdapter -InterfaceIndex $ifIdx -ErrorAction Stop | Enable-NetAdapter -Confirm:$false -ErrorAction Stop
        } catch {
            Write-Host "     (참고: 어댑터 재시작 건너뜀 - $($_.Exception.Message))" -ForegroundColor DarkGray
        }
    } else {
        Write-Host "  -> [3단계] 무선 어댑터 [$nicName] (ASAN 인증 유지 모드) 활성 스택 반영 확인 중..." -ForegroundColor Yellow
    }

    # 4단계: 최대 6초 폴링 후 영구(Reg) + 활성(OS) 2중 검증
    $nicNow = $null; $actIp = $null; $actGw = ''; $actDns = @(); $actOk = $false
    for ($try = 1; $try -le 6; $try++) {
        Start-Sleep -Seconds 1
        $nicNow = Get-NetAdapter -InterfaceIndex $ifIdx -ErrorAction SilentlyContinue
        $actIp  = @(Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $TargetIp })[0]
        $actCfg = Get-NetIPConfiguration -InterfaceIndex $ifIdx -ErrorAction SilentlyContinue
        $actGw  = if ($actCfg -and $actCfg.IPv4DefaultGateway) { [string](@($actCfg.IPv4DefaultGateway)[0].NextHop) } else { '' }
        $actDns = @((Get-DnsClientServerAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
        $actOk  = ($null -ne $actIp -and $actGw -eq $TargetGw -and ($actDns -contains $FixedDnsPrimary) -and ($actDns -contains $FixedDnsSecond))

        if ($actOk) { break }
        if ($IsWifi -and $try -eq 3) {
            [void](Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments "wlan connect name=`"$TargetWifiSSID`" ssid=`"$TargetWifiSSID`" interface=`"$nicName`"")
        }
        if ((-not $IsWifi) -and $try -ge 2 -and $nicNow -and $nicNow.Status -eq 'Disconnected') { break }
    }

    $regNow = Get-AdapterRegistryIPv4 -Nic $nicNow
    $regOk  = Test-RegistryMatchesTarget -RegObj $regNow -TargetIp $TargetIp -TargetGw $TargetGw

    Write-Host ''
    Write-Host '  ==================== [IPv4 적용 실시간 검증 결과] ====================' -ForegroundColor Cyan
    Write-Host "   * 대상 어댑터   : $nicName (링크 상태: $($nicNow.Status))" -ForegroundColor White
    if ($IsWifi) {
        $wiNow = Get-WifiConnectionInfo -Nic $nicNow
        Write-Host "   * 연결된 Wi-Fi  : $($wiNow.SSID) (연결상태: $($wiNow.Connected))" -ForegroundColor $(if ($wiNow.SSID -ieq $TargetWifiSSID) { 'Green' } else { 'Red' })
    }
    Write-Host '   * 영구 설정(Reg): ' -NoNewline -ForegroundColor Gray
    if ($regOk) {
        Write-Host "[정상 기록] IP=$($regNow.IP) / GW=$($regNow.Gateway) / DNS=$($regNow.DNS)" -ForegroundColor Green
    } else {
        Write-Host "[불일치!] DHCP=$($regNow.EnableDHCP) / IP=$($regNow.IP) / GW=$($regNow.Gateway) / DNS=$($regNow.DNS)" -ForegroundColor Red
    }

    Write-Host '   * 활성 스택(OS) : ' -NoNewline -ForegroundColor Gray
    if ($actOk) {
        Write-Host "[정상 활성] IP=$TargetIp / GW=$actGw / DNS=$($actDns -join ', ')" -ForegroundColor Green
    } elseif ((-not $IsWifi) -and $nicNow.Status -ne 'Up' -and $regOk) {
        Write-Host '[랜선 미연결] 영구 설정은 완료됨 -> 랜선을 꽂으면 즉시 적용됩니다.' -ForegroundColor Yellow
    } else {
        $curActIps = (@(Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress -join ', ')
        Write-Host "[미반영 감지!] 활성IP=($curActIps) / GW=($actGw) / DNS=($($actDns -join ', '))" -ForegroundColor Red
    }
    Write-Host '  ======================================================================' -ForegroundColor Cyan

    return ($regOk -and ($actOk -or ((-not $IsWifi) -and $nicNow.Status -ne 'Up')))
}