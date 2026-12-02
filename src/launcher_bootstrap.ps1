[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Launch diagnostics are displayed in the interactive host.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Scope='Function', Target='^Remove-AsanStage$', Justification='The internal cleanup routine only removes validated, unlocked session directories.')]
param()

function Open-AsanStageRoot {
    param([string]$Path, [Security.AccessControl.DirectorySecurity]$Security)
    $fullPath = [IO.Path]::GetFullPath($Path)
    $drive = [IO.Path]::GetPathRoot($fullPath)
    if ($drive -notmatch '^[A-Za-z]:\\$' -or [IO.DriveInfo]::new($drive).DriveType -ne [IO.DriveType]::Fixed -or
        (Get-AsanStorageBus -Root $drive) -notin 1, 2, 3, 8, 10, 11, 17, 18, 19) {
        throw "Staging requires a verified local disk: $Path"
    }

    $handles = [Collections.Generic.List[IDisposable]]::new()
    try {
        $current = $drive
        foreach ($part in $fullPath.Substring($drive.Length).Split('\')) {
            $current = [IO.Path]::Combine($current, $part)
            if (-not [IO.Directory]::Exists($current)) {
                if ($current -eq $fullPath) { [void][IO.Directory]::CreateDirectory($current, $Security) }
                else { [void][IO.Directory]::CreateDirectory($current) }
            }
            $handle = [AsanStorageBus]::PinDirectory($current)
            $handles.Add($handle)
            if ($handle.IsInvalid -or ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Cannot pin a normal staging directory: $current"
            }
        }
        $sections = [Security.AccessControl.AccessControlSections]'Owner, Access'
        $actual = [IO.Directory]::GetAccessControl($fullPath, $sections)
        $expectedSddl = $Security.GetSecurityDescriptorSddlForm($sections)
        $actualSddl = $actual.GetSecurityDescriptorSddlForm($sections)
        if ($actualSddl -cne $expectedSddl) {
            $accessSection = [Security.AccessControl.AccessControlSections]'Access'
            $ownerSection = [Security.AccessControl.AccessControlSections]'Owner'
            $expectedOwner = $Security.GetSecurityDescriptorSddlForm($ownerSection)
            $actualOwner = $actual.GetSecurityDescriptorSddlForm($ownerSection)
            $tokenOwnerSid = [Security.Principal.WindowsIdentity]::GetCurrent().Owner.Value
            $trustedAdminOwner = ($expectedOwner -ceq 'O:BA') -and ($actualOwner -in @('O:BA', 'O:SY', "O:$tokenOwnerSid"))
            $sameAccess = $actual.GetSecurityDescriptorSddlForm($accessSection) -ceq $Security.GetSecurityDescriptorSddlForm($accessSection)
            if (-not ($trustedAdminOwner -and $sameAccess)) {
                throw "Unexpected owner or permissions on staging directory: $fullPath"
            }
        }
        return [pscustomobject]@{ Path = $fullPath; Handles = $handles }
    } catch {
        foreach ($handle in $handles) { $handle.Dispose() }
        throw
    }
}

function Enter-AsanStageGuard {
    param([string]$Root)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::Unicode.GetBytes($Root.ToUpperInvariant()))) }
    finally { $sha.Dispose() }
    $mutex = [Threading.Mutex]::new($false, "Global\AsanNetCfg_$hash")
    try {
        if (-not $mutex.WaitOne(5000)) { throw "Timed out waiting for staging lock: $Root" }
    } catch [Threading.AbandonedMutexException] {
        Write-Verbose "Recovered abandoned staging lock: $Root"
    } catch {
        $mutex.Dispose()
        throw
    }
    $mutex
}

function Test-AsanStageTree {
    param([string]$Path)
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count) {
        $item = $pending.Pop()
        $attributes = [IO.File]::GetAttributes($item)
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        if ($attributes -band [IO.FileAttributes]::Directory) {
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($item)) { $pending.Push($child) }
        }
    }
    $true
}

