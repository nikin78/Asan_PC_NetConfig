[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
param()

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

# ============================================================================
# 사이트 설정 및 기종 분류
# ============================================================================
$script:AppVersion      = '@ASAN_VERSION@'
if ($script:AppVersion -ceq ('@ASAN_' + 'VERSION@')) {
    # Source scripts loaded directly by the test harness use the repository manifest.
    $sourceDirectory = if ($PSScriptRoot) { $PSScriptRoot } else { $MyInvocation.PSScriptRoot }
    $versionPath = Join-Path (Split-Path -Parent $sourceDirectory) 'VERSION'
    $script:AppVersion = 'v' + [IO.File]::ReadAllText($versionPath, [Text.Encoding]::ASCII).Trim()
}
$script:EmbeddedSiteConfig = '@ASAN_SITE_CONFIG@'
$script:FixedSubnetMask = '255.255.255.0'
$script:FixedPrefixLen  = 24
$script:FixedDnsPrimary = ''
$script:FixedDnsSecond  = ''
$script:TargetWifiSSID  = ''
$script:BackupServerIp  = ''
$script:SupportExt      = ''
$script:SiteConfigSources = @{}

# 기종 분류 (H3는 관리번호의 취득 연도에 따라 분류)
$script:RecycleModels   = @('S8', 'S9', 'D1', 'H1', 'H2', 'H7')
$script:DisposalModels  = @('S5', 'H4', 'H5', 'H6', 'H8', 'S4', 'H0', 'HS', 'HD')

$script:OldAssetRegex   = '^C\d{6}([A-Z][A-Z0-9])$'
$script:NewAssetRegex   = '^C\d{6}([A-Z]\d)$'
$script:RawAssetRegex   = '^C\d{6}[A-Z]\d_*$'

# The bootstrap passes staging paths to the application process.
$script:StageDir = [string]$env:ASAN_STAGE_DIR
if ($script:AsanStageLease) {
    $script:AsanStageLease.Dispose()
    $script:AsanStageLease = $null
}
if ($script:StageDir) {
    # Keep the session active even if the bootstrap is terminated during the GUI.
    $script:AsanStageLease = [IO.File]::Open((Join-Path $script:StageDir 'session.lock'), 'Open', 'Read', 'ReadWrite')
}
$script:SelfBatPath = [string]$env:ASAN_SELF_PATH
$script:OriginalSelfPath = [string]$env:ASAN_ORIGINAL_SELF_PATH
$script:OriginalLaunchDir = if ($script:OriginalSelfPath) { [string][IO.Path]::GetDirectoryName($script:OriginalSelfPath) } else { '' }

# 블루투스 / 가상 / VPN / 터널 어댑터 강력 제외 패턴
$script:ExcludedNicPattern = '(?i)Bluetooth|블루투스|Personal Area Network|BTH\\|Loopback|vEthernet|VMware|VirtualBox|Hyper-V|Virtual|Wi-Fi Direct|TAP-Windows|Wintun|WireGuard|OpenVPN|VPN|WAN Miniport|Teredo|ISATAP|6to4|Npcap|Cisco AnyConnect|Fortinet|Pulse|Juniper|Check Point|Mobile Broadband|WWAN|RNDIS'

# ============================================================================
# 한글 Windows 네이티브 명령어 CP949 명시 디코딩 실행 헬퍼
# (chcp 65001 콘솔에서 netsh wlan 한글 출력 깨짐 방지)
# ============================================================================
function Invoke-NativeCommandCP949 {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Arguments,
        [ValidateRange(1, 60000)][int]$TimeoutMilliseconds = 10000
    )

    $enc = $null
    try {
        $enc = [Text.Encoding]::GetEncoding(949)
    } catch {
        $enc = [Text.Encoding]::Default
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = if ([IO.Path]::IsPathRooted($FilePath)) { $FilePath }
                                  else { Join-Path ([Environment]::SystemDirectory) $FilePath }
    $psi.Arguments              = $Arguments
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow         = $true
    $psi.StandardOutputEncoding = $enc
    $psi.StandardErrorEncoding  = $enc

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutMilliseconds)) {
            try { $proc.Kill() } catch [InvalidOperationException] { Write-Verbose $_.Exception.Message }
            throw "명령 실행 제한 시간 초과 ($TimeoutMilliseconds ms): $FilePath"
        }
        $remaining = [Math]::Max(0, $TimeoutMilliseconds - [int]$clock.ElapsedMilliseconds)
        if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), $remaining)) {
            throw "명령 출력 수신 제한 시간 초과 ($TimeoutMilliseconds ms): $FilePath"
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $lines = @()
        if ($stdout) {
            $lines = @($stdout -split "`r?`n")
        }
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            Lines    = $lines
            RawText  = $stdout
            StdErr   = $stderr
        }
    } catch {
        return [pscustomobject]@{
            ExitCode = -1
            Lines    = @()
            RawText  = ''
            StdErr   = $_.Exception.Message
        }
    } finally {
        if ($proc) { $proc.Dispose() }
    }
}

