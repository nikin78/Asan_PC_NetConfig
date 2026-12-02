[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive messages belong on the host stream.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='The console entry point delegates mutations to interactive workflows.', Scope='Function', Target='^Start-AsanConsole$')]
param()

$script:NetClientRegistration = $null

function Select-AssetDbMatch {
    param([string]$OldId, [string]$IpAddress)
    $match = Find-AssetRecord -OldId $OldId -IpAddress $IpAddress
    if ($match.Candidates.Count -eq 0) { return $match }

    Write-Host ''
    Write-Host "  [중복 IP] $IpAddress 에 해당하는 자산을 선택하세요." -ForegroundColor Yellow
    Write-Host '   번호  구 관리번호 | 신규 관리번호 | 부서 | 위치' -ForegroundColor Cyan
    for ($i = 0; $i -lt $match.Candidates.Count; $i++) {
        $candidate = $match.Candidates[$i]
        $newId = if ($candidate.NewID) { $candidate.NewID } else { '미배정' }
        Write-Host "   [$($i + 1)] $($candidate.OldID) | $newId | $($candidate.Dept) | $($candidate.Location)"
    }
    while ($true) {
        $choice = ([string](Read-Host "  후보 번호 (1-$($match.Candidates.Count) / Enter=DB 매칭 건너뛰기)")).Trim()
        if (-not $choice) { return $match }
        $number = 0
        if ([int]::TryParse($choice, [ref]$number) -and $number -ge 1 -and $number -le $match.Candidates.Count) {
            return [pscustomobject]@{ Found = $true; MatchBy = 'IP주소 후보 선택'; Record = $match.Candidates[$number - 1]; Candidates = @() }
        }
        Write-Host '  목록에 있는 번호를 입력하세요.' -ForegroundColor Yellow
    }
}

function Get-PreferredOldAssetName {
    param([string]$ComputerName, [string]$NetClientAssetId)
    $computer = Test-AsanAssetName -Name $ComputerName
    if ($computer.IsValidFormat) { return $computer.Normalized }
    $netClient = Test-AsanAssetName -Name $NetClientAssetId
    if ($netClient.IsValidFormat) { return $netClient.Normalized }
    return $ComputerName
}

