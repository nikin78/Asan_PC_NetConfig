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

function Wait-AsanAdapterLink {
    param($Nic, [ValidateSet('Disabled','Enabled','Up')][string]$State, [int]$TimeoutMs, [string]$TargetIp)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $current = Get-AsanNetAdapter -InterfaceIndex $Nic.ifIndex
        $duplicate = $false
        if ($current -and $TargetIp) {
            $active = Get-AsanActiveIPv4 -Nic $current
            $duplicate = @($active.Addresses | Where-Object { $_.IPAddress -eq $TargetIp -and $_.AddressState -eq 'Duplicate' }).Count -gt 0
        }
        $ready = switch ($State) {
            'Disabled' { -not $current -or $current.Status -eq 'Disabled' -or ($current.DotNetAdapter -and $current.Status -eq 'Disconnected') }
            'Enabled' { $null -ne $current -and $current.Status -ne 'Disabled' }
            'Up' { $current.Status -eq 'Up' }
        }
        $remaining = $TimeoutMs - $watch.ElapsedMilliseconds
        if ($duplicate -or $ready -or $remaining -le 0) { break }
        Start-Sleep -Milliseconds ([int][Math]::Min(250, $remaining))
    } while ($true)
    [pscustomobject]@{ Nic = $current; Duplicate = $duplicate }
}