# ============================================================================
# 공통 유효성 검증 및 입력 헬퍼
# ============================================================================
function Test-ValidIPv4 {
    param([string]$Ip)
    if ([string]::IsNullOrWhiteSpace($Ip)) { return $false }
    if ($Ip.Trim() -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $false }
    foreach ($octet in @($matches[1], $matches[2], $matches[3], $matches[4])) {
        $n = [int]$octet
        if ($n -lt 0 -or $n -gt 255) { return $false }
    }
    return $true
}

function Test-AsanSiteSettingValue {
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [AllowEmptyString()][string]$Value
    )
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $trimmed = $Value.Trim()
    switch ($Key) {
        'ASAN_DNS_PRIMARY'       { return ((Test-ValidIPv4 -Ip $trimmed) -and $trimmed -ne '0.0.0.0') }
        'ASAN_DNS_SECONDARY'     { return ((Test-ValidIPv4 -Ip $trimmed) -and $trimmed -ne '0.0.0.0') }
        'ASAN_BACKUP_SERVER'     { return ((Test-ValidIPv4 -Ip $trimmed) -and $trimmed -ne '0.0.0.0') }
        'ASAN_WIFI_SSID'         { return ($trimmed -match '\A[^"\p{Cc}]+\z') }
        'ASAN_SUPPORT_EXTENSION' { return ($trimmed -match '\A[0-9]{1,8}\z') }
    }
    return $false
}

function Get-AsanEnvironmentValue {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Process', 'User', 'Machine')][string]$Scope
    )
    return [string][Environment]::GetEnvironmentVariable($Name, $Scope)
}

function Read-AsanSiteConfigMap {
    param([string]$JsonText)
    $result = @{}
    if ([string]::IsNullOrWhiteSpace($JsonText)) { return $result }
    try {
        $parsed = $JsonText | ConvertFrom-Json
        if (-not $parsed) { return $result }
        $aliases = @{
            ASAN_DNS_PRIMARY       = @('ASAN_DNS_PRIMARY', 'DnsPrimary')
            ASAN_DNS_SECONDARY     = @('ASAN_DNS_SECONDARY', 'DnsSecondary')
            ASAN_WIFI_SSID         = @('ASAN_WIFI_SSID', 'WifiSsid', 'TargetWifiSSID')
            ASAN_BACKUP_SERVER     = @('ASAN_BACKUP_SERVER', 'BackupServer', 'BackupServerIp')
            ASAN_SUPPORT_EXTENSION = @('ASAN_SUPPORT_EXTENSION', 'SupportExtension', 'SupportExt')
        }
        foreach ($canonical in $aliases.Keys) {
            foreach ($name in $aliases[$canonical]) {
                $prop = $parsed.PSObject.Properties[$name]
                if ($prop -and $null -ne $prop.Value) {
                    $val = ([string]$prop.Value).Trim()
                    if ($val) {
                        $result[$canonical] = $val
                        break
                    }
                }
            }
        }
    } catch {
        Write-Verbose "사이트 설정 JSON 파싱 건너뜀: $($_.Exception.Message)"
    }
    return $result
}

