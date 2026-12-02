[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification='Local mocks isolate the development PC from native and system mutations.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='These local stand-ins record or simulate actions without changing the system.', Scope='Function', Target='^(Start-(AsanUiWorker|AsanConsole|AsanWinFormsHost|Sleep|Process)|Set-(NetIPInterface|NetIPAddress|DnsClientServerAddress|ItemProperty|AsanAdapterEnabled)|Remove-Net(IPAddress|Route)|New-(AsanGuiForm|NetIPAddress|NetRoute|Object|Nc6FixtureProcess))$')]
param([string]$EmbeddedBatPath = '')

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $EmbeddedBatPath) {
    $EmbeddedBatPath = Join-Path $root 'dist\Asan_PC_NetConfig.test-embedded.bat'
    & (Join-Path $PSScriptRoot 'build.ps1') -EmbedDb -AssetDbPath (Join-Path $root 'data\Asan_AssetDB.sample.csv') `
        -SiteConfigPath (Join-Path $root 'config\site.sample.json') -OutputPath $EmbeddedBatPath
}
$EmbeddedBatPath = [IO.Path]::GetFullPath($EmbeddedBatPath)
$script:passed = 0

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ($Actual -cne $Expected) { throw "$Name expected [$Expected], got [$Actual]." }
    $script:passed++
    Write-Host "[PASS] $Name"
}

foreach ($module in '00_config.ps1', '01_storage.ps1', '10_db_engine.ps1', '20_netclient6.ps1', '30_network_wifi.ps1', '40_ipv4_activation.ps1') {
    $source = [IO.File]::ReadAllText((Join-Path $root "src\$module"), [Text.Encoding]::UTF8)
    . ([scriptblock]::Create($source))
}
$script:FixedDnsPrimary = '192.0.2.53'
$script:FixedDnsSecond = '198.51.100.53'
$script:TargetWifiSSID = 'Example-WiFi'
$script:BackupServerIp = '203.0.113.80'
$script:SupportExt = '1000'

# Load function definitions without entering the interactive dashboard.
$tokens = $errors = $null
$source = [IO.File]::ReadAllText((Join-Path $root 'src\50_workflows.ps1'), [Text.Encoding]::UTF8)
$ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors) { throw ($errors -join "`n") }
foreach ($definition in $ast.EndBlock.Statements) {
    if ($definition -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($definition.Extent.Text))
    }
}

foreach ($model in 'S8', 'S9', 'D1', 'H1', 'H2', 'H7') {
    Assert-Equal (Test-AsanAssetName "C230000$model").Category 'RECYCLE' "Model $model recycles"
}
foreach ($model in 'S5', 'H4', 'H5', 'H6', 'H8', 'S4', 'H0', 'HS', 'HD') {
    Assert-Equal (Test-AsanAssetName "C230000$model").Category 'DISPOSAL' "Model $model is disposed"
}
Assert-Equal (Test-AsanAssetName 'C249800H3_').Category 'RECYCLE' 'C24 H3'
Assert-Equal (Test-AsanAssetName ' C249800H3__ ').Normalized 'C249800H3' 'Trailing underscores stripped'
Assert-Equal (Test-AsanAssetName 'C139801H3').Category 'DISPOSAL' 'C13 H3'
Assert-Equal (Test-AsanAssetName 'C149802H3').Category 'DISPOSAL' 'C14 H3'

$versionBytes = [IO.File]::ReadAllBytes((Join-Path $root 'VERSION'))
$version = [Text.Encoding]::ASCII.GetString($versionBytes)
Assert-Equal ($version -cmatch '\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\r?\n)?\z') $true 'VERSION is ASCII SemVer'
Assert-Equal $AppVersion ('v' + $version.Trim()) 'AppVersion matches VERSION'
$readme = [IO.File]::ReadAllText((Join-Path $root 'README.md'), [Text.Encoding]::UTF8)
Assert-Equal ($readme.Contains("**현재 버전 $AppVersion**")) $true 'README matches VERSION'
$launcherBytes = [IO.File]::ReadAllBytes((Join-Path $root 'src\launcher.bat'))
Assert-Equal @($launcherBytes | Where-Object { $_ -gt 127 }).Count 0 'Launcher is pure ASCII'
$launcher = [Text.Encoding]::ASCII.GetString($launcherBytes)
Assert-Equal ($launcher -notmatch '(?<!\r)\n|\r(?!\n)') $true 'Launcher uses CRLF'
Assert-Equal ($launcher -notmatch '[\^|]|(?im)^\s*rem\b.*(?:[&]|\.csv)') $true 'Launcher avoids forbidden metacharacters'
Assert-Equal ([regex]::Matches($launcher, '(?m)^set "ASAN_STARTUP_BANNER=\[Asan_PC_NetConfig @ASAN_VERSION@ Startup\]"\r?$').Count) 1 'Launcher uses a build-time version token'
foreach ($parts in @(@('##__BOOTSTRAP_', 'ENTRY__'), @('##__POWERSHELL_', 'PAYLOAD__'), @('##__EMBEDDED_', 'ASSET_DB__'))) {
    $splitMarker = "'" + $parts[0] + "'+'" + $parts[1] + "'"
    $markerSource = if ($parts[1] -eq 'ASSET_DB__') {
        [IO.File]::ReadAllText((Join-Path $root 'src\launcher_bootstrap.ps1'))
    } else { $launcher }
    Assert-Equal ($markerSource.Contains($splitMarker) -and -not $markerSource.Contains(($parts -join ''))) $true "Launcher splits $($parts[1]) marker"
}
function Read-LauncherProbeResult {
    param([Diagnostics.Process]$Process)
    $Process.StandardInput.Close()
    $stdout = $Process.StandardOutput.ReadToEndAsync()
    $stderr = $Process.StandardError.ReadToEndAsync()
    if (-not $Process.WaitForExit(30000)) { throw 'Launcher fixture timed out.' }
    $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()
}

function Test-AsanLauncherSession {
    param()
    $fixture = Join-Path $PSScriptRoot ('launcher-test-' + [guid]::NewGuid().ToString('N'))
    $fixture = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($fixture) -ine $PSScriptRoot) { throw 'Fixture must be within the workspace.' }
    $fixtureSrc = Join-Path $fixture 'src'
    $stage = Join-Path $fixture 'fallback\sessions'
    $unavailable = Join-Path $fixture 'blocked'
    $sourceDir = Join-Path $fixture '새 폴더 (바탕화면) & !'
    $batch = Join-Path $sourceDir 'Asan NetConfig (테스트) & !.bat'
    $active = Join-Path $stage ('run_' + [guid]::NewGuid().ToString('N'))
    $stale = Join-Path $stage ('run_' + [guid]::NewGuid().ToString('N'))
    $linked = Join-Path $stage ('run_' + [guid]::NewGuid().ToString('N'))
    $junction = Join-Path $linked 'junction'
    $lease = $process = $deferredLock = $null
    $utf8 = [Text.UTF8Encoding]::new($true)
    try {
        [void][IO.Directory]::CreateDirectory($fixtureSrc)
        [void][IO.Directory]::CreateDirectory($sourceDir)
        foreach ($source in Get-ChildItem -LiteralPath (Join-Path $root 'src') -File) {
            [IO.File]::Copy($source.FullName, (Join-Path $fixtureSrc $source.Name))
        }
        $fixtureVersion = '42.3.17-rc.1'
        [IO.File]::WriteAllText((Join-Path $fixture 'VERSION'), $fixtureVersion, [Text.Encoding]::ASCII)
        [IO.File]::WriteAllText($unavailable, 'not a directory')
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $aclText = "O:$($sid)D:P(A;OICI;FA;;;$sid)"
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetSecurityDescriptorSddlForm($aclText)
        [void][IO.Directory]::CreateDirectory($stage, $acl)
        [void][IO.Directory]::CreateDirectory($active)
        [void][IO.Directory]::CreateDirectory($stale)
        [void][IO.Directory]::CreateDirectory($linked)
        [void](New-Item -ItemType Junction -Path $junction -Target $sourceDir)
        [IO.File]::WriteAllText((Join-Path $stale 'payload.ps1'), 'stale session')
        $lease = [IO.File]::Open((Join-Path $active 'session.lock'), 'CreateNew', 'ReadWrite', 'None')

        # The fixture uses the actual batch header and staging functions. Replace only
        # privileged dispatch and the application entry point before building it.
        $bootstrapPath = Join-Path $fixtureSrc 'launcher_bootstrap.ps1'
        $bootstrap = [IO.File]::ReadAllText($bootstrapPath)
        $fixtureDispatch = @'
$security = [Security.AccessControl.DirectorySecurity]::new()
$security.SetSecurityDescriptorSddlForm($env:ASAN_TEST_ACL)
$roots = $env:ASAN_TEST_BLOCKED, $env:ASAN_TEST_STAGE
$global:LASTEXITCODE = Invoke-AsanSession -OriginalPath $env:ASAN_LAUNCH_SOURCE -Roots $roots -Security $security -Cli:($env:ASAN_LAUNCH_CLI -ceq '--cli')
'@
        $bootstrap = $bootstrap.Replace('$global:LASTEXITCODE = Invoke-AsanLauncher', ($fixtureDispatch -replace '\r?\n',[Environment]::NewLine))
        [IO.File]::WriteAllText($bootstrapPath, $bootstrap, $utf8)
        $entry = @'
if ($args.Count -ne 1 -or $args[0] -cne '--cli') { throw 'CLI argument was not forwarded.' }
if ($AppVersion -cne $env:ASAN_TEST_VERSION -or $env:ASAN_STARTUP_BANNER -cne "[Asan_PC_NetConfig $($env:ASAN_TEST_VERSION) Startup]") {
    throw 'The payload and launcher did not use the fixture VERSION.'
}
if ($OriginalSelfPath -cne $env:ASAN_TEST_SOURCE -or $OriginalLaunchDir -cne [IO.Path]::GetDirectoryName($env:ASAN_TEST_SOURCE)) {
    throw "Unexpected original file or folder: $OriginalSelfPath"
}
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'STA is required.' }
if ([IO.Path]::GetDirectoryName($StageDir) -cne $env:ASAN_TEST_STAGE -or -not [IO.File]::Exists($SelfBatPath) -or
    -not [IO.File]::Exists($PSCommandPath)) { throw 'Payload was not extracted into the local staging session.' }