function Remove-AsanStage {
    param([string]$Root, [string]$Path)
    if ([IO.Path]::GetDirectoryName($Path) -ine $Root -or [IO.Path]::GetFileName($Path) -cnotmatch '^run_[0-9a-f]{32}$') {
        throw "Refusing to remove an unexpected staging path: $Path"
    }
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        if (-not [IO.Directory]::Exists($Path)) { return }
        try {
            if (-not (Test-AsanStageTree $Path)) { throw "Reparse point in staging directory: $Path" }
            [IO.Directory]::Delete($Path, $true)
            return
        } catch {
            if ($attempt -eq 3) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}

function New-AsanStage {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='The launcher must reserve an isolated session before any application work.')]
    param([string]$Root)
    # Hold the guard until the lease is open so sweeping cannot see a half-created session.
    $guard = Enter-AsanStageGuard $Root
    try {
        foreach ($path in [IO.Directory]::EnumerateDirectories($Root, 'run_*')) {
            if ([IO.Path]::GetFileName($path) -cnotmatch '^run_[0-9a-f]{32}$') { continue }
            $probe = $null
            try {
                if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { continue }
                $lock = Join-Path $path 'session.lock'
                if ([IO.File]::Exists($lock)) {
                    if ([IO.File]::GetAttributes($lock) -band [IO.FileAttributes]::ReparsePoint) { continue }
                    $probe = [IO.File]::Open($lock, 'Open', 'ReadWrite', 'None')
                }
            } catch {
                Write-Verbose "Skipping busy or inaccessible session: $path"
                continue
            } finally {
                if ($probe) { $probe.Dispose() }
            }
            try { Remove-AsanStage -Root $Root -Path $path }
            catch { Write-Warning "Retained stale session [$path]: $($_.Exception.Message)" }
        }
        $newPath = Join-Path $Root ('run_' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($newPath)
        try {
            $lease = [IO.File]::Open((Join-Path $newPath 'session.lock'), 'CreateNew', 'ReadWrite', 'Read')
        } catch {
            $reservationError = $_
            try { Remove-AsanStage -Root $Root -Path $newPath }
            catch { Write-Warning "Retained incomplete session [$newPath]: $($_.Exception.Message)" }
            throw $reservationError
        }
        [pscustomobject]@{ Path = $newPath; Lease = $lease }
    } finally {
        $guard.ReleaseMutex()
        $guard.Dispose()
    }
}

function Write-AsanPayloadFile {
    param([string]$Source, [string]$Destination)
    $reader = [IO.StreamReader]::new($Source, [Text.UTF8Encoding]::new($false, $true))
    try {
        $marker = '##__POWERSHELL_'+'PAYLOAD__'
        $dbMarker = '##__EMBEDDED_'+'ASSET_DB__'
        while ($null -ne ($line = $reader.ReadLine()) -and $line -cne $marker) {}
        if ($null -eq $line) { throw 'PowerShell payload marker missing.' }
        $code = [Text.StringBuilder]::new()
        while ($null -ne ($line = $reader.ReadLine()) -and $line -cne $dbMarker) { [void]$code.AppendLine($line) }
        if ($code.ToString().Trim().Length -lt 50) { throw 'PowerShell payload is empty or truncated.' }
        [IO.File]::WriteAllText($Destination, $code.ToString(), [Text.UTF8Encoding]::new($true))
    } finally { $reader.Dispose() }
}

