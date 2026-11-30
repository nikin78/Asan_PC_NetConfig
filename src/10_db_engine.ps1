[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Record construction and indexing are entirely in memory.', Scope='Function', Target='^(New-AssetDbRecord|Set-AsanAssetDbIndex)$')]
param()

# ============================================================================
# 정제 외부 CSV, 내장 DB 및 원본 CSV 로더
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

function Add-AssetIpRecord {
    param($Record)
    $ip = $Record.DB_IP
    if (-not $ip) { return }
    if (-not $script:AssetByIp.ContainsKey($ip)) {
        $script:AssetByIp[$ip] = New-Object System.Collections.Generic.List[object]
    }
    $script:AssetByIp[$ip].Add($Record)
}

function New-AssetDbRecord {
    param([string]$OldId, [string]$NewId, [bool]$Reissued, [string]$WorkType, [string]$Shift,
        [string]$Dept, [string]$Location, [string]$IpAddress)

    $rawNew = $NewId.Trim().ToUpperInvariant()
    if ($rawNew -notmatch $RawAssetRegex) { $rawNew = '' }
    $ip = $IpAddress.Trim()
    if (-not (Test-ValidIPv4 -Ip $ip)) { $ip = '' }
    [pscustomobject]@{
        OldID        = $OldId.Trim().ToUpperInvariant().TrimEnd('_')
        NewID        = $rawNew.TrimEnd('_')
        ReissuedFlag = $Reissued -or $rawNew.EndsWith('_')
        WorkType     = $WorkType.Trim()
        Shift        = $Shift.Trim()
        Dept         = $Dept.Trim()
        Location     = $Location.Trim()
        DB_IP        = $ip
    }
}

function Merge-AssetDbRecord {
    param([hashtable]$Records, $Record)
    $existing = $Records[$Record.OldID]
    if (-not $existing) {
        $Records[$Record.OldID] = $Record
        return
    }
    if (-not $existing.NewID -and $Record.NewID) {
        $existing.NewID = $Record.NewID
        $existing.ReissuedFlag = $Record.ReissuedFlag
    } elseif ($existing.NewID -eq $Record.NewID -and $Record.ReissuedFlag) {
        $existing.ReissuedFlag = $true
    }
    foreach ($field in 'WorkType', 'Shift', 'Dept', 'Location', 'DB_IP') {
        if (-not $existing.$field) { $existing.$field = $Record.$field }
    }
}

function Set-AsanAssetDbIndex {
    param([hashtable]$Records)
    $script:AssetByOldId = $Records
    $script:AssetByIp = @{}
    foreach ($record in $Records.Values) { Add-AssetIpRecord -Record $record }
}

function Add-AssetCsvRow {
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

        $old = ($cols[$idxOld].Trim().ToUpperInvariant() -replace '_+$', '')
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
        Add-AssetIpRecord -Record $rec
    }
}

function Import-EmbeddedAssetDB {
    param([string]$BatPath)
    if (-not $BatPath) { return $false }

    $marker = '##__EMBEDDED_' + 'ASSET_DB__'
    $batReader = [IO.File]::OpenText($BatPath)
    try {
        $line = $batReader.ReadLine()
        while ($null -ne $line -and $line -cne $marker) {
            $line = $batReader.ReadLine()
        }
        if ($null -eq $line) { return $false }
        $compressed = [Convert]::FromBase64String($batReader.ReadToEnd())
    } finally {
        $batReader.Dispose()
    }

    $memory = $gzip = $csvReader = $null
    try {
        $memory = [IO.MemoryStream]::new($compressed, $false)
        $gzip = [IO.Compression.GZipStream]::new($memory, [IO.Compression.CompressionMode]::Decompress, $true)
        $csvReader = [IO.StreamReader]::new($gzip, [Text.Encoding]::UTF8, $true, 4096, $true)
        $lines = New-Object System.Collections.Generic.List[string]
        while ($null -ne ($line = $csvReader.ReadLine())) {
            $lines.Add($line)
        }
        Add-AssetCsvRow -Lines $lines
        if ($script:AssetByOldId.Count -eq 0) { throw '내장 DB에 자산 레코드가 없습니다.' }
        return $true
    } finally {
        if ($csvReader) { $csvReader.Dispose() }
        if ($gzip) { $gzip.Dispose() }
        if ($memory) { $memory.Dispose() }
    }
}