if ([IO.Directory]::Exists($env:ASAN_TEST_STALE)) { throw 'Stale session was not removed before startup.' }
if (-not [IO.Directory]::Exists($env:ASAN_TEST_ACTIVE)) { throw 'Active session was removed.' }
$compiler = [CodeDom.Compiler.CompilerParameters]::new()
$compiler.CompilerOptions = '/langversion:5'
Add-Type -CompilerParameters $compiler -TypeDefinition 'public class AsanLoadedCleanupProbe {}'
$dll = [AsanLoadedCleanupProbe].Assembly.Location
if ([IO.Path]::GetDirectoryName($dll) -ine $StageDir -or -not [IO.File]::Exists($dll)) {
    throw "Expected the loaded assembly in the staging directory, got [$dll]."
}
try {
    [IO.File]::Open($dll, 'Open', 'ReadWrite', 'None').Dispose()
    throw 'The loaded assembly could be opened exclusively.'
} catch [IO.IOException], [UnauthorizedAccessException] {
    [Console]::WriteLine('ASAN_LOADED_DLL_LOCKED')
}
Set-Location -LiteralPath $StageDir
[IO.Directory]::SetCurrentDirectory($StageDir)
if ($env:ASAN_TEST_FAIL -eq '1') { throw 'Intentional fixture startup failure.' }
if ($env:ASAN_TEST_DEFER -eq '1') {
    [IO.File]::WriteAllText((Join-Path $StageDir 'held.tmp'), 'Fixture lock')
    [Console]::WriteLine('ASAN_DEFER ' + $StageDir)
    if ([Console]::ReadLine() -cne 'continue') { throw 'Deferred cleanup fixture was not released.' }
}
[Console]::WriteLine('ASAN_LAUNCH_PROBE_OK')
exit 0
'@
        [IO.File]::WriteAllText((Join-Path $fixtureSrc '70_entry.ps1'), $entry, $utf8)
        & (Join-Path $PSScriptRoot 'build.ps1') -ProjectRoot $fixture -OutputPath $batch
        [IO.File]::SetAttributes($batch, [IO.FileAttributes]::ReadOnly)

        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $psi.Arguments = '/d /c ""' + $batch + '" --cli"'
        $psi.WorkingDirectory = $fixture
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
        $psi.EnvironmentVariables['TEMP'] = $fixture
        $psi.EnvironmentVariables['TMP'] = $fixture
        $psi.EnvironmentVariables['ASAN_TEST_ACL'] = $aclText
        $psi.EnvironmentVariables['ASAN_TEST_BLOCKED'] = (Join-Path $unavailable 'sessions')
        $psi.EnvironmentVariables['ASAN_TEST_STAGE'] = $stage
        $psi.EnvironmentVariables['ASAN_TEST_SOURCE'] = $batch
        $psi.EnvironmentVariables['ASAN_TEST_STALE'] = $stale
        $psi.EnvironmentVariables['ASAN_TEST_ACTIVE'] = $active
        $psi.EnvironmentVariables['ASAN_TEST_FAIL'] = '0'
        $psi.EnvironmentVariables['ASAN_TEST_DEFER'] = '0'
        $psi.EnvironmentVariables['ASAN_TEST_VERSION'] = 'v' + $fixtureVersion
        $process = [Diagnostics.Process]::Start($psi)
        $output = Read-LauncherProbeResult $process
        if ($process.ExitCode -ne 0 -or $output -notmatch 'ASAN_LAUNCH_PROBE_OK') { throw "Launcher fixture failed: $output" }
        Assert-Equal $process.ExitCode 0 'Built batch starts on a Korean path with spaces, parentheses, ampersand and exclamation'
        Assert-Equal ($output -match 'Staging unavailable') $true 'Primary staging failure uses a safe local fallback'
        Assert-Equal ($output -match 'ASAN_LAUNCH_PROBE_OK') $true 'Payload extraction preserves CLI, STA and exact original paths'
        Assert-Equal ($output.Contains("[Asan_PC_NetConfig v$fixtureVersion Startup]")) $true 'Launcher and payload use the test manifest version'
        Assert-Equal ([IO.Directory]::Exists($stale)) $false 'Unlocked stale session is cleaned before launch'
        Assert-Equal ([IO.File]::Exists((Join-Path $active 'session.lock'))) $true 'Active session lease is preserved'
        Assert-Equal (([IO.File]::GetAttributes($junction) -band [IO.FileAttributes]::ReparsePoint) -ne 0) $true 'Stale session junction is never followed'
        Assert-Equal ($output -match 'ASAN_LOADED_DLL_LOCKED') $true 'PowerShell 5.1 holds its staged Add-Type DLL open'
        Assert-Equal @([IO.Directory]::EnumerateDirectories($stage)).Count 2 'Batch waits for the application exit and removes its loaded DLL and working directory'
        Assert-Equal ($output -match '\[ERROR\] Cleanup|Press Enter to close|Press any key') $false 'Successful cleanup has no error or exit prompt'
        Assert-Equal ([IO.File]::GetAttributes($batch)) ([IO.FileAttributes]::ReadOnly) 'Read-only batch source attributes are preserved'

        $process.Dispose()
        $process = $null
        $psi.EnvironmentVariables['ASAN_TEST_FAIL'] = '1'
        $process = [Diagnostics.Process]::Start($psi)
        $output = Read-LauncherProbeResult $process
        Assert-Equal $process.ExitCode 1 'Startup exception propagates a nonzero exit code'
        Assert-Equal ($output -match 'run staged PowerShell payload' -and $output -match 'Intentional fixture startup failure') $true 'Startup error identifies its phase and cause'
        Assert-Equal ($output -match 'Press Enter to close|Press any key') $false 'Startup failure exits without an input prompt'
        Assert-Equal @([IO.Directory]::EnumerateDirectories($stage)).Count 2 'Failed startup also removes its own session'

        $process.Dispose()
        $process = $null
        $psi.EnvironmentVariables['ASAN_TEST_FAIL'] = '0'
        $psi.EnvironmentVariables['ASAN_TEST_DEFER'] = '1'
        $process = [Diagnostics.Process]::Start($psi)
        $deferred = $null
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        while ($deadline.ElapsedMilliseconds -lt 30000) {
            $line = $process.StandardOutput.ReadLineAsync()
            if (-not $line.Wait([Math]::Max(0, 30000 - [int]$deadline.ElapsedMilliseconds)) -or $null -eq $line.Result) { break }
            if ($line.Result -match '^ASAN_DEFER (.+)$') { $deferred = $Matches[1]; break }
        }
        if (-not $deferred -or [IO.Path]::GetDirectoryName($deferred) -ine $stage -or
            [IO.Path]::GetFileName($deferred) -cnotmatch '^run_[0-9a-f]{32}$') { throw 'Deferred fixture did not provide a valid session path.' }
        $deferredLock = [IO.File]::Open((Join-Path $deferred 'held.tmp'), 'Open', 'Read', 'None')
        $process.StandardInput.WriteLine('continue')
        $output = Read-LauncherProbeResult $process
        Assert-Equal $process.ExitCode 0 'A temporarily locked cleanup file preserves the successful exit code'
        Assert-Equal ($output -match '\[ERROR\] Cleanup|Press Enter to close|Press any key') $false 'Deferred cleanup stays quiet'
        Assert-Equal ([IO.Directory]::Exists($deferred)) $true 'Locked cleanup file leaves a session for the next launch'
        $deferredLock.Dispose()
        $deferredLock = $null
        $process.Dispose()
        $process = $null
        $psi.EnvironmentVariables['ASAN_TEST_DEFER'] = '0'
        $process = [Diagnostics.Process]::Start($psi)
        $output = Read-LauncherProbeResult $process
        if ($process.ExitCode -ne 0) { throw "Deferred cleanup retry launch failed: $output" }
        Assert-Equal ([IO.Directory]::Exists($deferred)) $false 'Next launch cleans the deferred session after its file unlocks'
    } finally {
        if ($deferredLock) { $deferredLock.Dispose() }
        $probeFinished = -not $process -or $process.HasExited
        if ($process) { $process.Dispose() }
        if ($lease) { $lease.Dispose() }
        if (-not $probeFinished) { throw "Launcher fixture is still running. Retained safely: $fixture" }
        if ([IO.File]::Exists($batch)) { [IO.File]::SetAttributes($batch, [IO.FileAttributes]::Normal) }
        if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction) }
        if ([IO.Directory]::Exists($fixture)) { [IO.Directory]::Delete($fixture, $true) }
    }
}

Test-AsanLauncherSession

& {
    $fixtureRoot = Join-Path $PSScriptRoot ('wifi-fixture-' + [guid]::NewGuid().ToString('N'))
    $fieldFolder = Join-Path $fixtureRoot '드라이버(win10_x64)\WiFi(ASAN)_자동설정'
    $legacyFolder = Join-Path $fixtureRoot '드라이버(example)\a\b\WiFi'
    $installer = Join-Path $fieldFolder 'WiFi(ASAN)_자동설정.exe'
    $profileFile = Join-Path $fieldFolder 'Wi-Fi-ASAN.xml'
    $legacyExe = Join-Path $legacyFolder 'Example자동설정.exe'
    $fixtureCommands = [Collections.Generic.List[string]]::new()
    $mockExitCode = 5
    $oldProfileRoot = $env:USERPROFILE
    $oldLaunchDir = $script:OriginalLaunchDir
    function Test-Path {
        param($LiteralPath, $PathType)
        if (-not $LiteralPath.StartsWith($fixtureRoot, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType
    }
    function Get-ChildItem {
        [CmdletBinding()]
        param($LiteralPath, $Filter, [switch]$Directory, [switch]$File, [switch]$Recurse, [uint32]$Depth)
        if (-not $LiteralPath.StartsWith($fixtureRoot, [StringComparison]::OrdinalIgnoreCase)) { return }
        if ($Directory) { Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $LiteralPath -Directory; return }
        if (-not ($File -and $Recurse -and $Depth -eq 3)) { throw 'Unbounded installer traversal.' }
        Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $LiteralPath -Filter $Filter -File -Recurse -Depth $Depth
    }
    function Start-Process {
        [CmdletBinding()]
        param($FilePath, $WorkingDirectory, [switch]$Wait, [switch]$PassThru)
        if ($FilePath -ne $installer -or $WorkingDirectory -ne $fieldFolder -or -not ($Wait -and $PassThru)) {
            throw 'Unexpected Wi-Fi installer launch.'
        }
        $fixtureCommands.Add('EXE')
        $process = [pscustomobject]@{ ExitCode = $mockExitCode; Commands = $fixtureCommands }
        $process | Add-Member ScriptMethod Dispose { $this.Commands.Add('DISPOSE') }
        $process
    }
    function Invoke-NativeCommandCP949 {
        param($FilePath, $Arguments)
        if ($FilePath -ne 'netsh.exe' -or $Arguments -cne ('wlan add profile filename="{0}"' -f $profileFile)) {
            throw 'Unexpected WLAN profile registration.'
        }
        $fixtureCommands.Add('PROFILE')
        [pscustomobject]@{ ExitCode = 0 }
    }
    try {
        [void][IO.Directory]::CreateDirectory($fieldFolder)
        [void][IO.Directory]::CreateDirectory($legacyFolder)
        [IO.File]::WriteAllText($installer, '')
        [IO.File]::WriteAllText($profileFile, '')
        [IO.File]::WriteAllText($legacyExe, '')
        $env:USERPROFILE = $fixtureRoot
        $script:OriginalLaunchDir = $fixtureRoot
        Assert-Equal (Find-AsanWifiSetupExe) $installer 'Field Wi-Fi package takes priority over legacy installers'
        Invoke-AsanWifiSetup -Path $installer
        Assert-Equal ($fixtureCommands -join ',') 'EXE,DISPOSE,PROFILE' 'Failed installer uses its working directory and falls back to the sibling XML'
        $mockExitCode = 0
        $fixtureCommands.Clear()
        Invoke-AsanWifiSetup -Path $installer
        Assert-Equal ($fixtureCommands -join ',') 'EXE,DISPOSE' 'Successful installer skips the XML registration'
        [IO.File]::Delete($installer)
        Assert-Equal (Find-AsanWifiSetupExe) $legacyExe 'Legacy wildcard search finds an installer within three levels'
        [IO.File]::Delete($legacyExe)
        Assert-Equal (Find-AsanWifiSetupExe -AllowProfile) $profileFile 'Missing EXE leaves the field profile discoverable'
        $fixtureCommands.Clear()
        Invoke-AsanWifiSetup -Path $installer
        Assert-Equal ($fixtureCommands -join ',') 'PROFILE' 'Missing installer directly registers the sibling XML'
    } finally {
        $env:USERPROFILE = $oldProfileRoot
        $script:OriginalLaunchDir = $oldLaunchDir
        if ([IO.Directory]::Exists($fixtureRoot)) { [IO.Directory]::Delete($fixtureRoot, $true) }
    }
}

& {
    $script:entryCalls = [Collections.Generic.List[string]]::new()
    $stubs = {
        function Initialize-AsanWinFormsHost {
            $script:entryCalls.Add('GUI')
            if ($script:simulateGuiFailure -eq 'Startup') { throw 'Simulated startup failure.' }
        }
        function Start-AsanUiWorker {
            param($Definitions)
            if ('Start-AsanConsole' -notin $Definitions.Name) { throw 'GUI definitions missing from the payload AST.' }
            $script:entryCalls.Add('WORKER')
        }
        function New-AsanGuiForm {
            $script:AsanGui = @{ Worker = $null; RebootRequested = $false; WorkerDefinitions = $null }
            $form = [pscustomobject]@{ Shown = $null }
            $form | Add-Member -MemberType ScriptMethod -Name Add_Shown -Value { $this.Shown = $args[0] }
            $form | Add-Member -MemberType ScriptMethod -Name ShowDialog -Value {
                & $this.Shown
                if ($script:simulateGuiFailure -eq 'AfterShown') { throw 'Simulated failure after Shown.' }
            }
            $form
        }
        function Close-AsanGui { $script:AsanGui = $null }
        function Hide-AsanGuiConsole { $script:entryCalls.Add('HIDE') }
        function Show-AsanGuiConsole { $script:entryCalls.Add('SHOW') }
        function Show-AsanGuiFatalError { $script:entryCalls.Add('ERROR') }
        function Start-AsanConsole { $script:entryCalls.Add('CLI') }
    }
    $entryText = [IO.File]::ReadAllText((Join-Path $root 'src\70_entry.ps1'), [Text.Encoding]::UTF8)
    $entryTokens = $entryErrors = $null
    $entryAst = [Management.Automation.Language.Parser]::ParseInput($entryText, [ref]$entryTokens, [ref]$entryErrors)
    if ($entryErrors) { throw ($entryErrors -join [Environment]::NewLine) }
    $entryBody = $entryText.Substring($entryAst.EndBlock.Statements[0].Extent.StartOffset) -replace '(?m)^(\s*)exit ([01])\r?$', '$1return $2'
    $actions = [IO.File]::ReadAllText((Join-Path $root 'src\61_gui_actions.ps1'), [Text.Encoding]::UTF8)
    $actionsAst = [Management.Automation.Language.Parser]::ParseInput($actions, [ref]$entryTokens, [ref]$entryErrors)
    if ($entryErrors) { throw ($entryErrors -join [Environment]::NewLine) }
    $guiHost = $actionsAst.EndBlock.Statements | Where-Object Name -eq 'Start-AsanWinFormsHost'
    $entryPoint = [scriptblock]::Create(@($stubs.ToString(), $guiHost.Extent.Text, $entryBody) -join [Environment]::NewLine)
    $script:simulateGuiFailure = ''
    Assert-Equal (& $entryPoint) 0 'Normal GUI exit succeeds'
    Assert-Equal ($script:entryCalls -join ',') 'HIDE,GUI,WORKER' 'GUI hides the console and leaves it hidden after normal close'
    $script:entryCalls.Clear()
    Assert-Equal (& $entryPoint --cli) 0 'CLI exit succeeds'
    Assert-Equal ($script:entryCalls -join ',') 'CLI' 'CLI skips GUI initialization'
    $script:entryCalls.Clear()
    $script:simulateGuiFailure = 'Startup'
    Assert-Equal (& $entryPoint) 1 'GUI startup failure exits with an error'
    Assert-Equal ($script:entryCalls -join ',') 'HIDE,GUI,ERROR' 'GUI startup failure uses the fatal error dialog'
    $script:entryCalls.Clear()
    $script:simulateGuiFailure = 'AfterShown'
    Assert-Equal (& $entryPoint) 1 'GUI failure after Shown exits with an error'
    Assert-Equal ($script:entryCalls -join ',') 'HIDE,GUI,WORKER,ERROR' 'GUI failure after Shown uses the fatal error dialog'
    $bootstrap = [IO.File]::ReadAllText((Join-Path $root 'src\launcher_bootstrap.ps1'))
    $forms = [IO.File]::ReadAllText((Join-Path $root 'src\60_gui_winforms.ps1'))
    Assert-Equal ($bootstrap -match 'if \(-not \$cli\) \{ \$elevation\.WindowStyle = ''Hidden'' \}') $true 'UAC only hides the GUI supervisor'
    Assert-Equal ($forms -match 'GetConsoleWindow\(\)' -and $forms -match 'ShowWindow\(\$window, 0\)') $true 'GUI hides an inherited console using Win32'
    Assert-Equal (($forms + $actions + $entryText) -match 'SW_SHOW|ShowWindow\(\$window, (?!0\))') $false 'GUI never restores the console during cleanup'
}

Initialize-Nc6Win32Probe
Assert-Equal ([bool]('Nc6Win32Probe' -as [type])) $true 'NetClient6 probe compiles with C# 5.0'
Initialize-AsanStorageProbe
Assert-Equal ([AsanStorageBus].Assembly.Location) '' 'Storage probe does not lock a compiler DLL on disk'
$delay = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('Start-Sleep -Seconds 20'))
$nativeHost = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$native = Invoke-NativeCommandCP949 -FilePath $nativeHost -Arguments "-NoProfile -EncodedCommand $delay" -TimeoutMilliseconds 1500
Assert-Equal $native.ExitCode -1 'A hung child command returns a failure within its configured deadline'
Assert-Equal ($native.StdErr -match '1500 ms') $true 'Native timeout is reported in the result'
Assert-Equal (Invoke-NativeCommandCP949 -FilePath 'cmd.exe' -Arguments '/d /c exit 7').ExitCode 7 'Native command preserves a real exit code'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$compiler = New-Object System.CodeDom.Compiler.CompilerParameters
$compiler.CompilerOptions = '/langversion:5'
[void]$compiler.ReferencedAssemblies.Add('System.dll')
[void]$compiler.ReferencedAssemblies.Add('System.Windows.Forms.dll')
[void]$compiler.ReferencedAssemblies.Add('System.Drawing.dll')
Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class Nc6TestControls
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateWindowEx(int exStyle, string className, string text,
        int style, int x, int y, int width, int height, IntPtr parent, IntPtr id, IntPtr instance, IntPtr data);

    [DllImport("user32.dll")]
    public static extern bool DestroyWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    public static extern int SetWindowLong(IntPtr hwnd, int index, int value);

    public static IntPtr Create(string className, string text, IntPtr parent, int id)
    {
        int style = parent == IntPtr.Zero ? 0 : 0x40000000;
        return CreateWithStyle(className, text, parent, id, style);
    }

    public static IntPtr CreateWithStyle(string className, string text, IntPtr parent, int id, int style)
    {
        IntPtr hwnd = CreateWindowEx(0, className, text, style, 0, 0, 80, 22,
            parent, (IntPtr)id, IntPtr.Zero, IntPtr.Zero);
        if (hwnd == IntPtr.Zero) throw new InvalidOperationException("Unable to create Win32 test control");
        return hwnd;
    }
}