function Invoke-AsanSession {
    param([string]$OriginalPath, [string[]]$Roots, [Security.AccessControl.DirectorySecurity]$Security, [switch]$Cli)
    $stageRoot = $session = $readLock = $null
    $phase = 'staging root'
    $code = 1
    try {
        foreach ($candidate in $Roots) {
            try {
                $stageRoot = Open-AsanStageRoot -Path $candidate -Security $Security
                $session = New-AsanStage -Root $stageRoot.Path
                break
            } catch {
                Write-Warning "Staging unavailable [$candidate]: $($_.Exception.Message)"
                if ($stageRoot) { foreach ($handle in $stageRoot.Handles) { $handle.Dispose() }; $stageRoot = $null }
            }
        }
        if (-not $session) { throw 'No safe local staging directory could be reserved.' }
        $stagedBatch = Join-Path $session.Path 'Asan_PC_NetConfig.bat'
        $payload = Join-Path $session.Path 'AsanNetCfg.ps1'
        Write-Host "$env:ASAN_STARTUP_BANNER $($session.Path)"

        $phase = 'copy original batch'
        [IO.File]::Copy($OriginalPath, $stagedBatch)
        [IO.File]::SetAttributes($stagedBatch, [IO.FileAttributes]::Normal)
        $phase = 'extract PowerShell payload'
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try { Write-AsanPayloadFile -Source $stagedBatch -Destination $payload; break }
            catch [IO.IOException], [UnauthorizedAccessException] {
                if ($attempt -eq 3) { throw }
                Start-Sleep -Milliseconds 250
            }
        }

        $phase = 'open staged PowerShell payload'
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try { $readLock = [IO.File]::Open($payload, 'Open', 'Read', 'Read'); break }
            catch [IO.IOException], [UnauthorizedAccessException] {
                if ($attempt -eq 3) { throw }
                Start-Sleep -Milliseconds 250
            }
        }
        $phase = 'parse staged PowerShell payload'
        $tokens = $parseErrors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($payload, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors) { throw ($parseErrors -join [Environment]::NewLine) }

        $phase = 'run staged PowerShell payload'
        # Inherit the console and streams. The supervisor holds the session until
        # the application process (and its loaded compiler DLLs) has exited.
        $startInfo = [Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $startInfo.Arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File "' + $payload + '"'
        if ($Cli) { $startInfo.Arguments += ' --cli' }
        $startInfo.WorkingDirectory = $env:SystemRoot
        $startInfo.UseShellExecute = $false
        $startInfo.EnvironmentVariables['TEMP'] = $session.Path
        $startInfo.EnvironmentVariables['TMP'] = $session.Path
        $startInfo.EnvironmentVariables['ASAN_STAGE_DIR'] = $session.Path
        $startInfo.EnvironmentVariables['ASAN_ORIGINAL_SELF_PATH'] = $OriginalPath
        $startInfo.EnvironmentVariables['ASAN_SELF_PATH'] = $stagedBatch
        $application = [Diagnostics.Process]::Start($startInfo)
        try {
            $application.WaitForExit()
            $code = $application.ExitCode
        } finally { $application.Dispose() }
        if ($code -notin 0, 10) { Write-Host "[ERROR] $phase [$payload] exited with code $code." }
    } catch {
        $stagePath = if ($session) { $session.Path } else { '(unavailable)' }
        Show-AsanLaunchError ('[ERROR] {0}; original=[{1}]; staging=[{2}]; code={3}; {4}' -f
            $phase, $OriginalPath, $stagePath, $_.Exception.HResult, $_.Exception.Message)
    } finally {
        if ($readLock) { $readLock.Dispose() }
        if ($session) {
            $guard = $null
            try {
                $guard = Enter-AsanStageGuard $stageRoot.Path
                $session.Lease.Dispose()
                Remove-AsanStage -Root $stageRoot.Path -Path $session.Path
            } catch {
                Write-Verbose "Retained session for the next launch [$($session.Path)]: $($_.Exception.Message)"
            } finally {
                $session.Lease.Dispose()
                if ($guard) { $guard.ReleaseMutex(); $guard.Dispose() }
            }
        }
        if ($stageRoot) { foreach ($handle in $stageRoot.Handles) { $handle.Dispose() } }
    }
    $code
}