function Import-AsanAssetDB {
    $script:AssetByOldId = @{}
    $script:AssetByIp    = @{}
    $script:DbSourceKind = 'NONE'
    $script:DbStatusText = '미연결 (수동 입력 모드)'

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
        if (Test-Path -LiteralPath $cand -PathType Leaf) { $dbFile = $cand; break }
    }

    if ($dbFile) {
        try {
            $lines = [IO.File]::ReadLines($dbFile, [Text.Encoding]::UTF8)
            Add-AssetCsvRow -Lines $lines
            if ($script:AssetByOldId.Count -eq 0) { throw '외부 DB에 자산 레코드가 없습니다.' }
            $mappedCnt = @($script:AssetByOldId.Values | Where-Object { $_.NewID -ne '' }).Count
            $script:DbSourceKind = 'EXTERNAL_CSV'
            $script:DbStatusText = "외부 DB 연결됨 (총 $($script:AssetByOldId.Count)대 / 교체매칭 ${mappedCnt}건)"
            return
        } catch {
            $script:AssetByOldId.Clear()
            $script:AssetByIp.Clear()
            $script:DbStatusText = "외부 DB 로드 오류: $($_.Exception.Message)"
            Write-Warning $script:DbStatusText
        }
    }

    # 2순위: 배치 파일 내장 DB를 메모리에서 직접 해제
    try {
        if (Import-EmbeddedAssetDB -BatPath $SelfBatPath) {
            $mappedCnt = @($script:AssetByOldId.Values | Where-Object { $_.NewID -ne '' }).Count
            $script:DbSourceKind = 'EMBEDDED_DB'
            $script:DbStatusText = "내장 DB 연결됨 (RAM / 총 $($script:AssetByOldId.Count)대 / 교체매칭 ${mappedCnt}건)"
            return
        }
    } catch {
        $script:AssetByOldId.Clear()
        $script:AssetByIp.Clear()
        $script:DbStatusText = "내장 DB 로드 오류: $($_.Exception.Message)"
        Write-Warning $script:DbStatusText
    }

    # 3순위: 원본 병원 CSV (*작업대상목록*.csv) 직접 파싱
    $rawCsvs = @()
    foreach ($d in $searchDirs) {
        $found = @(Get-ChildItem -LiteralPath $d -Filter '*작업대상목록*.csv' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '사용안함' })
        if ($found.Count -gt 0) { $rawCsvs = $found; break }
    }

    if ($rawCsvs.Count -gt 0) {
        try {
            Set-AsanAssetDbIndex (Import-AssetDbUpdate -Paths $rawCsvs.FullName)
            $mappedCnt = @($script:AssetByOldId.Values | Where-Object { $_.NewID -ne '' }).Count
            $script:DbSourceKind = 'RAW_CSV'
            $script:DbStatusText = "원본 CSV 직접 로드 (총 $($script:AssetByOldId.Count)대 / 교체매칭 ${mappedCnt}건)"
        } catch {
            $script:AssetByOldId.Clear()
            $script:AssetByIp.Clear()
            $script:DbStatusText = "원본 CSV 파싱 오류: $($_.Exception.Message)"
        }
    }
}

function Find-AssetRecord {
    param([string]$OldId, [string]$IpAddress)
    $u = (([string]$OldId).Trim().ToUpperInvariant() -replace '_+$', '')
    if ($u -and $script:AssetByOldId.ContainsKey($u)) {
        return [pscustomobject]@{ Found = $true; MatchBy = '관리번호'; Record = $script:AssetByOldId[$u]; Candidates = @() }
    }
    $ip = ([string]$IpAddress).Trim()
    if ((Test-ValidIPv4 -Ip $ip) -and $ip -ne '0.0.0.0' -and $script:AssetByIp.ContainsKey($ip)) {
        $records = $script:AssetByIp[$ip]
        if ($records.Count -eq 1) {
            return [pscustomobject]@{ Found = $true; MatchBy = 'IP주소'; Record = $records[0]; Candidates = @() }
        }
        return [pscustomobject]@{ Found = $false; MatchBy = 'IP주소'; Record = $null; Candidates = $records.ToArray() }
    }
    return [pscustomobject]@{ Found = $false; MatchBy = ''; Record = $null; Candidates = @() }
}