function Initialize-AsanSiteConfig {
    param(
        [string]$LaunchDir = $script:OriginalLaunchDir,
        [string]$EmbeddedPayload = $script:EmbeddedSiteConfig
    )
    $localMap = @{}
    if (-not [string]::IsNullOrWhiteSpace($LaunchDir)) {
        foreach ($rel in 'site.local.json', 'config\site.local.json') {
            try {
                $candidatePath = Join-Path $LaunchDir $rel
                if ([IO.File]::Exists($candidatePath)) {
                    $localMap = Read-AsanSiteConfigMap -JsonText ([IO.File]::ReadAllText($candidatePath, [Text.Encoding]::UTF8))
                    break
                }
            } catch {
                Write-Verbose "실행 폴더 site.local.json 로드 건너뜀: $($_.Exception.Message)"
            }
        }
    }

    $embeddedMap = @{}
    $siteToken = '@ASAN_' + 'SITE_CONFIG@'
    if (-not [string]::IsNullOrWhiteSpace($EmbeddedPayload) -and $EmbeddedPayload -cne $siteToken) {
        try {
            $decoded = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($EmbeddedPayload.Trim()))
            $embeddedMap = Read-AsanSiteConfigMap -JsonText $decoded
        } catch {
            Write-Verbose "내장 사이트 설정 디코딩 건너뜀: $($_.Exception.Message)"
        }
    }

    $keys = @('ASAN_DNS_PRIMARY', 'ASAN_DNS_SECONDARY', 'ASAN_WIFI_SSID', 'ASAN_BACKUP_SERVER', 'ASAN_SUPPORT_EXTENSION')
    $resolved = @{}
    $sources = @{}
    foreach ($key in $keys) {
        $resolved[$key] = ''
        $sources[$key] = 'Missing'
        $candidates = @(
            @{ Source = 'Process';   Value = Get-AsanEnvironmentValue -Name $key -Scope 'Process' }
            @{ Source = 'User';      Value = Get-AsanEnvironmentValue -Name $key -Scope 'User' }
            @{ Source = 'Machine';   Value = Get-AsanEnvironmentValue -Name $key -Scope 'Machine' }
            @{ Source = 'LocalJson'; Value = [string]$localMap[$key] }
            @{ Source = 'Embedded';  Value = [string]$embeddedMap[$key] }
        )
        foreach ($cand in $candidates) {
            $val = ([string]$cand.Value).Trim()
            if (Test-AsanSiteSettingValue -Key $key -Value $val) {
                $resolved[$key] = $val
                $sources[$key] = $cand.Source
                break
            }
        }
    }

    $script:FixedDnsPrimary   = $resolved['ASAN_DNS_PRIMARY']
    $script:FixedDnsSecond    = $resolved['ASAN_DNS_SECONDARY']
    $script:TargetWifiSSID    = $resolved['ASAN_WIFI_SSID']
    $script:BackupServerIp    = $resolved['ASAN_BACKUP_SERVER']
    $script:SupportExt        = $resolved['ASAN_SUPPORT_EXTENSION']
    $script:SiteConfigSources = $sources
}

function Get-AsanMissingSiteSetting {
    param(
        [ValidateSet('All', 'Dns', 'Wifi', 'Ping', 'Support')]
        [string[]]$Feature = @('All')
    )
    $need = [Collections.Generic.List[string]]::new()
    $all = $Feature -contains 'All'
    if ($all -or $Feature -contains 'Dns') {
        $need.Add('ASAN_DNS_PRIMARY')
        $need.Add('ASAN_DNS_SECONDARY')
    }
    if ($all -or $Feature -contains 'Wifi') {
        if (-not $need.Contains('ASAN_WIFI_SSID')) { $need.Add('ASAN_WIFI_SSID') }
    }
    if ($all -or $Feature -contains 'Ping') {
        if (-not $need.Contains('ASAN_DNS_PRIMARY')) { $need.Add('ASAN_DNS_PRIMARY') }
        if (-not $need.Contains('ASAN_BACKUP_SERVER')) { $need.Add('ASAN_BACKUP_SERVER') }
    }
    if ($all -or $Feature -contains 'Support') {
        if (-not $need.Contains('ASAN_SUPPORT_EXTENSION')) { $need.Add('ASAN_SUPPORT_EXTENSION') }
    }

    $current = @{
        ASAN_DNS_PRIMARY       = $script:FixedDnsPrimary
        ASAN_DNS_SECONDARY     = $script:FixedDnsSecond
        ASAN_WIFI_SSID         = $script:TargetWifiSSID
        ASAN_BACKUP_SERVER     = $script:BackupServerIp
        ASAN_SUPPORT_EXTENSION = $script:SupportExt
    }
    $missing = [Collections.Generic.List[string]]::new()
    foreach ($key in $need) {
        if (-not (Test-AsanSiteSettingValue -Key $key -Value $current[$key])) {
            $missing.Add($key)
        }
    }
    return $missing.ToArray()
}

Initialize-AsanSiteConfig

function Convert-PrefixToSubnetMask {
    param([int]$PrefixLength)
    if ($PrefixLength -lt 0 -or $PrefixLength -gt 32) { return $script:FixedSubnetMask }
    $octets = New-Object int[] 4
    $rem = $PrefixLength
    for ($i = 0; $i -lt 4; $i++) {
        if ($rem -ge 8) {
            $octets[$i] = 255
            $rem -= 8
        } elseif ($rem -gt 0) {
            $octets[$i] = 256 - [int][math]::Pow(2, 8 - $rem)
            $rem = 0
        } else {
            $octets[$i] = 0
        }
    }
    return ($octets -join '.')
}

