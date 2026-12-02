# ============================================================================
# Asan_PC_NetConfig Single-File (.bat) Builder & PS 5.1 Static Validator
# (100% Pure ASCII so Windows PowerShell 5.1 never fails on UTF-8 without BOM)
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1 -EmbedDb
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1 -SiteConfig
# ============================================================================
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$ProjectRoot = '',
    [string]$OutputPath  = '',
    [string]$AssetDbPath = '',
    [switch]$SiteConfig,
    [Parameter(Position = 0)][string]$SiteConfigPath = '',
    [switch]$EmbedDb
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $ProjectRoot = Split-Path -Parent $PSScriptRoot
}

$srcDir       = Join-Path $ProjectRoot 'src'
$dataCsv      = if ($AssetDbPath) { $AssetDbPath } else { Join-Path $ProjectRoot 'data\Asan_AssetDB.csv' }
$launcherPath = Join-Path $srcDir 'launcher.bat'
$versionPath  = Join-Path $ProjectRoot 'VERSION'
$versionToken = '@ASAN_VERSION@'
$siteToken    = '@ASAN_SITE_CONFIG@'

if (-not (Test-Path -LiteralPath $launcherPath)) {
    throw "Required launcher file not found: $launcherPath"
}
if (-not [IO.File]::Exists($versionPath)) { throw "Required VERSION file not found: $versionPath" }
$version = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($versionPath))
if ($version -cnotmatch '\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\r?\n)?\z') {
    throw 'VERSION must contain an ASCII SemVer version.'
}
$appVersion = 'v' + $version.Trim()
$defaultOutput = [string]::IsNullOrWhiteSpace($OutputPath)
if ($defaultOutput) {
    $OutputPath = Join-Path $ProjectRoot ("dist\Asan_PC_NetConfig_$appVersion.bat")
}

function Test-BuildIPv4 {
    param([string]$Address)
    if ([string]::IsNullOrWhiteSpace($Address)) { return $false }
    $trimmed = $Address.Trim()
    if ($trimmed -eq '0.0.0.0' -or $trimmed -notmatch '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') { return $false }
    foreach ($octet in @($matches[1], $matches[2], $matches[3], $matches[4])) {
        $num = [int]$octet
        if ($num -lt 0 -or $num -gt 255) { return $false }
    }
    return $true
}

function ConvertTo-EmbeddedSiteConfig {
    param([string]$Path)
    $rawJson = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    $parsed = $rawJson | ConvertFrom-Json
    if (-not $parsed) { throw "Site config JSON is empty or invalid: $Path" }

    $aliases = [ordered]@{
        ASAN_DNS_PRIMARY       = @('ASAN_DNS_PRIMARY', 'DnsPrimary')
        ASAN_DNS_SECONDARY     = @('ASAN_DNS_SECONDARY', 'DnsSecondary')
        ASAN_WIFI_SSID         = @('ASAN_WIFI_SSID', 'WifiSsid', 'TargetWifiSSID')
        ASAN_BACKUP_SERVER     = @('ASAN_BACKUP_SERVER', 'BackupServer', 'BackupServerIp')
        ASAN_SUPPORT_EXTENSION = @('ASAN_SUPPORT_EXTENSION', 'SupportExtension', 'SupportExt')
    }
    $clean = [ordered]@{}
    foreach ($key in $aliases.Keys) {
        $val = ''
        foreach ($candidateName in $aliases[$key]) {
            $prop = $parsed.PSObject.Properties[$candidateName]
            if ($prop -and $null -ne $prop.Value) {
                $trimmed = ([string]$prop.Value).Trim()
                if ($trimmed) { $val = $trimmed; break }
            }
        }
        $valid = switch ($key) {
            'ASAN_DNS_PRIMARY'       { Test-BuildIPv4 -Address $val }
            'ASAN_DNS_SECONDARY'     { Test-BuildIPv4 -Address $val }
            'ASAN_BACKUP_SERVER'     { Test-BuildIPv4 -Address $val }
            'ASAN_WIFI_SSID'         { $val -match '\A[^"\p{Cc}]+\z' }
            'ASAN_SUPPORT_EXTENSION' { $val -match '\A[0-9]{1,8}\z' }
        }
        if (-not $valid) {
            throw "Invalid or missing site config field '$key' in: $Path"
        }
        $clean[$key] = $val
    }
    $compact = $clean | ConvertTo-Json -Compress
    return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($compact))
}