function Get-RawAssetColumnMap {
    param([string[]]$Upper, [string[]]$Lower)

    $columns = @{}
    $group = ''
    for ($i = 0; $i -lt [Math]::Max($Upper.Count, $Lower.Count); $i++) {
        $top = ([string]$Upper[$i]) -replace '\s+', ''
        $bottom = ([string]$Lower[$i]) -replace '\s+', ''
        if ($top -and $top -notmatch '^Unnamed:') { $group = $top }
        $label = if ($bottom -and ($bottom -notmatch '^Unnamed:' -or $bottom -match '^Unnamed:39(?:$|_level_)')) { $bottom } else { $top }
        if ($group -match '교체작업필요사항' -and $bottom -match '^(신규)?관리번호$') {
            $label = '교체작업필요사항/신규관리번호'
        } elseif ($top -eq '관리번호' -and $bottom -match '^(기존|구|신규)$') {
            $label = $bottom + $top
        } elseif ($top -eq '신규관리번호' -and $bottom -eq '관리번호') {
            $label = $top
        }
        $field = switch -Regex ($label) {
            '교체작업필요사항/신규관리번호'          { 'AuxNew'; break }
            '신규관리번호'                          { 'NewID'; break }
            '(?:^|/)(?:기존|구|전산비품)?관리번호$' { 'OldID'; break }
            '(?:^|/)IP(?:주소)?$'                   { 'DB_IP'; break }
            'PC교체'                               { 'Replace'; break }
            'OS업그레이드'                         { 'Upgrade'; break }
            '사용부서(?:\(소\)|$)'                  { 'Dept'; break }
            '설치장소'                             { 'Location'; break }
            '^Unnamed:39(?:_level_\d+)?$'          { 'DayNew'; break }
        }
        if ($field -and -not $columns.ContainsKey($field)) { $columns[$field] = $i }
    }
    return $columns
}

function Add-RawAssetRow {
    param([hashtable]$State, [string[]]$Cells, [hashtable]$Records)

    $columns = $State.Columns
    if (-not $State.Started) {
        $old = if ($columns.ContainsKey('OldID')) { ([string]$Cells[$columns.OldID]).Trim().TrimEnd('_') }
        if ([string]$old -notmatch $OldAssetRegex) {
            if ([string]::IsNullOrWhiteSpace(($Cells -join ''))) { return }
            $detected = Get-RawAssetColumnMap -Upper $State.Previous -Lower $Cells
            if ($detected.ContainsKey('OldID')) { $State.Columns = $detected }
            $State.Previous = $Cells
            return
        }
        $State.Started = $true
    }
    $old = ([string]$Cells[$columns.OldID]).Trim().TrimEnd('_')
    if ($old -notmatch $OldAssetRegex) { return }

    $values = @{}
    foreach ($key in $columns.Keys) { $values[$key] = ([string]$Cells[$columns[$key]]).Trim() }
    $new = [string]$values.NewID
    if ($new -notmatch $RawAssetRegex -and $State.Shift -eq '주간') {
        $new = if ($columns.ContainsKey('DayNew')) { $values.DayNew } else { ([string]$Cells[39]).Trim() }
    }
    if ($new -notmatch $RawAssetRegex) { $new = $values.AuxNew }
    $work = if ($values.Replace -ieq 'Y') { '교체' } elseif ($values.Upgrade -ieq 'Y') { '업그레이드' }
    $record = New-AssetDbRecord -OldId $old -NewId $new -WorkType $work -Shift $State.Shift `
        -Dept $values.Dept -Location $values.Location -IpAddress $values.DB_IP
    Merge-AssetDbRecord -Records $Records -Record $record
}

function Read-AssetDbCsv {
    param([string]$Path, [Text.Encoding]$Encoding)

    $records = @{}
    $shift = if ([IO.Path]::GetFileName($Path) -match '야간') { '야간' } else { '주간' }
    $state = @{ Columns = @{}; Previous = @(); Started = $false; Shift = $shift }
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $csv = $null
    try {
        $csv = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($stream, $Encoding, $true, $true)
        $csv.SetDelimiters(',')
        $columns = @{}
        $header = $csv.ReadFields()
        for ($i = 0; $i -lt $header.Count; $i++) { $columns[$header[$i].Trim()] = $i }
        if ($columns.ContainsKey('OldID')) {
            while (-not $csv.EndOfData) {
                $cells = $csv.ReadFields()
                $values = @{}
                foreach ($key in $columns.Keys) { $values[$key] = [string]$cells[$columns[$key]] }
                $record = New-AssetDbRecord -OldId $values.OldID -NewId $values.NewID -Reissued ($values.ReissuedFlag -ieq 'Y') `
                    -WorkType $values.WorkType -Shift $values.Shift -Dept $values.Dept -Location $values.Location -IpAddress $values.DB_IP
                if ($record.OldID) { Merge-AssetDbRecord -Records $records -Record $record }
            }
        } else {
            if ($header.Count) { Add-RawAssetRow -State $state -Cells $header -Records $records }
            while (-not $csv.EndOfData) {
                Add-RawAssetRow -State $state -Cells $csv.ReadFields() -Records $records
            }
        }
        return $records
    } finally {
        try { if ($csv) { $csv.Dispose() } }
        finally { $stream.Dispose() }
    }
}