# ============================================================================
# [1] 백업 실행 (유선/무선, Wi-Fi SSID, DHCP 여부, 실제 서브넷 자동 감지 및 로컬 저장)
# ============================================================================
function Save-AsanNetworkBackup {
    param($cur, $nc6, [string]$SaveDir, $Inventory)

    $devices = @(foreach ($nic in $Inventory.Devices) {
        [pscustomobject]@{
            Type = Get-AdapterConnectionType $nic
            Name = [string]$nic.Name
            Model = [string]$nic.InterfaceDescription
            Status = [string]$nic.Status
            Mac = [string]$nic.MacAddress
            IsPrimary = $cur.AdapterIndex -gt 0 -and $nic.ifIndex -eq $cur.AdapterIndex
        }
    })
    $backupObj = [pscustomobject]@{
        SavedAt          = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        ComputerName     = $cur.ComputerName
        Workgroup        = $cur.Workgroup
        ConnectionType   = $cur.ConnectionType
        WifiSSID         = $cur.WifiSSID
        IsDHCP           = $cur.IsDHCP
        IPAddress        = $cur.IPAddress
        SubnetMask       = $FixedSubnetMask
        ActualSubnetMask = $cur.ActualSubnetMask
        Gateway          = $cur.Gateway
        DnsPrimary       = $FixedDnsPrimary
        DnsSecondary     = $FixedDnsSecond
        OldAdapter       = $cur.AdapterName
        OldMac           = $cur.MacAddress
        OldAdapterModel  = [string]$cur.AdapterModel
        OldAdapterMac    = [string]$cur.MacAddress
        OldAdapterStatus = [string]$cur.LinkStatus
        Adapters         = $devices
        ExcludedAdapters = $Inventory.Excluded
        NetClientAssetId   = $nc6.NetClientAssetId
        NetClientEmpId     = $nc6.NetClientEmpId
        NetClientUserName  = $nc6.NetClientUserName
        NetClientDept      = if ($nc6.NetClientDept) { $nc6.NetClientDept } else { $nc6.NetClientUserDept }
        NetClientUserDept  = $nc6.NetClientUserDept
        NetClientLocation  = $nc6.NetClientLocation
        NetClientDetailLoc = $nc6.NetClientDetailLoc
        NetClientEquipId   = $nc6.NetClientEquipId
        NetClientIP        = $nc6.NetClientIP
        NetClientSubnet    = $nc6.NetClientSubnet
        NetClientGateway   = $nc6.NetClientGateway
        NetClientDns       = $nc6.NetClientDns
    }

    $jsonText  = $backupObj | ConvertTo-Json -Depth 4
    $namedFile = Join-Path $saveDir "AsanNetBackup_$($cur.ComputerName)($($cur.IPAddress)).json"
    if (-not (Test-FixedAssetDbPath -Path $namedFile)) {
        throw '백업을 저장하려면 고정 로컬 디스크 경로를 선택하세요.'
    }
    $tempPath = Join-Path $saveDir ('.AsanNetBackup-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $tempFile = [IO.File]::Open($tempPath, 'CreateNew', 'Write', 'None')
    try {
        try {
            $writer = [IO.StreamWriter]::new($tempFile, [Text.UTF8Encoding]::new($true), 4096, $true)
            try { $writer.Write($jsonText) } finally { $writer.Dispose() }
            $tempFile.Flush($true)
        } finally { $tempFile.Dispose() }
        if ([IO.File]::Exists($namedFile)) {
            for ($attempt = 1; $attempt -le 6; $attempt++) {
                try {
                    [IO.File]::Replace($tempPath, $namedFile, [NullString]::Value)
                    break
                } catch [IO.IOException] {
                    $errorCode = $_.Exception.GetBaseException().HResult -band 0xFFFF
                    if ($attempt -eq 6 -or $errorCode -notin 32, 33, 1175) { throw }
                    Start-Sleep -Milliseconds (80 * $attempt)
                }
            }
        } else {
            [IO.File]::Move($tempPath, $namedFile)
        }
    } finally {
        if ([IO.File]::Exists($tempPath)) { [IO.File]::Delete($tempPath) }
    }

    return $namedFile
}

function Invoke-NetConfigBackup {
    $inventory = Get-AsanAdapterInventory -IncludeIPv4
    $cur = Get-CurrentSystemNetInfo -Inventory $inventory

    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '            [1] 기존 PC 네트워크(IP/DNS) · 컴퓨터명 · 작업그룹 백업       ' -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host '==========================================================================' -ForegroundColor Cyan

    if ($cur.IsCableUnplugged) {
        Write-Host ''
        Write-Host '  [경고!] 유선 랜선(LAN 케이블)이 물리적으로 연결되어 있지 않습니다!      ' -ForegroundColor White -BackgroundColor Red
        Write-Host '          (레지스트리에 남아있는 기존 고정 IP를 추출했으나, 케이블 연결을 확인하세요.)' -ForegroundColor Yellow
    }

    $dhcpTag = if ($cur.IsDHCP) { ' [DHCP 자동할당]' } else { ' [고정 IP]' }

    Write-Host ''
    Write-Host '  [현재 PC에서 추출된 설정값]' -ForegroundColor Yellow
    Write-Host '   * 컴퓨터 이름 : ' -NoNewline -ForegroundColor Gray; Write-Host $cur.ComputerName -ForegroundColor Green
    Write-Host '   * 작업 그룹   : ' -NoNewline -ForegroundColor Gray; Write-Host $cur.Workgroup -ForegroundColor Cyan
    Write-Host '   * 연결 방식   : ' -NoNewline -ForegroundColor Gray
    if ($cur.ConnectionType -eq 'WIFI') {
        $ssidDisp = if ($cur.WifiSSID) { "SSID: $($cur.WifiSSID)" } else { 'SSID 미연결' }
        Write-Host "무선 (Wi-Fi / $ssidDisp)" -ForegroundColor Magenta
    } else {
        Write-Host "유선 (Ethernet / $($cur.AdapterName))" -ForegroundColor White
    }
    Write-Host '   * IPv4 주소   : ' -NoNewline -ForegroundColor Gray; Write-Host "$($cur.IPAddress)$dhcpTag" -ForegroundColor Yellow
    Write-Host '   * 게이트웨이  : ' -NoNewline -ForegroundColor Gray; Write-Host "$($cur.Gateway) (실제 서브넷: $($cur.ActualSubnetMask))" -ForegroundColor White
    $dnsBackupText = if ($FixedDnsPrimary -and $FixedDnsSecond) { "$FixedDnsPrimary / $FixedDnsSecond (아산 고정)" } else { '미설정 (환경변수 또는 site.local.json 필요)' }
    Write-Host '   * 기본/보조DNS: ' -NoNewline -ForegroundColor Gray; Write-Host $dnsBackupText -ForegroundColor $(if ($FixedDnsPrimary -and $FixedDnsSecond) { 'White' } else { 'Yellow' })

    $nc6 = Get-NetClient6Info
    $backupOldId = Get-PreferredOldAssetName -ComputerName $cur.ComputerName -NetClientAssetId $nc6.NetClientAssetId
    $dbMatch = Select-AssetDbMatch -OldId $backupOldId -IpAddress $cur.IPAddress
    if ($dbMatch.Found) {
        $r = $dbMatch.Record
        Write-Host ''
        Write-Host "  [DB 사전 조회 결과 ($($dbMatch.MatchBy) 일치)]" -ForegroundColor Magenta
        Write-Host "   * 부서/위치    : $($r.Dept) / $($r.Location) ($($r.Shift))" -ForegroundColor White
        if ($r.NewID) {
            $tag = if ($r.ReissuedFlag) { ' (재활용 재출고: 끝자리 _ 자동 제거)' } else { '' }
            Write-Host "   * 예정 신규번호: $($r.NewID)$tag" -ForegroundColor Green
        } else {
            Write-Host "   * 작업 구분    : $($r.WorkType) (신규 배정번호 없음)" -ForegroundColor Cyan
        }
    }

    Write-Host ''
    Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host '  백업 파일을 저장할 로컬 경로를 선택하세요 (USB에는 쓰지 않습니다):' -ForegroundColor Yellow
    $desktopPath = [Environment]::GetFolderPath('Desktop')
    $hasDriveD   = Test-FixedAssetDbPath -Path 'D:\'
    Write-Host "   [1] 바탕화면   ($desktopPath)" -ForegroundColor Cyan
    Write-Host '   [2] C:\ 루트   (C:\)' -ForegroundColor Green
    if ($hasDriveD) {
        Write-Host '   [3] D:\ 루트   (D:\)' -ForegroundColor Yellow
    }
    Write-Host '   [Q] 취소하고 메인 메뉴로 복귀' -ForegroundColor Gray
    Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan

    $locPrompt = if ($hasDriveD) { '  저장 위치 선택 (1 / 2 / 3 / Q)' } else { '  저장 위치 선택 (1 / 2 / Q)' }
    $locChoice = ([string](Read-Host $locPrompt)).Trim()
    if ($locChoice -ieq 'Q' -or [string]::IsNullOrWhiteSpace($locChoice)) { return }

    $saveDir = $desktopPath
    if ($locChoice -eq '2') { $saveDir = 'C:\' }
    elseif ($locChoice -eq '3' -and $hasDriveD) { $saveDir = 'D:\' }

    try {
        $namedFile = Save-AsanNetworkBackup -cur $cur -nc6 $nc6 -SaveDir $saveDir -Inventory $inventory
    } catch {
        Write-Warning $_.Exception.Message
        return
    }

    Write-Host ''
    Write-Host '==========================================================================' -ForegroundColor Green
    Write-Host '  [백업 완료] 로컬 디스크에 백업 파일이 생성되었습니다!' -ForegroundColor Green
    Write-Host "   * 저장 경로 : $namedFile" -ForegroundColor White
    Write-Host "   * 감지 유형 : $(if ($cur.ConnectionType -eq 'WIFI') {'무선(Wi-Fi) -> 복원 시 자동설정.exe + 지정 SSID 연결 절차 자동 작동'} else {'유선(Ethernet)'})" -ForegroundColor Yellow
    Write-Host '==========================================================================' -ForegroundColor Green
    [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
}

# ============================================================================
# [2] & [3] 복원 및 수정 실행 (DB 매칭 + OldID 승계 + 유/무선 게이트 + 예약 검증)
# ============================================================================
function Remove-AsanBackupJsonFile {
    [CmdletBinding(SupportsShouldProcess)]
    param($File)
    $path = $File.FullName
    if ($File.Name -notlike 'AsanNetBackup_*.json' -or -not (Test-FixedAssetDbPath $path)) {
        throw '고정 로컬 디스크에 있는 AsanNetBackup JSON만 정리할 수 있습니다.'
    }
    $current = Get-Item -LiteralPath $path -ErrorAction Stop
    if ($current.LastWriteTimeUtc -ne $File.LastWriteTimeUtc -or $current.Length -ne $File.Length) {
        throw '백업을 불러온 뒤 파일이 변경되었습니다. 파일을 다시 확인하세요.'
    }
    if ($PSCmdlet.ShouldProcess($path, 'Remove used backup')) {
        Remove-Item -LiteralPath $path -ErrorAction Stop
    }
}

function Get-AsanBackupJsonFile {
    $candidates = New-Object System.Collections.Generic.List[IO.FileInfo]
    $searchDirs = @(
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        'C:\',
        'D:\'
    ) | Select-Object -Unique

    foreach ($d in $searchDirs) {
        if (-not (Test-FixedAssetDbPath -Path $d)) { continue }
        if (Test-Path -LiteralPath $d) {
            foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter 'AsanNetBackup_*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
                if (-not ($candidates | Where-Object { $_.FullName -ieq $f.FullName })) {
                    $candidates.Add($f)
                }
            }
        }
    }

    $candidates.ToArray()
}

function Select-BackupJsonFile {
    $candidates = @(Get-AsanBackupJsonFile)

    if ($candidates.Count -eq 0) {
        Write-Host ''
        Write-Host '  [!] 바탕화면, C:\ 또는 D:\ 루트에서 백업 파일(AsanNetBackup_*.json)을 찾지 못했습니다.' -ForegroundColor Yellow
        $manualIn = ([string](Read-Host '  백업 파일 전체 경로 입력 또는 [M]=수동 입력 모드 (취소: Enter)')).Trim().Trim('"')
        if ([string]::IsNullOrWhiteSpace($manualIn)) { return $null }
        if ($manualIn -ieq 'M') { return 'MANUAL_MODE' }
        if (Test-Path -LiteralPath $manualIn) { return (Get-Item -LiteralPath $manualIn) }
        Write-Host '  [오류] 해당 파일을 찾을 수 없습니다.' -ForegroundColor Red
        Start-Sleep -Seconds 1.5
        return $null
    }

    Write-Host ''
    Write-Host '  [탐색된 로컬 백업 파일 목록]' -ForegroundColor Yellow
    $idx = 1
    foreach ($c in $candidates) {
        Write-Host ('   [{0}] {1,-44} ({2} | {3})' -f $idx, $c.Name, $c.LastWriteTime.ToString('yyyy-MM-dd HH:mm'), $c.DirectoryName) -ForegroundColor Cyan
        $idx++
    }
    Write-Host '   [M] 백업 파일 없이 처음부터 수동 입력' -ForegroundColor Gray
    Write-Host ''
    while ($true) {
        $sel = ([string](Read-Host '  불러올 파일 번호 선택 (Enter=1번 / M=수동 / Q=취소)')).Trim()
        if ($sel -ieq 'Q') { return $null }
        if ($sel -ieq 'M') { return 'MANUAL_MODE' }
        if (-not $sel) { return $candidates[0] }
        $number = 0
        if ([int]::TryParse($sel, [ref]$number) -and $number -ge 1 -and $number -le $candidates.Count) {
            return $candidates[$number - 1]
        }
        Write-Warning '목록에 있는 파일 번호를 입력하세요.'
    }
}

function Invoke-AsanActivationCheck {
    param($Nic, [string]$IpAddress, [string]$Gateway, [string]$OldName, [string]$NewName, [switch]$ResetFirst)
    $wired = (Get-AdapterConnectionType -Nic $Nic) -eq 'WIRED'
    $passed = if ($ResetFirst) {
        Restart-WiredAdapterAndTestActivation -Nic $Nic -Gateway $Gateway -TargetIp $IpAddress
    } else {
        Test-AsanActivationPing -Gateway $Gateway
    }
    while (-not $passed) {
        Show-AsanActivationCard -Nic $Nic -IpAddress $IpAddress -OldName $OldName -NewName $NewName
        $retryKey = if ($wired) { 'B' } else { 'P' }
        $retryLabel = if ($wired) { '유선 어댑터 리셋 및 Ping 재검증' } else { 'Ping 재검증' }
        Write-Host "   통화 후 [$retryKey] $retryLabel" -ForegroundColor Cyan
        $choice = ([string](Read-Host "  선택 ($retryKey=재검증 / Enter=계속 / Q=메인 메뉴)")).Trim()
        if ($choice -ieq 'Q') { return $false }
        if (-not $choice) { break }
        if ($choice -ieq $retryKey) {
            $passed = if ($wired) {
                Restart-WiredAdapterAndTestActivation -Nic $Nic -Gateway $Gateway -TargetIp $IpAddress
            } else {
                Test-AsanActivationPing -Gateway $Gateway
            }
        }
    }
    return $true
}

function Invoke-DashboardWiredReset {
    $missingPing = @(Get-AsanMissingSiteSetting -Feature 'Ping')
    if ($missingPing.Count -gt 0) {
        Write-Warning "개통 점검을 실행하려면 현장 설정이 필요합니다: $($missingPing -join ', ') (환경변수 또는 site.local.json 확인)"
        [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
        return
    }
    $nic = Get-TargetNetAdapter -PreferredType 'WIRED'
    if (-not $nic) {
        Write-Warning '리셋할 유선 어댑터가 없습니다.'
    } else {
        $info = Get-CurrentSystemNetInfo -CustomNic $nic -UseConfiguredGatewayOnly
        $newName = if ($info.PendingName) { $info.PendingName } else { $info.ComputerName }
        $check = Invoke-AsanActivationCheck -Nic $nic -IpAddress $info.IPAddress -Gateway $info.Gateway -OldName $info.ComputerName -NewName $newName -ResetFirst
        if (-not $check) { return }
    }
    [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
}

function Set-AsanComputerIdentity {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$TargetWorkgroup, [string]$TargetName, [switch]$Detailed, [switch]$Interactive)

    if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, "Set computer name to $TargetName and workgroup to $TargetWorkgroup")) {
        if ($Detailed) { return [pscustomobject]@{ NeedReboot = $false; ManualRequired = $true } }
        return $false
    }

    $needReboot = $false
    $manualRequired = $false
    Write-Host ''
    Write-Host "  [2/3] 작업 그룹 [$TargetWorkgroup] 설정 확인 중..." -ForegroundColor Yellow
    try {
        if ((Get-AsanWorkgroup) -ine $TargetWorkgroup) {
            $change = Add-Computer -WorkgroupName $TargetWorkgroup -PassThru -ErrorAction Stop
            if (-not $change.HasSucceeded) { throw 'Windows에서 작업그룹 변경을 확인하지 못했습니다.' }
            $needReboot = $true
            Write-Host "        -> 작업 그룹 [$TargetWorkgroup] 변경을 요청했습니다." -ForegroundColor Green
        } else {
            Write-Host "        -> 이미 [$TargetWorkgroup] 작업 그룹입니다." -ForegroundColor Green
        }
    } catch {
        Write-Warning "작업 그룹 변경 실패: $($_.Exception.Message)"
        $manualRequired = $true
    }

    Write-Host "  [3/3] 컴퓨터 이름 [$TargetName] 설정 확인 중..." -ForegroundColor Yellow
    try {
        if ($env:COMPUTERNAME -ine $TargetName -and (Get-PendingComputerName) -ine $TargetName) {
            Rename-Computer -NewName $TargetName -Force -ErrorAction Stop | Out-Null
            if ((Get-PendingComputerName) -ine $TargetName) { throw '레지스트리에 새 이름이 예약되지 않았습니다.' }
        }
        if ($env:COMPUTERNAME -ine $TargetName) { $needReboot = $true }
    } catch {
        Write-Warning "컴퓨터 이름 변경 실패: $($_.Exception.Message)"
        $manualRequired = $true
    }

    if ($Detailed -and -not $Interactive) {
        return [pscustomobject]@{ NeedReboot = $needReboot; ManualRequired = $manualRequired }
    }

    if ($manualRequired) {
        Write-Host "  시스템 속성(sysdm.cpl)의 [컴퓨터 이름] → [변경]에서 이름 [$TargetName]과 작업 그룹 [$TargetWorkgroup]을 확인하세요." -ForegroundColor Yellow
        $answer = ([string](Read-Host '  시스템 속성을 열까요? (Y=열기 / Enter=건너뛰기)')).Trim()
        if ($answer -ieq 'Y') {
            try {
                Start-Process 'sysdm.cpl' -ErrorAction Stop
                $completed = ([string](Read-Host '  변경을 저장했습니까? (Y=저장 완료 / Enter=건너뛰기)')).Trim()
                if ($completed -ieq 'Y') {
                    $needReboot = $true
                    $manualRequired = $false
                }
            } catch {
                Write-Warning "시스템 속성을 열 수 없습니다. 실행 창에서 sysdm.cpl을 여세요. $($_.Exception.Message)"
            }
        }
    }
    if ($Detailed) { return [pscustomobject]@{ NeedReboot = $needReboot; ManualRequired = $manualRequired } }
    return $needReboot
}

function Invoke-NetConfigRestore {
    param([switch]$ManualOnly)

    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '       [복원 및 수정] 관리번호 DB 매칭 · 유/무선 감지 · 고정 IP/DNS      ' -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host '==========================================================================' -ForegroundColor Cyan

    $selectedSrc = if ($ManualOnly) { 'MANUAL_MODE' } else { Select-BackupJsonFile }
    if (-not $selectedSrc) { return }

    $origOldName    = ''
    $targetName     = ''
    $targetWg       = 'WORKGROUP'
    $targetIp       = ''
    $oldGw          = ''
    $backupConnType = 'WIRED'
    $lookupIpOnly   = $false
    $useNetClientId = $false
    $bData = $null

    if ($selectedSrc -eq 'MANUAL_MODE') {
        $cur = Get-CurrentSystemNetInfo
        $backupConnType = if ($cur.ConnectionType -eq 'WIFI') { 'WIFI' } else { 'WIRED' }
        Write-Host ''
        $lookupIn = ([string](Read-Host '  DB 조회할 기존 PC 관리번호 또는 IP 입력 (건너뛰기: Enter)')).Trim().ToUpperInvariant()
        if ($lookupIn) {
            if (Test-ValidIPv4 -Ip $lookupIn) {
                $targetIp    = $lookupIn
                $origOldName = $cur.ComputerName
                $lookupIpOnly = $true
            } else {
                $origOldName = ($lookupIn -replace '_+$', '')
                $targetIp    = if ($cur.IPAddress -ne '0.0.0.0') { $cur.IPAddress } else { '' }
            }
        } else {
            $origOldName = $cur.ComputerName
            $targetIp    = if ($cur.IPAddress -ne '0.0.0.0') { $cur.IPAddress } else { '' }
        }
        $targetName = $origOldName
        $targetWg   = $cur.Workgroup
        $oldGw      = $cur.Gateway
    } else {
        try {
            if ($selectedSrc -isnot [IO.FileInfo] -or $selectedSrc.Extension -ne '.json') {
                throw 'Asan NetConfig 백업 JSON 파일을 선택하세요.'
            }
            $bData = Get-Content -LiteralPath $selectedSrc.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($bData -isnot [pscustomobject] -or -not $bData.ComputerName -or -not $bData.PSObject.Properties['IPAddress']) {
                throw '컴퓨터 이름과 IPv4가 들어 있는 백업이 필요합니다.'
            }
        } catch {
            Write-Warning "백업을 읽을 수 없습니다. $($_.Exception.Message)"
            [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
            return
        }
        $origOldName = ([string]$bData.ComputerName).Trim().ToUpperInvariant()
        $targetName  = $origOldName
        $targetWg    = if ([string]::IsNullOrWhiteSpace($bData.Workgroup)) { 'WORKGROUP' } else { ([string]$bData.Workgroup).Trim().ToUpperInvariant() }
        $targetIp    = ([string]$bData.IPAddress).Trim()
        $oldGw       = ([string]$bData.Gateway).Trim()

        $rawConn = ([string]$bData.ConnectionType).Trim().ToUpperInvariant()
        if ($rawConn -eq 'WIFI' -or ([string]$bData.OldAdapter -match '(?i)wi-?fi|wireless|wlan|무선')) {
            $backupConnType = 'WIFI'
        } else {
            $backupConnType = 'WIRED'
        }

        $wasDhcp = ($null -ne $bData.PSObject.Properties['IsDHCP'] -and [bool]$bData.IsDHCP)

        Write-Host ''
        Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
        Write-Host "  [불러온 원본 백업 정보] (백업 일시: $($bData.SavedAt))" -ForegroundColor Yellow
        Write-Host "   * 원본 컴퓨터명 : $origOldName" -ForegroundColor White
        Write-Host "   * 원본 작업그룹 : $targetWg" -ForegroundColor White
        Write-Host "   * 원본 IPv4주소 : $targetIp$(if ($wasDhcp) {'  (참고: 원본은 DHCP 자동할당 상태였음)'} else {''})" -ForegroundColor White
        Write-Host "   * 백업 연결방식 : $(if ($backupConnType -eq 'WIFI') {'무선 (Wi-Fi -> 복원 시 지정 SSID 무선망 설치·인증 선행!)'} else {'유선 (Ethernet)'})" -ForegroundColor $(if ($backupConnType -eq 'WIFI') {'Magenta'} else {'Cyan'})
        if ($bData.OldAdapterModel) { Write-Host "   * 백업 모델명   : $($bData.OldAdapterModel)" -ForegroundColor White }
        Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
        $preferred = Get-PreferredOldAssetName -ComputerName $origOldName -NetClientAssetId $bData.NetClientAssetId
        if ($preferred -and $preferred -ne $origOldName -and -not (Test-AsanAssetName $origOldName).IsValidFormat) {
            $origOldName = $preferred
            $useNetClientId = $true
            Write-Host "  [넷클라 관리번호] 백업된 [$preferred] 을(를) 사용합니다." -ForegroundColor Cyan
        }
    }

    # 1단계: 관리번호 우선 조회. IP를 직접 입력한 경우 해당 IP로 조회.
    $lookupOldId = if ($lookupIpOnly) { '' } else { $origOldName }
    $lookupIp = if (-not $useNetClientId) { $targetIp }
    $dbRes = Select-AssetDbMatch -OldId $lookupOldId -IpAddress $lookupIp
    $dbMatchedNewId = ''
    $dbRecord = $null

    if ($dbRes.Found) {
        $dbRecord = $dbRes.Record
        if ([string]::IsNullOrWhiteSpace($targetIp) -and (Test-ValidIPv4 -Ip $dbRecord.DB_IP)) {
            $targetIp = $dbRecord.DB_IP
        }
        Write-Host ''
        Write-Host '  ========================================================================' -ForegroundColor Magenta
        Write-Host "   [DB 매칭 결과 ($($dbRes.MatchBy))]" -ForegroundColor Green
        Write-Host "   * 구 관리번호 : $($dbRecord.OldID)  |  DB 구분: $($dbRecord.WorkType) ($($dbRecord.Shift))" -ForegroundColor White
        Write-Host "   * 부서 / 위치 : $($dbRecord.Dept) / $($dbRecord.Location)" -ForegroundColor Gray
        if ($dbRecord.NewID) {
            $dbMatchedNewId = $dbRecord.NewID
            Write-Host '   * 신규 관리번호: ' -NoNewline -ForegroundColor White
            Write-Host " $dbMatchedNewId " -NoNewline -ForegroundColor Black -BackgroundColor Green
            if ($dbRecord.ReissuedFlag) {
                Write-Host "  <-- 재활용 재출고(끝자리 '_' 자동 제거 완료!)" -ForegroundColor Yellow
            } else {
                Write-Host ''
            }
        } else {
            Write-Host '   * 신규 관리번호: DB에 배정된 신규 번호 없음 (업그레이드 또는 미배정)' -ForegroundColor Yellow
        }
        Write-Host '  ========================================================================' -ForegroundColor Magenta
    }

    # 2단계: 조회한 자산의 관리번호 승계 및 기종 판별
    $assetCheck = Test-AsanAssetName -Name $origOldName
    if ($dbRes.Found -and $dbRecord.OldID -and ($lookupIpOnly -or -not $assetCheck.IsValidFormat -or $dbRes.MatchBy -eq 'IP주소 후보 선택')) {
        Write-Host "  [관리번호 승계] 조회된 자산의 구 관리번호 [$($dbRecord.OldID)] 을(를) 사용합니다." -ForegroundColor Cyan
        $origOldName = $dbRecord.OldID
        $targetName  = $origOldName
        $assetCheck  = Test-AsanAssetName -Name $origOldName
    }
    if ($assetCheck.IsValidFormat) {
        $origOldName = $assetCheck.Normalized
        $targetName = $origOldName
    }

    if ($dbMatchedNewId) {
        Write-Host ''
        $extraOpt = if ($assetCheck.Category -eq 'RECYCLE') { ' / K=기존번호 유지' } else { '' }
        $useDb = ([string](Read-Host "  DB 매칭 신규 관리번호 [$dbMatchedNewId] 을(를) 적용할까요? (Enter/Y=적용$extraOpt / N=직접 입력)")).Trim()
        if ([string]::IsNullOrWhiteSpace($useDb) -or $useDb -ieq 'Y') {
            $targetName = $dbMatchedNewId
        } elseif ($assetCheck.Category -eq 'RECYCLE' -and $useDb -ieq 'K') {
            $targetName = $origOldName
        } else {
            $targetName = Request-NewAssetNumber -ReasonMessage '직접 적용할 새 관리번호를 입력하세요.' -SuggestedId $dbMatchedNewId
        }
    } elseif (-not $assetCheck.IsValidFormat) {
        $targetName = Request-NewAssetNumber -ReasonMessage "기존 이름 [$origOldName] 이(가) 아산병원 표준 관리번호 양식(예: C179810H6)이 아닙니다."
    } elseif ($assetCheck.Category -eq 'DISPOSAL') {
        Write-Host ''
        Write-Host "  [기종 판별] [$origOldName] 기종: [$($assetCheck.ModelCode)] -> " -NoNewline -ForegroundColor White
        Write-Host ' [폐기/교체 대상 PC (S5/H4/H5/H6/H8 등)] ' -ForegroundColor White -BackgroundColor Red
        $targetName = Request-NewAssetNumber -ReasonMessage "폐기 대상 기종($($assetCheck.ModelCode))이며 DB 매칭 번호가 없습니다. 새 관리번호(D8 등)를 입력하세요."
    } elseif ($assetCheck.Category -eq 'RECYCLE') {
        Write-Host ''
        Write-Host "  [기종 판별] [$origOldName] 기종: [$($assetCheck.ModelCode)] -> " -NoNewline -ForegroundColor White
        Write-Host ' [업그레이드 / 재활용 대상] ' -ForegroundColor Black -BackgroundColor Green
        Write-Host ''
        Write-Host '  현재 진행 중인 작업 유형을 선택하세요:' -ForegroundColor Yellow
        Write-Host "   [1] 업그레이드 (기존 관리번호 [$origOldName] 그대로 유지)" -ForegroundColor Green
        Write-Host '   [2] PC 본체 교체 (새 관리번호 직접 입력)' -ForegroundColor Cyan

        while ($true) {
            $workType = ([string](Read-Host '  작업 유형 선택 (1=업그레이드 유지 / 2=본체 교체 새 번호 입력)')).Trim()
            if ($workType -eq '1') {
                $targetName = $origOldName
                break
            } elseif ($workType -eq '2') {
                $targetName = Request-NewAssetNumber -ReasonMessage 'PC 본체 교체를 선택하셨습니다. 새로 설치하는 본체의 관리번호를 입력하세요.'
                break
            }
        }
    } else {
        Write-Host ''
        $keepAns = ([string](Read-Host "  관리번호 [$origOldName] 을(를) 그대로 사용하시겠습니까? (Enter/Y=유지 / N=새로 입력)")).Trim()
        if ($keepAns -ieq 'N') {
            $targetName = Request-NewAssetNumber -ReasonMessage '새로운 관리번호를 입력하세요.'
        }
    }

    # 3단계: 대상 어댑터 자동 선택 및 적용 전 최종 확인/수정 루프 (5개 항목 수정 가능)
    $devices = @(Get-ValidAsanAdapter)
    $selectedNic = Get-AsanBackupAdapterRecommendation -Devices $devices -ConnectionType $backupConnType -Model $bData.OldAdapterModel
    $missingWifiWarn = $backupConnType -eq 'WIFI' -and (Get-AdapterConnectionType $selectedNic) -ne 'WIFI'

    while ($true) {
        if ($selectedNic) {
            $selectedNic = Get-AsanNetAdapter -InterfaceIndex $selectedNic.ifIndex
        }
        $selConnType = if ($selectedNic) { Get-AdapterConnectionType -Nic $selectedNic } else { $backupConnType }
        $isWifiMode  = ($selConnType -eq 'WIFI')
        $targetGw    = Get-GatewayFromIP -IpAddress $targetIp -OldGateway $oldGw
        $nicLabel    = if ($selectedNic) {
            $typeStr = if ($isWifiMode) { '무선 Wi-Fi' } else { '유선 LAN' }
            "$($selectedNic.Name) [$typeStr / $($selectedNic.Status)] - $($selectedNic.InterfaceDescription)"
        } else { '유효한 유선/무선 어댑터 없음' }

        Clear-Host
        Write-Host '==========================================================================' -ForegroundColor Cyan
        Write-Host '             [복원될 설정값 최종 확인 및 수정 (적용 전 단계)]             ' -ForegroundColor White -BackgroundColor DarkBlue
        Write-Host '==========================================================================' -ForegroundColor Cyan

        if ($missingWifiWarn -and (-not $isWifiMode)) {
            Write-Host ''
            Write-Host '  ========================================================================' -ForegroundColor Red
            Write-Host '   [경고!] 백업은 무선(Wi-Fi)이나 현재 PC에서 무선 랜카드가 감지되지 않음! ' -ForegroundColor White -BackgroundColor Red
            Write-Host '   -> USB 무선 랜카드를 장착한 뒤 [R]로 재탐색하거나, 유선이면 그대로 진행하세요.' -ForegroundColor Yellow
            Write-Host '  ========================================================================' -ForegroundColor Red
        } elseif ($selectedNic -and (-not $isWifiMode) -and ($selectedNic.Status -ne 'Up')) {
            Write-Host ''
            Write-Host '  ========================================================================' -ForegroundColor Red
            Write-Host '   [경고!] 유선 랜선(LAN 케이블)이 물리적으로 연결되어 있지 않습니다!     ' -ForegroundColor White -BackgroundColor Red
            Write-Host "   현재 어댑터 [$($selectedNic.Name)] 상태: $($selectedNic.Status)" -ForegroundColor Yellow
            Write-Host '   -> PC 본체 뒷면 랜선을 연결한 뒤 [R]로 새로고침하거나, 무선 PC면 [4]로 변경하세요.' -ForegroundColor Yellow
            Write-Host '  ========================================================================' -ForegroundColor Red
        } elseif ($isWifiMode) {
            Write-Host ''
            Write-Host "  [무선 모드 안내] 적용 시작 시 wifi\자동설정.exe 실행 후 [$TargetWifiSSID] 연결을 확인하고 IP를 복원합니다." -ForegroundColor Magenta
        }

        Write-Host ''
        Write-Host '  [수정 가능 항목]' -ForegroundColor Yellow
        Write-Host '   [1] 컴퓨터 이름 (관리번호) : ' -NoNewline -ForegroundColor White; Write-Host $targetName -ForegroundColor Green
        Write-Host '   [2] 작업 그룹 (Workgroup)  : ' -NoNewline -ForegroundColor White; Write-Host $targetWg -ForegroundColor Cyan
        Write-Host '   [3] 고정 IPv4 주소         : ' -NoNewline -ForegroundColor White; Write-Host $targetIp -ForegroundColor Yellow
        Write-Host '   [4] 대상 네트워크 어댑터   : ' -NoNewline -ForegroundColor White; Write-Host $nicLabel -ForegroundColor Magenta
        Write-Host '   [5] 기본 게이트웨이        : ' -NoNewline -ForegroundColor White; Write-Host "$targetGw (특수 VLAN 시 수동 수정 가능)" -ForegroundColor White
        Write-Host ''
        Write-Host '  [아산병원 표준 고정 항목 (자동 적용)]' -ForegroundColor Gray
        Write-Host "   * 서브넷 마스크            : $FixedSubnetMask (고정)" -ForegroundColor DarkGray
        $dnsTargetText = if ($FixedDnsPrimary -and $FixedDnsSecond) { "$FixedDnsPrimary / $FixedDnsSecond (고정)" } else { '미설정 (적용 전 환경변수 또는 site.local.json 설정 필요)' }
        Write-Host "   * 기본 / 보조 DNS          : $dnsTargetText" -ForegroundColor $(if ($FixedDnsPrimary -and $FixedDnsSecond) { 'DarkGray' } else { 'Yellow' })
        Write-Host '==========================================================================' -ForegroundColor Cyan
        Write-Host '  * 수정: [1] 이름 / [2] 작업그룹 / [3] IPv4 / [4] 어댑터 / [5] 게이트웨이 / [R] 재탐색' -ForegroundColor White
        Write-Host '  * 적용: [Enter] 또는 [A] 누르면 복원 절차 시작' -ForegroundColor Green
        Write-Host '  * 취소: [Q] 메인 메뉴로 복귀' -ForegroundColor Gray
        Write-Host '==========================================================================' -ForegroundColor Cyan

        $editChoice = ([string](Read-Host '  선택 (1-5 수정 / R 재탐색 / Enter 또는 A = 적용 / Q = 취소)')).Trim()

        if ([string]::IsNullOrWhiteSpace($editChoice) -or $editChoice -ieq 'A') {
            $reqFeatures = if ($isWifiMode) { @('Dns', 'Wifi', 'Ping') } else { @('Dns', 'Ping') }
            $missingApply = @(Get-AsanMissingSiteSetting -Feature $reqFeatures)
            if ($missingApply.Count -gt 0) {
                Write-Host "  [현장 설정 필요] 적용 작업을 위해 다음 설정이 필요합니다: $($missingApply -join ', ')" -ForegroundColor Red
                Write-Host '  -> 환경변수(Process/User/Machine) 또는 실행 폴더 site.local.json을 설정한 뒤 다시 실행하세요.' -ForegroundColor Yellow
                [void](([string](Read-Host '  Enter를 누르면 확인 화면으로 돌아갑니다')).Trim())
                continue
            }
            if (-not (Test-ValidIPv4 -Ip $targetIp) -or $targetIp -eq '0.0.0.0') {
                Write-Host '  [오류] 유효한 IPv4 주소가 아닙니다. [3]번을 눌러 IPv4 주소를 입력하세요.' -ForegroundColor Red
                Start-Sleep -Seconds 2
                continue
            }
            if (-not (Test-ValidIPv4 -Ip $targetGw) -or $targetGw -eq '0.0.0.0') {
                Write-Host '  [오류] 유효한 게이트웨이 주소가 아닙니다. [5]번을 눌러 게이트웨이를 입력하세요.' -ForegroundColor Red
                Start-Sleep -Seconds 2
                continue
            }
            break
        } elseif ($editChoice -ieq 'Q') {
            return
        } elseif ($editChoice -ieq 'R') {
            $reNic = Get-TargetNetAdapter -PreferredType $backupConnType
            if ($reNic) { $selectedNic = $reNic; $missingWifiWarn = $false }
        } elseif ($editChoice -eq '1') {
            $targetName = Request-NewAssetNumber -ReasonMessage '수정할 새 컴퓨터 이름(관리번호)을 입력하세요.' -SuggestedId $dbMatchedNewId
        } elseif ($editChoice -eq '2') {
            $newWg = ([string](Read-Host "  새 작업 그룹(Workgroup) 입력 (현재: $targetWg)")).Trim().ToUpperInvariant()
            if (-not [string]::IsNullOrWhiteSpace($newWg)) { $targetWg = $newWg }
        } elseif ($editChoice -eq '3') {
            while ($true) {
                $newIp = ([string](Read-Host "  새 IPv4 주소 입력 (현재: $targetIp)")).Trim()
                if (Test-ValidIPv4 -Ip $newIp) {
                    $targetIp = $newIp
                    $oldGw = ''
                    break
                }
                Write-Host '  [오류] 올바른 IPv4 형식(예: 192.0.2.103)으로 입력하세요.' -ForegroundColor Red
            }
        } elseif ($editChoice -eq '5') {
            while ($true) {
                $newGw = ([string](Read-Host "  새 기본 게이트웨이 입력 (현재: $targetGw / 자동계산 복귀: A)")).Trim()
                if ($newGw -ieq 'A') {
                    $oldGw = ''
                    break
                }
                if (Test-ValidIPv4 -Ip $newGw) {
                    $oldGw = $newGw
                    break
                }
                Write-Host '  [오류] 올바른 IPv4 형식(예: 192.0.2.1 또는 .254)으로 입력하세요.' -ForegroundColor Red
            }
        } elseif ($editChoice -eq '4') {
            $allNics = @(Get-ValidAsanAdapter -TypeFilter 'ALL')
            if ($allNics.Count -eq 0) {
                Write-Host '  [오류] 선택 가능한 유선/무선 물리 어댑터가 없습니다.' -ForegroundColor Red
                Start-Sleep -Seconds 1.5
                continue
            }
            Write-Host ''
            Write-Host '  [사용 가능한 유선/무선 어댑터 목록 (블루투스/가상 제외)]' -ForegroundColor Yellow
            $nIdx = 1
            foreach ($n in $allNics) {
                $tStr = if ((Get-AdapterConnectionType -Nic $n) -eq 'WIFI') { '무선 Wi-Fi' } else { '유선 LAN  ' }
                Write-Host ("   [{0}] [{1}] {2,-15} | 상태: {3,-12} | {4}" -f $nIdx, $tStr, $n.Name, $n.Status, $n.InterfaceDescription) -ForegroundColor Cyan
                $nIdx++
            }
            $nSel = ([string](Read-Host "  대상 어댑터 번호 선택 (1-$($allNics.Count))")).Trim()
            $number = 0
            if ([int]::TryParse($nSel, [ref]$number) -and $number -ge 1 -and $number -le $allNics.Count) {
                $selectedNic = $allNics[$number - 1]
                $missingWifiWarn = $false
            }
        }
    }

    # 4단계: 연결 유형별 사전 게이트 (무선 = 자동설정.exe + 지정 SSID 연결 / 유선 = 랜선 물리 연결 체크)
    $finalIsWifi = ($selectedNic -and (Get-AdapterConnectionType -Nic $selectedNic) -eq 'WIFI')

    if ($finalIsWifi) {
        $wifiReady = Invoke-AsanWifiPreparation -WifiNic $selectedNic
        if (-not $wifiReady) {
            Write-Host '  [취소] 지정 SSID 무선망 연결이 완료되지 않아 IP 복원을 중단했습니다.' -ForegroundColor Yellow
            Start-Sleep -Seconds 2
            return
        }
        $selectedNic = Get-AsanNetAdapter -InterfaceIndex $selectedNic.ifIndex
    } else {
        while ($selectedNic) {
            $selectedNic = Get-AsanNetAdapter -InterfaceIndex $selectedNic.ifIndex
            if ($selectedNic.Status -eq 'Up') { break }

            Write-Host ''
            Write-Host '  ========================================================================' -ForegroundColor Red
            Write-Host '   [경고!] 유선 랜선이 물리적으로 연결되어 있지 않습니다! (상태: Disconnected)' -ForegroundColor White -BackgroundColor Red
            Write-Host '   랜선을 꽂지 않으면 IP가 활성 스택에 올라오지 않을 수 있습니다.' -ForegroundColor Yellow
            Write-Host '  ========================================================================' -ForegroundColor Red
            Write-Host '   [Enter] 랜선 연결 완료 -> 링크 상태 다시 확인' -ForegroundColor Green
            Write-Host '   [F]     랜선 미연결 상태로 영구 고정 IP만 미리 기록하고 진행' -ForegroundColor Yellow
            Write-Host '   [Q]     복원 취소' -ForegroundColor Gray
            $cabAct = ([string](Read-Host '  선택 (Enter=재확인 / F=강제 진행 / Q=취소)')).Trim()
            if ($cabAct -ieq 'F') { break }
            if ($cabAct -ieq 'Q') { return }
        }
    }

    if (-not $selectedNic) {
        Write-Warning '설정할 네트워크 어댑터가 없습니다.'
        [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
        return
    }

    # 5단계: 실제 시스템 적용 (IPv4 -> 작업 그룹 -> 컴퓨터 이름 순서)
    Write-Host ''
    Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
    Write-Host '  [1/3] 고정 IPv4 / 게이트웨이 / DNS 적용 및 실시간 검증...' -ForegroundColor Yellow

    while ($true) {
        $ipOk = Set-AsanStaticIPv4 -Nic $selectedNic -TargetIp $targetIp -TargetGw $targetGw -IsWifi $finalIsWifi
        if ($ipOk) { break }

        try { Set-Clipboard -Value $targetIp } catch { Write-Verbose $_.Exception.Message }
        Write-Host ''
        Write-Host '  [주의] IPv4 설정이 아직 활성 스택에 완전히 반영되지 않았습니다!' -ForegroundColor Red
        Write-Host "         (IP 주소 [$targetIp] 를 클립보드에 복사해 두었습니다)" -ForegroundColor Yellow
        Write-Host '   [R] 4중 엔진 강제 재적용' -ForegroundColor Cyan
        Write-Host '   [N] 네트워크 연결 창(ncpa.cpl) 열어서 직접 확인/입력' -ForegroundColor Yellow
        Write-Host '   [Enter] 다음 단계(작업그룹/컴퓨터명 변경)로 계속 진행' -ForegroundColor Gray
        $fixChoice = ([string](Read-Host '  선택 (R / N / Enter)')).Trim()
        if ($fixChoice -ieq 'R') {
            continue
        } elseif ($fixChoice -ieq 'N') {
            Start-Process 'ncpa.cpl'
            [void](([string](Read-Host '  ncpa.cpl 에서 확인/저장 완료 후 Enter를 누르세요')).Trim())
            break
        } else {
            break
        }
    }

    $reportOldId = if ($dbRecord) { $dbRecord.OldID } else { $origOldName }
    if (-not (Invoke-AsanActivationCheck -Nic $selectedNic -IpAddress $targetIp -Gateway $targetGw -OldName $reportOldId -NewName $targetName)) { return }

    Write-Host ''
    $identity = Set-AsanComputerIdentity -TargetWorkgroup $targetWg -TargetName $targetName -Detailed -Interactive

    $script:NetClientRegistration = [pscustomobject]@{
        Name = $targetName
        EmpId = [string]$bData.NetClientEmpId
        DetailLocation = [string]$bData.NetClientDetailLoc
    }
    Show-NetClientRegistrationHelper -Registration $script:NetClientRegistration
    Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
    if ($ipOk -and -not $identity.ManualRequired) {
        Write-Host '  [모든 설정 작업 완료]' -ForegroundColor Green
    } else {
        Write-Warning '자동 검증이 완료되지 않았습니다. IPv4와 컴퓨터 이름 및 작업그룹을 확인하세요.'
    }

    if ($ipOk -and -not $identity.ManualRequired -and $selectedSrc -is [IO.FileInfo] -and
        $selectedSrc.Name -like 'AsanNetBackup_*.json' -and (Test-FixedAssetDbPath -Path $selectedSrc.FullName) -and
        (Test-Path -LiteralPath $selectedSrc.FullName)) {
        Write-Host ''
        $delBakAns = ([string](Read-Host "  복원에 사용한 임시 백업 파일($($selectedSrc.Name))을 이 PC에서 삭제할까요? (Y=삭제 / Enter=유지)")).Trim()
        if ($delBakAns -ieq 'Y') {
            try {
                Remove-AsanBackupJsonFile -File $selectedSrc
                Write-Host "  -> 임시 백업 파일 삭제 완료: $($selectedSrc.FullName)" -ForegroundColor Green
            } catch { Write-Warning "임시 백업 파일 정리 실패: $($_.Exception.Message)" }
        }
    }

    if ($identity.NeedReboot) {
        Write-Host '  * 컴퓨터 이름 및 작업 그룹을 최종 반영하려면 재부팅이 필요합니다.' -ForegroundColor Yellow
        $rbAns = ([string](Read-Host '  지금 바로 PC를 재부팅하시겠습니까? (Y=즉시 재부팅 / N=나중에 재부팅)')).Trim()
        if ($rbAns -ieq 'Y') {
            $script:AsanRebootRequested = $true
            return
        }
    } else {
        [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
    }
}

function Show-NetClientRegistrationHelper {
    param($Registration)

    if (-not $Registration) {
        $source = Select-BackupJsonFile
        if (-not $source) { return }
        $backup = if ($source -is [IO.FileInfo]) {
            try { Get-Content -LiteralPath $source.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch {
                Write-Warning "백업 파일을 읽을 수 없습니다: $($_.Exception.Message)"
                [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
                return
            }
        }
        $suggested = Get-PendingComputerName
        if (-not (Test-AsanAssetName -Name $suggested).IsValidFormat) { $suggested = $env:COMPUTERNAME }
        $name = Request-NewAssetNumber -ReasonMessage '넷클라에 등록할 신규 관리번호를 입력하세요.' -SuggestedId $suggested
        $Registration = [pscustomobject]@{
            Name = $name
            EmpId = [string]$backup.NetClientEmpId
            DetailLocation = [string]$backup.NetClientDetailLoc
        }
        $script:NetClientRegistration = $Registration
    }

    Write-Host "`n  [넷클라 등록 도우미]" -ForegroundColor Cyan
    $labels = '신규 관리번호', '사번', '세부위치'
    $values = $Registration.Name, $Registration.EmpId, $Registration.DetailLocation
    for ($i = 0; $i -lt $labels.Count; $i++) {
        $shown = if ($values[$i]) { $values[$i] } else { '(기록 없음)' }
        Write-Host "   [$($i + 1)] $($labels[$i])  $shown"
    }
    Write-Host '  숫자 키로 복사 / Enter로 돌아가기' -ForegroundColor Gray
    while ($true) {
        try {
            $key = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
            if ($key.VirtualKeyCode -eq 13) { return }
            $choice = [string]$key.Character
        } catch {
            $choice = ([string](Read-Host '  복사할 번호 (1-3 / Enter=돌아가기)')).Trim()
            if (-not $choice) { return }
        }
        if ($choice -notmatch '^[1-3]$') { continue }
        $index = [int]$choice - 1
        if (-not $values[$index]) {
            Write-Host "  $($labels[$index])에 복사할 값이 없습니다." -ForegroundColor Yellow
            continue
        }
        try {
            Set-Clipboard -Value $values[$index] -ErrorAction Stop
            Write-Host "  $($labels[$index]) 복사 완료" -ForegroundColor Green
        } catch {
            Write-Warning "클립보드 복사 실패: $($_.Exception.Message)"
        }
    }
}

function Invoke-AssetDbUpdate {
    Write-Host "`n  [U] 내장 자산 DB 갱신" -ForegroundColor Cyan
    Write-Host '  정제 CSV 또는 원본 XLSX 한 개를 선택하세요. 원본 CSV는 주간과 야간 파일을 함께 지정할 수 있습니다.'
    Write-Host '  XLSX에서는 주간·야간 작업대상목록 시트의 상위 5행에서 관리번호 헤더를 찾습니다.'
    $paths = [Collections.Generic.List[string]]::new()
    $prompt = '  파일 경로 (Enter=취소)'
    while ($true) {
        $path = ([string](Read-Host $prompt)).Trim().Trim('"')
        if (-not $path) { break }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or [IO.Path]::GetExtension($path) -notin '.csv', '.xlsx') {
            Write-Warning '읽을 수 있는 CSV 또는 XLSX 파일 경로를 입력하세요.'
            continue
        }
        $fullPath = (Get-Item -LiteralPath $path).FullName
        if ($paths.Count -and [IO.Path]::GetExtension($fullPath) -ieq '.xlsx') {
            Write-Warning 'XLSX는 단독으로 선택하세요.'
            continue
        }
        if ($fullPath -notin $paths) { $paths.Add($fullPath) }
        if ([IO.Path]::GetExtension($fullPath) -ieq '.xlsx') { break }
        $prompt = '  추가 CSV 경로 (Enter=갱신)'
    }
    if (-not $paths.Count) { return }

    try {
        Write-Host '  자산 데이터를 읽는 중...' -ForegroundColor Gray
        $records = Import-AssetDbUpdate -Paths $paths.ToArray()
        $saved = Save-AssetDbUpdate -Records $records
        Set-AsanAssetDbIndex -Records $records
        $script:DbSourceKind = 'UPDATED_DB'
        $script:DbStatusText = "내장 DB 갱신됨 (총 $($records.Count)대)"
        Write-Host "  [갱신 완료] $($saved.Path)" -ForegroundColor Green
        if ($saved.BackupPath) { Write-Host "  원본 백업  $($saved.BackupPath)" -ForegroundColor Gray }
    } catch {
        Write-Warning "내장 DB 갱신 실패: $($_.Exception.Message)"
    }
    [void](([string](Read-Host '  Enter를 누르면 메인 메뉴로 돌아갑니다')).Trim())
}

# ============================================================================
# [4] DB 단독 빠른 조회 (구 관리번호 / 신 관리번호 / IP 검색)
# ============================================================================
function Show-DbQuickLookup {
    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '            [4] 아산병원 PC 교체 관리번호 DB 빠른 조회                    ' -ForegroundColor White -BackgroundColor DarkBlue
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host "  DB 상태: $($script:DbStatusText)" -ForegroundColor Gray

    if ($script:AssetByOldId.Count -eq 0) {
        Write-Host "`n  [!] 로드된 DB가 없습니다. Asan_AssetDB.csv 를 스크립트와 같은 폴더나 바탕화면에 두세요.`n" -ForegroundColor Red
        [void](([string](Read-Host '  Enter를 누르면 돌아갑니다')).Trim())
        return
    }

    while ($true) {
        Write-Host ''
        $q = ([string](Read-Host '  조회할 구 관리번호(일부 가능) / 신 관리번호 / IP 입력 (종료: Enter)')).Trim().ToUpperInvariant()
        if ([string]::IsNullOrWhiteSpace($q)) { return }

        $hits = @($script:AssetByOldId.Values | Where-Object {
            $_.OldID -like "*$q*" -or $_.NewID -like "*$q*" -or $_.DB_IP -like "*$q*"
        } | Select-Object -First 15)

        if ($hits.Count -eq 0) {
            Write-Host "  [!] '$q' 와 일치하는 항목이 DB에 없습니다." -ForegroundColor Yellow
            continue
        }

        Write-Host ''
        Write-Host ('  {0,-11} {1,-11} {2,-4} {3,-7} {4,-16} {5}' -f '구 관리번호','신규번호','재출','구분','DB IP','부서 / 설치장소') -ForegroundColor Cyan
        Write-Host ('  {0,-11} {1,-11} {2,-4} {3,-7} {4,-16} {5}' -f '-----------','--------','----','----','-----','---------------') -ForegroundColor DarkGray
        foreach ($h in $hits) {
            $reTag  = if ($h.ReissuedFlag) { '(_)' } else { ' - ' }
            $newStr = if ($h.NewID) { $h.NewID } else { '(없음)' }
            Write-Host ('  {0,-11} ' -f $h.OldID) -NoNewline -ForegroundColor Yellow
            Write-Host ('{0,-11} ' -f $newStr) -NoNewline -ForegroundColor $(if ($h.NewID) { 'Green' } else { 'DarkGray' })
            Write-Host ('{0,-4} ' -f $reTag) -NoNewline -ForegroundColor Magenta
            Write-Host ('{0,-7} ' -f $h.WorkType) -NoNewline -ForegroundColor Cyan
            Write-Host ('{0,-16} ' -f $h.DB_IP) -NoNewline -ForegroundColor White
            Write-Host "$($h.Dept) / $($h.Location)" -ForegroundColor Gray
        }
    }
}

# ============================================================================
# 메인 대시보드 루프
# ============================================================================
function Start-AsanConsole {
    Write-Host '  관리번호 DB 및 시스템 정보 로드 중...' -ForegroundColor Gray
    Import-AsanAssetDB

    while ($true) {
        $info = Get-CurrentSystemNetInfo
        $chk  = Test-AsanAssetName -Name $info.ComputerName

        $modelTag = '양식 외 이름'
        $modelColor = 'Yellow'
        if ($chk.IsValidFormat) {
            if ($chk.Category -eq 'DISPOSAL') { $modelTag = "폐기/교체 기종 ($($chk.ModelCode))"; $modelColor = 'Red' }
            elseif ($chk.Category -eq 'RECYCLE') { $modelTag = "업그레이드/재활용 기종 ($($chk.ModelCode))"; $modelColor = 'Green' }
            else { $modelTag = "표준 관리번호 ($($chk.ModelCode))"; $modelColor = 'Cyan' }
        }

        $dhcpBadge = if ($info.IsDHCP) { ' [DHCP]' } else { ' [고정]' }

        Clear-Host
        Write-Host '==========================================================================' -ForegroundColor Cyan
        Write-Host "      아산병원 PC 관리번호(DB매칭) · 유/무선 · 고정 IP/DNS 도구 $AppVersion" -ForegroundColor White -BackgroundColor DarkBlue
        Write-Host '==========================================================================' -ForegroundColor Cyan

        if ($info.IsCableUnplugged) {
            Write-Host '  [경고!] 유선 랜선(LAN 케이블)이 물리적으로 연결되어 있지 않습니다!      ' -ForegroundColor White -BackgroundColor Red
            Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
        }
        $missingAll = @(Get-AsanMissingSiteSetting -Feature 'All')
        if ($missingAll.Count -gt 0) {
            Write-Host "  [설정 안내] 미설정 현장 항목: $($missingAll -join ', ')" -ForegroundColor Yellow
            Write-Host '              (백업·DB 조회·DB 갱신은 가능하며, IP 적용·Ping 점검 시 환경변수/site.local.json이 필요합니다.)' -ForegroundColor DarkYellow
            Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
        }

        Write-Host '  현재 컴퓨터명  : ' -NoNewline -ForegroundColor Gray
        Write-Host "$($info.ComputerName) " -NoNewline -ForegroundColor Yellow
        Write-Host "[$modelTag]" -NoNewline -ForegroundColor $modelColor
        if ($info.PendingName) {
            Write-Host "  (재부팅 후 변경 예정: $($info.PendingName))" -ForegroundColor Magenta
        } else {
            Write-Host ''
        }
        Write-Host '  현재 작업그룹  : ' -NoNewline -ForegroundColor Gray; Write-Host $info.Workgroup -ForegroundColor Cyan
        Write-Host '  감지된 연결    : ' -NoNewline -ForegroundColor Gray
        if ($info.ConnectionType -eq 'WIFI') {
            $ssidStr = if ($info.WifiSSID) { "SSID: $($info.WifiSSID)" } else { '미연결' }
            Write-Host "[무선 Wi-Fi] $($info.AdapterName) ($ssidStr)" -ForegroundColor Magenta
        } else {
            Write-Host "[유선 LAN] $($info.AdapterName)" -ForegroundColor $(if ($info.IsCableUnplugged) { 'Red' } else { 'White' })
        }
        Write-Host '  현재 IPv4 / GW : ' -NoNewline -ForegroundColor Gray; Write-Host "$($info.IPAddress)$dhcpBadge  (GW: $($info.Gateway))" -ForegroundColor Green
        Write-Host '  관리번호 DB    : ' -NoNewline -ForegroundColor Gray
        Write-Host $script:DbStatusText -ForegroundColor $(if ($script:AssetByOldId.Count -gt 0) { 'Green' } else { 'Yellow' })
        Write-Host '--------------------------------------------------------------------------' -ForegroundColor DarkCyan
        Write-Host '  [1] ' -NoNewline -ForegroundColor Cyan;    Write-Host '기존 PC 설정 로컬 백업 ' -NoNewline -ForegroundColor White; Write-Host '(유/무선·DHCP 감지 -> 바탕화면/C:\ /D:\)' -ForegroundColor Gray
        Write-Host '  [2] ' -NoNewline -ForegroundColor Green;   Write-Host '새 PC 설정 복원 및 수정 ' -NoNewline -ForegroundColor White; Write-Host '(DB 매칭 + 무선 지정 SSID 선연결 + IPv4)' -ForegroundColor Gray
        Write-Host '  [3] ' -NoNewline -ForegroundColor Yellow;  Write-Host '백업 파일 없이 즉시 수동 세팅 ' -NoNewline -ForegroundColor White; Write-Host '(구 관리번호/IP로 DB 조회 가능)' -ForegroundColor Gray
        Write-Host '  [4] ' -NoNewline -ForegroundColor Magenta; Write-Host '관리번호 교체 DB 빠른 검색 ' -NoNewline -ForegroundColor White; Write-Host '(구번호 / 신번호 / IP 검색)' -ForegroundColor Gray
        Write-Host '  [B] 유선 어댑터 리셋 및 개통 Ping 점검' -ForegroundColor Cyan
        Write-Host '  [C] 넷클라 등록 도우미' -ForegroundColor Cyan
        Write-Host '  [U] 내장 자산 DB 갱신 (CSV / XLSX)' -ForegroundColor Cyan
        Write-Host '  [N] ' -NoNewline -ForegroundColor Blue;    Write-Host '네트워크 연결(ncpa.cpl) 바로 열기' -ForegroundColor White
        Write-Host '  [Q] ' -NoNewline -ForegroundColor Red;     Write-Host '종료 (임시 스테이징 폴더 및 DB 흔적 자동 삭제)' -ForegroundColor Gray
        Write-Host '==========================================================================' -ForegroundColor Cyan

        $sel = ([string](Read-Host '  원하는 작업 번호를 선택하세요 (1-4, B, C, U, N, Q)')).Trim()
        switch -Regex ($sel) {
            '^1$'    { Invoke-NetConfigBackup }
            '^2$'    { Invoke-NetConfigRestore }
            '^3$'    { Invoke-NetConfigRestore -ManualOnly }
            '^4$'    { Show-DbQuickLookup }
            '^B$'    { Invoke-DashboardWiredReset }
            '^C$'    { Show-NetClientRegistrationHelper -Registration $script:NetClientRegistration }
            '^U$'    { Invoke-AssetDbUpdate }
            '^[nN]$' { Start-Process 'ncpa.cpl' }
            '^[qQ]$' { exit 0 }
        }
        if ($script:AsanRebootRequested) { return }
    }
}