$siteConfigFile = ''
$embeddedSiteB64 = ''
if ($SiteConfig -or $EmbedDb -or $PSBoundParameters.ContainsKey('SiteConfigPath')) {
    $siteConfigFile = if ($PSBoundParameters.ContainsKey('SiteConfigPath')) { $SiteConfigPath }
        else { Join-Path $ProjectRoot 'config\site.local.json' }
    if (-not $siteConfigFile -or -not (Test-Path -LiteralPath $siteConfigFile -PathType Leaf)) {
        throw "Site configuration file not found. Set up config\site.local.json or pass -SiteConfigPath: $siteConfigFile"
    }
    $siteConfigFile = (Get-Item -LiteralPath $siteConfigFile).FullName
    $embeddedSiteB64 = ConvertTo-EmbeddedSiteConfig -Path $siteConfigFile
}

$moduleOrder = @(
    '00_config.ps1',
    '01_storage.ps1',
    '10_db_engine.ps1',
    '20_netclient6.ps1',
    '30_network_wifi.ps1',
    '40_ipv4_activation.ps1',
    '50_workflows.ps1',
    '60_gui_winforms.ps1',
    '61_gui_actions.ps1',
    '70_entry.ps1'
)

function ConvertTo-CrLf {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $t = $Text.TrimStart([char]0xFEFF)
    $t = $t -replace "`r`n", "`n"
    $t = $t -replace "`r", "`n"
    return ($t -replace "`n", "`r`n")
}

function Read-PayloadSource {
    param([string]$Path)
    $text = ConvertTo-CrLf -Text ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8))
    # Analyzer-only attributes must not introduce a param block into merged code.
    $text -replace '\A(?:\[Diagnostics\.CodeAnalysis\.SuppressMessageAttribute\([^\r\n]+\)\]\r\n)+param\(\)\r\n', ''
}

function Get-PsCodeText {
    param([string]$Code)
    $sb = New-Object System.Text.StringBuilder
    $i = 0
    $n = $Code.Length
    while ($i -lt $n) {
        $ch = $Code[$i]
        if ($ch -eq '#') {
            while ($i -lt $n -and $Code[$i] -ne "`n") { $i++ }
        } elseif ($ch -eq "'") {
            $i++
            while ($i -lt $n) {
                if ($Code[$i] -eq "'") {
                    if (($i + 1) -lt $n -and $Code[$i + 1] -eq "'") { $i += 2; continue }
                    $i++
                    break
                }
                $i++
            }
        } elseif ($ch -eq '"') {
            $i++
            while ($i -lt $n) {
                if ($Code[$i] -eq '`' -and ($i + 1) -lt $n) { $i += 2; continue }
                if ($Code[$i] -eq '"') { $i++; break }
                $i++
            }
        } else {
            [void]$sb.Append($ch)
            $i++
        }
    }
    return $sb.ToString()
}

# ============================================================================
# 1. Validate Section 1 (Pure ASCII Batch Launcher)
# ============================================================================
$launcherRaw = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($launcherPath))