function Import-AssetDbUpdate {
    param([string[]]$Paths)

    if ($Paths.Count -eq 1 -and [IO.Path]::GetExtension($Paths[0]) -ieq '.xlsx') {
        $records = Read-AssetDbWorkbook -Path $Paths[0]
    } else {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $records = @{}
        $utf8 = [Text.UTF8Encoding]::new($false, $true)
        foreach ($path in ($Paths | Sort-Object { [IO.Path]::GetFileName($_) -match '야간' })) {
            if ([IO.Path]::GetExtension($path) -ine '.csv') { throw 'XLSX 한 개 또는 CSV 파일을 선택하세요.' }
            if ([IO.Path]::GetFileName($path) -match '사용안함') { continue }
            try {
                $csvRecords = Read-AssetDbCsv -Path $path -Encoding $utf8
            } catch {
                if ($_.Exception.GetBaseException() -isnot [Text.DecoderFallbackException]) { throw }
                $csvRecords = Read-AssetDbCsv -Path $path -Encoding ([Text.Encoding]::GetEncoding(949))
            }
            if ($csvRecords.Count -eq 0) { throw "CSV에 유효한 자산 행이 없습니다. ($path)" }
            foreach ($record in $csvRecords.Values) { Merge-AssetDbRecord -Records $records -Record $record }
        }
    }
    if ($records.Count -eq 0) { throw '선택한 파일에 유효한 자산 행이 없습니다.' }
    return $records
}

function Open-AssetZipXml {
    param($Zip, [string]$EntryPath)
    $entry = $Zip.GetEntry($EntryPath)
    if (-not $entry) { throw "엑셀 구성 파일이 없습니다. ($EntryPath)" }
    $settings = [Xml.XmlReaderSettings]::new()
    $settings.CloseInput = $true
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $stream = $entry.Open()
    try { return [Xml.XmlReader]::Create($stream, $settings) }
    catch { $stream.Dispose(); throw }
}

function Read-AssetXmlText {
    param([Xml.XmlReader]$Reader, [string]$Element)
    $text = [Text.StringBuilder]::new()
    $node = $Reader.ReadSubtree()
    try {
        $phoneticDepth = -1
        while ($node.Read()) {
            if ($node.Depth -le $phoneticDepth) { $phoneticDepth = -1 }
            if ($node.NodeType -ne [Xml.XmlNodeType]::Element) { continue }
            if ($node.LocalName -eq 'rPh' -and -not $node.IsEmptyElement) { $phoneticDepth = $node.Depth }
            if ($phoneticDepth -lt 0 -and $node.LocalName -eq $Element) {
                [void]$text.Append($node.ReadString())
            }
        }
        return $text.ToString()
    } finally { $node.Dispose() }
}