public sealed class Nc6CaptureForm : Form
{
    public List<string> Commands { get; private set; }
    public int ButtonClicks { get; private set; }

    public Nc6CaptureForm()
    {
        Commands = new List<string>();
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x0111)
        {
            long wp = m.WParam.ToInt64();
            int ctrlId = (int)(wp & 0xFFFF);
            int code = (int)((wp >> 16) & 0xFFFF);
            Commands.Add(ctrlId.ToString() + ":" + code.ToString());
            if (ctrlId == 1 && code == 0) ButtonClicks++;
        }
        base.WndProc(ref m);
    }
}

public sealed class Nc6TamperReadBackWindow : NativeWindow
{
    private readonly string forcedText;

    public Nc6TamperReadBackWindow(IntPtr handle, string forced)
    {
        forcedText = forced ?? String.Empty;
        AssignHandle(handle);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x000E)
        {
            m.Result = (IntPtr)forcedText.Length;
            return;
        }
        if (m.Msg == 0x000D)
        {
            int maxChars = Math.Max(0, m.WParam.ToInt32() - 1);
            string clipped = forcedText.Length > maxChars ? forcedText.Substring(0, maxChars) : forcedText;
            char[] chars = (clipped + "\0").ToCharArray();
            Marshal.Copy(chars, 0, m.LParam, chars.Length);
            m.Result = (IntPtr)clipped.Length;
            return;
        }
        base.WndProc(ref m);
    }
}
'@
$window = [Nc6TestControls]::Create('Static', '', [IntPtr]::Zero, 0)
try {
    $page = [Nc6TestControls]::Create('Static', '', $window, 5034)
    $ids = [int[]]@(1087, 1053, 1061, 1063, 1089)
    foreach ($id in $ids) {
        [void][Nc6TestControls]::Create('Static', "Ignored-$id", $page, $id)
        if ($id -ne 1089) { [void][Nc6TestControls]::Create('Edit', "Expected-$id", $page, $id) }
    }
    $found = [Nc6Win32Probe]::ReadControls($window, $ids, 2000)
    foreach ($id in $ids[0..3]) {
        Assert-Equal $found[$id] "Expected-$id" "Duplicate CtrlId $id reads Edit"
    }
    Assert-Equal ($found.ContainsKey(1089)) $false 'Static-only control is ignored'
} finally {
    [void][Nc6TestControls]::DestroyWindow($window)
}
& {
    function New-Nc6FixtureProcess {
        param([int]$Session, [IntPtr]$Handle)
        $testProcess = [pscustomobject]@{ SessionId = $Session; MainWindowHandle = $Handle; HasExited = $false }
        $testProcess | Add-Member -MemberType ScriptMethod -Name Refresh -Value {}
        $testProcess | Add-Member -MemberType ScriptMethod -Name Dispose -Value {}
        $testProcess
    }
    function Get-Process { param($Name, $ErrorAction) if ($Name -eq 'n6clientui' -and $ErrorAction -eq 'SilentlyContinue') { $fixtureProcesses } }
    $current = [Diagnostics.Process]::GetCurrentProcess()
    try { $session = $current.SessionId } finally { $current.Dispose() }
    $script:fixtureNc6Writes = 0
    function Start-Process { $script:fixtureNc6Writes++ }
    function Start-Sleep { $script:fixtureNc6Writes++ }
    $fixtureProcesses = @()
    Assert-Equal (Get-NetClient6Info).NetClientAssetId '' 'Missing NetClient6 process returns directly'
    $fixtureProcesses = @((New-Nc6FixtureProcess $session ([IntPtr]::Zero)))
    Assert-Equal (Get-NetClient6Info).NetClientAssetId '' 'NetClient6 process with no window returns directly'
    Assert-Equal $script:fixtureNc6Writes 0 'NetClient6 probe neither launches nor waits for a missing window'
    $windows = [Collections.Generic.List[IntPtr]]::new()
    try {
        foreach ($controls in @(@{1070='OTHER';1050='OTHER'}, @{1089='Old location'}, @{1070='C249800H3';1050='1234'})) {
            $window = [Nc6TestControls]::Create('Static', '', [IntPtr]::Zero, 0)
            $windows.Add($window)
            $page = [Nc6TestControls]::Create('Static', '', $window, 5034)
            foreach ($id in $controls.Keys) { [void][Nc6TestControls]::Create('Edit', $controls[$id], $page, $id) }
        }
        $fixtureProcesses = @(
            (New-Nc6FixtureProcess ($session + 1) $windows[0])
            (New-Nc6FixtureProcess $session $windows[1])
            (New-Nc6FixtureProcess $session $windows[2])
        )
        $nc = Get-NetClient6Info
        Assert-Equal $nc.NetClientAssetId 'C249800H3' 'NetClient6 uses the current Windows session'
        Assert-Equal $nc.NetClientDetailLoc '' 'NetClient6 does not merge data from different windows'
    } finally {
        foreach ($window in $windows) { [void][Nc6TestControls]::DestroyWindow($window) }
    }
}

# Regression: Nc6Win32Probe.WriteControls safety guards (writable Edit + Read-Back + WM_COMMAND vs ES_READONLY / Disabled / non-Edit / ReadBackMismatch).
& {
    $hostForm = [Nc6CaptureForm]::new()
    $tamperHook = $null
    try {
        $hostForm.ShowInTaskbar = $false
        $hostForm.Opacity = 0
        $hostForm.Show()
        $wsVisibleChild = 0x50000000
        $esReadOnly = 0x0800
        $wsDisabled = 0x08000000

        [void][Nc6TestControls]::CreateWithStyle('Edit', 'OLD-ID', $hostForm.Handle, 1070, $wsVisibleChild)
        [void][Nc6TestControls]::CreateWithStyle('Edit', 'OLD-EMP', $hostForm.Handle, 1050, $wsVisibleChild)
        [void][Nc6TestControls]::CreateWithStyle('Edit', 'OLD-LOC', $hostForm.Handle, 1089, $wsVisibleChild)
        [void][Nc6TestControls]::CreateWithStyle('Edit', 'LOCKED-DEPT', $hostForm.Handle, 1085, ($wsVisibleChild -bor $esReadOnly))
        [void][Nc6TestControls]::CreateWithStyle('Edit', 'DISABLED-DEPT', $hostForm.Handle, 1053, ($wsVisibleChild -bor $wsDisabled))
        $tamperEdit = [Nc6TestControls]::CreateWithStyle('Edit', 'ORIG', $hostForm.Handle, 1087, $wsVisibleChild)
        $tamperHook = [Nc6TamperReadBackWindow]::new($tamperEdit, 'TAMPERED')
        [void][Nc6TestControls]::CreateWithStyle('Button', '저장', $hostForm.Handle, 1, $wsVisibleChild)
        $wfBox = [Windows.Forms.TextBox]::new()
        $wfBox.Text = 'WF-BOX'
        $hostForm.Controls.Add($wfBox)
        [void][Nc6TestControls]::SetWindowLong($wfBox.Handle, -12, 1051)

        $writeInput = @{
            1070 = 'C269803D8'
            1050 = '90000001'
            1089 = '본관 3층 예시실'
            1085 = '변경시도부서'
            1053 = '비활성부서'
            1087 = '예시본관'
            1051 = '홍길동예시'
            1063 = 'EQ-0001'
            1    = '절대클릭금지'
        }
        $writeRes = [Nc6Win32Probe]::WriteControls($hostForm.Handle, $writeInput, 3000)

        Assert-Equal $writeRes.AutoFilled.Count 3 'WriteControls marks only verified writable Edit controls as AutoFilled'
        Assert-Equal $writeRes.AutoFilled[1070] 'C269803D8' 'Asset ID 1070 auto-filled and verified by Read-Back'
        Assert-Equal $writeRes.AutoFilled[1050] '90000001' 'Employee ID 1050 auto-filled and verified by Read-Back'
        Assert-Equal $writeRes.AutoFilled[1089] '본관 3층 예시실' 'Detail location 1089 auto-filled and verified by Read-Back'
        Assert-Equal ($hostForm.Commands -contains '1070:1024' -and $hostForm.Commands -contains '1070:768') $true 'Parent form receives EN_UPDATE and EN_CHANGE for 1070'
        Assert-Equal $hostForm.ButtonClicks 0 'WriteControls never clicks buttons'

        Assert-Equal $writeRes.ManualRequired.ContainsKey(1085) $true 'ES_READONLY Edit control is rejected into ManualRequired'
        Assert-Equal $writeRes.Reasons[1085] 'ReadOnly' 'ES_READONLY reason recorded'
        Assert-Equal $writeRes.ManualRequired.ContainsKey(1053) $true 'Disabled Edit control is rejected into ManualRequired'
        Assert-Equal $writeRes.Reasons[1053] 'Disabled' 'Disabled reason recorded'
        Assert-Equal $writeRes.ManualRequired.ContainsKey(1087) $true 'Read-Back mismatch is rejected into ManualRequired'
        Assert-Equal $writeRes.Reasons[1087] 'ReadBackMismatch' 'ReadBackMismatch reason recorded'
        Assert-Equal $writeRes.ManualRequired.ContainsKey(1051) $true 'Non-native Edit class is ignored into ManualRequired'
        Assert-Equal $writeRes.ManualRequired.ContainsKey(1063) $true 'Missing CtrlId is classified as ManualRequired'
        Assert-Equal $wfBox.Text 'WF-BOX' 'Non-native WinForms TextBox content remains untouched'

        $verifyRead = [Nc6Win32Probe]::ReadControls($hostForm.Handle, [int[]]@(1070, 1085, 1053), 2000)
        Assert-Equal $verifyRead[1070] 'C269803D8' 'ReadControls confirms persisted 1070 text'
        Assert-Equal $verifyRead[1085] 'LOCKED-DEPT' 'ES_READONLY Edit preserves original value'
        Assert-Equal $verifyRead[1053] 'DISABLED-DEPT' 'Disabled Edit preserves original value'
    } finally {
        if ($tamperHook) { $tamperHook.ReleaseHandle() }
        $hostForm.Close()
        $hostForm.Dispose()
    }
}