for ($idx = 0; $idx -lt $launcherRaw.Length; $idx++) {
    if ([int]$launcherRaw[$idx] -gt 127) {
        throw "Non-ASCII character found in launcher.bat at index $idx. Batch header must be Pure ASCII."
    }
}
if ($launcherRaw -match '(?<!\r)\n|\r(?!\n)') {
    throw 'launcher.bat must use CRLF line endings.'
}
if ([regex]::Matches($launcherRaw, '(?m)^set "ASAN_STARTUP_BANNER=\[Asan_PC_NetConfig @ASAN_VERSION@ Startup\]"\r?$').Count -ne 1) {
    throw 'The launcher must contain one VERSION token in the startup banner.'
}
$launcherRaw = $launcherRaw.Replace($versionToken, $appVersion)
if ($launcherRaw.Contains('^')) {
    throw 'Caret (^) line continuation found in launcher.bat. Keep commands on single lines.'
}
if ($launcherRaw.Contains('|')) {
    throw 'Pipe (|) character found in launcher.bat. Remove pipes to avoid CMD parsing issues.'
}

$hdrLines = $launcherRaw -split "`r`n"
for ($li = 0; $li -lt $hdrLines.Length; $li++) {
    $line   = $hdrLines[$li]
    $qCount = ($line.ToCharArray() | Where-Object { $_ -eq '"' }).Count
    if (($qCount % 2) -ne 0) {
        throw "Odd number of double quotes on launcher.bat line $($li + 1): $line"
    }
    if ($line -match '(?i)^\s*rem\b' -and $line -match '(?i)\.csv|&') {
        throw "Forbidden token (.csv or &) inside rem comment on launcher.bat line $($li + 1): $line"
    }
}

# ============================================================================
# 2. Merge Section 2 (PowerShell 5.1 Modules) & Static Validation
# ============================================================================
$psBuilder     = New-Object System.Text.StringBuilder
$loadedModules = New-Object System.Collections.Generic.List[string]

foreach ($mod in $moduleOrder) {
    $modPath = Join-Path $srcDir $mod
    if (-not (Test-Path -LiteralPath $modPath)) {
        throw "Required module file not found: $modPath"
    }
    $modText = Read-PayloadSource -Path $modPath
    if ($mod -eq '00_config.ps1') {
        if ([regex]::Matches($modText, '(?m)^\s*\$script:AppVersion\s*=\s*''@ASAN_VERSION@''\s*$').Count -ne 1) {
            throw '00_config.ps1 must contain one VERSION token in the AppVersion assignment.'
        }
        if ([regex]::Matches($modText, '(?m)^\s*\$script:EmbeddedSiteConfig\s*=\s*''@ASAN_SITE_CONFIG@''\s*$').Count -ne 1) {
            throw '00_config.ps1 must contain one SITE_CONFIG token in the EmbeddedSiteConfig assignment.'
        }
        $modText = $modText.Replace($versionToken, $appVersion)
        $modText = $modText.Replace($siteToken, $embeddedSiteB64)
    }
    [void]$psBuilder.AppendLine($modText.TrimEnd())
    [void]$psBuilder.AppendLine('')
    $loadedModules.Add($mod)
}

$psPayload = $psBuilder.ToString()
$bootstrap = (Read-PayloadSource (Join-Path $srcDir '01_storage.ps1')).TrimEnd() + [Environment]::NewLine +
    (Read-PayloadSource (Join-Path $srcDir 'launcher_bootstrap.ps1')).Trim()

# Official PowerShell 5.1 AST syntax check
$parseTokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseInput($psPayload, [ref]$parseTokens, [ref]$parseErrors)
if ($parseErrors -and $parseErrors.Count -gt 0) {
    foreach ($pe in $parseErrors) {
        Write-Host "  [SYNTAX ERROR] Line $($pe.Extent.StartLineNumber): $($pe.Message)" -ForegroundColor Red
    }
    throw "Build aborted: $($parseErrors.Count) PowerShell syntax error(s) found."
}

[void][System.Management.Automation.Language.Parser]::ParseInput($bootstrap, [ref]$parseTokens, [ref]$parseErrors)
if ($parseErrors) { throw "Invalid launcher bootstrap: $($parseErrors -join [Environment]::NewLine)" }