function Read-AssetXlsxRelation {
    param($Zip)
    $parts = @{}
    $reader = Open-AssetZipXml -Zip $Zip -EntryPath 'xl/_rels/workbook.xml.rels'
    $base = [Uri]'https://xlsx.invalid/xl/workbook.xml'
    try {
        while ($reader.Read()) {
            if ($reader.NodeType -ne [Xml.XmlNodeType]::Element -or $reader.LocalName -ne 'Relationship') { continue }
            $target = $reader.GetAttribute('Target')
            if (-not $target -or $reader.GetAttribute('TargetMode') -eq 'External') { continue }
            $uri = [Uri]::new($base, $target)
            if ($uri.Scheme -ne $base.Scheme -or $uri.Host -ne $base.Host) { continue }
            $part = [Uri]::UnescapeDataString($uri.AbsolutePath.TrimStart('/'))
            $parts[$reader.GetAttribute('Id')] = $part
            if ($reader.GetAttribute('Type') -like '*/sharedStrings') { $parts['SharedStrings'] = $part }
        }
        return $parts
    } finally { $reader.Dispose() }
}

function Get-AssetSheetShift {
    param([string]$Name)
    if ($Name -match '사용안함') { return }
    if (($Name -replace '\s+', '') -match '^(주간|야간).*작업대상목록') { return $matches[1] }
}

function Read-AssetXlsxSheet {
    param($Zip, [string]$EntryPath, [string]$Shift, [Collections.Generic.List[string]]$SharedStrings, [hashtable]$Records)

    $reader = Open-AssetZipXml -Zip $Zip -EntryPath $EntryPath
    $state = @{ Columns = @{}; Previous = @(); Started = $false; Shift = $Shift }
    $cells = [Collections.Generic.List[string]]::new(64)
    try {
        while ($reader.Read()) {
            if ($reader.NodeType -ne [Xml.XmlNodeType]::Element -or $reader.LocalName -ne 'row') { continue }
            $cells.Clear()
            $row = $reader.ReadSubtree()
            try {
                while ($row.Read()) {
                    if ($row.NodeType -ne [Xml.XmlNodeType]::Element -or $row.Depth -ne 1 -or $row.LocalName -ne 'c') { continue }
                    $reference = $row.GetAttribute('r')
                    $index = $cells.Count
                    if ($reference -cmatch '^([A-Z]{1,3})\d+$') {
                        $index = 0
                        foreach ($letter in $matches[1].ToCharArray()) { $index = 26 * $index + [int]$letter - 64 }
                        $index--
                    }
                    if ($index -ge 16384) { throw '엑셀 열 번호가 범위를 벗어났습니다.' }
                    while ($cells.Count -le $index) { $cells.Add('') }
                    if ($row.IsEmptyElement -or ($state.Started -and -not $state.Columns.ContainsValue($index) -and
                        ($Shift -ne '주간' -or $index -ne 39))) { continue }
                    $type = $row.GetAttribute('t')
                    $element = if ($type -eq 'inlineStr') { 't' } else { 'v' }
                    $value = Read-AssetXmlText -Reader $row -Element $element
                    if ($type -eq 's') {
                        $slot = 0
                        if (-not [int]::TryParse($value, [ref]$slot) -or $slot -lt 0 -or $slot -ge $SharedStrings.Count) {
                            throw '엑셀 공유 문자열을 읽을 수 없습니다.'
                        }
                        $value = $SharedStrings[$slot]
                    }
                    $cells[$index] = $value
                }
            } finally { $row.Dispose() }
            if ($cells.Count) { Add-RawAssetRow -State $state -Cells $cells.ToArray() -Records $Records }
        }
    } finally { $reader.Dispose() }
}