function Get-AsanStageRootList {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $list = [Collections.Generic.List[string]]::new()
    $rawCandidates = @(
        'C:\Users\Public\AsanNetCfg\sessions'
        $(if ($env:PUBLIC) { Join-Path $env:PUBLIC 'AsanNetCfg\sessions' })
        $(if ([Environment]::GetFolderPath('CommonApplicationData')) { Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'AsanNetCfg\sessions' })
        $(if ([Environment]::GetFolderPath('Windows')) { Join-Path ([Environment]::GetFolderPath('Windows')) 'Temp\AsanNetCfg\sessions' })
    )
    foreach ($item in $rawCandidates) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        $normalized = [IO.Path]::GetFullPath($item).TrimEnd('\')
        if ($seen.Add($normalized)) { $list.Add($normalized) }
    }
    return $list.ToArray()
}

function Invoke-AsanLauncher {
    $originalPath = $env:ASAN_LAUNCH_SOURCE
    $cli = $env:ASAN_LAUNCH_CLI -ceq '--cli'
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    $hostPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        if ($env:ASAN_LAUNCH_ELEVATED -eq '1') { throw 'Windows did not grant administrator privileges.' }
        $drive = [IO.Path]::GetPathRoot($originalPath)
        if ($drive -match '^[A-Za-z]:\\$') {
            $mapping = Get-PSDrive -Name $drive.Substring(0, 1) -PSProvider FileSystem -ErrorAction SilentlyContinue
            if ($mapping.DisplayRoot) { $originalPath = [IO.Path]::Combine($mapping.DisplayRoot, $originalPath.Substring($drive.Length)) }
        }
        $pathData = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($originalPath))
        $cliFlag = if ($cli) { '--cli' } else { '' }
        $loader = '$env:ASAN_LAUNCH_SOURCE=[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(''{0}'')); $env:ASAN_LAUNCH_CLI=''{1}''; $env:ASAN_LAUNCH_ELEVATED=''1''; $env:ASAN_STARTUP_BANNER=''{2}''; {3}' -f
            $pathData, $cliFlag, $env:ASAN_STARTUP_BANNER, $env:ASAN_BOOTSTRAP_LOADER
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($loader))
        Write-Host '[INFO] Requesting administrator privileges (UAC).'
        try {
            $elevation = @{
                FilePath = $hostPath; Verb = 'RunAs'; WorkingDirectory = $env:SystemRoot; ErrorAction = 'Stop'
                ArgumentList = '-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-EncodedCommand', $encoded
            }
            # The original batch hands off to the elevated supervisor, which
            # owns the new console, waits for the application and cleans up.
            if (-not $cli) { $elevation.WindowStyle = 'Hidden' }
            Start-Process @elevation
        } catch { throw "UAC elevation failed or was cancelled: $($_.Exception.Message)" }
        return 0
    }

    # The native probe is needed before a staging volume can be selected. Keep compiler
    # scratch files in Windows Temp regardless of the caller's TEMP/TMP.
    $windowsTemp = [IO.Path]::Combine([Environment]::GetFolderPath('Windows'), 'Temp')
    $windowsDrive = [IO.Path]::GetPathRoot($windowsTemp)
    if ([IO.DriveInfo]::new($windowsDrive).DriveType -ne [IO.DriveType]::Fixed) {
        throw "Windows compiler scratch directory is not on a fixed volume: $windowsTemp"
    }
    for ($directory = $windowsTemp; $directory -and $directory -ne $windowsDrive; $directory = [IO.Path]::GetDirectoryName($directory)) {
        if ([IO.File]::GetAttributes($directory) -band [IO.FileAttributes]::ReparsePoint) {
            throw "Windows compiler scratch directory is redirected: $directory"
        }
    }
    Initialize-AsanStorageProbe -CompilerDirectory $windowsTemp

    $roots = Get-AsanStageRootList
    $security = [Security.AccessControl.DirectorySecurity]::new()
    $security.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)')
    $rc = Invoke-AsanSession -OriginalPath $originalPath -Roots $roots -Security $security -Cli:$cli
    if ($rc -eq 10) {
        & (Join-Path $env:SystemRoot 'System32\shutdown.exe') /r /t 0
        return $LASTEXITCODE
    }
    $rc
}

$global:LASTEXITCODE = Invoke-AsanLauncher