# PowerShell 5.1 forbidden pattern checks
foreach ($codeBlock in @($psPayload, $bootstrap)) {
    if ($codeBlock -match 'New-Object\s+\S+\(') {
        throw "Forbidden PS 5.1 pattern detected: 'New-Object Type(arg)'. Use '-ArgumentList' instead."
    }
    if ($codeBlock -match 'Import-Csv[^\r\n]*-LiteralPath') {
        throw "Forbidden PS 5.1 pattern detected: 'Import-Csv -LiteralPath' is unsupported in PS 5.1."
    }
}

$stripped = Get-PsCodeText -Code $psPayload
$bDiff = ($stripped.ToCharArray() | Where-Object { $_ -eq '{' }).Count - ($stripped.ToCharArray() | Where-Object { $_ -eq '}' }).Count
$pDiff = ($stripped.ToCharArray() | Where-Object { $_ -eq '(' }).Count - ($stripped.ToCharArray() | Where-Object { $_ -eq ')' }).Count
$kDiff = ($stripped.ToCharArray() | Where-Object { $_ -eq '[' }).Count - ($stripped.ToCharArray() | Where-Object { $_ -eq ']' }).Count
if ($bDiff -ne 0 -or $pDiff -ne 0 -or $kDiff -ne 0) {
    throw "Bracket balance mismatch: {=$bDiff, (=$pDiff, [=$kDiff"
}

# ============================================================================
# 3. Assemble Section 1 + Section 2 + Optional Section 3 (GZip+Base64 DB)
# ============================================================================
$markerBootstrap = '##__BOOTSTRAP_'+'ENTRY__'
$markerPs = '##__POWERSHELL_' + 'PAYLOAD__'
$markerDb = '##__EMBEDDED_' + 'ASSET_DB__'

$finalBuilder = New-Object System.Text.StringBuilder
[void]$finalBuilder.Append($launcherRaw.TrimEnd())
[void]$finalBuilder.Append("`r`n`r`n$markerBootstrap`r`n")
[void]$finalBuilder.Append($bootstrap)
[void]$finalBuilder.Append("`r`n$markerPs`r`n")
[void]$finalBuilder.Append($psPayload.TrimEnd())
[void]$finalBuilder.Append("`r`n")

$dbEmbeddedBytes = 0
if ($EmbedDb) {
    if (-not (Test-Path -LiteralPath $dataCsv)) {
        throw "-EmbedDb specified, but DB file was not found: $dataCsv"
    }
    Add-Type -AssemblyName Microsoft.VisualBasic
    $dbRecordCount = 0
    $csvStream = [IO.File]::OpenRead($dataCsv)
    $ms = [IO.MemoryStream]::new()
    try {
        if ($csvStream.ReadByte() -ne 0xEF -or $csvStream.ReadByte() -ne 0xBB -or $csvStream.ReadByte() -ne 0xBF) {
            $csvStream.Position = 0
        }
        $utf8Strict = [Text.UTF8Encoding]::new($false, $true)
        $csv = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($csvStream, $utf8Strict, $false, $true)
        try {
            $csv.SetDelimiters(',')
            $expected = 'OldID,NewID,ReissuedFlag,WorkType,Shift,Dept,Location,DB_IP'
            $header = $csv.ReadFields()
            if ($header.Count -ne 8 -or ($header -join ',') -cne $expected) {
                throw 'Embedded DB must use the canonical 8-column asset CSV header.'
            }
            while (-not $csv.EndOfData) {
                $fields = $csv.ReadFields()
                if ($fields.Count -ne 8 -or [string]::IsNullOrWhiteSpace($fields[0])) {
                    throw 'Embedded DB contains a row with an invalid column count or missing OldID.'
                }
                $dbRecordCount++
            }
            if (-not $dbRecordCount) { throw 'Embedded DB contains no records.' }
        } catch [Microsoft.VisualBasic.FileIO.MalformedLineException] {
            throw ('Embedded DB CSV has invalid quoting on line {0}.' -f $csv.ErrorLineNumber)
        } catch [Text.DecoderFallbackException] {
            throw 'Embedded DB CSV must use UTF-8 encoding.'
        } finally { $csv.Dispose() }

        $csvStream.Position = 0
        $gz = [IO.Compression.GZipStream]::new($ms, [IO.Compression.CompressionLevel]::Optimal, $true)
        try { $csvStream.CopyTo($gz) } finally { $gz.Dispose() }
        $gzBytes = $ms.ToArray()
    } finally {
        $csvStream.Dispose()
        $ms.Dispose()
    }

    $b64 = [Convert]::ToBase64String($gzBytes)
    $dbEmbeddedBytes = $b64.Length
    [void]$finalBuilder.Append("`r`n$markerDb`r`n")
    for ($pos = 0; $pos -lt $b64.Length; $pos += 120) {
        $take = [Math]::Min(120, $b64.Length - $pos)
        [void]$finalBuilder.Append($b64.Substring($pos, $take))
        [void]$finalBuilder.Append("`r`n")
    }
}