function Read-AssetXlsxZip {
    param($Zip)
    $parts = Read-AssetXlsxRelation -Zip $Zip
    $shared = [Collections.Generic.List[string]]::new()
    if ($parts.SharedStrings) {
        $reader = Open-AssetZipXml -Zip $Zip -EntryPath $parts.SharedStrings
        try {
            while ($reader.Read()) {
                if ($reader.NodeType -eq [Xml.XmlNodeType]::Element -and $reader.LocalName -eq 'si') {
                    $shared.Add((Read-AssetXmlText -Reader $reader -Element 't'))
                }
            }
        } finally { $reader.Dispose() }
    }

    $sheets = [Collections.Generic.List[object]]::new()
    $reader = Open-AssetZipXml -Zip $Zip -EntryPath 'xl/workbook.xml'
    try {
        while ($reader.Read()) {
            if ($reader.NodeType -ne [Xml.XmlNodeType]::Element -or $reader.LocalName -ne 'sheet') { continue }
            $shift = Get-AssetSheetShift -Name $reader.GetAttribute('name')
            if (-not $shift) { continue }
            $id = $reader.GetAttribute('id', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')
            if (-not $id) { $id = $reader.GetAttribute('id', 'http://purl.oclc.org/ooxml/officeDocument/relationships') }
            if (-not $id -or -not $parts[$id]) { throw '작업대상목록 시트의 경로를 찾을 수 없습니다.' }
            $sheets.Add([pscustomobject]@{ Path = $parts[$id]; Shift = $shift })
        }
    } finally { $reader.Dispose() }

    $records = @{}
    foreach ($sheet in ($sheets | Sort-Object { $_.Shift -eq '야간' })) {
        Read-AssetXlsxSheet -Zip $Zip -EntryPath $sheet.Path -Shift $sheet.Shift -SharedStrings $shared -Records $records
    }
    return $records
}

function Read-AssetWorkbookWithExcel {
    param([string]$Path)
    $excel = $books = $book = $sheets = $null
    if (-not (Test-FixedAssetDbPath -Path $StageDir) -or -not [IO.Directory]::Exists($StageDir)) {
        throw 'Excel에서 읽을 파일을 복사할 로컬 스테이징 폴더가 없습니다.'
    }
    $copyPath = Join-Path $StageDir ('AssetDb-' + [guid]::NewGuid().ToString('N') + '.xlsx')
    try {
        # Excel과 DRM 구성 요소는 원본 경로 대신 로컬 복사본만 연다.
        [IO.File]::Copy($Path, $copyPath)
        [IO.File]::SetAttributes($copyPath, [IO.FileAttributes]::Normal)
        $excel = New-Object -ComObject Excel.Application
        $excel.DisplayAlerts = $false
        $excel.AutomationSecurity = 3
        $books = $excel.Workbooks
        $book = $books.Open($copyPath, 0, $true)
        $sheets = $book.Worksheets
        $records = @{}
        foreach ($wantedShift in '주간', '야간') {
            for ($i = 1; $i -le $sheets.Count; $i++) {
                $sheet = $range = $null
                try {
                    $sheet = $sheets.Item($i)
                    if ((Get-AssetSheetShift -Name $sheet.Name) -ne $wantedShift) { continue }
                    $range = $sheet.UsedRange
                    $grid = $range.Value2
                    if ($grid -isnot [Array] -or $grid.Rank -ne 2) { continue }
                    $state = @{ Columns = @{}; Previous = @(); Started = $false; Shift = $wantedShift }
                    $firstCol = $range.Column
                    $cells = [string[]]::new($firstCol - 1 + $grid.GetLength(1))
                    for ($r = $grid.GetLowerBound(0); $r -le $grid.GetUpperBound(0); $r++) {
                        $offset = $firstCol - 1
                        for ($c = $grid.GetLowerBound(1); $c -le $grid.GetUpperBound(1); $c++) {
                            $cells[$offset++] = [string]$grid[$r, $c]
                        }
                        Add-RawAssetRow -State $state -Cells ([string[]]$cells.Clone()) -Records $records
                    }
                } finally {
                    if ($range) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($range) }
                    if ($sheet) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($sheet) }
                }
            }
        }
        return $records
    } catch {
        throw "Excel에서 통합 문서를 읽을 수 없습니다. $($_.Exception.Message)"
    } finally {
        if ($book) { try { $book.Close($false) } catch { Write-Verbose $_.Exception.Message } }
        if ($excel) { try { $excel.Quit() } catch { Write-Verbose $_.Exception.Message } }
        foreach ($comObject in $sheets, $book, $books, $excel) {
            if ($comObject) { try { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($comObject) } catch { Write-Verbose $_.Exception.Message } }
        }
        if ([IO.File]::Exists($copyPath)) {
            try { [IO.File]::Delete($copyPath) }
            catch { Write-Warning "스테이징 복사본 삭제 실패: $($_.Exception.Message)" }
        }
    }
}

