[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive messages belong on the host stream.')]
param()

# ============================================================================
# IPv4 4중 강화 적용 엔진 (Numeric InterfaceIndex + NIC 리셋 + 2중 실시간 검증)
# ============================================================================

function Set-AsanAdapterEnabled {
    [CmdletBinding(SupportsShouldProcess)]
    param($Nic, [bool]$Enabled)
    if (-not $PSCmdlet.ShouldProcess($Nic.Name, "Set adapter enabled state to $Enabled")) { return }
    if (-not $Nic.DotNetAdapter) {
        try {
            if ($Enabled) {
                $Nic | Enable-NetAdapter -Confirm:$false -ErrorAction Stop | Out-Null
            } else {
                $Nic | Disable-NetAdapter -Confirm:$false -ErrorAction Stop | Out-Null
            }
            return
        } catch { Write-Verbose $_.Exception.Message }
    }
    $state = if ($Enabled) { 'ENABLED' } else { 'DISABLED' }
    $result = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments "interface set interface name=`"$($Nic.Name)`" admin=$state"
    if ($result.ExitCode -ne 0) { throw "netsh 어댑터 상태 변경 실패 ($state, ExitCode=$($result.ExitCode))" }
}

function Reset-WiredAdapter {
    [CmdletBinding(SupportsShouldProcess)]
    param($Nic)
    if ((Get-AdapterConnectionType -Nic $Nic) -ne 'WIRED' -or (Test-IsExcludedAdapter -Nic $Nic)) {
        Write-Warning '리셋할 유선 어댑터를 찾을 수 없습니다.'
        return $false
    }

    if (-not $PSCmdlet.ShouldProcess($Nic.Name, 'Restart wired adapter')) { return $false }
    Write-Host "  유선 어댑터 [$($Nic.Name)] 재시작 중..." -ForegroundColor Yellow
    try {
        try {
            Set-AsanAdapterEnabled -Nic $Nic -Enabled $false -Confirm:$false
            Start-Sleep -Milliseconds 1500
        } finally {
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Set-AsanAdapterEnabled -Nic $Nic -Enabled $true -Confirm:$false
                    break
                } catch {
                    if ($attempt -eq 3) { throw }
                    Start-Sleep -Milliseconds 500
                }
            }
        }
        return $true
    } catch {
        Write-Warning "유선 어댑터 [$($Nic.Name)] 리셋 실패: $($_.Exception.Message)"
        return $false
    }
}

function Test-AsanActivationPing {
    param([string]$Gateway)
    $missingPing = @(Get-AsanMissingSiteSetting -Feature 'Ping')
    if ($missingPing.Count -gt 0) {
        Write-Warning "개통 Ping 점검에 필요한 현장 설정이 누락되었습니다: $($missingPing -join ', ')"
        return $false
    }
    $targets = [ordered]@{ '게이트웨이' = $Gateway; 'DNS' = $FixedDnsPrimary; '백업서버' = $BackupServerIp }
    $allPassed = $true
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($target in $targets.GetEnumerator()) {
            $address = [string]$target.Value
            $status = '주소 없음'
            if ((Test-ValidIPv4 -Ip $address) -and $address -ne '0.0.0.0') {
                try {
                    $status = [string]$ping.Send($address, 1000).Status
                } catch {
                    $status = '전송 오류'
                }
            }
            $passed = $status -eq 'Success'
            if (-not $passed) { $allPassed = $false }
            Write-Host "  Ping $($target.Key) ($address) - $status" -ForegroundColor $(if ($passed) { 'Green' } else { 'Yellow' })
        }
    } finally {
        $ping.Dispose()
    }
    return $allPassed
}

function Get-AsanActivationReport {
    param($Nic, [string]$IpAddress, [string]$OldName, [string]$NewName)
    $mac = [string]$Nic.PermanentAddress
    if (-not $mac -or $mac -match '^([0:\-])+$') { $mac = [string]$Nic.MacAddress }
    if (-not $mac) { $mac = '확인 필요' }
    if (-not $OldName) { $OldName = '확인 필요' }
    if (-not $NewName) { $NewName = '확인 필요' }

    [pscustomobject]@{ IPAddress = $IpAddress; MacAddress = $mac; OldName = $OldName; NewName = $NewName }
}

function Show-AsanActivationCard {
    param($Nic, [string]$IpAddress, [string]$OldName, [string]$NewName)
    $report = Get-AsanActivationReport -Nic $Nic -IpAddress $IpAddress -OldName $OldName -NewName $NewName
    $extLabel = if ($SupportExt) { $SupportExt } else { '미설정(ASAN_SUPPORT_EXTENSION)' }

    Write-Host ''
    Write-Host "  ======================= [내선 $extLabel 보고 카드] =======================" -ForegroundColor White -BackgroundColor DarkRed
    Write-Host "   적용 IP         $IpAddress" -ForegroundColor Yellow
    Write-Host "   물리 MAC 주소   $($report.MacAddress)" -ForegroundColor Yellow
    Write-Host "   구→신 관리번호  $($report.OldName) → $($report.NewName)" -ForegroundColor Yellow
    Write-Host "   유지보수실(내선 $extLabel)에 전화해 망분리 작업 MAC 등록 또는 IP 차단 해제를 요청하세요." -ForegroundColor White
}

function Restart-WiredAdapterAndTestActivation {
    [CmdletBinding(SupportsShouldProcess)]
    param($Nic, [string]$Gateway)
    if (-not $PSCmdlet.ShouldProcess($Nic.Name, 'Restart wired adapter and verify connectivity')) { return $false }
    if (Reset-WiredAdapter -Nic $Nic -Confirm:$false) { Start-Sleep -Seconds 4 }
    return (Test-AsanActivationPing -Gateway $Gateway)
}

function Test-RegistryMatchesTarget {
    param($RegObj, [string]$TargetIp, [string]$TargetGw)
    if (-not $RegObj -or $null -eq $RegObj.EnableDHCP) { return $false }
    $servers = $RegObj.DNS -split '[,\s]+'
    $dnsOk = $servers -contains $FixedDnsPrimary -and $servers -contains $FixedDnsSecond
    return ($RegObj.EnableDHCP -eq 0 -and $RegObj.IP -eq $TargetIp -and $RegObj.Subnet -eq $FixedSubnetMask -and $RegObj.Gateway -eq $TargetGw -and $dnsOk)
}

function Set-AsanStaticIPv4 {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        $Nic,
        [string]$TargetIp,
        [string]$TargetGw,
        [bool]$IsWifi = $false,
        [switch]$Detailed
    )

    if (-not $Nic) {
        Write-Host '  [오류] 적용할 네트워크 어댑터를 찾을 수 없습니다.' -ForegroundColor Red
        if ($Detailed) { return [pscustomobject]@{ Status = 'Failed' } }
        return $false
    }

    $ifIdx   = [int]$Nic.ifIndex
    $nicName = [string]$Nic.Name
    if ($ifIdx -le 0 -or $TargetIp -eq '0.0.0.0' -or $TargetGw -eq '0.0.0.0' -or
        -not (Test-ValidIPv4 -Ip $TargetIp) -or -not (Test-ValidIPv4 -Ip $TargetGw)) {
        Write-Warning '어댑터 인덱스, IPv4 주소 또는 게이트웨이가 올바르지 않습니다.'
        if ($Detailed) { return [pscustomobject]@{ Status = 'Failed' } }
        return $false
    }

    $neededCfg = if ($IsWifi) { @('Dns', 'Wifi') } else { @('Dns') }
    $missingCfg = @(Get-AsanMissingSiteSetting -Feature $neededCfg)
    if ($missingCfg.Count -gt 0) {
        Write-Warning "고정 IPv4/DNS 적용에 필요한 현장 설정이 누락되었습니다: $($missingCfg -join ', ')"
        if ($Detailed) { return [pscustomobject]@{ Status = 'Failed' } }
        return $false
    }

    if (-not $PSCmdlet.ShouldProcess($nicName, "Set IPv4 address $TargetIp and DNS")) {
        if ($Detailed) { return [pscustomobject]@{ Status = 'Failed' } }
        return $false
    }

    Write-Host "  -> [1단계] 어댑터 [$nicName (Index=$ifIdx)] 기존 DHCP 및 Active/Persistent 설정 초기화..." -ForegroundColor Yellow
    foreach ($store in @('ActiveStore', 'PersistentStore')) {
        try {
            Set-NetIPInterface -InterfaceIndex $ifIdx -AddressFamily IPv4 -Dhcp Disabled -PolicyStore $store -ErrorAction SilentlyContinue
            Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -PolicyStore $store -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            Get-NetRoute -InterfaceIndex $ifIdx -DestinationPrefix '0.0.0.0/0' -PolicyStore $store -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
        } catch { Write-Verbose $_.Exception.Message }
    }

    Write-Host "  -> [2단계] 4중 엔진 교차 적용 (Netsh[Index] -> NetTCPIP -> WMI -> Registry 보정)..." -ForegroundColor Yellow

    # 엔진 1: Netsh (숫자 인터페이스 인덱스로 전달해 한글 어댑터명 인코딩 충돌 차단)
    $addressArgs = "interface ipv4 set address name=$ifIdx source=static address=$TargetIp mask=$FixedSubnetMask gateway=$TargetGw gwmetric=1"
    $netshCommands = @(
        "$addressArgs store=persistent"
        "$addressArgs store=active"
        "interface ipv4 set dnsservers name=$ifIdx source=static address=$FixedDnsPrimary register=primary validate=no"
        "interface ipv4 add dnsservers name=$ifIdx address=$FixedDnsSecond index=2 validate=no"
    )
    foreach ($arguments in $netshCommands) {
        $result = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments $arguments
        if ($result.ExitCode -ne 0) {
            Write-Warning "netsh 적용 실패 (Index=$ifIdx, ExitCode=$($result.ExitCode)). 다음 적용 단계에서 재확인합니다."
        }
    }

    # 엔진 2: NetTCPIP (ActiveStore/PersistentStore 보강)
    try {
        $hasActIp = @(Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $TargetIp }).Count -gt 0
        if (-not $hasActIp) {
            New-NetIPAddress -InterfaceIndex $ifIdx -IPAddress $TargetIp -PrefixLength $FixedPrefixLen -DefaultGateway $TargetGw -ErrorAction SilentlyContinue | Out-Null
        }
    } catch { Write-Verbose $_.Exception.Message }
    try { Set-DnsClientServerAddress -InterfaceIndex $ifIdx -ServerAddresses @($FixedDnsPrimary, $FixedDnsSecond) -ErrorAction SilentlyContinue } catch { Write-Verbose $_.Exception.Message }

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
        } catch { Write-Verbose $_.Exception.Message }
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
        } catch { Write-Verbose $_.Exception.Message }
    }

    # 3단계: 유선은 어댑터 강제 리셋, 무선은 802.1X 지정 SSID 인증 세션 유지 우선
    if (-not $IsWifi) {
        [void](Reset-WiredAdapter -Nic $Nic)
    } else {
        Write-Host "  -> [3단계] 무선 어댑터 [$nicName] (지정 SSID 인증 유지 모드) 활성 스택 반영 확인 중..." -ForegroundColor Yellow
    }

    # 4단계: 최대 6초 폴링 후 영구(Reg) + 활성(OS) 2중 검증
    $nicNow = $null; $actIp = $null; $actGw = ''; $actDns = @(); $actOk = $false; $ipConflict = $false
    $activeAddresses = @()
    for ($try = 1; $try -le 6; $try++) {
        Start-Sleep -Seconds 1
        $nicNow = Get-AsanNetAdapter -InterfaceIndex $ifIdx
        $activeAddresses = @(); $actGw = ''; $actDns = @()
        try {
            $activeAddresses = @(Get-NetIPAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction Stop)
        } catch { Write-Verbose $_.Exception.Message }
        try {
            $actCfg = Get-NetIPConfiguration -InterfaceIndex $ifIdx -ErrorAction Stop
            $actGw  = if ($actCfg.IPv4DefaultGateway) { [string](@($actCfg.IPv4DefaultGateway)[0].NextHop) } else { '' }
        } catch { Write-Verbose $_.Exception.Message }
        try {
            $actDns = @((Get-DnsClientServerAddress -InterfaceIndex $ifIdx -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses)
        } catch { Write-Verbose $_.Exception.Message }
        if ($activeAddresses.Count -eq 0 -or -not $actGw -or $actDns.Count -eq 0) {
            $fallback = Get-AsanDotNetIPv4 -Nic $Nic
            if ($fallback) {
                if ($activeAddresses.Count -eq 0) { $activeAddresses = $fallback.Addresses }
                if (-not $actGw) { $actGw = $fallback.Gateway }
                if ($actDns.Count -eq 0) { $actDns = $fallback.Dns }
            }
        }
        $actIp = @($activeAddresses | Where-Object { $_.IPAddress -eq $TargetIp })[0]
        $ipConflict = $actIp.AddressState -eq 'Duplicate'
        if ($ipConflict) { break }
        $maskOk = $actIp.PrefixLength -eq $FixedPrefixLen -or $actIp.SubnetMask -eq $FixedSubnetMask
        $actOk  = ($actIp.AddressState -eq 'Preferred' -and $maskOk -and $actGw -eq $TargetGw -and ($actDns -contains $FixedDnsPrimary) -and ($actDns -contains $FixedDnsSecond))

        if ($actOk) { break }
        if ($IsWifi -and $try -eq 3) {
            [void](Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments "wlan connect name=`"$TargetWifiSSID`" ssid=`"$TargetWifiSSID`" interface=`"$nicName`"")
        }
        if ((-not $IsWifi) -and $try -ge 2 -and $nicNow -and $nicNow.Status -eq 'Disconnected') { break }
    }

    $regNow = Get-AdapterRegistryIPv4 -Nic $Nic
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
    if ($ipConflict) {
        Write-Host "[IP 충돌] $TargetIp (AddressState = Duplicate). 해당 IP를 사용 중인 장비를 확인하세요." -ForegroundColor Red
    } elseif ($actOk) {
        Write-Host "[정상 활성] IP=$TargetIp / GW=$actGw / DNS=$($actDns -join ', ')" -ForegroundColor Green
    } elseif ((-not $IsWifi) -and $nicNow.Status -eq 'Disconnected' -and $regOk) {
        Write-Host '[랜선 미연결] 영구 설정은 완료됨 -> 랜선을 꽂으면 즉시 적용됩니다.' -ForegroundColor Yellow
    } else {
        $curActIps = ($activeAddresses.IPAddress -join ', ')
        Write-Host "[미반영 감지!] 활성IP=($curActIps) / GW=($actGw) / DNS=($($actDns -join ', '))" -ForegroundColor Red
    }
    Write-Host '  ======================================================================' -ForegroundColor Cyan

    $status = if ($ipConflict) { 'Duplicate' }
        elseif ($regOk -and $actOk) { 'Active' }
        elseif ($regOk -and -not $IsWifi -and $nicNow.Status -eq 'Disconnected') { 'PersistentOnly' }
        else { 'Failed' }
    if ($Detailed) { return [pscustomobject]@{ Status = $status } }
    return ($status -in 'Active', 'PersistentOnly')
}