# ============================================================================
# 4. Write UTF-8 (No BOM) + CRLF and Run Post-Build Extraction Verification
# ============================================================================
$outDir = Split-Path -Parent $OutputPath
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList $false
$finalText = $finalBuilder.ToString()
[IO.File]::WriteAllText($OutputPath, $finalText, $utf8NoBom)

$outputStream = [IO.File]::OpenRead($OutputPath)
try {
    $writtenLength = $outputStream.Length
    if ($outputStream.ReadByte() -eq 0xEF -and $outputStream.ReadByte() -eq 0xBB -and $outputStream.ReadByte() -eq 0xBF) {
        throw 'Post-build check failed: Output .bat file contains a UTF-8 BOM!'
    }
} finally { $outputStream.Dispose() }

$psIdx = $finalText.LastIndexOf($markerPs)
if ($psIdx -lt 0) {
    throw 'Post-build check failed: PowerShell payload marker not found.'
}

$start = $psIdx + $markerPs.Length
$dbIdx = $finalText.LastIndexOf($markerDb)
$extractedPs = if ($dbIdx -gt $start) { $finalText.Substring($start, $dbIdx - $start) } else { $finalText.Substring($start) }
if ($extractedPs.Trim().Length -lt 100) {
    throw 'Post-build check failed: Extracted PowerShell payload is unexpectedly short.'
}

if ($defaultOutput) {
    $checksumPath = Join-Path $outDir 'SHA256SUMS.txt'
    $hash = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $checksumLine = '{0}  {1}' -f $hash, (Split-Path -Leaf $OutputPath)
    [IO.File]::WriteAllText($checksumPath, ($checksumLine + "`r`n"), [Text.Encoding]::ASCII)
}

Write-Host ''
Write-Host "  [BUILD OK] Asan_PC_NetConfig $appVersion single-file .bat assembled and verified." -ForegroundColor Green
Write-Host "   * Version         : $appVersion" -ForegroundColor White
Write-Host "   * Output File     : $OutputPath" -ForegroundColor White
Write-Host "   * File Size       : $([Math]::Round($writtenLength / 1KB, 1)) KB ($writtenLength bytes)" -ForegroundColor Cyan
Write-Host "   * Loaded Modules  : $($loadedModules -join ', ')" -ForegroundColor Gray
if ($siteConfigFile) {
    Write-Host "   * Site Config     : Embedded 5 validated settings ($(Split-Path -Leaf $siteConfigFile))" -ForegroundColor Yellow
} else {
    Write-Host '   * Site Config     : Not included (Runtime env / site.local.json mode; pass -EmbedDb or -SiteConfig)' -ForegroundColor DarkGray
}
if ($EmbedDb) {
    Write-Host "   * Embedded DB     : $dbRecordCount records, $($gzBytes.Length) gzip bytes, $dbEmbeddedBytes Base64 bytes" -ForegroundColor Yellow
} else {
    Write-Host '   * Embedded DB     : Not included (External CSV mode; pass -EmbedDb to embed)' -ForegroundColor DarkGray
}
Write-Host ''