function Test-AsanAssetName {
    param([string]$Name, [switch]$StrictNew)
    if ([string]::IsNullOrWhiteSpace($Name)) {
        return [pscustomobject]@{ IsValidFormat = $false; Normalized = ''; ModelCode = 'N/A'; Category = 'INVALID' }
    }
    $u = ($Name.Trim().ToUpperInvariant() -replace '_+$', '')
    $rx = if ($StrictNew) { $script:NewAssetRegex } else { $script:OldAssetRegex }
    if ($u -match $rx) {
        $modelCode = $matches[1]
        $category = 'OTHER'
        if ($modelCode -eq 'H3') {
            $category = if ($u.StartsWith('C24')) { 'RECYCLE' } else { 'DISPOSAL' }
        }
        elseif ($script:DisposalModels -contains $modelCode) { $category = 'DISPOSAL' }
        elseif ($script:RecycleModels -contains $modelCode) { $category = 'RECYCLE' }
        return [pscustomobject]@{ IsValidFormat = $true; Normalized = $u; ModelCode = $modelCode; Category = $category }
    }
    return [pscustomobject]@{ IsValidFormat = $false; Normalized = $u; ModelCode = 'N/A'; Category = 'INVALID' }
}

function Get-GatewayFromIP {
    param([string]$IpAddress, [string]$OldGateway)
    if ($IpAddress -match '^(\d+\.\d+\.\d+)\.\d+$') {
        $netPrefix = $matches[1]
        if ((Test-ValidIPv4 -Ip $OldGateway) -and $OldGateway.StartsWith("$netPrefix.")) {
            return $OldGateway
        }
        return "$netPrefix.1"
    }
    return $OldGateway
}

function Request-NewAssetNumber {
    param([string]$ReasonMessage, [string]$SuggestedId = '')

    Write-Host ''
    Write-Host '  ========================================================================' -ForegroundColor Yellow
    Write-Host "   [관리번호 입력] $ReasonMessage" -ForegroundColor Yellow
    Write-Host '   * 표준 양식 : C + 숫자6자리 + 기종영문1자리 + 기종숫자1자리 (끝자리 _ 자동 제거)' -ForegroundColor Cyan
    if ($SuggestedId) {
        Write-Host "   * DB 추천값 : [$SuggestedId]  (그대로 사용하려면 빈칸으로 Enter)" -ForegroundColor Green
    }
    Write-Host '  ========================================================================' -ForegroundColor Yellow

    while ($true) {
        $promptText = if ($SuggestedId) { "  새 관리번호 입력 (Enter = $SuggestedId 적용)" } else { '  새 컴퓨터 이름(관리번호) 입력' }
        $rawIn = ([string](Read-Host $promptText)).Trim().ToUpperInvariant()
        if ([string]::IsNullOrWhiteSpace($rawIn) -and $SuggestedId) {
            $inputName = ($SuggestedId -replace '_+$', '')
        } else {
            $inputName = ($rawIn -replace '_+$', '')
        }
        if ([string]::IsNullOrWhiteSpace($inputName)) { continue }

        if ($rawIn.EndsWith('_')) {
            Write-Host "  [안내] 입력값 끝의 언더바(_)를 현장 표준에 맞춰 자동 제거했습니다: $rawIn -> $inputName" -ForegroundColor Cyan
        }

        $chk = Test-AsanAssetName -Name $inputName -StrictNew
        if ($chk.IsValidFormat) {
            if ($chk.Category -eq 'DISPOSAL') {
                Write-Host "  [경고] 입력하신 [$inputName] 의 뒤 두 자리($($chk.ModelCode))는 폐기 대상 기종입니다!" -ForegroundColor Red
                $forceAns = ([string](Read-Host '  정말 이 번호를 그대로 사용하시겠습니까? (Y/N)')).Trim()
                if ($forceAns -ieq 'Y') { return $inputName }
                continue
            }
            Write-Host "  -> [확인 완료] 관리번호: $inputName (기종: $($chk.ModelCode))" -ForegroundColor Green
            return $inputName
        } else {
            Write-Host "  [양식 오류] '$inputName' 은(는) 표준 관리번호 양식(예: C269809D8)이 아닙니다." -ForegroundColor Red
            $override = ([string](Read-Host '  표준 양식이 아니더라도 이 이름으로 강제 지정하시겠습니까? (Y/N)')).Trim()
            if ($override -ieq 'Y') { return $inputName }
        }
    }
}
