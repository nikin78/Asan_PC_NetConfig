# ============================================================================
# 외부 DB 고속 로더 (PowerShell 5.1 100% 호환 — ReadLines 기반 0.3초대 파싱)
# 향후 Step 3에서 단일 파일 내장 GZip+Base64 RAM 로더를 이 모듈에 결합
# ============================================================================
$script:AssetByOldId = @{}
$script:AssetByIp    = @{}
$script:DbStatusText = '미연결 (수동 입력 모드)'
$script:DbSourceKind = 'NONE'

function Split-CsvLineFast {
    param([string]$Line)
    $fields = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Line) { return ,$fields.ToArray() }

    $sb = New-Object System.Text.StringBuilder
    $inQuotes = $false
    $len = $Line.Length

    for ($i = 0; $i -lt $len; $i++) {
        $ch = $Line[$i]
        if ($inQuotes) {
            if ($ch -eq '"') {
                if (($i + 1) -lt $len -and $Line[$i + 1] -eq '"') {
                    [void]$sb.Append('"')
                    $i++
                } else {
                    $inQuotes = $false
                }
            } else {
                [void]$sb.Append($ch)
            }
        } else {
            if ($ch -eq ',') {
                $fields.Add($sb.ToString())
                [void]$sb.Clear()
            } elseif ($ch -eq '"' -and $sb.Length -eq 0) {
                $inQuotes = $true
            } else {
                [void]$sb.Append($ch)
            }
        }
    }
    $fields.Add($sb.ToString())
    return ,$fields.ToArray()
}

function Add-AssetRowsFromLines {
    param([System.Collections.Generic.IEnumerable[string]]$Lines)

    $headerCols = $null
    $idxOld = -1; $idxNew = -1; $idxRei = -1; $idxWt = -1
    $idxShf = -1; $idxDep = -1; $idxLoc = -1; $idxIp = -1

    foreach ($rawLine in $Lines) {
        if ([string]::IsNullOrWhiteSpace($rawLine)) { continue }
        $line = $rawLine
        if ($null -eq $headerCols) {
            if ($line.Length -gt 0 -and [int]$line[0] -eq 0xFEFF) {
                $line = $line.Substring(1)
            }
            $headerCols = Split-CsvLineFast -Line $line
            for ($c = 0; $c -lt $headerCols.Length; $c++) {
                $h = $headerCols[$c].Trim()
                switch -Exact ($h) {
                    'OldID'        { $idxOld = $c }
                    'NewID'        { $idxNew = $c }
                    'ReissuedFlag' { $idxRei = $c }
                    'WorkType'     { $idxWt  = $c }
                    'Shift'        { $idxShf = $c }
                    'Dept'         { $idxDep = $c }
                    'Location'     { $idxLoc = $c }
                    'DB_IP'        { $idxIp  = $c }
                }
            }
            if ($idxOld -lt 0) { throw 'Asan_AssetDB CSV 헤더에 OldID 열이 없습니다.' }
            continue
        }

        $cols = Split-CsvLineFast -Line $line
        if ($cols.Length -le $idxOld) { continue }

        $old = $cols[$idxOld].Trim().ToUpperInvariant()
        if (-not $old) { continue }

        $rawNew   = if ($idxNew -ge 0 -and $idxNew -lt $cols.Length) { $cols[$idxNew].Trim().ToUpperInvariant() } else { '' }
        $reiCol   = if ($idxRei -ge 0 -and $idxRei -lt $cols.Length) { $cols[$idxRei].Trim().ToUpperInvariant() } else { '' }
        $reissued = ($reiCol -eq 'Y') -or $rawNew.EndsWith('_')
        $cleanNew = ($rawNew -replace '_+$', '')
        if ($cleanNew -notmatch $NewAssetRegex) { $cleanNew = '' }

        $ipStr = if ($idxIp -ge 0 -and $idxIp -lt $cols.Length) { $cols[$idxIp].Trim() } else { '' }
        if (-not (Test-ValidIPv4 -Ip $ipStr)) { $ipStr = '' }

        $rec = [pscustomobject]@{
            OldID        = $old
            NewID        = $cleanNew
            ReissuedFlag = $reissued
            WorkType     = if ($idxWt  -ge 0 -and $idxWt  -lt $cols.Length) { $cols[$idxWt].Trim()  } else { '' }
            Shift        = if ($idxShf -ge 0 -and $idxShf -lt $cols.Length) { $cols[$idxShf].Trim() } else { '' }
            Dept         = if ($idxDep -ge 0 -and $idxDep -lt $cols.Length) { $cols[$idxDep].Trim() } else { '' }
            Location     = if ($idxLoc -ge 0 -and $idxLoc -lt $cols.Length) { $cols[$idxLoc].Trim() } else { '' }
            DB_IP        = $ipStr
        }

        $script:AssetByOldId[$old] = $rec
        if ($ipStr -and -not $script:AssetByIp.ContainsKey($ipStr)) {
            $script:AssetByIp[$ipStr] = $rec
        }
    }
}