# Regression: Find-AsanNetClientInstaller priority order, newest LastWriteTime selection, depth-2 limit, and autofill workflow.
& {
    $ncFixture = Join-Path $PSScriptRoot ('nc6-installer-' + [guid]::NewGuid().ToString('N'))
    $adminWin10 = Join-Path $ncFixture 'Users\admin\드라이버(win10_x64)'
    $profileRootMock = Join-Path $ncFixture 'Users\operator'
    $profileWin10 = Join-Path $profileRootMock '드라이버(win10_x64)'
    $singularAdminWin10 = Join-Path $ncFixture 'User\admin\드라이버(win10_x64)'
    $adminWin11 = Join-Path $ncFixture 'Users\admin\드라이버(win11_x64)'
    $localDriverDepth2 = Join-Path $ncFixture '드라이버(local)\sub1\sub2'
    $tooDeepDir = Join-Path $ncFixture '드라이버(local)\sub1\sub2\sub3'
    $oldUserProfile = $env:USERPROFILE
    $oldLaunchDir = $script:OriginalLaunchDir

    $olderExe = Join-Path $adminWin10 'n6iclient_old.exe'
    $newerExe = Join-Path $adminWin10 'pkg\n6iclient_latest.exe'
    $profileExe = Join-Path $profileWin10 'n6iclient_profile.exe'
    $singularExe = Join-Path $singularAdminWin10 'n6iclient_singular.exe'
    $depth2Exe = Join-Path $localDriverDepth2 'n6iclient_depth2.exe'
    $tooDeepExe = Join-Path $tooDeepDir 'n6iclient_toodeep.exe'

    $pathMap = @{
        'C:\Users\admin'                   = (Join-Path $ncFixture 'Users\admin')
        'C:\Users\admin\드라이버(win10_x64)' = $adminWin10
        'C:\User\admin'                    = (Join-Path $ncFixture 'User\admin')
        'C:\User\admin\드라이버(win10_x64)'  = $singularAdminWin10
        'C:\Users\admin\드라이버(win11_x64)' = $adminWin11
        'C:\드라이버(win10_x64)'             = (Join-Path $ncFixture 'RootWin10')
        'C:\User\admin\드라이버(win11_x64)'  = (Join-Path $ncFixture 'User\admin\드라이버(win11_x64)')
        'C:\드라이버(win11_x64)'             = (Join-Path $ncFixture 'RootWin11')
        'C:\'                              = $ncFixture
    }
    function Resolve-NcFixturePath {
        param([string]$InputPath)
        if ($pathMap.ContainsKey($InputPath)) { return $pathMap[$InputPath] }
        return $InputPath
    }
    function Test-Path {
        param($LiteralPath, $PathType)
        $mapped = Resolve-NcFixturePath $LiteralPath
        if (-not $mapped -or -not $mapped.StartsWith($ncFixture, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        Microsoft.PowerShell.Management\Test-Path -LiteralPath $mapped -PathType $PathType
    }
    function Get-ChildItem {
        [CmdletBinding()]
        param($LiteralPath, $Filter, [switch]$Directory, [switch]$File, [switch]$Recurse, [uint32]$Depth)
        $mapped = Resolve-NcFixturePath $LiteralPath
        if (-not $mapped -or -not $mapped.StartsWith($ncFixture, [StringComparison]::OrdinalIgnoreCase)) { return }
        if ($Directory) {
            Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $mapped -Directory -ErrorAction SilentlyContinue
            return
        }
        if (-not ($File -and $Recurse -and $Depth -eq 2)) {
            throw "Expected bounded Depth 2 search for NetClient6 installer, got Depth=$Depth."
        }
        Microsoft.PowerShell.Management\Get-ChildItem -LiteralPath $mapped -Filter $Filter -File -Recurse -Depth $Depth -ErrorAction SilentlyContinue
    }

    try {
        foreach ($dir in @((Split-Path -Parent $newerExe), $profileWin10, $singularAdminWin10, $adminWin11, $localDriverDepth2, $tooDeepDir)) {
            [void][IO.Directory]::CreateDirectory($dir)
        }
        foreach ($exe in @($olderExe, $newerExe, $profileExe, $singularExe, $depth2Exe, $tooDeepExe)) {
            [IO.File]::WriteAllText($exe, 'mock-installer')
        }
        [IO.File]::SetLastWriteTimeUtc($olderExe, [datetime]::UtcNow.AddHours(-5))
        [IO.File]::SetLastWriteTimeUtc($newerExe, [datetime]::UtcNow.AddMinutes(-1))

        $env:USERPROFILE = $profileRootMock
        $script:OriginalLaunchDir = $ncFixture

        Assert-Equal (Find-AsanNetClientInstaller) $newerExe '1st priority folder selects newest n6iclient_*.exe'
        [IO.File]::Delete($newerExe)
        Assert-Equal (Find-AsanNetClientInstaller) $olderExe '1st priority folder falls back to remaining installer'
        [IO.File]::Delete($olderExe)
        Assert-Equal (Find-AsanNetClientInstaller) $profileExe '2nd priority %USERPROFILE%\드라이버(win10_x64) is searched next'
        [IO.File]::Delete($profileExe)
        Assert-Equal (Find-AsanNetClientInstaller) $singularExe '3rd priority singular C:\User\admin\드라이버(win10_x64) fallback works'
        [IO.File]::Delete($singularExe)
        Assert-Equal (Find-AsanNetClientInstaller) $depth2Exe '4th priority local driver folder finds installer within depth 2'
        [IO.File]::Delete($depth2Exe)
        Assert-Equal (Find-AsanNetClientInstaller) $null 'Installer deeper than depth 2 is ignored'

        # Workflow test: adaptive polling + WriteControls + cancellation without launching real processes.
        [IO.File]::WriteAllText($singularExe, 'mock-installer')
        $wfForm = [Nc6CaptureForm]::new()
        try {
            $wfForm.ShowInTaskbar = $false
            $wfForm.Opacity = 0
            $wfForm.Show()
            [void][Nc6TestControls]::CreateWithStyle('Edit', '', $wfForm.Handle, 1070, 0x50000000)
            [void][Nc6TestControls]::CreateWithStyle('Edit', 'FIXED', $wfForm.Handle, 1085, 0x50000800)

            $launchedPaths = [Collections.Generic.List[string]]::new()
            function Start-Process {
                param($FilePath, $WorkingDirectory, [switch]$PassThru)
                $launchedPaths.Add("$FilePath|$WorkingDirectory|$PassThru")
                $p = [pscustomobject]@{ HasExited = $true }
                $p | Add-Member ScriptMethod Dispose {}
                $p
            }
            function Start-Sleep { param([int]$Milliseconds) $null = $Milliseconds }
            function Get-AsanNetClientWindow {
                $script:ncPollCount++
                if ($script:ncPollCount -lt 2) {
                    return [pscustomobject]@{ IsRunning = $false; WindowHandle = [IntPtr]::Zero; ControlCount = 0; InstalledExe = '' }
                }
                [pscustomobject]@{ IsRunning = $true; WindowHandle = $wfForm.Handle; ControlCount = 2; InstalledExe = '' }
            }
            $script:ncPollCount = 0
            $wfRes = Invoke-AsanNetClientInstallAndAutofill -InstallerPath $singularExe -FieldValues @{ 1070 = 'c269803d8_'; 1085 = '예시부서' } -TimeoutSeconds 5 6>$null
            Assert-Equal $wfRes.Status 'Completed' 'Installer workflow polls until NetClient6 window appears and completes'
            Assert-Equal $wfRes.AutoFilled[1070] 'C269803D8' 'Workflow normalizes trailing underscore on 1070 and writes value'
            Assert-Equal $wfRes.ManualRequired[1085] '예시부서' 'Workflow classifies read-only 1085 as ManualRequired'
            Assert-Equal $launchedPaths.Count 1 'Workflow launches the discovered installer once'

            $cancelToken = @{ Cancelled = $true }
            $cancelRes = Invoke-AsanNetClientInstallAndAutofill -SkipInstall -FieldValues @{ 1070 = 'C269803D8' } -CancelState $cancelToken 6>$null
            Assert-Equal $cancelRes.Status 'Cancelled' 'User cancellation exits polling immediately'
            Assert-Equal $cancelRes.ManualRequired[1070] 'C269803D8' 'Cancelled workflow preserves fields in ManualRequired'
        } finally {
            $wfForm.Close()
            $wfForm.Dispose()
        }
    } finally {
        $env:USERPROFILE = $oldUserProfile
        $script:OriginalLaunchDir = $oldLaunchDir
        if ([IO.Directory]::Exists($ncFixture)) { [IO.Directory]::Delete($ncFixture, $true) }
    }
}
& {
    function Invoke-NativeCommandCP949 {
        param($FilePath, $Arguments)
        if ($FilePath -ne 'netsh.exe' -or $Arguments -ne 'wlan show interfaces') { throw 'Unexpected WLAN fixture call' }
        [pscustomobject]@{ ExitCode = 0; Lines = $wlanLines }
    }
    $guid = '22222222-2222-2222-2222-222222222222'
    $nic = [pscustomobject]@{ InterfaceGuid = $guid; Name = '무선 2'; Status = 'Up' }
    $wlanLines = @('Name: Wi-Fi', 'State: connected', 'SSID: Example-WiFi', '이름: 무선 2', "GUID: {$guid}", '상태: 연결 끊김')
    Assert-Equal (Get-WifiConnectionInfo $nic).Connected $false 'A second adapter never inherits a target Wi-Fi connection'
    $wlanLines = @('이름: 무선 2', "GUID: {$guid}", '상태: 연결됨', 'SSID: Example-WiFi', 'AP BSSID: aa:bb:cc:dd:ee:ff')
    $wifi = Get-WifiConnectionInfo $nic
    Assert-Equal $wifi.Connected $true 'Korean WLAN output accepts braced GUIDs'
    Assert-Equal $wifi.BSSID 'aa:bb:cc:dd:ee:ff' 'WLAN output recognizes AP BSSID'
}
Assert-Equal (Get-PreferredOldAssetName 'DESKTOP-TEST' 'C249800H3_') 'C249800H3' 'NetClient6 supplies a nonstandard computer name'
Assert-Equal (Get-PreferredOldAssetName 'C149811HD' 'C249800H3') 'C149811HD' 'Standard computer name takes precedence'
Assert-Equal (Import-EmbeddedAssetDB $EmbeddedBatPath) $true 'Embedded database loaded in memory'

& {
    $header = 'OldID,NewID,ReissuedFlag,WorkType,Shift,Dept,Location,DB_IP'
    $rows = @'
C249800H3_,c269803d8_,,교체,주간,외래,본관,192.0.2.42
C149811HD,C269808D8,y,교체,야간,"외래, 진료","야간 위치, ""2층""
동쪽",192.0.2.42
C249800H3,,Y,,,다른부서,다른위치,198.51.100.1
C259812H2,#REF!,y,업그레이드,주간,#N/A,#REFerral,192.0.2.999
___,,,,,,,
'@
    $parse = {
        param([string]$CsvHeader)
        $encoding = [Text.Encoding]::UTF8
        $stream = [IO.MemoryStream]::new($encoding.GetBytes("$CsvHeader`r`n$rows"))
        try { Read-AssetCsvStream -Stream $stream -Encoding $encoding } finally { $stream.Dispose() }
    }
    $fast = & $parse $header
    $reference = & $parse "$header,Ignored"
    Assert-Equal $fast.Count 3 'Canonical CSV skips blank asset IDs and merges duplicates'
    foreach ($id in $reference.Keys) {
        Assert-Equal ($fast[$id] | ConvertTo-Json -Compress) ($reference[$id] | ConvertTo-Json -Compress) "Canonical and general CSV processing agree for $id"
    }
    Assert-Equal $fast['C149811HD'].Location ('야간 위치, "2층"{0}동쪽' -f [Environment]::NewLine) 'Quoted newlines, commas, and doubled quotes survive the canonical path'
    Assert-Equal $fast['C259812H2'].Dept '' 'Canonical CSV clears formula error cells'
    Assert-Equal $fast['C259812H2'].Location '#REFerral' 'Canonical CSV keeps ordinary text starting with #'
}
Assert-Equal $script:AssetByOldId.Count 3 'Embedded record count'
Assert-Equal @($script:AssetByOldId.Values | Where-Object NewID).Count 2 'Embedded replacement count'
$duplicates = @($script:AssetByIp.GetEnumerator() | Where-Object { $_.Value.Count -gt 1 })
Assert-Equal $duplicates.Count 1 'Duplicate IP count'
$duplicate = $duplicates[0]
$match = Find-AssetRecord -IpAddress $duplicate.Key
Assert-Equal $match.Found $false 'Duplicate IP requires selection'
Assert-Equal $match.Candidates.Count $duplicate.Value.Count 'All candidates returned'
$single = @($script:AssetByIp.GetEnumerator() | Where-Object { $_.Value.Count -eq 1 })[0]
Assert-Equal ((Find-AssetRecord -IpAddress $single.Key).Record.OldID -eq $single.Value[0].OldID) $true 'Unique IP matched automatically'
Assert-Equal ((Find-AssetRecord -OldId ($duplicate.Value[0].OldID + '_') -IpAddress $duplicate.Key).Record.OldID -eq $duplicate.Value[0].OldID) $true 'Normalized ID takes priority over duplicate IP'

# Restrict search paths to isolated fixtures so machine CSVs do not affect precedence tests.
& {
    $fixture = Join-Path $PSScriptRoot ('test-db-' + [guid]::NewGuid().ToString('N'))
    $override = Join-Path $fixture 'Asan_AssetDB.csv'
    $raw = Join-Path $fixture 'sample-작업대상목록.csv'
    $savedStageDir, $savedLaunchDir, $savedSelf = $script:StageDir, $script:OriginalLaunchDir, $script:SelfBatPath
    $script:StageDir = $fixture
    $script:OriginalLaunchDir = ''
    $script:SelfBatPath = $EmbeddedBatPath

    function Test-Path {
        param([string]$LiteralPath, [string]$PathType = 'Any')
        return ($LiteralPath.StartsWith($fixture, [StringComparison]::OrdinalIgnoreCase) -and
            (Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath -PathType $PathType))
    }
    [void][IO.Directory]::CreateDirectory($fixture)
    try {
        [IO.File]::WriteAllText($raw, "관리번호,IP`r`nC139801H3,192.0.2.5", [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($override, "OldID,NewID,Dept,Location,DB_IP`r`nC249800H3,,A,1,192.0.2.4`r`nC149811HD,C269803D8,B,2,192.0.2.4`r`nC249800H3_,C269804D1,,,192.0.2.9", [Text.Encoding]::UTF8)
        Import-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'EXTERNAL_CSV' 'External override has priority'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.4').Candidates.Count 2 'Repeated asset IDs do not create phantom IP candidates'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.9').Found $false 'Old ID and IP indexes agree after merging a repeated asset'
        Assert-Equal (Find-AssetRecord -OldId 'C249800H3').Record.NewID 'C269804D1' 'Repeated asset fills missing replacement ID'
        & {
            function Read-Host { '1' }
            $selected = Select-AssetDbMatch -IpAddress '192.0.2.4'
            Assert-Equal $selected.Record.OldID 'C149811HD' 'Explicit duplicate candidate selected'
        }
        [IO.File]::Delete($override)
        Import-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'EMBEDDED_DB' 'Embedded database precedes raw fallback'
        $script:SelfBatPath = ''
        Import-AsanAssetDB
        Assert-Equal $script:DbSourceKind 'RAW_CSV' 'Raw CSV fallback loaded'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.5').Record.OldID 'C139801H3' 'Raw IP indexed'
    } finally {
        $script:StageDir, $script:OriginalLaunchDir, $script:SelfBatPath = $savedStageDir, $savedLaunchDir, $savedSelf
        [IO.File]::Delete($override)
        [IO.File]::Delete($raw)
        [IO.Directory]::Delete($fixture)
    }
}

& {
    function Test-FixedAssetDbPath { param($Path) [IO.Path]::GetDirectoryName($Path) -eq $PSScriptRoot }
    $pc = [pscustomobject]@{ ComputerName = 'ASAN-' + [guid]::NewGuid().ToString('N'); IPAddress = '192.0.2.12' }
    $nc = [pscustomobject]@{
        NetClientDept = '사용부서'; NetClientUserDept = '부서명'; NetClientIP = '192.0.2.20'
        NetClientSubnet = '255.255.255.0'; NetClientGateway = '192.0.2.1'; NetClientDns = '192.0.2.53'
    }
    $wired = [pscustomobject]@{ ifIndex = 1; Name = 'Ethernet'; InterfaceDescription = 'Fixture LAN'; Status = 'Up'; HardwareInterface = $true }
    $wifi = [pscustomobject]@{ ifIndex = 2; Name = 'Wi-Fi 2'; InterfaceDescription = 'Fixture Wireless'; Status = 'Disconnected'; MacAddress = '02-00-00-00-00-02'; HardwareInterface = $true }
    $otherWifi = [pscustomobject]@{ ifIndex = 3; Name = 'Wi-Fi'; InterfaceDescription = 'Alternate Wireless'; Status = 'Up'; HardwareInterface = $true }
    $bt = [pscustomobject]@{ ifIndex = 4; Name = 'Bluetooth LAN'; HardwareInterface = $true }
    $virtual = [pscustomobject]@{ ifIndex = 5; Name = 'vEthernet'; Virtual = $true }
    $vpn = [pscustomobject]@{ ifIndex = 6; Name = 'Fixture VPN' }
    function Get-NetAdapter { $wired; $wifi; $otherWifi; $bt; $virtual; $vpn }
    $inventory = Get-AsanAdapterInventory
    $pc | Add-Member -NotePropertyMembers @{
        ConnectionType = 'WIFI'; AdapterIndex = 2; AdapterModel = $wifi.InterfaceDescription
        MacAddress = $wifi.MacAddress; LinkStatus = $wifi.Status; AdapterName = $wifi.Name
    }
    $path = $null
    try {
        $path = Save-AsanNetworkBackup -cur $pc -nc6 $nc -SaveDir $PSScriptRoot -Inventory $inventory
        $saved = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Equal $saved.OldAdapterModel 'Fixture Wireless' 'Backup records the selected hardware model'
        Assert-Equal $saved.OldAdapterMac $wifi.MacAddress 'Backup records the selected MAC'
        Assert-Equal $saved.OldAdapterStatus 'Disconnected' 'Backup records the selected status'
        Assert-Equal $saved.Adapters.Count 3 'Backup includes the physical wired and wireless adapters'
        Assert-Equal @($saved.Adapters | Where-Object IsPrimary).Name 'Wi-Fi 2' 'Only the selected Wi-Fi adapter is primary'
        Assert-Equal $saved.ExcludedAdapters.Bluetooth.Count 1 'Backup counts excluded Bluetooth'
        Assert-Equal $saved.ExcludedAdapters.Bluetooth.Names[0] 'Bluetooth LAN' 'Backup labels excluded Bluetooth'
        Assert-Equal $saved.ExcludedAdapters.Virtual.Count 1 'Backup counts excluded virtual adapters'
        Assert-Equal $saved.ExcludedAdapters.VPN.Count 1 'Backup counts excluded VPN'
        Assert-Equal (Get-AsanBackupAdapterRecommendation $inventory.Devices $saved.ConnectionType $saved.OldAdapterModel).Name 'Wi-Fi 2' 'Restore prefers an exact same-type model over another linked Wi-Fi adapter'
        $legacy = '{"ConnectionType":"WIFI","OldAdapter":"Wi-Fi"}' | ConvertFrom-Json
        Assert-Equal (Get-AsanBackupAdapterRecommendation $inventory.Devices $legacy.ConnectionType $legacy.OldAdapterModel).Name 'Wi-Fi' 'Legacy backup recommends the active adapter of its type'
        foreach ($name in $nc.PSObject.Properties.Name) {
            Assert-Equal $saved.$name $nc.$name "Backup JSON round-trips $name"
        }
        $held = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            $nc.NetClientDept = '새 부서'
            $failed = $false
            try { [void](Save-AsanNetworkBackup -cur $pc -nc6 $nc -SaveDir $PSScriptRoot) }
            catch [IO.IOException] { $failed = $true }
            Assert-Equal $failed $true 'A locked backup rejects replacement'
            $saved = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            Assert-Equal $saved.NetClientDept '사용부서' 'A failed replacement preserves the original backup'
        } finally { $held.Dispose() }
        Assert-Equal (Save-AsanNetworkBackup -cur $pc -nc6 $nc -SaveDir $PSScriptRoot) $path 'Backup replacement succeeds once unlocked'
    } finally {
        if ($path) { [IO.File]::Delete($path) }
    }
}

& {
    function Get-AsanStorageBus { param($Root) if ($Root -eq [IO.Path]::GetPathRoot($PSScriptRoot)) { 7 } }
    Assert-Equal (Test-FixedAssetDbPath -Path $PSScriptRoot) $false 'USB storage bus is rejected even when DriveType is Fixed'
}

& {
    function Get-AsanBackupJsonFile { $backups }
    function Read-Host { $choices.Dequeue() }
    $choices = [Collections.Generic.Queue[string]]::new()
    $paths = foreach ($i in 1, 2) { Join-Path $PSScriptRoot ("test-backup-$i-" + [guid]::NewGuid().ToString('N') + '.json') }
    try {
        [IO.File]::WriteAllText($paths[0], '{"ComputerName":"ASAN-TEST","IPAddress":"192.0.2.30"}')
        [IO.File]::WriteAllText($paths[1], '{"ComputerName":"ASAN-TEST",')
        $backups = @(Get-Item -LiteralPath $paths)
        foreach ($choice in '99999999999999999999', '3', '2') { $choices.Enqueue($choice) }
        Assert-Equal (Select-BackupJsonFile).FullName $paths[1] 'Invalid restore selections retry without loading the first backup'
        $choices.Enqueue('2')
        $choices.Enqueue('')
        $restoreWarning = Invoke-NetConfigRestore 3>&1
        Assert-Equal ($restoreWarning.Message -match '백업을 읽을 수 없습니다') $true 'A malformed backup returns to the CLI menu'
        Assert-Equal $choices.Count 0 'Invalid JSON stops before any restore inputs or device actions'
    } finally {
        foreach ($path in $paths) { [IO.File]::Delete($path) }
    }
}

# Exercise mismatched XLSX headers and the field-update CSV round trip.
& {
    Add-Type -AssemblyName System.IO.Compression
    $base = Join-Path $PSScriptRoot ('test-batch-' + [guid]::NewGuid().ToString('N'))
    $xlsx = "$base.xlsx"
    $bat = "$base.bat"
    $savedOriginalSelf, $savedSelf = $script:OriginalSelfPath, $script:SelfBatPath
    $backup = $null
    $desktopBat = "$base-desktop.bat"
    $csvPath = "$base-야간.csv"
    $office = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
    $main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
    $package = 'http://schemas.openxmlformats.org/package/2006/relationships'
    $contentTypes = 'http://schemas.openxmlformats.org/package/2006/content-types'
    $sheetType = 'application/vnd.openxmlformats-officedocument.spreadsheetml'
    $inline = '<c r="{0}" t="inlineStr"><is><t>{1}</t></is></c>'
    $day = @(
        '<row r="1"><c r="A1" t="s"><v>0</v></c>' + ($inline -f 'B1', '신규 관리번호') +
            ($inline -f 'C1', '사용부서&#10; (소)') + ($inline -f 'D1', '설치장소') + ($inline -f 'E1', 'IP') +
            ($inline -f 'AN1', '신규  관리번호') + '</row>'
        '<row r="3">' + ($inline -f 'A3', 'C249800H3_') + ($inline -f 'B3', '26.07.22') +
            ($inline -f 'C3', '주간 부서') + ($inline -f 'AN3', 'C269803D8__') + '</row>'
        '<row r="4">' + ($inline -f 'A4', 'C149802H3') + ($inline -f 'B4', '#N / A') +
            '<c r="D4" t="e"><v>#REF!</v></c>' + ($inline -f 'E4', '확인불가') +
            ($inline -f 'F4', 'C269808D8') + '</row>'
    ) -join ''
    $night = @(
        '<row r="1">' + ($inline -f 'A1', '작업대상목록') + '</row>'
        '<row r="2">' + ($inline -f 'A2', '관리번호') + ($inline -f 'B2', '신규 관리번호') +
            ($inline -f 'C2', '설치장소') + ($inline -f 'D2', 'IP') + ($inline -f 'E2', '운영체제') +
            ($inline -f 'F2', '신규&#13;&#10;관리번호') + ($inline -f 'G2', '신규 관리번호') + '</row>'
        '<row r="3">' + ($inline -f 'A3', 'C249800H3') + ($inline -f 'C3', '야간 위치, &quot;2층&quot;&#10;동쪽') +
            ($inline -f 'D3', '  192.0.2.5  ') + '</row>'
        '<row r="4">' + ($inline -f 'A4', 'C139812HD') + '<c r="B4"><v>46253</v></c>' +
            ($inline -f 'D4', '192.0.2.5') + ($inline -f 'F4', 'C269806D8_') +
            ($inline -f 'G4', 'C269809D8') + ($inline -f 'H4', 'C269810D8') + '</row>'
    ) -join ''
    try {
        $file = [IO.File]::Open($xlsx, [IO.FileMode]::CreateNew)
        try {
            $zip = [IO.Compression.ZipArchive]::new($file, [IO.Compression.ZipArchiveMode]::Create, $true)
            try {
                $entries = @{
                    '[Content_Types].xml' = "<Types xmlns='$contentTypes'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Default Extension='xml' ContentType='application/xml'/><Override PartName='/xl/workbook.xml' ContentType='$sheetType.sheet.main+xml'/><Override PartName='/xl/worksheets/day.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/worksheets/night.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/worksheets/excluded.xml' ContentType='$sheetType.worksheet+xml'/><Override PartName='/xl/sharedStrings.xml' ContentType='$sheetType.sharedStrings+xml'/></Types>"
                    '_rels/.rels' = "<Relationships xmlns='$package'><Relationship Id='workbook' Type='$office/officeDocument' Target='xl/workbook.xml'/></Relationships>"
                    'xl/workbook.xml' = "<workbook xmlns='$main' xmlns:r='$office'><sheets><sheet name='작업대상목록(행삽입,줄바꿈금지)야간' sheetId='2' r:id='night'/><sheet name='작업대상목록(행삽입,줄바꿈금지)주간' sheetId='1' r:id='day'/><sheet name='주간 작업대상목록 XXXX사용안함XXXX' sheetId='3' r:id='excluded'/></sheets></workbook>"
                    'xl/_rels/workbook.xml.rels' = "<Relationships xmlns='$package'><Relationship Id='day' Type='$office/worksheet' Target='worksheets/day.xml'/><Relationship Id='night' Type='$office/worksheet' Target='/xl/worksheets/night.xml'/><Relationship Id='excluded' Type='$office/worksheet' Target='worksheets/excluded.xml'/><Relationship Id='strings' Type='$office/sharedStrings' Target='sharedStrings.xml'/></Relationships>"
                    'xl/worksheets/day.xml' = "<worksheet xmlns='$main'><sheetData>$day</sheetData></worksheet>"
                    'xl/worksheets/night.xml' = "<worksheet xmlns='$main'><sheetData>$night</sheetData></worksheet>"
                    'xl/worksheets/excluded.xml' = "<worksheet xmlns='$main'><sheetData>$($day.Replace('C249800H3','C249805H3'))</sheetData></worksheet>"
                    'xl/sharedStrings.xml' = "<sst xmlns='$main'><si><r><t>관리</t></r><r><t>번호</t></r></si></sst>"
                }
                foreach ($part in $entries.GetEnumerator()) {
                    $writer = [IO.StreamWriter]::new($zip.CreateEntry($part.Key).Open())
                    try { $writer.Write($part.Value) } finally { $writer.Dispose() }
                }
            } finally { $zip.Dispose() }
        } finally { $file.Dispose() }

        $records = Import-AssetDbUpdate -Paths $xlsx
        Assert-Equal $records.Count 3 'XLSX merges shifts and skips disabled sheet'
        Assert-Equal $records['C249800H3'].NewID 'C269803D8' 'XLSX day alternate column strips repeated trailing underscores'
        Assert-Equal $records['C249800H3'].ReissuedFlag $true 'XLSX replacement underscore sets reissue'
        Assert-Equal $records['C249800H3'].Dept '주간 부서' 'XLSX merge preserves day department'
        Assert-Equal $records['C249800H3'].Location ("야간 위치, `"2층`"`n동쪽") 'XLSX merge fills night location'
        Assert-Equal $records['C249800H3'].DB_IP '192.0.2.5' 'XLSX merge fills night IP'
        Assert-Equal $records['C149802H3'].NewID '' 'XLSX ignores asset IDs in unnamed columns and formula error text'
        Assert-Equal $records['C149802H3'].Location '' 'XLSX ignores typed formula errors'
        Assert-Equal $records['C149802H3'].DB_IP '' 'XLSX invalid IP removed'
        $aliases = Get-RawAssetColumnMap -Lower @('작업일정 (예정)', '작업 예정', '작업일정(완료)', '작업 완료', '반납상태', '반납현황')
        foreach ($field in 'Scheduled', 'Completed', 'ReturnStatus') {
            Assert-Equal $aliases[$field].Count 2 "Raw header aliases map to $field"
        }
        foreach ($name in '현황', '상세일정', 'N0', 'N1 작업대상목록 주간', 'N2', 'N3', '주간 작업대상목록 현황') {
            Assert-Equal (-not (Get-AssetSheetShift -Name $name)) $true "Helper worksheet excluded: $name"
        }
        Assert-Equal $records['C139812HD'].NewID 'C269806D8' 'XLSX uses first valid duplicate night ID'

        [IO.File]::WriteAllText($csvPath, "관리번호,교체작업필요사항/신규 관리번호`r`nC149811HD_,C269807D8_", [Text.Encoding]::GetEncoding(949))
        Assert-Equal (Import-AssetDbUpdate -Paths $csvPath)['C149811HD'].NewID 'C269807D8' 'CP949 raw CSV uses the auxiliary column'
        [IO.File]::WriteAllText($csvPath, "OldID,NewID,Dept`r`nC249800H3_,C269813D8_,`"외래, 진료`"", [Text.Encoding]::UTF8)
        Assert-Equal (Import-AssetDbUpdate -Paths $csvPath)['C249800H3'].Dept '외래, 진료' 'Clean CSV preserves quoted department'
        $duplicateCsv = "OldID,NewID,,NewID,Dept,Dept,Location`r`nC249800H3_,#N/A,ignored,C269813D8_,#VALUE!,외래,#NAME?"
        [IO.File]::WriteAllText($csvPath, $duplicateCsv, [Text.Encoding]::UTF8)
        $clean = (Import-AssetDbUpdate -Paths $csvPath)['C249800H3']
        Assert-Equal $clean.NewID 'C269813D8' 'Clean CSV resolves duplicate replacement headers'
        Assert-Equal $clean.Dept '외래' 'Clean CSV fills the first valid duplicate value'
        Assert-Equal $clean.Location '' 'Clean CSV drops formula error strings'

        $marker = '##__POWERSHELL_' + 'PAYLOAD__'
        $template = "@echo off`r`n$marker`r`nWrite-Host test`r`n"
        [IO.File]::WriteAllText($bat, $template, [Text.UTF8Encoding]::new($false))
        $script:OriginalSelfPath = $bat
        $result = Save-AssetDbUpdate -Records $records
        $backup = $result.BackupPath
        Assert-Equal $result.Path $bat 'Fixed original is updated in place'
        Assert-Equal ([IO.File]::ReadAllText($backup)) $template 'Atomic replacement backs up original batch'
        Write-AssetDbBatch -SourcePath $bat -TargetPath $desktopBat -Records $records
        & {
            $readLock = [IO.File]::Open($desktopBat, 'Open', 'Read', 'ReadWrite')
            $waits = [Collections.Generic.List[int]]::new()
            function Start-Sleep {
                param([int]$Milliseconds)
                $waits.Add($Milliseconds)
                $readLock.Dispose()
                if ($waits.Count -gt 1) { Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 80 }
            }
            try {
                Write-AssetDbBatch -SourcePath $bat -TargetPath $desktopBat -Records $records
                Assert-Equal $waits[0] 150 'Atomic DB replacement retries a temporary file lock'
            } finally { $readLock.Dispose() }
        }
        Set-AsanAssetDbIndex @{}
        Assert-Equal (Import-EmbeddedAssetDB -BatPath $desktopBat) $true 'Updated batch DB reloads from RAM'
        Assert-Equal $script:AssetByOldId['C249800H3'].Location ("야간 위치, `"2층`"`n동쪽") 'Updated batch preserves multiline and quoted CSV fields'
        Assert-Equal (Find-AssetRecord -IpAddress '192.0.2.5').Candidates.Count 2 'Updated batch retains duplicate IP choices'

        & {
            $script:OriginalSelfPath = '\\test.invalid\share\original.bat'
            $script:SelfBatPath = $bat
            function Test-FixedAssetDbPath { param($Path) return $Path -notlike '\\*' }
            function Write-AssetDbBatch {
                param($SourcePath, $TargetPath, $BackupPath, $Records)
                Assert-Equal $SourcePath $bat 'Network original uses local staged batch'
                Assert-Equal (Split-Path -Leaf $TargetPath) "Asan_PC_NetConfig_$($AppVersion)_Updated_$(Get-Date -Format 'yyyyMMdd').bat" 'Network original exports versioned dated desktop batch'
                Assert-Equal $Records.Count 3 'Desktop export receives all records'
                Assert-Equal $BackupPath '' 'Desktop export has no original backup'
            }
            $null = Save-AssetDbUpdate -Records $records
        }

        & {
            [IO.File]::WriteAllText($xlsx, 'invalid ZIP signature')
            function Read-AssetWorkbookWithExcel { param($Path) return @{ Invoked = $Path } }
            Assert-Equal (Read-AssetDbWorkbook -Path $xlsx).Invoked $xlsx 'Invalid ZIP dispatches to Excel fallback'
        }
    } finally {
        $script:OriginalSelfPath, $script:SelfBatPath = $savedOriginalSelf, $savedSelf
        foreach ($path in $xlsx, $bat, $backup, $desktopBat, $csvPath) { if ($path) { [IO.File]::Delete($path) } }
    }
}

# WMI, registry and computer identity are isolated from the development PC.
& {
    $script:fixtureProviderCalls = @{}
    function Get-CimInstance { $script:fixtureProviderCalls.Computer++; throw 'WMI unavailable' }
    function Get-NetAdapter { $script:fixtureProviderCalls.Adapter++; throw 'NetAdapter CIM unavailable' }
    function Get-NetIPInterface { $script:fixtureProviderCalls.Ip++; throw 'NetTCPIP CIM unavailable' }
    function Get-NetIPAddress { throw 'NetTCPIP CIM unavailable' }
    function Get-NetIPConfiguration { throw 'NetTCPIP CIM unavailable' }
    function Get-AsanLocalWorkgroup { $mockLocalGroup }
    function Get-ItemProperty {
        param($LiteralPath, $Name)
        if ($Name -eq 'Workgroup' -and $registryGroup) { return @{ Workgroup = $registryGroup } }
        if ($LiteralPath -like '*\Tcpip\Parameters\Interfaces\{*}') {
            return @{ EnableDHCP = 0; IPAddress = @('192.0.2.42'); SubnetMask = @($FixedSubnetMask); DefaultGateway = @('192.0.2.1') }
        }
        throw 'Registry value unavailable'
    }
    function Get-AsanDotNetAdapter { $mockNic }
    function Get-AsanDotNetIPv4 { $dotNet }
    function Get-PendingComputerName { '' }

    $mockNic = [pscustomobject]@{
        ifIndex = 42; Name = 'Test Ethernet'; Status = 'Up'; DotNetAdapter = $true; InterfaceType = 6
        InterfaceGuid = '852100c2-ec67-451a-a8dc-ca94e42ae999'
    }
    $registryGroup = 'TESTGROUP'
    $info = Get-CurrentSystemNetInfo
    Assert-Equal $info.Workgroup 'TESTGROUP' 'WMI failure falls back to registry workgroup'
    Assert-Equal $info.IPAddress '192.0.2.42' 'CIM failure falls back to configured IPv4'
    Assert-Equal $info.Gateway '192.0.2.1' 'CIM failure falls back to configured gateway'
    Assert-Equal (Get-AsanNetAdapter -InterfaceIndex 42).Name $mockNic.Name 'NetAdapter failure falls back to .NET enumeration'
    $mockNic.Status = 'Disconnected'
    Assert-Equal (Get-TargetNetAdapter -PreferredType 'WIRED').Name $mockNic.Name 'A single disconnected wired adapter remains selectable'
    $mockNic.Status = 'Up'

    $registryGroup = ''
    $info = Get-CurrentSystemNetInfo -CustomNic $mockNic
    Assert-Equal $info.Workgroup 'WORKGROUP' 'Missing workgroup falls back to WORKGROUP'
    $mockLocalGroup = 'NATIVEGROUP'
    $dotNet = [pscustomobject]@{
        IsDhcp = $true
        Addresses = @([pscustomobject]@{ IPAddress = '192.0.2.43'; SubnetMask = '255.255.255.128' })
        Gateway = '192.0.2.2'
        Dns = @('192.0.2.53', '198.51.100.53')
    }
    $info = Get-CurrentSystemNetInfo -CustomNic $mockNic
    Assert-Equal $info.Workgroup 'NATIVEGROUP' 'Read-only native workgroup takes precedence'
    Assert-Equal $info.IPAddress '192.0.2.43' '.NET live IPv4 takes precedence'
    Assert-Equal $info.ActualSubnetMask '255.255.255.128' '.NET subnet available under CIM failure'
    Assert-Equal $info.Gateway '192.0.2.2' '.NET live gateway takes precedence'
    Assert-Equal $info.IsDHCP $true '.NET reports DHCP under CIM failure'
    Assert-Equal ($info.ActiveDns -join ',') '192.0.2.53,198.51.100.53' '.NET reports active ordered DNS under CIM failure'
    foreach ($provider in 'Computer', 'Adapter', 'Ip') {
        Assert-Equal $script:fixtureProviderCalls[$provider] 1 "Failed $provider provider is queried once per session"
    }

    $mockNic = $null
    $info = Get-CurrentSystemNetInfo
    Assert-Equal $info.ConnectionType 'UNKNOWN' 'CIM failure with no adapter stays usable'
    Assert-Equal $info.IPAddress '0.0.0.0' 'No adapter returns default IPv4'
    $script:AsanComputerSystemUnavailable = $script:AsanNetAdapterUnavailable = $script:AsanNetTcpIpUnavailable = $false

    function Add-Computer { $calls.Add('Add'); throw 'WMI unavailable' }
    function Rename-Computer { $calls.Add('Rename'); throw 'WMI unavailable' }
    function Start-Process { param($FilePath) $calls.Add($FilePath) }
    function Read-Host { $answers.Dequeue() }
    $calls = [Collections.Generic.List[string]]::new()
    $answers = [Collections.Generic.Queue[string]]::new()
    $answers.Enqueue(' Y ')
    $answers.Enqueue('')
    Assert-Equal (Set-AsanComputerIdentity -TargetWorkgroup 'TESTGROUP' -TargetName 'ASAN-TEST') $false 'Manual identity path continues with Stop preference'
    Assert-Equal ($calls -join ',') 'Add,Rename,sysdm.cpl' 'Failed identity changes lead to one sysdm.cpl prompt'

    function Add-Computer { [pscustomobject]@{ HasSucceeded = $false } }
    $answers.Enqueue('')
    $result = Set-AsanComputerIdentity -TargetWorkgroup 'TESTGROUP' -TargetName 'ASAN-TEST' -Detailed -Interactive
    Assert-Equal $result.ManualRequired $true 'CLI preserves the manual-required result after an unsuccessful workgroup change'
    Assert-Equal $result.NeedReboot $false 'Failed identity actions do not request a restart'
}

$functionParameters = @{}
$guiTasks = @()
foreach ($module in '00_config', '01_storage', '10_db_engine', '20_netclient6', '30_network_wifi',
        '40_ipv4_activation', '50_workflows', '60_gui_winforms', '61_gui_actions') {
    $modulePath = Join-Path $root "src\$module.ps1"
    $moduleAst = [Management.Automation.Language.Parser]::ParseFile($modulePath, [ref]$tokens, [ref]$errors)
    if ($errors) { throw ($errors -join [Environment]::NewLine) }
    foreach ($definition in $moduleAst.EndBlock.Statements) {
        if ($definition -is [Management.Automation.Language.FunctionDefinitionAst]) {
            $functionParameters[$definition.Name] = @($definition.Body.ParamBlock.Parameters.Name.VariablePath.UserPath)
        }
    }
    $guiTasks += @($moduleAst.FindAll({
        param($node)
        $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Start-AsanUiTask'
    }, $true))
}
$script:FixedDnsPrimary = '192.0.2.53'
$script:FixedDnsSecond = '198.51.100.53'
$script:TargetWifiSSID = 'Example-WiFi'
$script:BackupServerIp = '203.0.113.80'
$script:SupportExt = '1000'

foreach ($task in $guiTasks) {
    $operation = $task.CommandElements[2]
    $inputs = $task.CommandElements[3]
    if ($operation -isnot [Management.Automation.Language.StringConstantExpressionAst] -or
        $inputs -isnot [Management.Automation.Language.HashtableAst] -or -not $functionParameters.ContainsKey($operation.Value)) {
        throw "Invalid GUI runspace operation at line $($task.Extent.StartLineNumber)."
    }
    foreach ($pair in $inputs.KeyValuePairs) {
        if ($pair.Item1.Value -notin $functionParameters[$operation.Value]) {
            throw "Unknown GUI argument '$($pair.Item1.Value)' for $($operation.Value) at line $($task.Extent.StartLineNumber)."
        }
    }
}
Assert-Equal ($guiTasks.Count -gt 0) $true "All $($guiTasks.Count) GUI runspace operation signatures match"

# Regression 1 & 2: Embedded site config precedence, scope isolation, and zero-config non-embedded fallback.
& {
    $cfgFixture = Join-Path $PSScriptRoot ('test-sitecfg-' + [guid]::NewGuid().ToString('N'))
    $launchDir = Join-Path $cfgFixture 'launch'
    $siteJsonPath = Join-Path $cfgFixture 'embedded-site.json'
    $localJsonPath = Join-Path $launchDir 'site.local.json'
    $embeddedSiteBat = Join-Path $cfgFixture 'embedded-site.bat'
    $plainBat = Join-Path $cfgFixture 'plain.bat'
    $savedState = @{
        Dns1 = $script:FixedDnsPrimary; Dns2 = $script:FixedDnsSecond; Ssid = $script:TargetWifiSSID
        Backup = $script:BackupServerIp; Ext = $script:SupportExt; Embedded = $script:EmbeddedSiteConfig
        OrigSelf = $script:OriginalSelfPath; OrigDir = $script:OriginalLaunchDir; SelfBat = $script:SelfBatPath
        EnvOrig = $env:ASAN_ORIGINAL_SELF_PATH
    }
    try {
        [void][IO.Directory]::CreateDirectory($launchDir)
        $embeddedJson = @{
            ASAN_DNS_PRIMARY       = '192.0.2.11'
            ASAN_DNS_SECONDARY     = '198.51.100.11'
            ASAN_WIFI_SSID         = 'Embedded-WiFi'
            ASAN_BACKUP_SERVER     = '203.0.113.11'
            ASAN_SUPPORT_EXTENSION = '1111'
        } | ConvertTo-Json
        [IO.File]::WriteAllText($siteJsonPath, $embeddedJson, [Text.UTF8Encoding]::new($false))
        & (Join-Path $PSScriptRoot 'build.ps1') -SiteConfig $siteJsonPath -OutputPath $embeddedSiteBat
        & (Join-Path $PSScriptRoot 'build.ps1') -OutputPath $plainBat

        $builtEmbeddedText = [IO.File]::ReadAllText($embeddedSiteBat, [Text.Encoding]::UTF8)
        $builtPlainText = [IO.File]::ReadAllText($plainBat, [Text.Encoding]::UTF8)
        Assert-Equal ($builtEmbeddedText -match '(?m)^\$script:EmbeddedSiteConfig = ''([A-Za-z0-9+/=]+)''\r?$') $true 'Build injects Base64 site config with -SiteConfig'
        $injectedPayload = $matches[1]
        Assert-Equal ($builtPlainText -match '(?m)^\$script:EmbeddedSiteConfig = ''''\r?$') $true 'Non-embedded build clears site config token cleanly'

        $envScopes = @{ Process = @{}; User = @{}; Machine = @{} }
        function Get-AsanEnvironmentValue {
            param([string]$Name, [string]$Scope)
            return [string]$envScopes[$Scope][$Name]
        }

        # Scope check: outer local $OriginalSelfPath must never shadow $script:OriginalSelfPath in 00_config.ps1.
        & {
            $OriginalSelfPath = 'C:\Shadowed\WrongPath.bat'
            Assert-Equal ($OriginalSelfPath.Length -gt 0) $true 'Shadow variable initialized'
            $env:ASAN_ORIGINAL_SELF_PATH = Join-Path $launchDir "Asan_PC_NetConfig_$AppVersion.bat"
            $cfgCode = [IO.File]::ReadAllText((Join-Path $root 'src\00_config.ps1'), [Text.Encoding]::UTF8)
            . ([scriptblock]::Create($cfgCode))
            Assert-Equal $script:OriginalLaunchDir $launchDir 'OriginalLaunchDir uses $script:OriginalSelfPath without scope shadowing'
        }

        # Embedded defaults alone (zero env vars, no launch site.local.json).
        Initialize-AsanSiteConfig -LaunchDir '' -EmbeddedPayload $injectedPayload
        Assert-Equal $script:FixedDnsPrimary '192.0.2.11' 'Embedded primary DNS loads without env vars'
        Assert-Equal $script:FixedDnsSecond '198.51.100.11' 'Embedded secondary DNS loads without env vars'
        Assert-Equal $script:TargetWifiSSID 'Embedded-WiFi' 'Embedded Wi-Fi SSID loads without env vars'
        Assert-Equal $script:BackupServerIp '203.0.113.11' 'Embedded backup server loads without env vars'
        Assert-Equal $script:SupportExt '1111' 'Embedded support extension loads without env vars'
        Assert-Equal @(Get-AsanMissingSiteSetting -Feature 'All').Count 0 'All 5 site settings satisfied by embedded defaults'

        # 5-tier precedence: Process > User > Machine > Launch site.local.json > Embedded.
        $localOverrideJson = @{
            ASAN_DNS_PRIMARY   = '192.0.2.22'
            ASAN_DNS_SECONDARY = '198.51.100.22'
            ASAN_WIFI_SSID     = 'LocalJson-WiFi'
            ASAN_BACKUP_SERVER = '203.0.113.22'
        } | ConvertTo-Json
        [IO.File]::WriteAllText($localJsonPath, $localOverrideJson, [Text.UTF8Encoding]::new($false))
        $envScopes['Machine'] = @{ ASAN_DNS_PRIMARY = '192.0.2.33'; ASAN_DNS_SECONDARY = '198.51.100.33'; ASAN_WIFI_SSID = 'Machine-WiFi' }
        $envScopes['User']    = @{ ASAN_DNS_PRIMARY = '192.0.2.44'; ASAN_DNS_SECONDARY = '198.51.100.44' }
        $envScopes['Process'] = @{ ASAN_DNS_PRIMARY = '192.0.2.55' }
        Initialize-AsanSiteConfig -LaunchDir $launchDir -EmbeddedPayload $injectedPayload
        Assert-Equal $script:FixedDnsPrimary '192.0.2.55' 'Process env overrides User, Machine, site.local.json and Embedded'
        Assert-Equal $script:FixedDnsSecond '198.51.100.44' 'User env overrides Machine, site.local.json and Embedded'
        Assert-Equal $script:TargetWifiSSID 'Machine-WiFi' 'Machine env overrides site.local.json and Embedded'
        Assert-Equal $script:BackupServerIp '203.0.113.22' 'Launch folder site.local.json overrides Embedded'
        Assert-Equal $script:SupportExt '1111' 'Embedded value fills remaining unset item'

        # Non-embedded build with zero env vars and no site.local.json: safe startup & action-time guidance.
        $envScopes = @{ Process = @{}; User = @{}; Machine = @{} }
        Initialize-AsanSiteConfig -LaunchDir '' -EmbeddedPayload ''
        Assert-Equal @(Get-AsanMissingSiteSetting -Feature 'All').Count 5 'Zero-config non-embedded state reports 5 missing items'

        $entryCallsZero = [Collections.Generic.List[string]]::new()
        $entryTextZero = [IO.File]::ReadAllText((Join-Path $root 'src\70_entry.ps1'), [Text.Encoding]::UTF8)
        $eTok = $eErr = $null
        $eAst = [Management.Automation.Language.Parser]::ParseInput($entryTextZero, [ref]$eTok, [ref]$eErr)
        $eBody = $entryTextZero.Substring($eAst.EndBlock.Statements[0].Extent.StartOffset) -replace '(?m)^(\s*)exit ([01])\r?$', '$1return $2'
        $zeroStubs = {
            function Hide-AsanGuiConsole {}
            function Start-AsanWinFormsHost { $entryCallsZero.Add('GUI_OK'); return $false }
            function Start-AsanConsole { $entryCallsZero.Add('CLI_OK') }
            function Show-AsanGuiFatalError { $entryCallsZero.Add('FATAL') }
        }
        $zeroEntry = [scriptblock]::Create(@($zeroStubs.ToString(), $eBody) -join [Environment]::NewLine)
        Assert-Equal (& $zeroEntry) 0 'Non-embedded GUI entry succeeds without site env vars'
        Assert-Equal (& $zeroEntry --cli) 0 'Non-embedded CLI entry succeeds without site env vars'
        Assert-Equal ($entryCallsZero -join ',') 'GUI_OK,CLI_OK' 'Zero-config startup enters GUI and CLI without fatal error'
        $entryCallsZero.Clear()
        Initialize-AsanSiteConfig -LaunchDir '' -EmbeddedPayload $injectedPayload
        Assert-Equal (& $zeroEntry) 0 'Embedded GUI entry succeeds without site env vars'
        Assert-Equal ($entryCallsZero -join ',') 'GUI_OK' 'Embedded defaults allow normal GUI dispatch'
        Initialize-AsanSiteConfig -LaunchDir '' -EmbeddedPayload ''

        $dummyNic = [pscustomobject]@{ ifIndex = 9; Name = 'Test LAN'; Status = 'Up' }
        Assert-Equal ((Set-AsanStaticIPv4 -Nic $dummyNic -TargetIp '192.0.2.50' -TargetGw '192.0.2.1' -Detailed 3>$null).Status) 'Failed' 'Set-AsanStaticIPv4 safely rejects apply when DNS settings are missing'
        Assert-Equal (Test-AsanActivationPing -Gateway '192.0.2.1' 3>$null) $false 'Test-AsanActivationPing safely returns false when Ping settings are missing'

        & {
            foreach ($guiMod in '60_gui_winforms', '61_gui_actions') {
                $guiSrc = [IO.File]::ReadAllText((Join-Path $root "src\$guiMod.ps1"), [Text.Encoding]::UTF8)
                . ([scriptblock]::Create($guiSrc))
            }
            $promptedMissing = [Collections.Generic.List[string]]::new()
            function Show-AsanUiMissingConfig { param([string[]]$Missing) $promptedMissing.Add(($Missing -join '+')) }
            Initialize-AsanWinFormsHost
            $zeroForm = New-AsanGuiForm
            try {
                $zeroForm.ShowInTaskbar = $false
                $zeroForm.Opacity = 0
                $zeroForm.Show()
                Assert-Equal $script:AsanGui.Warning.Visible $true 'GUI displays missing site config warning banner on startup'
                Assert-Equal ($script:AsanGui.CableWarning.Text -match '현장 설정 미구성') $true 'GUI banner explains missing site config'
                $script:AsanGui.Info = [pscustomobject]@{ ComputerName = 'C249800H3'; Workgroup = 'WORKGROUP'; IPAddress = '192.0.2.50'; Gateway = '192.0.2.1' }
                $adapterItem = [pscustomobject]@{ Label = 'Ethernet'; Type = 'WIRED'; Nic = $dummyNic }
                [void]$script:AsanGui.Fields.Adapter.Items.Add($adapterItem)
                $script:AsanGui.Fields.Adapter.SelectedIndex = 0
                Start-AsanUiRestore
                Start-AsanUiMaintenance
                Assert-Equal $promptedMissing[0] 'ASAN_DNS_PRIMARY+ASAN_DNS_SECONDARY+ASAN_BACKUP_SERVER' 'Wired restore prompts exact missing settings at execution time'
                Assert-Equal $promptedMissing[1] 'ASAN_DNS_PRIMARY+ASAN_BACKUP_SERVER' 'Maintenance ping prompts exact missing settings at execution time'
            } finally {
                Close-AsanGui
                if ($zeroForm -and -not $zeroForm.IsDisposed) { $zeroForm.Dispose() }
            }
        }
    } finally {
        $env:ASAN_ORIGINAL_SELF_PATH = $savedState.EnvOrig
        $script:FixedDnsPrimary = $savedState.Dns1
        $script:FixedDnsSecond = $savedState.Dns2
        $script:TargetWifiSSID = $savedState.Ssid
        $script:BackupServerIp = $savedState.Backup
        $script:SupportExt = $savedState.Ext
        $script:EmbeddedSiteConfig = $savedState.Embedded
        $script:OriginalSelfPath = $savedState.OrigSelf
        $script:OriginalLaunchDir = $savedState.OrigDir
        $script:SelfBatPath = $savedState.SelfBat
        if ([IO.Directory]::Exists($cfgFixture)) { [IO.Directory]::Delete($cfgFixture, $true) }
    }
}

# Regression 3: Versioned default build filename Asan_PC_NetConfig_v{VERSION}.bat and [U] worker propagation.
& {
    $verFixture = Join-Path $PSScriptRoot ('test-verbuild-' + [guid]::NewGuid().ToString('N'))
    $verSrc = Join-Path $verFixture 'src'
    try {
        [void][IO.Directory]::CreateDirectory($verSrc)
        foreach ($srcFile in Get-ChildItem -LiteralPath (Join-Path $root 'src') -File) {
            [IO.File]::Copy($srcFile.FullName, (Join-Path $verSrc $srcFile.Name))
        }
        [IO.File]::Copy((Join-Path $root 'VERSION'), (Join-Path $verFixture 'VERSION'))
        & (Join-Path $PSScriptRoot 'build.ps1') -ProjectRoot $verFixture
        $expectedDefaultBat = Join-Path $verFixture "dist\Asan_PC_NetConfig_$AppVersion.bat"
        $legacyUnversionedBat = Join-Path $verFixture 'dist\Asan_PC_NetConfig.bat'
        Assert-Equal ([IO.File]::Exists($expectedDefaultBat)) $true 'build.ps1 defaults to Asan_PC_NetConfig_v{VERSION}.bat'
        Assert-Equal ([IO.File]::Exists($legacyUnversionedBat)) $false 'build.ps1 no longer writes unversioned default filename'
        $cfgDir = Join-Path $verFixture 'config'
        [void][IO.Directory]::CreateDirectory($cfgDir)
        [IO.File]::Copy((Join-Path $root 'config\site.sample.json'), (Join-Path $cfgDir 'site.local.json'))
        & (Join-Path $PSScriptRoot 'build.ps1') -ProjectRoot $verFixture -SiteConfig
        Assert-Equal ([IO.File]::Exists($expectedDefaultBat)) $true 'Bare -SiteConfig uses the local configuration and versioned filename'

        $allDefs = [Collections.Generic.List[object]]::new()
        foreach ($modName in '00_config','01_storage','10_db_engine','20_netclient6','30_network_wifi','40_ipv4_activation','50_workflows','61_gui_actions') {
            $mAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root "src\$modName.ps1"), [ref]$tokens, [ref]$errors)
            foreach ($stmt in $mAst.EndBlock.Statements) {
                if ($stmt -is [Management.Automation.Language.FunctionDefinitionAst]) { $allDefs.Add($stmt) }
            }
        }
        . ([scriptblock]::Create(($allDefs | Where-Object Name -eq 'New-AsanGuiWorker').Extent.Text))
        . ([scriptblock]::Create(($allDefs | Where-Object Name -eq 'Test-AsanGuiWorkerCommand').Extent.Text))
        $worker = New-AsanGuiWorker $allDefs.ToArray()
        try {
            $ps = [powershell]::Create()
            try {
                $ps.Runspace = $worker
                [void]$ps.AddScript('$AppVersion')
                $workerVer = @($ps.Invoke())[0]
                Assert-Equal $workerVer $AppVersion 'GUI worker runspace receives AppVersion for [U] versioned batch export'
                Assert-Equal (Test-AsanGuiWorkerCommand $worker) $true 'CreateDefault2 exposes the required worker cmdlets'
            } finally { $ps.Dispose() }
        } finally { $worker.Dispose() }
    } finally {
        if ([IO.Directory]::Exists($verFixture)) { [IO.Directory]::Delete($verFixture, $true) }
    }
}

# Regression 4: Secondary local staging fallback when primary root fails SDDL verification, plus session cleanup.
& {
    $stageFixture = Join-Path $PSScriptRoot ('test-stagefallback-' + [guid]::NewGuid().ToString('N'))
    $badPrimary = Join-Path $stageFixture 'primary\sessions'
    $goodSecondary = Join-Path $stageFixture 'secondary\sessions'
    $miniBat = Join-Path $stageFixture 'MiniProbe.bat'
    try {
        $bootSrc = [IO.File]::ReadAllText((Join-Path $root 'src\launcher_bootstrap.ps1'), [Text.Encoding]::UTF8)
        $bTok = $bErr = $null
        $bAst = [Management.Automation.Language.Parser]::ParseInput($bootSrc, [ref]$bTok, [ref]$bErr)
        if ($bErr) { throw ($bErr -join [Environment]::NewLine) }
        foreach ($fn in $bAst.EndBlock.Statements) {
            if ($fn -is [Management.Automation.Language.FunctionDefinitionAst]) {
                . ([scriptblock]::Create($fn.Extent.Text))
            }
        }
        $defaultRoots = @(Get-AsanStageRootList)
        Assert-Equal ($defaultRoots.Count -ge 2) $true 'Default launcher staging provides at least one secondary local fallback root'
        Assert-Equal ($defaultRoots[0] -ieq 'C:\Users\Public\AsanNetCfg\sessions') $true 'Primary staging root remains C:\Users\Public\AsanNetCfg\sessions'
        Assert-Equal $defaultRoots[1] 'C:\Users\Public\AsanNetCfg\sessions-fallback' 'Secondary staging root stays within the protected local tree'

        [void][IO.Directory]::CreateDirectory($stageFixture)
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $strictAclText = "O:$($sid)D:P(A;OICI;FA;;;$sid)"
        $strictAcl = [Security.AccessControl.DirectorySecurity]::new()
        $strictAcl.SetSecurityDescriptorSddlForm($strictAclText)

        # Pre-create primary root with an extra Everyone Read ACE so SDDL validation rejects it.
        $permissiveAcl = [Security.AccessControl.DirectorySecurity]::new()
        $permissiveAcl.SetSecurityDescriptorSddlForm("O:$($sid)D:P(A;OICI;FA;;;$sid)(A;OICI;FR;;;WD)")
        [void][IO.Directory]::CreateDirectory($badPrimary, $permissiveAcl)

        $psMarker = '##__POWERSHELL_' + 'PAYLOAD__'
        $payloadLine = 'if (-not [IO.Directory]::Exists($env:ASAN_STAGE_DIR)) { exit 3 }; exit 0' + (' ' * 30)
        [IO.File]::WriteAllText($miniBat, "@echo off`r`n$psMarker`r`n$payloadLine`r`n", [Text.UTF8Encoding]::new($false))

        $sessionOut = @(Invoke-AsanSession -OriginalPath $miniBat -Roots @($badPrimary, $goodSecondary) -Security $strictAcl -Cli 3>&1)
        $rc = $sessionOut[-1]
        $sddlWarns = @($sessionOut | Where-Object { $_ -is [Management.Automation.WarningRecord] -and $_.Message -match 'Unexpected owner or permissions' })
        Assert-Equal $rc 0 'Invoke-AsanSession succeeds via secondary local root when primary SDDL mismatches'
        Assert-Equal ($sddlWarns.Count -eq 1) $true 'Primary root SDDL mismatch is detected and skipped'
        Assert-Equal ([IO.Directory]::Exists($goodSecondary)) $true 'Secondary local staging root is created on verified fixed disk'
        Assert-Equal @([IO.Directory]::EnumerateDirectories($goodSecondary, 'run_*')).Count 0 'Secondary staging root cleans up its run session upon exit'
    } finally {
        if ([IO.Directory]::Exists($stageFixture)) { [IO.Directory]::Delete($stageFixture, $true) }
    }
}

if (Get-Module -ListAvailable PSScriptAnalyzer) {
    $scanPaths = (Join-Path $root 'src'), $PSScriptRoot
    $diagnostics = @(Get-ChildItem -LiteralPath $scanPaths -Filter '*.ps1' | ForEach-Object {
        Invoke-ScriptAnalyzer -Path $_.FullName -Severity Error,Warning,ParseError
    })
    if ($diagnostics) { $diagnostics | Format-Table ScriptName, Line, RuleName | Out-Host }
    Assert-Equal $diagnostics.Count 0 'PSScriptAnalyzer reports zero errors and warnings'
} else {
    Write-Host '[SKIP] PSScriptAnalyzer is not installed'
}

# All network writes and ping requests are intercepted before exercising activation.
& {
    $testNic = [pscustomobject]@{ ifIndex = 42; Name = 'Test Ethernet'; Status = 'Up' }
    $testIp = '192.0.2.42'
    $testGw = '192.0.2.1'
    $script:steps = [Collections.Generic.List[string]]::new()
    $script:nativeCalls = [Collections.Generic.List[string]]::new()
    $script:testAddress = [pscustomobject]@{ IPAddress = $testIp; PrefixLength = 24; AddressState = 'Preferred' }
    $script:testActive = [pscustomobject]@{ Addresses = @($script:testAddress); Gateway = $testGw; Dns = @($FixedDnsPrimary,$FixedDnsSecond); IsDhcp = $false }
    $script:testRegistry = [pscustomobject]@{ RegPath = 'fixture'; EnableDHCP = 0; IP = $testIp; Subnet = $FixedSubnetMask; Gateway = $testGw; DNS = "$FixedDnsPrimary,$FixedDnsSecond" }
    function netsh.exe { throw 'Unexpected direct netsh execution.' }
    function Get-AsanNetworkInterface {}
    function Get-AsanDotNetIPv4 { $script:testActive }
    function Get-AdapterRegistryIPv4 { $script:testRegistry }
    function Get-AsanNetAdapter { $testNic }
    function Get-WifiConnectionInfo { [pscustomobject]@{ SSID = $TargetWifiSSID; Connected = $true } }
    function Invoke-NativeCommandCP949 {
        param($FilePath, $Arguments)
        if ($FilePath -ne 'netsh.exe' -or $Arguments -notmatch '^interface ipv4 .* name=42 ') { throw 'Unexpected native command.' }
        $script:nativeCalls.Add($Arguments)
        [pscustomobject]@{ ExitCode = 0 }
    }
    function Set-NetIPInterface { $script:steps.Add('TCPIP') }
    function Get-NetIPAddress { $script:testAddress }
    function Remove-NetIPAddress { throw 'Unexpected IPv4 removal.' }
    function Get-NetRoute { [pscustomobject]@{ NextHop = $testGw } }
    function Remove-NetRoute { throw 'Unexpected route removal.' }
    function New-NetRoute { throw 'Unexpected route creation.' }
    function New-NetIPAddress { throw 'Unexpected IPv4 creation.' }
    function Set-NetIPAddress { throw 'Unexpected prefix update.' }
    function Set-DnsClientServerAddress {
        $script:steps.Add('TCPIP DNS')
        if ($script:repairEngine -eq 'TCPIP') { $script:testActive.Dns = @($FixedDnsPrimary, $FixedDnsSecond) }
    }
    function Get-CimInstance { [pscustomobject]@{ InterfaceIndex = 42 } }
    function Invoke-CimMethod {
        param($InputObject, $MethodName, $Arguments)
        if ($InputObject.InterfaceIndex -ne 42 -or -not $Arguments.Count) { throw 'Unexpected CIM fixture.' }
        $script:steps.Add($MethodName)
        if ($script:repairEngine -eq 'WMI' -and $MethodName -eq 'SetDNSServerSearchOrder') { $script:testActive.IsDhcp = $false }
    }
    function Set-ItemProperty {
        param($LiteralPath, $Name, $Value, $Type)
        if ($LiteralPath -ne 'fixture' -or -not $Type) { throw 'Unexpected registry write.' }
        $script:steps.Add($Name)
        if ($Name -eq 'NameServer') { $script:testRegistry.DNS = $Value }
    }
    function Set-AsanAdapterEnabled {
        [CmdletBinding(SupportsShouldProcess)]
        param($Nic, $Enabled)
        if ($Nic.ifIndex -ne 42) { throw 'Unexpected adapter reset request' }
        if (-not $PSCmdlet.ShouldProcess($Nic.Name, 'Record mock enable state')) { return }
        $script:steps.Add([string]$Enabled)
        if ($script:retryEnable -and $Enabled -and @($script:steps | Where-Object { $_ -eq 'True' }).Count -eq 1) {
            throw 'Transient enable failure'
        }
        $Nic.Status = if ($Enabled) { 'Up' } else { 'Disabled' }
    }
    function Start-Sleep {
        param([int]$Milliseconds)
        $script:steps.Add("Wait:$Milliseconds")
        if ($script:testAddress.AddressState -eq 'Tentative') { $script:testAddress.AddressState = $script:nextAddressState }
    }

    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp '0.0.0.0' -TargetGw $testGw -Detailed).Status 'Failed' 'IPv4 core rejects unspecified addresses'
    Assert-Equal $script:nativeCalls.Count 0 'Invalid IPv4 does not invoke a network command'
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Active' 'Verified netsh settings short-circuit the remaining engines'
    Assert-Equal $script:steps.Count 0 'Verified IPv4 requires no additional writes, resets or waits'
    Assert-Equal $script:nativeCalls.Count 4 'netsh applies IPv4 and both DNS servers by numeric index'
    Assert-Equal @($script:nativeCalls | Where-Object { $_ -match 'store=(?:active|persistent)$' }).Count 2 'netsh applies both policy stores'

    $script:testAddress.AddressState = 'Tentative'
    $script:nextAddressState = 'Duplicate'
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -IsWifi $true -Detailed).Status 'Duplicate' 'Address conflict is detected during adaptive polling'
    Assert-Equal ($script:steps -join ',') 'Wait:250' 'Duplicate aborts after the first polling interval'
    $script:steps.Clear()
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Duplicate' 'Existing Duplicate is detected on the first read'
    Assert-Equal $script:steps.Count 0 'Existing Duplicate does not reset, wait or write through another engine'
    $script:testAddress.AddressState = 'Tentative'
    $script:nextAddressState = 'Preferred'
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Active' 'Preferred ends the adaptive poll immediately'
    Assert-Equal ($script:steps -join ',') 'Wait:250' 'Preferred needs only the first interval'

    $script:steps.Clear()
    $script:repairEngine = 'TCPIP'
    $script:testActive.Dns = @($FixedDnsSecond,$FixedDnsPrimary)
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Active' 'Reversed active DNS order falls back to NetTCPIP'
    Assert-Equal ($script:steps -join ',') 'TCPIP,TCPIP DNS' 'Successful NetTCPIP skips WMI and registry writes'
    $script:steps.Clear()
    $script:repairEngine = 'WMI'
    $script:testActive.IsDhcp = $true
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Active' 'Active DHCP mismatch triggers WMI even when registry matches'
    Assert-Equal ($script:steps -join ',') 'TCPIP,TCPIP DNS,EnableStatic,SetGateways,SetDNSServerSearchOrder' 'WMI follows NetTCPIP and avoids a verified registry write'
    $script:steps.Clear()
    $script:repairEngine = 'Registry'
    $script:testRegistry.DNS = "$FixedDnsSecond,$FixedDnsPrimary"
    Assert-Equal (Set-AsanStaticIPv4 -Nic $testNic -TargetIp $testIp -TargetGw $testGw -Detailed).Status 'Active' 'Registry correction still needs active verification'
    Assert-Equal ($script:steps -join ',') 'TCPIP,TCPIP DNS,EnableStatic,SetGateways,SetDNSServerSearchOrder,EnableDHCP,IPAddress,SubnetMask,DefaultGateway,NameServer' 'Registry is the last correction engine'

    $script:steps.Clear()
    $script:retryEnable = $true
    Assert-Equal (Reset-WiredAdapter -Nic $testNic) $true 'Reset recovers from a transient adapter enable failure'
    Assert-Equal ($script:steps -join ',') 'False,True,Wait:250,True' 'Reset polls state and retries enable only'
    $script:retryEnable = $false

    $script:pingBatch = [Collections.Generic.List[object]]::new()
    function New-Object {
        param([string]$TypeName)
        if ($TypeName -ne 'System.Net.NetworkInformation.Ping') { throw "Unexpected object $TypeName" }
        $ping = [pscustomobject]@{}
        $ping | Add-Member ScriptMethod SendPingAsync {
            param($Address, $Timeout)
            $script:steps.Add("Ping:$Address/$Timeout")
            $completion = [Threading.Tasks.TaskCompletionSource[object]]::new()
            $script:pingBatch.Add($completion)
            if ($script:pingBatch.Count -eq 3) {
                for ($i = 2; $i -ge 0; $i--) {
                    $status = if ($script:steps.Contains('True') -or $i -ne 1) { 'Success' } else { 'TimedOut' }
                    $script:pingBatch[$i].SetResult([pscustomobject]@{ Status = $status })
                }
                $script:pingBatch.Clear()
            }
            $task = [pscustomobject]@{ Completion = $completion.Task }
            $task | Add-Member ScriptMethod GetAwaiter { $this }
            $task | Add-Member ScriptMethod GetResult {
                if (-not $this.Completion.IsCompleted) { throw 'Await before dispatching all three pings.' }
                $this.Completion.GetAwaiter().GetResult()
            }
            $task
        }
        $ping | Add-Member ScriptMethod Dispose { $script:steps.Add('Dispose') }
        $ping
    }
    $script:steps.Clear()
    $answers = [Collections.Generic.Queue[string]]::new()
    $answers.Enqueue('B')
    function Read-Host { $answers.Dequeue() }
    function Show-AsanActivationCard { $script:steps.Add('Card') }
    $output = @(Invoke-AsanActivationCheck -Nic $testNic -IpAddress $testIp -Gateway $testGw 6>&1)
    Assert-Equal $output[-1] $true 'One failed Ping triggers the retry and all Success passes after reset'
    $pings = "Ping:$testGw/1000,Ping:$FixedDnsPrimary/1000,Ping:$BackupServerIp/1000,Dispose,Dispose,Dispose"
    Assert-Equal ($script:steps -join ',') "$pings,Card,False,True,$pings" 'Each target is dispatched once at 1000 ms and all Ping objects are disposed'
    $labels = @($output | Where-Object { $_ -match 'Ping (게이트웨이|DNS|백업서버)' } | ForEach-Object { "$_" -replace '^\s*Ping (\S+).+$','$1' })
    Assert-Equal ($labels -join ',') '게이트웨이,DNS,백업서버,게이트웨이,DNS,백업서버' 'Ping output stays ordered even when tasks complete in reverse order'
}

& (Join-Path $PSScriptRoot 'test_winforms.ps1')
Assert-Equal $? $true 'WinForms smoke suite passed'

Write-Host "[PASS TOTAL] $script:passed"