function Read-AssetDbWorkbook {
    param([string]$Path)
    Add-Type -AssemblyName System.IO.Compression
    $stream = $zip = $null
    try {
        try {
            $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read, $true)
            [void]$zip.Entries.Count
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [IO.InvalidDataException] -and $cause -isnot [IO.IOException]) { throw }
            if ($zip) { $zip.Dispose(); $zip = $null }
            if ($stream) { $stream.Dispose(); $stream = $null }
            return Read-AssetWorkbookWithExcel -Path $Path
        }
        return Read-AssetXlsxZip -Zip $zip
    } finally {
        if ($zip) { $zip.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

function Get-AsanStorageBus {
    param([string]$Root)
    if (-not ('AsanStorageBus' -as [type])) {
        $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
        $compiler.CompilerOptions = '/langversion:5'
        Add-Type -CompilerParameters $compiler -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class AsanStorageBus
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFile(string path, uint access, uint share,
        IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll")]
    private static extern bool DeviceIoControl(SafeFileHandle device, uint control,
        byte[] input, int inputLength, [Out] byte[] output, int outputLength,
        out int transferred, IntPtr overlapped);

    public static int Read(string volume)
    {
        const uint queryStorageProperty = 0x002D1400;
        const int busTypeOffset = 28;
        // A zeroed StorageDeviceProperty query requests the standard descriptor.
        byte[] query = new byte[12];
        byte[] descriptor = new byte[4096];
        using (SafeFileHandle handle = CreateFile(volume, 0, 7, IntPtr.Zero, 3, 0, IntPtr.Zero))
        {
            int returned;
            if (handle.IsInvalid || !DeviceIoControl(handle, queryStorageProperty, query, query.Length,
                descriptor, descriptor.Length, out returned, IntPtr.Zero) || returned < busTypeOffset + 4)
                return 0;
            return BitConverter.ToInt32(descriptor, busTypeOffset);
        }
    }
}
'@
    }
    [AsanStorageBus]::Read(('\\.\' + $Root.TrimEnd('\')))
}

function Test-FixedAssetDbPath {
    param([string]$Path)
    if (-not $Path -or $Path -notmatch '^[A-Za-z]:\\') { return $false }
    try {
        $path = [IO.Path]::GetFullPath($Path)
        $root = [IO.Path]::GetPathRoot($path)
        if ([IO.DriveInfo]::new($root).DriveType -ne [IO.DriveType]::Fixed) { return $false }
        # USB hard disks can report DriveType.Fixed. Only accept known local storage buses.
        $bus = Get-AsanStorageBus -Root $root
        if ($bus -notin 1, 2, 3, 8, 10, 11, 17, 18, 19) { return $false }
        while ($path) {
            try {
                if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { return $false }
            } catch [IO.FileNotFoundException] { Write-Verbose $_.Exception.Message }
            $path = [IO.Path]::GetDirectoryName($path)
        }
        return $true
    } catch { return $false }
}

function Write-AssetDbBatch {
    param([string]$SourcePath, [string]$TargetPath, [string]$BackupPath, [hashtable]$Records)

    $csv = $Records.Values | Sort-Object OldID | Select-Object OldID, NewID,
        @{Name='ReissuedFlag'; Expression={ if ($_.ReissuedFlag) { 'Y' } else { '' } }},
        WorkType, Shift, Dept, Location, DB_IP | ConvertTo-Csv -NoTypeInformation
    $csvLines = $csv -replace '\r\n|\n|\r', ' '
    $csvBytes = [Text.Encoding]::UTF8.GetBytes(($csvLines -join "`r`n") + "`r`n")
    $memory = [IO.MemoryStream]::new()
    try {
        $gzip = [IO.Compression.GZipStream]::new($memory, [IO.Compression.CompressionLevel]::Optimal, $true)
        try { $gzip.Write($csvBytes, 0, $csvBytes.Length) }
        finally { $gzip.Dispose() }
        $encoded = [Convert]::ToBase64String($memory.ToArray())
    } finally { $memory.Dispose() }

    $payloadMarker = '##__POWERSHELL_' + 'PAYLOAD__'
    $dbMarker = '##__EMBEDDED_' + 'ASSET_DB__'
    # File.Replace에는 대상과 같은 볼륨의 임시 파일이 필요하다.
    $tempPath = Join-Path ([IO.Path]::GetDirectoryName($TargetPath)) ('.AsanNetCfg-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $created = $false
    try {
        $outFile = [IO.File]::Open($tempPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        $created = $true
        try {
            $writer = [IO.StreamWriter]::new($outFile, [Text.UTF8Encoding]::new($false), 4096, $true)
            try {
                $writer.NewLine = "`r`n"
                $seenPayload = $false
                $reader = [IO.File]::OpenText($SourcePath)
                try {
                    while ($null -ne ($line = $reader.ReadLine()) -and $line -cne $dbMarker) {
                        if ($line -ceq $payloadMarker) { $seenPayload = $true }
                        $writer.WriteLine($line)
                    }
                } finally { $reader.Dispose() }
                if (-not $seenPayload) { throw '원본 배치의 PowerShell 마커를 찾을 수 없습니다.' }
                $writer.WriteLine($dbMarker)
                for ($i = 0; $i -lt $encoded.Length; $i += 120) {
                    $writer.WriteLine($encoded.Substring($i, [Math]::Min(120, $encoded.Length - $i)))
                }
            } finally { $writer.Dispose() }
            $outFile.Flush($true)
        } finally { $outFile.Dispose() }

        if (-not $BackupPath -and -not [IO.File]::Exists($TargetPath)) {
            [IO.File]::Move($tempPath, $TargetPath)
            return
        }
        for ($attempt = 1; $attempt -le 4; $attempt++) {
            try {
                if ($BackupPath) { [IO.File]::Replace($tempPath, $TargetPath, $BackupPath) }
                else { [IO.File]::Replace($tempPath, $TargetPath, [NullString]::Value) }
                break
            } catch [IO.IOException] {
                # Sharing/lock violations and ERROR_UNABLE_TO_REMOVE_REPLACED preserve both paths.
                $errorCode = $_.Exception.GetBaseException().HResult -band 0xFFFF
                if ($attempt -eq 4 -or $errorCode -notin 32, 33, 1175) { throw }
                Start-Sleep -Milliseconds (150 * $attempt)
            }
        }
    } finally {
        if ($created -and [IO.File]::Exists($tempPath)) { [IO.File]::Delete($tempPath) }
    }
}

function Save-AssetDbUpdate {
    param([hashtable]$Records)
    $backup = ''
    if (Test-FixedAssetDbPath -Path $OriginalSelfPath) {
        $target = $OriginalSelfPath
        $source = $target
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backup = "$target.$stamp.$([guid]::NewGuid().ToString('N')).bak"
    } else {
        $source = $SelfBatPath
        $fileName = "Asan_PC_NetConfig_Updated_$(Get-Date -Format 'yyyyMMdd').bat"
        $target = $null
        foreach ($folder in [Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('CommonDesktopDirectory')) {
            if (-not $folder) { continue }
            $candidate = Join-Path $folder $fileName
            if (Test-FixedAssetDbPath -Path $candidate) { $target = $candidate; break }
        }
        if (-not $target) { throw '고정 디스크에서 사용할 수 있는 바탕화면 폴더가 없습니다.' }
    }
    Write-AssetDbBatch -SourcePath $source -TargetPath $target -BackupPath $backup -Records $Records
    return [pscustomobject]@{ Path = $target; BackupPath = $backup }
}