function Reset-WiredAdapter {
    [CmdletBinding(SupportsShouldProcess)]
    param($Nic, [switch]$SkipLinkWait, [string]$TargetIp)
    if ((Get-AdapterConnectionType -Nic $Nic) -ne 'WIRED' -or (Test-IsExcludedAdapter -Nic $Nic)) {
        Write-Warning '리셋할 유선 어댑터를 찾을 수 없습니다.'
        return $false
    }

    if (-not $PSCmdlet.ShouldProcess($Nic.Name, 'Restart wired adapter')) { return $false }
    Write-Host "  유선 어댑터 [$($Nic.Name)] 재시작 중..." -ForegroundColor Yellow
    try {
        try {
            Set-AsanAdapterEnabled -Nic $Nic -Enabled $false -Confirm:$false
            [void](Wait-AsanAdapterLink -Nic $Nic -State Disabled -TimeoutMs 1500)
        } finally {
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    Set-AsanAdapterEnabled -Nic $Nic -Enabled $true -Confirm:$false
                    break
                } catch {
                    if ($attempt -eq 3) { throw }
                    Start-Sleep -Milliseconds 250
                }
            }
        }
        if (-not $SkipLinkWait -and (Wait-AsanAdapterLink -Nic $Nic -State Up -TimeoutMs 4000 -TargetIp $TargetIp).Duplicate) {
            Write-Warning "IP 충돌이 감지되었습니다. $TargetIp"
            return $false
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
    $probes = [Collections.Generic.List[object]]::new()
    $allPassed = $true
    try {
        foreach ($target in $targets.GetEnumerator()) {
            $probe = @{ Label = $target.Key; Address = [string]$target.Value; Status = '주소 없음'; Ping = $null; Task = $null }
            $probes.Add($probe)
            if ((Test-ValidIPv4 -Ip $probe.Address) -and $probe.Address -ne '0.0.0.0') {
                try {
                    $probe.Ping = New-Object System.Net.NetworkInformation.Ping
                    $probe.Task = $probe.Ping.SendPingAsync($probe.Address, 1000)
                } catch { $probe.Status = '전송 오류' }
            }
        }
        foreach ($probe in $probes) {
            if ($probe.Task) {
                try { $probe.Status = [string]$probe.Task.GetAwaiter().GetResult().Status }
                catch { $probe.Status = '전송 오류' }
            }
            $passed = $probe.Status -eq 'Success'
            if (-not $passed) { $allPassed = $false }
            Write-Host "  Ping $($probe.Label) ($($probe.Address)) - $($probe.Status)" -ForegroundColor $(if ($passed) { 'Green' } else { 'Yellow' })
        }
    } finally {
        foreach ($probe in $probes) {
            if ($probe.Ping) { $probe.Ping.Dispose() }
        }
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
    param($Nic, [string]$Gateway, [string]$TargetIp)
    if (-not $PSCmdlet.ShouldProcess($Nic.Name, 'Restart wired adapter and verify connectivity')) { return $false }
    if (-not (Reset-WiredAdapter -Nic $Nic -TargetIp $TargetIp -Confirm:$false)) { return $false }
    return (Test-AsanActivationPing -Gateway $Gateway)
}

function Test-RegistryMatchesTarget {
    param($RegObj, [string]$TargetIp, [string]$TargetGw)
    if (-not $RegObj -or $null -eq $RegObj.EnableDHCP) { return $false }
    if ($RegObj.IPAddresses.Count -gt 1 -or $RegObj.Subnets.Count -gt 1 -or $RegObj.Gateways.Count -gt 1) { return $false }
    $servers = @($RegObj.DNS -split '[,\s]+' | Where-Object { $_ })
    return ($RegObj.EnableDHCP -eq 0 -and $RegObj.IP -eq $TargetIp -and $RegObj.Subnet -eq $FixedSubnetMask -and
        $RegObj.Gateway -eq $TargetGw -and $servers.Count -eq 2 -and $servers[0] -eq $FixedDnsPrimary -and $servers[1] -eq $FixedDnsSecond)
}

function Get-AsanIPv4Verification {
    param($Nic, [string]$TargetIp, [string]$TargetGw)
    $active = Get-AsanActiveIPv4 -Nic $Nic
    $address = @($active.Addresses | Where-Object IPAddress -eq $TargetIp)[0]
    $duplicate = $address.AddressState -eq 'Duplicate'
    $registry = Get-AdapterRegistryIPv4 -Nic $Nic
    $persistent = Test-RegistryMatchesTarget -RegObj $registry -TargetIp $TargetIp -TargetGw $TargetGw
    $maskOk = $address.PrefixLength -eq $FixedPrefixLen -or $address.SubnetMask -eq $FixedSubnetMask
    $dns = @($active.Dns | Where-Object { $_ })
    $otherAddresses = @($active.Addresses | Where-Object { $_.IPAddress -and $_.IPAddress -ne $TargetIp -and $_.IPAddress -notmatch '^169\.254\.' })
    $configured = ($address -and $maskOk -and -not $otherAddresses.Count -and $active.Gateways.Count -le 1 -and $active.Gateway -eq $TargetGw -and $null -ne $active.IsDhcp -and -not $active.IsDhcp -and
        $dns.Count -eq 2 -and $dns[0] -eq $FixedDnsPrimary -and $dns[1] -eq $FixedDnsSecond)
    [pscustomobject]@{
        Duplicate = $duplicate
        Active = ($configured -and $address.AddressState -eq 'Preferred')
        Tentative = ($configured -and $address.AddressState -eq 'Tentative')
        Persistent = $persistent
        Registry = $registry
        Network = $active
    }
}

function Set-AsanNetTcpIpIPv4 {
    [CmdletBinding(SupportsShouldProcess)]
    param([int]$Index, [string]$Ip, [string]$Gateway)
    if ($script:AsanNetTcpIpUnavailable -or -not $PSCmdlet.ShouldProcess($Index, 'Correct IPv4 and DNS through NetTCPIP')) { return }
    try {
        # An omitted PolicyStore writes both stores for new IPv4 and route entries.
        Set-NetIPInterface -InterfaceIndex $Index -AddressFamily IPv4 -Dhcp Disabled -ErrorAction Stop
        $addresses = @(Get-NetIPAddress -InterfaceIndex $Index -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction SilentlyContinue)
        $address = @($addresses | Where-Object IPAddress -eq $Ip)[0]
        if (-not $address) {
            New-NetIPAddress -InterfaceIndex $Index -IPAddress $Ip -PrefixLength $FixedPrefixLen -ErrorAction Stop | Out-Null
        } elseif ($address.PrefixLength -ne $FixedPrefixLen) {
            $address | Set-NetIPAddress -PrefixLength $FixedPrefixLen -ErrorAction Stop
        }
        $addresses | Where-Object { $_.IPAddress -ne $Ip } | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

        $routes = @(Get-NetRoute -InterfaceIndex $Index -DestinationPrefix '0.0.0.0/0' -PolicyStore ActiveStore -ErrorAction SilentlyContinue)
        if ($Gateway -notin $routes.NextHop) {
            New-NetRoute -InterfaceIndex $Index -DestinationPrefix '0.0.0.0/0' -NextHop $Gateway -RouteMetric 1 -ErrorAction Stop | Out-Null
        }
        $routes | Where-Object { $_.NextHop -ne $Gateway } | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    } catch { Write-Verbose $_.Exception.Message }
    try { Set-DnsClientServerAddress -InterfaceIndex $Index -ServerAddresses @($FixedDnsPrimary, $FixedDnsSecond) -ErrorAction Stop }
    catch { Write-Verbose $_.Exception.Message }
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

    Write-Host "  -> 어댑터 [$nicName (Index=$ifIdx)] IPv4 적용 및 교차 검증" -ForegroundColor Yellow
    $addressArgs = "interface ipv4 set address name=$ifIdx source=static address=$TargetIp mask=$FixedSubnetMask gateway=$TargetGw gwmetric=1"
    $netshCommands = @(
        "$addressArgs store=persistent"
        "$addressArgs store=active"
        "interface ipv4 set dnsservers name=$ifIdx source=static address=$FixedDnsPrimary register=primary validate=no"
        "interface ipv4 add dnsservers name=$ifIdx address=$FixedDnsSecond index=2 validate=no"
    )
    foreach ($arguments in $netshCommands) {
        try {
            $result = Invoke-NativeCommandCP949 -FilePath 'netsh.exe' -Arguments $arguments
            if ($result.ExitCode -ne 0) {
                Write-Warning "netsh 적용 실패 (Index=$ifIdx, ExitCode=$($result.ExitCode)). 다음 적용 단계에서 재확인합니다."
            }
        } catch { Write-Verbose $_.Exception.Message }
    }

    $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
    if (-not ($check.Duplicate -or ($check.Persistent -and ($check.Active -or $check.Tentative)))) {
        Set-AsanNetTcpIpIPv4 -Index $ifIdx -Ip $TargetIp -Gateway $TargetGw -Confirm:$false
        $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
    }
    if (-not ($check.Duplicate -or ($check.Persistent -and ($check.Active -or $check.Tentative)))) {
        try {
            $wmiNic = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "InterfaceIndex=$ifIdx" -ErrorAction Stop
            if ($wmiNic) {
                Invoke-CimMethod -InputObject $wmiNic -MethodName EnableStatic -Arguments @{ IPAddress = [string[]]@($TargetIp); SubnetMask = [string[]]@($FixedSubnetMask) } -ErrorAction SilentlyContinue | Out-Null
                Invoke-CimMethod -InputObject $wmiNic -MethodName SetGateways -Arguments @{ DefaultIPGateway = [string[]]@($TargetGw); GatewayCostMetric = [uint16[]]@(1) } -ErrorAction SilentlyContinue | Out-Null
                Invoke-CimMethod -InputObject $wmiNic -MethodName SetDNSServerSearchOrder -Arguments @{ DNSServerSearchOrder = [string[]]@($FixedDnsPrimary, $FixedDnsSecond) } -ErrorAction SilentlyContinue | Out-Null
            }
        } catch { Write-Verbose $_.Exception.Message }
        $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
    }
    if (-not $check.Duplicate -and -not $check.Persistent -and $check.Registry) {
        try {
            $path = $check.Registry.RegPath
            Set-ItemProperty -LiteralPath $path -Name 'EnableDHCP' -Value 0 -Type DWord -ErrorAction Stop
            Set-ItemProperty -LiteralPath $path -Name 'IPAddress' -Value ([string[]]@($TargetIp)) -Type MultiString -ErrorAction Stop
            Set-ItemProperty -LiteralPath $path -Name 'SubnetMask' -Value ([string[]]@($FixedSubnetMask)) -Type MultiString -ErrorAction Stop
            Set-ItemProperty -LiteralPath $path -Name 'DefaultGateway' -Value ([string[]]@($TargetGw)) -Type MultiString -ErrorAction Stop
            Set-ItemProperty -LiteralPath $path -Name 'NameServer' -Value "$FixedDnsPrimary,$FixedDnsSecond" -Type String -ErrorAction Stop
        } catch { Write-Verbose $_.Exception.Message }
        $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
    }

    $nicNow = if ($check.Duplicate) { $Nic } else { Get-AsanNetAdapter -InterfaceIndex $ifIdx }
    if (-not ($IsWifi -or $check.Duplicate -or $check.Tentative -or ($check.Persistent -and $check.Active)) -and $nicNow.Status -ne 'Disconnected') {
        [void](Reset-WiredAdapter -Nic $Nic -SkipLinkWait -Confirm:$false)
        $nicNow = Get-AsanNetAdapter -InterfaceIndex $ifIdx
        $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
    }

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $reconnectAttempted = $false
    while (-not ($check.Duplicate -or ($check.Persistent -and $check.Active))) {
        $elapsed = $watch.ElapsedMilliseconds
        if ($elapsed -ge 6000 -or (-not $IsWifi -and $nicNow.Status -eq 'Disconnected' -and $elapsed -ge 2000)) { break }
        if ($IsWifi -and -not $reconnectAttempted -and $elapsed -ge 3000) {
            $reconnectAttempted = $true
            $wifi = Get-WifiConnectionInfo -Nic $nicNow
            if (-not ($wifi.Connected -and $wifi.SSID -ieq $TargetWifiSSID)) { Connect-AsanWifiProfile -AdapterName $nicName }
        }
        Start-Sleep -Milliseconds ([int][Math]::Min(250, 6000 - $elapsed))
        $check = Get-AsanIPv4Verification -Nic $Nic -TargetIp $TargetIp -TargetGw $TargetGw
        if (-not $check.Duplicate) { $nicNow = Get-AsanNetAdapter -InterfaceIndex $ifIdx }
    }

    $ipConflict = $check.Duplicate
    $actOk = $check.Active
    $regOk = $check.Persistent
    $regNow = $check.Registry
    $actGw = $check.Network.Gateway
    $actDns = $check.Network.Dns
    $activeAddresses = $check.Network.Addresses

    Write-Host ''
    Write-Host '  ==================== [IPv4 적용 실시간 검증 결과] ====================' -ForegroundColor Cyan
    Write-Host "   * 대상 어댑터   : $nicName (링크 상태: $($nicNow.Status))" -ForegroundColor White
    if ($IsWifi -and -not $ipConflict) {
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