function Load-AsanAssetDB {
    $script:AssetByOldId = @{}
    $script:AssetByIp    = @{}
    $script:DbSourceKind = 'NONE'

    $searchDirs = @()
    if ($StageDir -and (Test-Path -LiteralPath $StageDir)) { $searchDirs += $StageDir }
    if ($OriginalLaunchDir -and (Test-Path -LiteralPath $OriginalLaunchDir)) { $searchDirs += $OriginalLaunchDir }
    $searchDirs += @(
        [Environment]::GetFolderPath('Desktop'),
        'C:\Users\admin\Desktop',
        'C:\Users\Public\Desktop',
        'C:\',
        'D:\'
    )
    $searchDirs = @($searchDirs | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique)

    # 1순위: 정제된 외부 Asan_AssetDB.csv 고속 탐색 및 로드
    $dbFile = $null
    foreach ($d in $searchDirs) {
        $cand = Join-Path $d 'Asan_AssetDB.csv'
        if (Test-Path -LiteralPath $cand) { $dbFile = $cand; break }
    }

    if ($dbFile) {
        try {
            $lines = [IO.File]::ReadLines($dbFile, [Text.Encoding]::UTF8)
            Add-AssetRowsFromLines -Lines $lines
            $mappedCnt = @($script:AssetByOldId.Values | Where-Object { $_.NewID -ne '' }).Count
            $script:DbSourceKind = 'EXTERNAL_CSV'
            $script:DbStatusText = "외부 DB 연결됨 (총 $($script:AssetByOldId.Count)대 / 교체매칭 ${mappedCnt}건)"
            return
        } catch {
            $script:DbStatusText = "DB 로드 오류: $($_.Exception.Message)"
            return
        }
    }

    # 2순위 폴백: 원본 병원 CSV (*작업대상목록*.csv) 직접 파싱
    $rawCsvs = @()
    foreach ($d in $searchDirs) {
        $found = @(Get-ChildItem -LiteralPath $d -Filter '*작업대상목록*.csv' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '사용안함' })
        if ($found.Count -gt 0) { $rawCsvs = $found; break }
    }

    if ($rawCsvs.Count -gt 0) {
        try {
            foreach ($cf in $rawCsvs) {
                $escapedPath = [Management.Automation.WildcardPattern]::Escape($cf.FullName)
                $rows = Import-Csv -Path $escapedPath -Encoding UTF8
                if (-not $rows -or $rows.Count -eq 0) { continue }
                $cols   = $rows[0].PSObject.Properties.Name
                $colOld = @($cols | Where-Object { $_ -match '(^|/)관리번호$' })[0]
                $colNew = @($cols | Where-Object { $_ -match '신규[\s\r\n]*관리번호' })[0]
                $colIp  = @($cols | Where-Object { $_ -match '(^|/)IP$' })[0]
                $colRep = @($cols | Where-Object { $_ -match 'PC교체' })[0]
                $colUpg = @($cols | Where-Object { $_ -match 'OS업그레이드' })[0]
                $colDep = @($cols | Where-Object { $_ -match '사용부서\(소\)' })[0]
                $colLoc = @($cols | Where-Object { $_ -match '설치장소' })[0]
                if (-not $colOld) { continue }

                foreach ($r in $rows) {
                    $old = ([string]$r.$colOld).Trim().ToUpperInvariant()
                    if (-not $old) { continue }
                    $rawNew = if ($colNew) { ([string]$r.$colNew).Trim().ToUpperInvariant() } else { '' }
                    if ($rawNew -notmatch $RawAssetRegex) { $rawNew = '' }
                    $reissued = $rawNew.EndsWith('_')
                    $cleanNew = ($rawNew -replace '_+$', '')
                    $wt = ''
                    if ($colRep -and ([string]$r.$colRep).Trim() -ieq 'Y') { $wt = '교체' }
                    elseif ($colUpg -and ([string]$r.$colUpg).Trim() -ieq 'Y') { $wt = '업그레이드' }
                    $ipVal = if ($colIp) { ([string]$r.$colIp).Trim() } else { '' }
                    if (-not (Test-ValidIPv4 -Ip $ipVal)) { $ipVal = '' }

                    $rec = [pscustomobject]@{
                        OldID        = $old
                        NewID        = $cleanNew
                        ReissuedFlag = $reissued
                        WorkType     = $wt
                        Shift        = if ($cf.Name -match '야간') { '야간' } else { '주간' }
                        Dept         = if ($colDep) { ([string]$r.$colDep).Trim() } else { '' }
                        Location     = if ($colLoc) { ([string]$r.$colLoc).Trim() } else { '' }
                        DB_IP        = $ipVal
                    }
                    if (-not $script:AssetByOldId.ContainsKey($old) -or ($cleanNew -and -not $script:AssetByOldId[$old].NewID)) {
                        $script:AssetByOldId[$old] = $rec
                    }
                    if ($ipVal -and -not $script:AssetByIp.ContainsKey($ipVal)) {
                        $script:AssetByIp[$ipVal] = $rec
                    }
                }
            }
            $mappedCnt = @($script:AssetByOldId.Values | Where-Object { $_.NewID -ne '' }).Count
            $script:DbSourceKind = 'RAW_CSV'
            $script:DbStatusText = "원본 CSV 직접 로드 (총 $($script:AssetByOldId.Count)대 / 교체매칭 ${mappedCnt}건)"
        } catch {
            $script:DbStatusText = "원본 CSV 파싱 오류: $($_.Exception.Message)"
        }
    }
}

function Find-AssetRecord {
    param([string]$OldId, [string]$IpAddress)
    $u = ([string]$OldId).Trim().ToUpperInvariant()
    if ($u -and $script:AssetByOldId.ContainsKey($u)) {
        return [pscustomobject]@{ Found = $true; MatchBy = '관리번호'; Record = $script:AssetByOldId[$u] }
    }
    $ip = ([string]$IpAddress).Trim()
    if ((Test-ValidIPv4 -Ip $ip) -and $ip -ne '0.0.0.0' -and $script:AssetByIp.ContainsKey($ip)) {
        return [pscustomobject]@{ Found = $true; MatchBy = 'IP주소'; Record = $script:AssetByIp[$ip] }
    }
    return [pscustomobject]@{ Found = $false; MatchBy = ''; Record = $null }
}