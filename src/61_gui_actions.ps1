[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='These callbacks render UI or dispatch work from an interactive workflow with its own confirmation.', Scope='Function', Target='^(New-Asan(GuiWorker|UiDialog)|Set-AsanUi.*|Start-Asan(Ui.*|WinFormsHost)|Update-AsanUi.*|Stop-AsanUi(RestoreStep|NetClientSetup))$')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Application progress is displayed in the attached console.')]
param()

# Network and file operations run in an STA runspace. Controls stay on the UI thread.
function Get-AsanGuiSnapshot {
    param([switch]$LoadDb, [string]$BackupGuid, [string]$WifiGuid)
    if ($LoadDb) {
        Write-Host '[DB] 자산 목록 로드'
        Import-AsanAssetDB
        Write-Host "[DB] $script:DbStatusText"
    }
    $inventory = Get-AsanAdapterInventory -IncludeIPv4
    $devices = $inventory.Devices
    $primary = Get-TargetNetAdapter -Inventory $inventory
    $wifi = @($devices | Where-Object { $WifiGuid -and $_.InterfaceGuid -eq $WifiGuid -and (Get-AdapterConnectionType $_) -eq 'WIFI' })[0]
    if (-not $wifi) {
        $wifi = if ((Get-AdapterConnectionType $primary) -eq 'WIFI') { $primary }
            else { Get-TargetNetAdapter -Inventory $inventory -PreferredType 'WIFI' }
    }
    $wired = Get-TargetNetAdapter -Inventory $inventory -PreferredType 'WIRED'
    $wifiStatus = if ($wifi) { Get-WifiConnectionInfo -Nic $wifi }
    $info = Get-CurrentSystemNetInfo -CustomNic $primary -Inventory $inventory -UseConfiguredGatewayOnly `
        -WifiStatus $(if ($primary -and $primary.ifIndex -eq $wifi.ifIndex) { $wifiStatus })
    $backupNic = @($devices | Where-Object { $BackupGuid -and $_.InterfaceGuid -eq $BackupGuid })[0]
    $backupInfo = if ($backupNic -and $backupNic.ifIndex -ne $primary.ifIndex) {
        Get-CurrentSystemNetInfo -CustomNic $backupNic -Inventory $inventory -ComputerInfo $info -UseConfiguredGatewayOnly `
            -WifiStatus $(if ($backupNic.ifIndex -eq $wifi.ifIndex) { $wifiStatus })
    } else { $info }
    $locations = @(
        [pscustomobject]@{ Label = '바탕화면'; Path = [Environment]::GetFolderPath('DesktopDirectory') }
        [pscustomobject]@{ Label = 'C:\'; Path = 'C:\' }
        [pscustomobject]@{ Label = 'D:\'; Path = 'D:\' }
    )
    [pscustomobject]@{
        Info = $info; Devices = $devices; Wired = $wired; Wifi = $wifi; WifiStatus = $wifiStatus; ExcludedAdapters = $inventory.Excluded
        BackupInfo = $backupInfo
        NetClient = Get-NetClient6Info
        Backups = @(Get-AsanBackupJsonFile | Sort-Object LastWriteTime -Descending)
        Locations = @($locations | Where-Object { (Test-FixedAssetDbPath $_.Path) -and [IO.Directory]::Exists($_.Path) })
        Db = if ($LoadDb) { Get-AsanGuiDbState }
    }
}

function Get-AsanGuiDbState {
    [pscustomobject]@{
        ByOldId = $script:AssetByOldId
        ByIp = $script:AssetByIp
        Status = $script:DbStatusText
        Records = $script:AssetRecords
    }
}

function Get-AsanGuiNetClientPlan {
    param()
    [pscustomobject]@{
        Window    = Get-AsanNetClientWindow
        Installer = Find-AsanNetClientInstaller
    }
}

function Update-AsanGuiDbFile {
    [CmdletBinding(SupportsShouldProcess)]
    param([string[]]$Paths)
    $records = Import-AssetDbUpdate -Paths $Paths
    if (-not $PSCmdlet.ShouldProcess('Asan NetConfig batch', 'Update embedded asset database')) { return }
    $saved = Save-AssetDbUpdate -Records $records
    Set-AsanAssetDbIndex -Records $records
    $script:DbSourceKind = 'UPDATED_DB'
    $script:DbStatusText = "내장 DB 갱신됨 · $($records.Count)대"
    [pscustomobject]@{ Saved = $saved; Db = Get-AsanGuiDbState }
}

function Read-AsanGuiBackupFile {
    param([string]$Path)
    if (-not (Test-FixedAssetDbPath $Path) -or [IO.Path]::GetExtension($Path) -ine '.json') {
        throw '고정 로컬 디스크의 백업 JSON을 선택하세요.'
    }
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    $backup = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $backup.ComputerName -or -not $backup.PSObject.Properties['IPAddress']) {
        throw '컴퓨터 이름과 IPv4가 들어 있는 Asan NetConfig 백업이 필요합니다.'
    }
    [pscustomobject]@{ Data = $backup; File = $file }
}

function Get-AsanGuiJobAdapter {
    param($Job)
    $nic = Get-AsanNetAdapter -InterfaceIndex $Job.Index
    if (-not $nic -or ([string]$nic.InterfaceGuid).Trim('{}') -ine ([string]$Job.Guid).Trim('{}') -or (Test-IsExcludedAdapter $nic)) {
        throw '선택한 물리 어댑터가 변경되었습니다. 어댑터를 재탐색하세요.'
    }
    $nic
}

function Get-AsanGuiLinkGate {
    param($Job, [switch]$PrepareWifi, [switch]$Reconnect, [string]$Installer, [switch]$WaitForWifi, [int]$WifiWaitSeconds = 12)
    $nic = Get-AsanGuiJobAdapter $Job
    if ($Job.Type -eq 'WIRED') {
        $status = if ($nic.Status -eq 'Up') { 'Ready' } elseif ($nic.Status -eq 'Disconnected') { 'Cable' } else { 'Down' }
        return [pscustomobject]@{ Status = $status; Link = [string]$nic.Status }
    }
    if (@(Get-AsanMissingSiteSetting -Feature 'Wifi').Count -gt 0) {
        throw '무선 연결에 필요한 ASAN_WIFI_SSID 설정이 없습니다.'
    }
    if ($PrepareWifi) { $nic = Initialize-AsanWifiAdapter -WifiNic $nic }
    if (-not $nic) { throw '무선 어댑터를 다시 찾을 수 없습니다.' }
    if ($Installer) {
        Invoke-AsanWifiSetup -Path $Installer -Confirm:$false
        $Reconnect = $true
    }
    if ($Reconnect) {
        Connect-AsanWifiProfile -AdapterName $nic.Name
        try { Start-Process 'ms-availablenetworks:' -ErrorAction Stop } catch { Write-Warning "Windows Wi-Fi 목록을 직접 열어 [$TargetWifiSSID]에 연결하세요." }
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $wifi = Get-WifiConnectionInfo -Nic $nic
        if ($wifi.Connected -and $wifi.SSID -ieq $TargetWifiSSID) {
            return [pscustomobject]@{ Status = 'Ready'; Link = $wifi.SSID }
        }
        $remaining = 1000 * $WifiWaitSeconds - $watch.ElapsedMilliseconds
        if (-not $WaitForWifi -or $remaining -le 0) { break }
        Start-Sleep -Milliseconds ([int][Math]::Min(750, $remaining))
        $nic = Get-AsanGuiJobAdapter $Job
    } while ($true)
    $setup = if ($PrepareWifi -and -not $Installer) { Find-AsanWifiSetupExe -AllowProfile }
    [pscustomobject]@{ Status = 'Wifi'; Link = [string]$wifi.SSID; Setup = $setup }
}

function Invoke-AsanGuiIPv4 {
    param($Job, [switch]$AllowDisconnected)
    $gate = Get-AsanGuiLinkGate -Job $Job
    if ($gate.Status -ne 'Ready' -and -not ($AllowDisconnected -and $gate.Status -eq 'Cable')) {
        return [pscustomobject]@{ Gate = $gate }
    }
    $nic = Get-AsanGuiJobAdapter $Job
    $result = Set-AsanStaticIPv4 -Nic $nic -TargetIp $Job.IP -TargetGw $Job.Gateway -IsWifi ($Job.Type -eq 'WIFI') -Detailed
    $report = Get-AsanActivationReport -Nic $nic -IpAddress $Job.IP -OldName $Job.OldName -NewName $Job.Name
    if ($result.Status -eq 'Active' -and $Job.Type -eq 'WIFI') {
        $wifi = Get-WifiConnectionInfo -Nic (Get-AsanGuiJobAdapter $Job)
        if (-not $wifi.Connected -or -not ($wifi.SSID -ieq $TargetWifiSSID)) { $result.Status = 'Failed' }
    }
    $passed = $result.Status -eq 'Active' -and (Test-AsanActivationPing -Gateway $Job.Gateway)
    [pscustomobject]@{ Status = $result.Status; Passed = $passed; Report = $report }
}

function Invoke-AsanGuiActivation {
    param($Job, [switch]$Reset)
    if ($Job) {
        $nic = Get-AsanGuiJobAdapter $Job
        $gateway = $Job.Gateway
        $report = Get-AsanActivationReport -Nic $nic -IpAddress $Job.IP -OldName $Job.OldName -NewName $Job.Name
    } else {
        $type = if ($Reset) { 'WIRED' } else { 'AUTO' }
        $nic = Get-TargetNetAdapter -PreferredType $type
        if (-not $nic) { throw '점검할 물리 어댑터가 없습니다. 어댑터를 재탐색하세요.' }
        $info = Get-CurrentSystemNetInfo -CustomNic $nic -UseConfiguredGatewayOnly
        $gateway = $info.Gateway
        $name = if ($info.PendingName) { $info.PendingName } else { $info.ComputerName }
        $report = Get-AsanActivationReport -Nic $nic -IpAddress $info.IPAddress -OldName $info.ComputerName -NewName $name
    }
    if ($Reset) {
        $target = if ($Job) { $Job.IP } else { $info.IPAddress }
        $resetOk = Reset-WiredAdapter -Nic $nic -TargetIp $target
    } else { $resetOk = $true }
    $verified = $true
    if ($Job) {
        $nic = Get-AsanGuiJobAdapter $Job
        $check = Get-AsanIPv4Verification -Nic $nic -TargetIp $Job.IP -TargetGw $gateway
        if ($check.Duplicate) {
            return [pscustomobject]@{ Passed = $false; Report = $report; Status = 'Duplicate'; Type = $Job.Type }
        }
        $wifiOk = if ($Job.Type -eq 'WIFI') {
            $wifiInfo = Get-WifiConnectionInfo -Nic $nic
            $wifiInfo.Connected -and ($wifiInfo.SSID -ieq $TargetWifiSSID)
        } else { $true }
        $verified = ($nic.Status -eq 'Up' -and $wifiOk -and $check.Active -and $check.Persistent)
    }
    $passed = $resetOk -and $verified -and (Test-AsanActivationPing -Gateway $gateway)
    $status = if ($resetOk -and $verified) { 'Active' } else { 'Failed' }
    [pscustomobject]@{ Passed = $passed; Report = $report; Status = $status; Type = Get-AdapterConnectionType $nic }
}

function New-AsanGuiWorker {
    param($Definitions, [switch]$Async, [switch]$UseDefault)
    if ('Get-AsanGuiSnapshot' -notin $Definitions.Name) { throw 'GUI 작업 모듈을 초기화할 수 없습니다.' }
    $state = if ($UseDefault) { [Management.Automation.Runspaces.InitialSessionState]::CreateDefault() }
        else { [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2() }
    if (-not $UseDefault) {
        $modules = foreach ($name in 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility') {
            Join-Path $PSHOME "Modules\$name\$name.psd1"
        }
        $state.ImportPSModule([string[]]$modules)
    }
    foreach ($definition in $Definitions) {
        $body = $definition.Body.Extent.Text
        $entry = [Management.Automation.Runspaces.SessionStateFunctionEntry]::new($definition.Name, $body.Substring(1,$body.Length - 2))
        $state.Commands.Add($entry)
    }
    foreach ($name in 'AppVersion','EmbeddedSiteConfig','FixedSubnetMask','FixedPrefixLen','FixedDnsPrimary','FixedDnsSecond',
            'TargetWifiSSID','BackupServerIp','SupportExt','RecycleModels','DisposalModels','OldAssetRegex','NewAssetRegex',
            'RawAssetRegex','AssetCellErrorPattern','StageDir','SelfBatPath','OriginalLaunchDir','OriginalSelfPath',
            'ExcludedNicPattern','ErrorActionPreference') {
        $state.Variables.Add([Management.Automation.Runspaces.SessionStateVariableEntry]::new($name,(Get-Variable -Name $name -ValueOnly),''))
    }
    $worker = [runspacefactory]::CreateRunspace($state)
    try {
        $worker.ApartmentState = 'STA'
        $worker.ThreadOptions = 'ReuseThread'
        if ($Async) { $worker.OpenAsync() } else { $worker.Open() }
        $worker
    } catch {
        $worker.Dispose()
        throw
    }
}

function Test-AsanGuiWorkerCommand {
    param([Management.Automation.Runspaces.Runspace]$Worker)
    $required = 'Add-Type','ConvertFrom-Json','ConvertTo-Json','Get-ChildItem','Get-Item','Get-ItemProperty',
        'Get-Process','New-Item','Set-ItemProperty','Sort-Object','Start-Process','Test-Path'
    $commands = $Worker.SessionStateProxy.InvokeCommand
    foreach ($name in $required) {
        if (-not $commands.GetCommand($name, 'Cmdlet')) { return $false }
    }
    $true
}

function Start-AsanUiWorker {
    param($Definitions, [switch]$UseDefault)
    $ui = $script:AsanGui
    $ui.WorkerDefinitions = $Definitions
    $ui.WorkerUsesDefault = $UseDefault.IsPresent
    try {
        $ui.Worker = New-AsanGuiWorker $Definitions -Async -UseDefault:$UseDefault
    } catch {
        if ($UseDefault) { throw }
        Start-AsanUiWorker $Definitions -UseDefault
        return
    }
    $ui.TaskTimer.Interval = 25
    $ui.TaskTimer.Start()
    Set-AsanUiStatus '작업 환경을 준비하는 중입니다.' -Tone Working -Log
}

function Receive-AsanUiWorker {
    $ui = $script:AsanGui
    $state = $ui.Worker.RunspaceStateInfo
    if ($state.State -eq 'Opening') { return }
    $ui.TaskTimer.Stop()
    $ui.TaskTimer.Interval = 120
    try {
        if ($state.State -eq 'Opened' -and (Test-AsanGuiWorkerCommand $ui.Worker)) {
            $ui.WorkerDefinitions = $null
            Start-AsanUiRefresh
            return
        }
        if ($ui.WorkerUsesDefault) { throw "GUI 작업 환경이나 필수 PowerShell 명령을 열 수 없습니다. $($state.Reason)" }
        $ui.Worker.Dispose()
        $ui.Worker = $null
        Start-AsanUiWorker $ui.WorkerDefinitions -UseDefault
    } catch {
        $ui.StartupError = $_
        $ui.Form.Close()
    }
}

function Start-AsanUiTask {
    param([string]$Title, [string]$Operation, [hashtable]$Inputs = @{}, [scriptblock]$Complete)
    $ui = $script:AsanGui
    if ($ui.Active -or -not $ui.Worker -or $ui.Worker.RunspaceStateInfo.State -ne 'Opened') { return }
    $job = [powershell]::Create()
    $job.Runspace = $ui.Worker
    [void]$job.AddCommand($Operation).AddParameters($Inputs)
    try { $pending = $job.BeginInvoke() }
    catch { $job.Dispose(); throw }
    $ui.Active = @{ PowerShell = $job; Pending = $pending; Complete = $Complete }
    Set-AsanUiStatus $Title -Tone Working -Log
    Sync-AsanUiAction
    $ui.TaskTimer.Start()
}

function Receive-AsanUiTask {
    $ui = $script:AsanGui
    if (-not $ui -or $ui.ReceivingTask) { return }
    $job = $ui.Active
    if (-not $job) {
        if ($ui.WorkerDefinitions) { Receive-AsanUiWorker }
        return
    }
    $ui.ReceivingTask = $true
    try {
        $pendingLines = [Collections.Generic.List[string]]::new()
        foreach ($line in $job.PowerShell.Streams.Information.ReadAll()) {
            $msg = ([string]$line.MessageData).Trim()
            if ($msg) { $pendingLines.Add($msg) }
        }
        foreach ($line in $job.PowerShell.Streams.Warning.ReadAll()) {
            $msg = ([string]$line.Message).Trim()
            if ($msg) { $pendingLines.Add($msg) }
        }
        if ($pendingLines.Count -gt 0) {
            $stamp = Get-Date
            $batch = ($pendingLines | ForEach-Object { '{0:HH:mm:ss}  {1}' -f $stamp, $_ }) -join [Environment]::NewLine
            $ui.Log.AppendText($batch + [Environment]::NewLine)
            Write-Host $batch
        }
        if (-not $job.Pending.IsCompleted) { return }
        $failure = $null
        $result = $null
        try {
            $result = @($job.PowerShell.EndInvoke($job.Pending))
            if ($job.PowerShell.Streams.Error.Count) { $failure = $job.PowerShell.Streams.Error[0] }
        } catch { $failure = $_ }
        finally {
            $job.PowerShell.Dispose()
            $ui.Active = $null
            $ui.TaskTimer.Stop()
        }
        if (-not $ui.Form.IsDisposed) { Sync-AsanUiAction }
        if ($failure) { Show-AsanUiError $failure }
        else { try { & $job.Complete $result[0] } catch { Show-AsanUiError $_ } }
        if (-not $ui.Form.IsDisposed) { Sync-AsanUiAction }
    } finally {
        if ($script:AsanGui) { $script:AsanGui.ReceivingTask = $false }
    }
}

function Add-AsanUiLog {
    param([string]$Text)
    if (-not $Text.Trim()) { return }
    $log = $script:AsanGui.Log
    $line = '{0:HH:mm:ss}  {1}' -f (Get-Date), $Text.Trim()
    $log.AppendText($line + [Environment]::NewLine)
    Write-Host $line
}

function Set-AsanUiStatus {
    param([string]$Text, [string]$Tone, [switch]$Log)
    $ui = $script:AsanGui
    $singleLine = ($Text -replace '\s+', ' ').Trim()
    $ui.Status.Text = $singleLine
    $ui.Tooltip.SetToolTip($ui.Status, $Text)
    $ui.Status.ForeColor = switch ($Tone) {
        'Error' { $ui.Theme.BadInk }
        'Working' { $ui.Theme.Deep }
        default { $ui.Theme.Secondary }
    }
    if ($Log) { Add-AsanUiLog $Text }
}

function Show-AsanUiMissingConfig {
    param([string[]]$Missing)
    $ui = $script:AsanGui
    $joined = $Missing -join ', '
    $statusText = "현장 설정 누락 · $joined"
    $message = @(
        '이 작업을 실행하려면 아래 현장 설정이 필요합니다.'
        ''
        ($Missing | ForEach-Object { " · $_" })
        ''
        'Windows 환경 변수(Process/User/Machine)에 값을 설정하거나, 배치 파일과 같은 폴더에 site.local.json을 배치한 뒤 다시 실행하세요.'
    ) -join [Environment]::NewLine
    Set-AsanUiStatus $statusText -Tone Error -Log
    [void][Windows.Forms.MessageBox]::Show($ui.Form, $message, '현장 설정 필요', 'OK', 'Warning')
}

function Show-AsanUiError {
    param($Failure)
    $ui = $script:AsanGui
    $ui.NetClientInstalling = $false
    $ui.NetClientCancelState = $null
    if ($ui.RestoreJob -or $ui.WifiSetupJob) {
        $ui.RestoreJob = $ui.WifiSetupJob = $null
        $ui.WifiAuthenticating = $false
        $ui.RestoreProgress = '작업이 중단되었습니다. 상태 확인 후 다시 시도하세요.'
    }
    Set-AsanUiStatus $Failure.Exception.Message -Tone Error -Log
    Sync-AsanUiAction
    [void][Windows.Forms.MessageBox]::Show($ui.Form,$Failure.Exception.Message,'작업을 완료하지 못했습니다','OK','Error')
}

function Switch-AsanUiLog {
    param([switch]$Show)
    $ui = $script:AsanGui
    $visible = $Show -or -not $ui.LogPanel.Visible
    $ui.LogExpanded = $visible
    Update-AsanUiLogLayout
}

function Update-AsanUiLogLayout {
    $ui = $script:AsanGui
    $scale = $ui.LayoutScale
    $height = if ($ui.LogExpanded) {
        if ($ui.Tabs.SelectedIndex -eq 1) {
            [Math]::Min(96 * $scale, [Math]::Max(30 * $scale, $ui.Form.ClientSize.Height - 548 * $scale - $ui.Root.RowStyles[3].Height))
        } else { 96 * $scale }
    } else { 0 }
    $ui.Root.RowStyles[6].Height = $height
    $ui.LogPanel.Visible = $ui.LogExpanded
    $ui.LogToggle.Text = if ($ui.LogExpanded) { '상세 로그 접기' } else { '상세 로그 보기' }
}

function Sync-AsanUiAction {
    $ui = $script:AsanGui
    if (-not ($ui.Apply -and $ui.Register)) { return }
    $working = $ui.Active -or -not $ui.Worker -or $ui.WorkerDefinitions
    $ui.Form.UseWaitCursor = $working
    $busy = if ($working) { '현재 작업이 진행 중입니다. 완료 후 다시 시도하세요.' }
    $restoreLock = if ($busy) { $busy } elseif ($ui.RestoreJob) { '진행 중인 복원 단계를 먼저 완료하세요.' }
    $notReady = if (-not $ui.Info) { 'PC 정보를 불러오려면 새로고침하세요.' }
    $invalid = if ($restoreLock) { $restoreLock }
        elseif ($notReady) { $notReady }
        elseif (-not $ui.Fields.Adapter.SelectedItem) { '물리 어댑터를 장착하고 재탐색하세요.' }
        elseif ($ui.MatchStale) { '갱신된 DB로 매칭을 다시 확인하세요.' }
        elseif ($ui.RestoreMatchedIp -and $ui.Fields.Ip.Text.Trim() -ne $ui.RestoreMatchedIp) { 'IPv4가 변경되었습니다. 조회 조건을 확인하고 자산을 다시 매칭하세요.' }
        elseif ($ui.DuplicatePending) { '동일 IP의 자산을 선택하거나 DB 매칭을 건너뛰세요.' }
        elseif ($ui.Fields.Name.Text.Trim().TrimEnd('_') -notmatch '^(?![0-9]+$)[A-Za-z0-9][A-Za-z0-9-]{0,14}$') { '관리번호를 입력하세요. 문자, 숫자 및 하이픈을 사용할 수 있습니다.' }
        elseif ($ui.Fields.Group.Text.Trim() -notmatch '^[^\x00-\x20\\/:*?"<>|.,;]{1,15}$') { '유효한 작업그룹 이름을 15자 이내로 입력하세요.' }
        elseif (-not (Test-ValidIPv4 $ui.Fields.Ip.Text) -or $ui.Fields.Ip.Text.Trim() -eq '0.0.0.0') { '유효한 IPv4 주소를 입력하세요.' }
        elseif (-not (Test-ValidIPv4 $ui.Fields.Gateway.Text) -or $ui.Fields.Gateway.Text.Trim() -eq '0.0.0.0') { '유효한 게이트웨이 주소를 입력하세요.' }
    Set-AsanUiButtonState $ui.Apply $invalid
    Set-AsanUiButtonState $ui.Refresh $restoreLock
    Set-AsanUiButtonState $ui.Scan $restoreLock
    Set-AsanUiButtonState $ui.WifiSetupButton $(if ($restoreLock) { $restoreLock } elseif (-not $ui.Wifi) { '무선 어댑터를 장착하고 재탐색하세요.' })
    $ui.WifiCopyId.Visible = [bool]($ui.WifiAuthenticating -and $ui.BackupSource.Data.NetClientEmpId)
    Set-AsanUiButtonState $ui.MatchAsset $(if ($restoreLock) { $restoreLock } else { $notReady })
    Set-AsanUiButtonState $ui.BrowseBackup $(if ($restoreLock) { $restoreLock } else { $notReady })
    Set-AsanUiButtonState $ui.SaveBackup $(if ($busy) { $busy } elseif ($notReady) { $notReady }
        elseif (-not $ui.BackupInfo) { '백업 기준 어댑터 정보를 확인하세요.' }
        elseif (-not $ui.SaveLocation.SelectedItem) { '쓰기 가능한 고정 로컬 디스크를 선택하세요.' })
    $ui.BackupAdapter.Enabled = -not $busy -and $ui.BackupAdapter.Items.Count -gt 1
    Set-AsanUiButtonState $ui.UpdateDb $restoreLock
    Set-AsanUiButtonState $ui.ClearSearch $(if (-not $ui.Search.Text) { '검색어를 입력하면 지울 수 있습니다.' })
    Set-AsanUiButtonState $ui.Reset $(if ($restoreLock) { $restoreLock } elseif (-not $ui.Wired) { '유선 어댑터를 장착하고 새로고침하세요.' })
    Set-AsanUiButtonState $ui.Ping $(if ($restoreLock) { $restoreLock } elseif (-not ($ui.Wired -or $ui.Wifi)) { '물리 어댑터를 연결하고 새로고침하세요.' })
    Set-AsanUiButtonState $ui.Register $(if ($restoreLock) { $restoreLock } else { $notReady })
    if ($ui.NetClientButton) {
        $ncDisabled = if ($restoreLock) { $restoreLock } elseif (-not $ui.ActivationPassed) { '네트워크 개통 확인 후 활성화됩니다' }
        Set-AsanUiButtonState $ui.NetClientButton $ncDisabled
    }
    if ($ui.NetClientCancel) {
        $installing = [bool]$ui.NetClientInstalling
        $ui.NetClientCancel.Visible = $installing
        $ui.NetClientCancel.Enabled = $installing
        $ui.Scan.Visible = -not $installing
    }
    if ($ui.SidePanel -and -not $ui.SidePanel.Form.IsDisposed) {
        Set-AsanUiButtonState $ui.SidePanel.RetryButton $(if ($restoreLock) { $restoreLock } else { $notReady })
    }
    $ui.BackupFiles.Enabled = -not ($restoreLock -or $notReady)
    $ui.BackupCandidate.Enabled = -not $busy -and $ui.BackupCandidate.Items.Count -gt 0
    $ui.RestoreCandidate.Enabled = -not $restoreLock -and $ui.RestoreCandidate.Items.Count -gt 0
    $ui.SaveLocation.Enabled = -not ($busy -or $notReady) -and $ui.SaveLocation.Items.Count -gt 0
    foreach ($field in $ui.Fields.Values) { $field.Enabled = -not $restoreLock }
    $ui.Lookup.Enabled = -not $restoreLock
    if ($ui.RestoreProgress) {
        $ui.RestoreNotice.Text = $ui.RestoreProgress
        $ui.RestoreNotice.ForeColor = $ui.Theme.Deep
    } elseif ($ui.Fields.Adapter.SelectedItem) {
        $adapter = $ui.Fields.Adapter.SelectedItem
        $note = if ($adapter.Type -eq 'WIFI') { '무선 · 적용 전 지정 SSID 연결 확인' }
            elseif ($ui.PreferredType -eq 'WIFI' -and -not $ui.Wifi) { '무선 백업 · 어댑터를 장착하거나 유선을 선택하세요.' }
            elseif ($adapter.Nic.Status -ne 'Up') { '유선 · 랜선 연결 및 어댑터 상태를 확인하세요.' }
            else { '유선 · 링크 연결됨' }
        $ui.RestoreNotice.Text = $note
        $ui.RestoreNotice.ForeColor = if ($adapter.Nic.Status -eq 'Up') { $ui.Theme.Deep } else { $ui.Theme.WarnInk }
    } else {
        $ui.RestoreNotice.Text = '물리 어댑터를 재탐색하세요.'
        $ui.RestoreNotice.ForeColor = $ui.Theme.WarnInk
    }
    $ui.Tooltip.SetToolTip($ui.RestoreNotice, $ui.RestoreNotice.Text)
}

function Invoke-AsanUiShortcut {
    param($KeyEvent)
    $ui = $script:AsanGui
    if ($KeyEvent.Alt -and $KeyEvent.KeyCode -in 'D1','D2','D3','D4') {
        $ui.Tabs.SelectedIndex = [int]$KeyEvent.KeyCode - [int][Windows.Forms.Keys]::D1
        $KeyEvent.SuppressKeyPress = $true
        return
    }
    if ($ui.Active) { return }
    $button = if ($KeyEvent.KeyCode -eq 'F5') { $ui.Refresh }
        elseif ($KeyEvent.Alt) {
            switch ($KeyEvent.KeyCode) {
                'R' { $ui.Tabs.SelectedIndex = 1; $ui.Scan }
                'U' { $ui.Tabs.SelectedIndex = 2; $ui.UpdateDb }
                'B' { $ui.Tabs.SelectedIndex = 3; $ui.Reset }
                'C' { $ui.Tabs.SelectedIndex = 3; $ui.Register }
            }
        }
    if ($button -and $button.Enabled) { $button.PerformClick(); $KeyEvent.SuppressKeyPress = $true }
}

function Set-AsanUiBadge {
    param($Label, [string]$Text, [string]$Kind)
    $t = $script:AsanGui.Theme
    $styles = @{ Good = @($t.GoodBg,$t.Deep); Info = @($t.InfoBg,$t.InfoInk); Warning = @($t.WarnBg,$t.WarnInk); Bad = @($t.BadBg,$t.BadInk) }
    $Label.Text = $Text
    $Label.BackColor, $Label.ForeColor = $styles[$Kind]
}

function Get-AsanUiModelText {
    param($Check)
    switch ($Check.Category) {
        'RECYCLE' { "$($Check.ModelCode) · 재활용" }
        'DISPOSAL' { "$($Check.ModelCode) · 폐기·교체" }
        'OTHER' { "$($Check.ModelCode) · 기타 기종" }
        default { '관리번호 미확인' }
    }
}

function Update-AsanUiBannerState {
    $ui = $script:AsanGui
    if (-not $ui -or -not $ui.Warning) { return }
    $t = $ui.Theme
    $missing = @(Get-AsanMissingSiteSetting -Feature 'All')
    $unplugged = [bool]$ui.CableUnplugged
    $visible = $unplugged -or ($missing.Count -gt 0)
    if ($unplugged -and $missing.Count -gt 0) {
        $ui.Warning.BackColor = $t.BadBg
        if ($ui.WarningStripe) { $ui.WarningStripe.BackColor = $t.Bad }
        $ui.CableWarning.ForeColor = $t.BadInk
        $ui.CableWarning.Text = '유선 랜선 미연결 및 현장 설정 미구성 · 랜선 연결과 환경변수(또는 site.local.json)를 확인하세요.'
        $ui.Tooltip.SetToolTip($ui.CableWarning, "누락 항목: $($missing -join ', ')")
    } elseif ($unplugged) {
        $ui.Warning.BackColor = $t.BadBg
        if ($ui.WarningStripe) { $ui.WarningStripe.BackColor = $t.Bad }
        $ui.CableWarning.ForeColor = $t.BadInk
        $ui.CableWarning.Text = '유선 랜선이 연결되어 있지 않습니다. 랜선을 연결한 뒤 새로고침하세요.'
        $ui.Tooltip.SetToolTip($ui.CableWarning, $ui.CableWarning.Text)
    } elseif ($missing.Count -gt 0) {
        $ui.Warning.BackColor = $t.WarnBg
        if ($ui.WarningStripe) { $ui.WarningStripe.BackColor = $t.Orange }
        $ui.CableWarning.ForeColor = $t.WarnInk
        $ui.CableWarning.Text = '현장 설정 미구성 · 환경변수 또는 site.local.json 설정 전까지 IP 적용·Wi-Fi·Ping이 제한됩니다.'
        $ui.Tooltip.SetToolTip($ui.CableWarning, "누락 항목: $($missing -join ', ')")
    }
    $ui.Root.RowStyles[3].Height = 40 * $ui.LayoutScale * [int]$visible
    $ui.Warning.Visible = $visible
    if ($ui.FixedDnsLabel) {
        $dnsText = if ((Test-AsanSiteSettingValue -Key 'ASAN_DNS_PRIMARY' -Value $FixedDnsPrimary) -and
            (Test-AsanSiteSettingValue -Key 'ASAN_DNS_SECONDARY' -Value $FixedDnsSecond)) {
            "$FixedDnsPrimary / $FixedDnsSecond"
        } else { '미설정 (환경변수·site.local.json)' }
        $ui.FixedDnsLabel.Text = "고정 /24  ·  DNS $dnsText"
    }
    Update-AsanUiLogLayout
}

function Set-AsanUiHeaderInfo {
    param($Snapshot)
    $ui = $script:AsanGui
    $info = $Snapshot.Info
    $pending = if ($info.PendingName) { "   → $($info.PendingName) 예약" }
    $ui.Computer.Text = "$($info.ComputerName)$pending  ·  $($info.Workgroup)"
    $ui.Address.Text = "IPv4 $($info.IPAddress)  ·  GW $($info.Gateway)"
    $model = Test-AsanAssetName $info.ComputerName
    $kind = switch ($model.Category) { 'RECYCLE' { 'Good' }; 'DISPOSAL' { 'Bad' }; 'OTHER' { 'Info' }; default { 'Warning' } }
    Set-AsanUiBadge $ui.Model (Get-AsanUiModelText $model) $kind
    if ($info.IsDHCP) { Set-AsanUiBadge $ui.Dhcp 'DHCP 자동 할당' Info }
    elseif ($info.ConnectionType -eq 'UNKNOWN' -or $info.IPAddress -eq '0.0.0.0') { Set-AsanUiBadge $ui.Dhcp 'IPv4 미확인' Warning }
    else { Set-AsanUiBadge $ui.Dhcp '고정 IPv4' Good }
    $wired = if (-not $Snapshot.Wired) { '없음' } else { Get-AsanUiLinkLabel $Snapshot.Wired.Status }
    $wifi = if (-not $Snapshot.Wifi) { '없음' }
        elseif ($Snapshot.WifiStatus.Connected -and $Snapshot.WifiStatus.SSID) { $Snapshot.WifiStatus.SSID }
        else { Get-AsanUiLinkLabel $Snapshot.Wifi.Status }
    $ui.Links.Text = "유선 $wired  ·  무선 $wifi"
    $ui.Tooltip.SetToolTip($ui.Computer,$ui.Computer.Text)
    $ui.Tooltip.SetToolTip($ui.Links,$ui.Links.Text)
    $ui.CableUnplugged = [bool]($Snapshot.Wired.Status -eq 'Disconnected' -or ($info.ConnectionType -eq 'WIRED' -and $info.LinkStatus -eq 'Disconnected'))
    Update-AsanUiBannerState
}

function Get-AsanUiLinkLabel {
    param([string]$Status)
    switch ($Status) {
        'Up' { '연결됨' }
        'Disabled' { '비활성화' }
        'Disconnected' { '미연결' }
        default { $Status }
    }
}

function Set-AsanUiDbState {
    param($Db)
    $ui = $script:AsanGui
    $script:AssetByOldId = $Db.ByOldId
    $script:AssetByIp = $Db.ByIp
    $script:AssetRecords = $Db.Records
    $ui.Records = $Db.Records
    $ui.DbStatus.Text = $Db.Status
    $ui.Tooltip.SetToolTip($ui.DbStatus,$Db.Status)
    Update-AsanUiSearch
}

function Set-AsanUiComboItem {
    param($Combo, [object[]]$Items, [int]$Selected = -1)
    $Combo.BeginUpdate()
    try {
        $Combo.Items.Clear()
        if ($Items.Count) { $Combo.Items.AddRange($Items) }
        $Combo.SelectedIndex = $Selected
    } finally { $Combo.EndUpdate() }
}

function Set-AsanUiBackupList {
    param($Files)
    $ui = $script:AsanGui
    $selectedPath = $ui.BackupFiles.SelectedItem.Path
    $choices = @([pscustomobject]@{ Label = '백업 없이 수동 입력'; Path = '' })
    $choices += @(foreach ($file in $Files) {
        [pscustomobject]@{ Label = "$($file.Name)  ·  $($file.DirectoryName)"; Path = $file.FullName; Name = $file.Name }
    })
    if ($ui.BackupSource -and $ui.BackupSource.File.FullName -notin $choices.Path) {
        $file = $ui.BackupSource.File
        $choices += [pscustomobject]@{ Label = $file.FullName; Path = $file.FullName; Name = $file.Name }
    }
    $pick = 0
    for ($i = 1; $i -lt $choices.Count; $i++) {
        if ($choices[$i].Path -eq $selectedPath) { $pick = $i; break }
    }
    Set-AsanUiComboItem $ui.BackupFiles $choices $pick
}

function Get-AsanUiAdapterChoice {
    param($Devices)
    foreach ($nic in $Devices) {
        $type = Get-AdapterConnectionType $nic
        $mode = if ($type -eq 'WIFI') { '무선' } else { '유선' }
        $model = if ($nic.InterfaceDescription) { $nic.InterfaceDescription } else { '모델 확인 불가' }
        [pscustomobject]@{ Label = "[$mode] $($nic.Name) · $model · $(Get-AsanUiLinkLabel $nic.Status)"; Type = $type; Nic = $nic }
    }
}

function Set-AsanUiAdapterChoice {
    param($Devices, [switch]$PreferBackup)
    $ui = $script:AsanGui
    $combo = $ui.Fields.Adapter
    $guid = $combo.SelectedItem.Nic.InterfaceGuid
    $selected = if (-not $PreferBackup -and $guid) { @($Devices | Where-Object InterfaceGuid -eq $guid)[0] }
    if (-not $selected) {
        $selected = Get-AsanBackupAdapterRecommendation -Devices $Devices -ConnectionType $ui.PreferredType -Model $ui.PreferredModel
    }
    $options = @(Get-AsanUiAdapterChoice $Devices)
    $pick = if ($selected) { [array]::IndexOf([object[]]$options.Nic, $selected) } else { -1 }
    Set-AsanUiComboItem $combo $options $pick
}

function Read-AsanGuiBackupAdapter {
    param($Job, $ComputerInfo)
    $nic = Get-AsanGuiJobAdapter $Job
    Get-CurrentSystemNetInfo -CustomNic $nic -ComputerInfo $ComputerInfo -UseConfiguredGatewayOnly
}

function Start-AsanUiBackupAdapterRead {
    $ui = $script:AsanGui
    $nic = $ui.BackupAdapter.SelectedItem.Nic
    if ($ui.Active -or -not $nic) { return }
    $ui.BackupInfo = $null
    $ui.Preview.Rows.Clear()
    Start-AsanUiTask '선택한 백업 어댑터의 IPv4 설정을 읽는 중입니다.' 'Read-AsanGuiBackupAdapter' @{
        Job = @{ Index = [int]$nic.ifIndex; Guid = $nic.InterfaceGuid }
        ComputerInfo = $ui.Info
    } {
        param($result)
        $script:AsanGui.BackupInfo = $result
        Set-AsanUiBackupPreview
        Set-AsanUiStatus '백업 기준 어댑터를 변경했습니다.' -Log
    }
}

function Start-AsanUiRefresh {
    param([string]$WifiGuid, [string]$Status)
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob) { return }
    $ui.RefreshStatus = $Status
    Start-AsanUiTask 'PC, 어댑터 및 백업 목록을 확인하는 중입니다.' 'Get-AsanGuiSnapshot' @{
        LoadDb = (-not $ui.Info); BackupGuid = $ui.BackupAdapter.SelectedItem.Nic.InterfaceGuid; WifiGuid = $WifiGuid
    } {
        param($result)
        $ui = $script:AsanGui
        $initial = -not $ui.Info
        $ui.Info = $result.Info
        $ui.BackupInfo = if ($result.BackupInfo) { $result.BackupInfo } else { $result.Info }
        $ui.ExcludedAdapters = $result.ExcludedAdapters
        $ui.Devices = $result.Devices
        $choices = @(Get-AsanUiAdapterChoice $ui.Devices)
        $selected = @($choices | Where-Object { $_.Nic.ifIndex -eq $ui.BackupInfo.AdapterIndex })[0]
        Set-AsanUiComboItem $ui.BackupAdapter $choices ([array]::IndexOf($choices, $selected))
        $ui.Wired = $result.Wired
        $ui.Wifi = $result.Wifi
        $ui.NetClient = $result.NetClient
        if ($result.Db) { Set-AsanUiDbState $result.Db }
        Set-AsanUiHeaderInfo $result
        Set-AsanUiBackupList $result.Backups
        $destination = $ui.SaveLocation.SelectedItem.Path
        $select = if ($result.Locations.Count) { 0 } else { -1 }
        for ($i = 0; $i -lt $result.Locations.Count; $i++) {
            if ($result.Locations[$i].Path -eq $destination) { $select = $i; break }
        }
        Set-AsanUiComboItem $ui.SaveLocation $result.Locations $select
        Set-AsanUiBackupPreview
        Set-AsanUiAdapterChoice $ui.Devices
        if ($initial) {
            Initialize-AsanUiRestoreField
            for ($i = 1; $i -lt $ui.BackupFiles.Items.Count; $i++) {
                if (-not $ui.BackupFiles.Items[$i].Name.StartsWith("AsanNetBackup_$($ui.Info.ComputerName)(", 'OrdinalIgnoreCase')) {
                    $ui.BackupFiles.SelectedIndex = $i
                    $ui.Tabs.SelectedIndex = 1
                    Open-AsanUiRestoreSource
                    return
                }
            }
        }
        $status = if ($ui.RefreshStatus) { $ui.RefreshStatus } else { 'PC 상태를 확인했습니다.' }
        Set-AsanUiStatus $status -Log
    }
}

function Get-AsanUiCandidateItem {
    param($Records, [switch]$Skip)
    foreach ($record in $Records) {
        [pscustomobject]@{ Label = "$($record.OldID)  ·  $($record.NewID)  ·  $($record.Dept) / $($record.Location)"; Record = $record }
    }
    if ($Skip -and $Records.Count) { [pscustomobject]@{ Label = 'DB 매칭 건너뛰기'; Record = $null } }
}

function Format-AsanUiAssetRecord {
    param($Record)
    $replacement = if ($Record.NewID) { $Record.NewID } else { '미배정' }
    $lines = @(
        "구 관리번호   $($Record.OldID)"
        "신규 관리번호   $replacement"
        "DB IPv4   $($Record.DB_IP)"
        "구분   $($Record.WorkType)  $($Record.Shift)"
        "부서   $($Record.Dept)"
        "설치장소   $($Record.Location)"
    )
    if ($Record.ReissuedFlag) { $lines += '재출고 번호의 끝자리 _를 제거했습니다.' }
    $lines -join [Environment]::NewLine
}

function Set-AsanUiBackupPreview {
    $ui = $script:AsanGui
    $pc = $ui.BackupInfo
    $nc = $ui.NetClient
    $ui.Preview.Rows.Clear()
    $values = [ordered]@{
        '컴퓨터 이름' = $pc.ComputerName; '작업그룹' = $pc.Workgroup; '어댑터' = $pc.AdapterName; '하드웨어 모델' = $pc.AdapterModel
        'Wi-Fi SSID' = $pc.WifiSSID; '활성 DNS' = $pc.ActiveDns -join ' / '
        'IPv4' = $pc.IPAddress; '게이트웨이' = $pc.Gateway; '서브넷' = $pc.ActualSubnetMask
        'IPv4 할당' = $(if ($pc.IsDHCP) { 'DHCP' } else { '고정' }); '아산 표준 DNS' = $(if ($FixedDnsPrimary -and $FixedDnsSecond) { "$FixedDnsPrimary / $FixedDnsSecond" } else { '미설정' })
        '관리번호 1070' = $nc.NetClientAssetId; '사용부서 1085' = $nc.NetClientDept; '설치장소 1087' = $nc.NetClientLocation
        '세부위치 1089' = $nc.NetClientDetailLoc; '사번 1050' = $nc.NetClientEmpId; '사용자명 1051' = $nc.NetClientUserName
        '부서명 1053' = $nc.NetClientUserDept; 'IP 1055' = $nc.NetClientIP; '서브넷 1057' = $nc.NetClientSubnet
        '게이트웨이 1059' = $nc.NetClientGateway; 'DNS 1061' = $nc.NetClientDns; '장비번호 1063' = $nc.NetClientEquipId
    }
    if ($ui.ExcludedAdapters) {
        foreach ($category in @(@('Bluetooth','블루투스'), @('Virtual','가상'), @('VPN','VPN'), @('Other','기타'))) {
            $group = $ui.ExcludedAdapters.($category[0])
            $names = if ($group.Count) { " · $($group.Names -join ', ')" }
            $values["제외된 $($category[1])"] = "$($group.Count)개$names"
        }
    }
    foreach ($entry in $values.GetEnumerator()) {
        $value = if ($entry.Value) { [string]$entry.Value } else { '—' }
        $row = $ui.Preview.Rows.Add([object[]]@($entry.Key, $value))
        $ui.Preview.Rows[$row].Cells[1].ToolTipText = $value
    }
    $old = Get-PreferredOldAssetName $pc.ComputerName $nc.NetClientAssetId
    $ui.BackupDbMatch = Find-AssetRecord $old $pc.IPAddress
    $ui.BackupCandidate.DisplayMember = 'Label'
    Set-AsanUiComboItem $ui.BackupCandidate @(Get-AsanUiCandidateItem $ui.BackupDbMatch.Candidates)
    Set-AsanUiBackupMatch
}

function Set-AsanUiBackupMatch {
    $ui = $script:AsanGui
    $record = if ($ui.BackupDbMatch.Found) { $ui.BackupDbMatch.Record } else { $ui.BackupCandidate.SelectedItem.Record }
    $ui.BackupMatch.Text = if ($record) { Format-AsanUiAssetRecord $record }
        elseif ($ui.BackupDbMatch.Candidates.Count) { '동일 IP를 사용하는 자산이 여러 대입니다. 아래 목록에서 확인할 자산을 선택하세요.' }
        else { '현재 관리번호 또는 IPv4와 일치하는 자산이 없습니다.' }
}

function Save-AsanUiBackup {
    $ui = $script:AsanGui
    if ($ui.Active -or -not $ui.BackupInfo -or -not $ui.SaveLocation.SelectedItem) { return }
    $folder = $ui.SaveLocation.SelectedItem.Path
    $path = Join-Path $folder "AsanNetBackup_$($ui.BackupInfo.ComputerName)($($ui.BackupInfo.IPAddress)).json"
    if ([IO.File]::Exists($path) -and -not (Confirm-AsanUi '백업 덮어쓰기' "선택한 위치의 기존 백업을 덮어쓸까요?$([Environment]::NewLine)$path")) { return }
    Start-AsanUiTask '로컬 백업을 저장하는 중입니다.' 'Save-AsanNetworkBackup' @{
        cur = $ui.BackupInfo; nc6 = $ui.NetClient; SaveDir = $folder
        Inventory = @{ Devices = $ui.Devices; Excluded = $ui.ExcludedAdapters }
    } {
        param($saved)
        Set-AsanUiStatus "백업 저장 완료 · $saved" -Log
        Start-AsanUiTask '저장된 백업 목록을 갱신하는 중입니다.' 'Get-AsanGuiBackupList' @{} {
            param($result)
            Set-AsanUiBackupList $result.Files
            Set-AsanUiStatus '백업 JSON을 저장했습니다.' -Log
        }
    }
}

function Get-AsanGuiBackupList {
    [pscustomobject]@{ Files = @(Get-AsanBackupJsonFile | Sort-Object LastWriteTime -Descending) }
}

function Open-AsanUiRestoreSource {
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob) { return }
    $path = $ui.BackupFiles.SelectedItem.Path
    if ($path) { Start-AsanUiBackupRead $path }
    else {
        $ui.BackupSource = $null
        Initialize-AsanUiRestoreField
    }
}

function Select-AsanUiFile {
    param([string]$Title, [string]$Filter, [switch]$Multi)
    $dialog = [Windows.Forms.OpenFileDialog]::new()
    try {
        $dialog.Title = $Title
        $dialog.Filter = $Filter
        $dialog.Multiselect = $Multi
        $dialog.RestoreDirectory = $true
        $dialog.CheckFileExists = $true
        if ($dialog.ShowDialog($script:AsanGui.Form) -eq 'OK') { $dialog.FileNames }
    } finally { $dialog.Dispose() }
}

function Open-AsanUiBackupDialog {
    if ($script:AsanGui.Active -or $script:AsanGui.RestoreJob) { return }
    $path = @(Select-AsanUiFile '로컬 백업 JSON 선택' '백업 JSON (*.json)|*.json')[0]
    if ($path) { Start-AsanUiBackupRead $path }
}

function Start-AsanUiBackupRead {
    param([string]$Path)
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob) { return }
    $ui.BackupSource = $null
    $ui.BackupFiles.SelectedIndex = 0
    Initialize-AsanUiRestoreField
    Start-AsanUiTask '선택한 백업 JSON을 읽는 중입니다.' 'Read-AsanGuiBackupFile' @{ Path = $Path } {
        param($result)
        $ui = $script:AsanGui
        $ui.BackupSource = $result
        $match = @($ui.BackupFiles.Items | Where-Object { $_.Path -eq $result.File.FullName })[0]
        if (-not $match) {
            $match = [pscustomobject]@{ Label = $result.File.FullName; Path = $result.File.FullName; Name = $result.File.Name }
            [void]$ui.BackupFiles.Items.Add($match)
        }
        $ui.BackupFiles.SelectedItem = $match
        Initialize-AsanUiRestoreField
        Set-AsanUiStatus "백업 불러오기 완료 · $($result.File.Name)" -Log
    }
}

function Initialize-AsanUiRestoreField {
    $ui = $script:AsanGui
    $data = if ($ui.BackupSource) { $ui.BackupSource.Data } else { $ui.Info }
    $ui.NetClientResult = $null
    $ui.RestoreProgress = ''
    $ui.PreferredType = if ($data.ConnectionType -in 'WIFI', 'WIRED') { ([string]$data.ConnectionType).ToUpperInvariant() }
        elseif ($data.OldAdapter -match '(?i)wi-?fi|wireless|wlan|무선') { 'WIFI' }
        else { 'WIRED' }
    $ui.PreferredModel = [string]$data.OldAdapterModel
    $ui.RestoreOldName = Get-PreferredOldAssetName $data.ComputerName $data.NetClientAssetId
    $ui.Lookup.Text = if (([string]$data.ComputerName).Trim().TrimEnd('_') -eq $ui.RestoreOldName) { [string]$data.ComputerName } else { [string]$ui.RestoreOldName }
    $ui.Fields.Group.Text = if ($data.Workgroup) { [string]$data.Workgroup } else { 'WORKGROUP' }
    $ui.AutoGateway = $true
    $ui.GatewayHint = [string]$data.Gateway
    $ui.Fields.Ip.Text = if ($data.IPAddress -ne '0.0.0.0') { [string]$data.IPAddress }
    Set-AsanUiGatewaySuggestion
    Set-AsanUiAdapterChoice $ui.Devices -PreferBackup
    Find-AsanUiRestoreMatch -Source
}

function Set-AsanUiGatewaySuggestion {
    $ui = $script:AsanGui
    if ($ui.AutoGateway) {
        $ui.SuggestingGateway = $true
        try {
            $ui.Fields.Gateway.Text = if (Test-ValidIPv4 $ui.Fields.Ip.Text) {
                Get-GatewayFromIP $ui.Fields.Ip.Text.Trim() $ui.GatewayHint
            } else { '' }
        } finally { $ui.SuggestingGateway = $false }
    }
    Sync-AsanUiAction
}

function Find-AsanUiRestoreMatch {
    param([switch]$Source)
    $ui = $script:AsanGui
    $ui.RestoreProgress = ''
    $ui.MatchStale = $false
    $lookup = $ui.Lookup.Text.Trim()
    $ui.LookupNormalized = $lookup.EndsWith('_')
    $query = $lookup.TrimEnd('_').ToUpperInvariant()
    $ui.Lookup.Text = $query
    $ip = $ui.Fields.Ip.Text
    $ui.LookupIpOnly = Test-ValidIPv4 $query
    if ($ui.LookupIpOnly) {
        $ip = $query
        $query = ''
        $ui.Fields.Ip.Text = $ip
    } elseif ($Source -and $ui.BackupSource -and $query -ne ([string]$ui.BackupSource.Data.ComputerName).Trim().TrimEnd('_')) {
        $ip = ''
    }
    $ui.RestoreBaseName = if ($query) { $query } else { $ui.RestoreOldName }
    $ui.RestoreDbMatch = Find-AssetRecord -OldId $query -IpAddress $ip
    $ui.RestoreMatchedIp = if ($ui.RestoreDbMatch.MatchBy -eq 'IP주소') { $ip.Trim() }
    $ui.DuplicatePending = $ui.RestoreDbMatch.Candidates.Count -gt 0
    $ui.RestoreCandidate.DisplayMember = 'Label'
    Set-AsanUiComboItem $ui.RestoreCandidate @(Get-AsanUiCandidateItem $ui.RestoreDbMatch.Candidates -Skip)
    Set-AsanUiRestoreMatch
}

function Set-AsanUiRestoreMatch {
    $ui = $script:AsanGui
    $match = $ui.RestoreDbMatch
    $pick = $ui.RestoreCandidate.SelectedItem
    $ui.DuplicatePending = $match.Candidates.Count -gt 0 -and -not $pick
    $record = if ($match.Found) { $match.Record } else { $pick.Record }
    $ui.RestoreRecord = $record
    $orig = $ui.RestoreBaseName
    if ($record -and ($pick -or $ui.LookupIpOnly -or -not (Test-AsanAssetName $orig).IsValidFormat)) { $orig = $record.OldID }
    $ui.RestoreModel = Test-AsanAssetName $orig
    if ($record -and (-not (Test-ValidIPv4 $ui.Fields.Ip.Text) -or $ui.Fields.Ip.Text -eq '0.0.0.0') -and (Test-ValidIPv4 $record.DB_IP)) {
        $ui.Fields.Ip.Text = $record.DB_IP
    }
    $lines = @((Get-AsanUiModelText $ui.RestoreModel))
    if ($ui.BackupSource) {
        $mode = if ($ui.PreferredType -eq 'WIFI') { '무선' } else { '유선' }
        $allocation = if ($ui.BackupSource.Data.IsDHCP) { ' · DHCP' }
        $lines += "원본 $($ui.BackupSource.Data.ComputerName)$allocation"
        $model = if ($ui.PreferredModel) { " · $($ui.PreferredModel)" }
        $lines += "백업 어댑터 $mode$model"
    }
    if ($ui.LookupNormalized) { $lines += '입력한 관리번호의 끝자리 _를 제거했습니다.' }
    $lines += if ($record) { Format-AsanUiAssetRecord $record }
        elseif ($ui.DuplicatePending) { '동일 IP의 자산이 여러 대입니다. 부서 및 위치를 확인한 뒤 자산을 선택하세요.' }
        elseif ($pick) { 'DB 매칭을 건너뛰었습니다. 적용값을 직접 확인하세요.' }
        else { '일치하는 자산이 없습니다. 적용값을 직접 확인하세요.' }
    $ui.RestoreMatch.Text = $lines -join [Environment]::NewLine
    $modes = @()
    if ($record.NewID) { $modes += 'DB 신규 관리번호 적용' }
    if ($ui.RestoreModel.Category -eq 'RECYCLE') { $modes += '업그레이드 · 기존 관리번호 유지' }
    elseif ($ui.RestoreModel.Category -eq 'OTHER') { $modes += '기존 관리번호 유지' }
    $modes += '본체 교체 · 신규 관리번호 직접 입력'
    Set-AsanUiComboItem $ui.Fields.WorkType $modes 0
    Set-AsanUiTargetName
}

function Set-AsanUiTargetName {
    $ui = $script:AsanGui
    $ui.Fields.Name.Text = switch -Wildcard ($ui.Fields.WorkType.SelectedItem) {
        'DB 신규*' { $ui.RestoreRecord.NewID }
        '*관리번호 유지' { $ui.RestoreModel.Normalized }
        default { '' }
    }
    Sync-AsanUiAction
    if ($ui.SidePanel -and -not $ui.SidePanel.Form.IsDisposed) { Update-AsanUiNetClientSidePanel }
}

function Update-AsanUiSearch {
    $ui = $script:AsanGui
    $query = $ui.Search.Text.Trim().TrimEnd('_')
    $comparison = [StringComparison]::OrdinalIgnoreCase
    $rows = if ($query) {
        @(foreach ($record in $ui.Records) {
            if (([string]$record.OldID).IndexOf($query,$comparison) -ge 0 -or ([string]$record.NewID).IndexOf($query,$comparison) -ge 0 -or
                ([string]$record.DB_IP).IndexOf($query,$comparison) -ge 0) { $record }
        })
    } else { $ui.Records }
    $ui.DbGrid.Tag = @($rows)
    $ui.DbGrid.RowCount = $ui.DbGrid.Tag.Count
    $ui.DbGrid.Invalidate()
    $ui.SearchStatus.Text = if ($ui.DbGrid.RowCount) { "$($ui.DbGrid.RowCount)건" }
        elseif (-not $ui.Records.Count) { '자산 DB가 비어 있습니다. CSV 또는 XLSX로 갱신할 수 있습니다.' }
        else { '검색 조건과 일치하는 자산이 없습니다.' }
}

function Open-AsanUiDbDialog {
    if ($script:AsanGui.Active -or $script:AsanGui.RestoreJob) { return }
    $paths = @(Select-AsanUiFile '자산 DB 작업표 선택' '자산 작업표 (*.csv;*.xlsx)|*.csv;*.xlsx|CSV (*.csv)|*.csv|Excel (*.xlsx)|*.xlsx' -Multi)
    if (-not $paths.Count) { return }
    if ($paths.Count -gt 1 -and @($paths | Where-Object { [IO.Path]::GetExtension($_) -ieq '.xlsx' }).Count) {
        Set-AsanUiStatus 'XLSX는 한 개만 선택하세요. CSV는 주간·야간 파일을 함께 선택할 수 있습니다.' -Tone Error
        return
    }
    $target = if (Test-FixedAssetDbPath $script:OriginalSelfPath) { '원본 배치를 백업하고 내장 DB를 갱신합니다.' }
        else { '고정 로컬 바탕화면에 내장 DB를 갱신한 새 배치를 저장합니다.' }
    if (-not (Confirm-AsanUi '자산 DB 갱신' "$target 계속할까요?")) { return }
    Start-AsanUiTask '작업표를 읽고 내장 DB를 갱신하는 중입니다.' 'Update-AsanGuiDbFile' @{ Paths = $paths } {
        param($result)
        if (-not $result) { return }
        Set-AsanUiDbState $result.Db
        if ($script:AsanGui.Info) {
            Set-AsanUiBackupPreview
            $script:AsanGui.MatchStale = $true
            $script:AsanGui.RestoreMatch.Text = 'DB가 갱신되었습니다. 적용값을 검토하려면 DB 매칭을 다시 실행하세요.'
        }
        if ($result.Saved.BackupPath) { Add-AsanUiLog "원본 백업 · $($result.Saved.BackupPath)" }
        Set-AsanUiStatus "자산 DB 갱신 완료 · $($result.Saved.Path)" -Log
    }
}

function Confirm-AsanUi {
    param([string]$Title,[string]$Message)
    [Windows.Forms.MessageBox]::Show($script:AsanGui.Form,$Message,$Title,'YesNo','Question','Button2') -eq 'Yes'
}

function Copy-AsanUiText {
    param([string]$Text, $Button)
    if (-not $Text) { return }
    [Windows.Forms.Clipboard]::SetText($Text)
    $Button.Text = '복사됨'
    $Button.Tag.CopyTimer.Stop()
    $Button.Tag.CopyTimer.Start()
    Set-AsanUiStatus '클립보드에 복사했습니다.'
}

function Add-AsanUiCopyFeedback {
    param($Button, $Timers)
    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 1500
    $timer.Tag = @{ Button = $Button; Caption = $Button.Text }
    $timer.Add_Tick({
        param($src)
        $src.Stop()
        $src.Tag.Button.Text = $src.Tag.Caption
    })
    $Button.Tag.CopyTimer = $timer
    $Timers.Add($timer)
}

function New-AsanUiDialog {
    param([string]$Title, [int]$Height)
    $ui = $script:AsanGui
    $dialog = [Windows.Forms.Form]::new()
    $dialog.SuspendLayout()
    $dialog.Text = $Title
    $dialog.StartPosition = 'CenterParent'
    $dialog.Font = $ui.FontBody
    $dialog.BackColor = $ui.Theme.Canvas
    $dialog.ShowInTaskbar = $false
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.AutoScaleDimensions = [Drawing.SizeF]::new(96,96)
    $dialog.AutoScaleMode = 'Dpi'
    $dialog.ClientSize = [Drawing.Size]::new(650,$Height)
    $dialog
}

function Show-AsanUiDecision {
    param([string]$Title,[string]$Message,[Collections.Specialized.OrderedDictionary]$Options,[string]$CopyText)
    $ui = $script:AsanGui
    $dialog = New-AsanUiDialog $Title 242
    $timers = [Collections.Generic.List[Windows.Forms.Timer]]::new()
    try {
        $card = New-AsanUiCard 1 @(35,-100,39,34) @(-100)
        $card.Margin = [Windows.Forms.Padding]::new(0)
        $titleLabel = New-AsanUiLabel $Title -Bold
        $titleLabel.ForeColor = $ui.Theme.Deep
        if ($CopyText) {
            $titleLabel.BackColor = $ui.Theme.BadBg
            $titleLabel.ForeColor = $ui.Theme.BadInk
            $titleLabel.Padding = [Windows.Forms.Padding]::new(10,0,10,0)
        }
        $card.Controls.Add($titleLabel,0,0)
        $messagePanel = New-AsanUiTextPanel
        $messagePanel.Text.Text = $Message
        $card.Controls.Add($messagePanel.Panel,0,1)
        $row = New-AsanUiFlow -Right
        foreach ($choice in $Options.GetEnumerator()) {
            $button = New-AsanUiButton $choice.Value {} $(if ($choice.Key -eq 'Cancel') { 'Secondary' } else { 'Soft' })
            $button.DialogResult = [Windows.Forms.DialogResult]$choice.Key
            $row.Controls.Add($button)
            if ($choice.Key -eq 'Cancel') { $dialog.CancelButton = $button }
        }
        $card.Controls.Add($row,0,2)
        if ($CopyText) {
            $copy = New-AsanUiButton '보고 정보 복사' { param($control) Copy-AsanUiText $control.Tag.Copy $control }
            $copy.Tag.Copy = $CopyText
            Add-AsanUiCopyFeedback $copy $timers
            $tools = New-AsanUiFlow
            $tools.Controls.Add($copy)
            $card.Controls.Add($tools,0,3)
        } else { $card.RowStyles[3].Height = 0 }
        $dialog.Controls.Add($card)
        $dialog.Add_Shown({ param($src) if ($src.CancelButton) { $src.CancelButton.Select() } })
        $dialog.ResumeLayout($true)
        return $dialog.ShowDialog($ui.Form)
    } finally {
        foreach ($timer in $timers) { $timer.Dispose() }
        $dialog.Dispose()
    }
}

function Get-AsanUiNetClientContext {
    $ui = $script:AsanGui
    $src = if ($ui.BackupSource -and $ui.BackupSource.Data) { $ui.BackupSource.Data }
        elseif ($ui.Registration -and $ui.Registration.PSObject.Properties['SourceData'] -and $ui.Registration.SourceData) { $ui.Registration.SourceData }
        else { $ui.NetClient }
    $ncLive = $ui.NetClient
    $rec = $ui.RestoreRecord

    $fieldName = if ($ui.Fields.Name) { $ui.Fields.Name.Text.Trim().TrimEnd('_').ToUpperInvariant() } else { '' }
    $assetId = if ($ui.Registration -and $ui.Registration.Name) { ([string]$ui.Registration.Name).Trim().TrimEnd('_').ToUpperInvariant() }
        elseif ($fieldName -and $fieldName -match '^(?![0-9]+$)[A-Za-z0-9][A-Za-z0-9-]{0,14}$') { $fieldName }
        elseif ($rec -and $rec.NewID) { ([string]$rec.NewID).Trim().TrimEnd('_').ToUpperInvariant() }
        elseif ($ui.Info -and $ui.Info.PendingName) { ([string]$ui.Info.PendingName).Trim().TrimEnd('_').ToUpperInvariant() }
        elseif ($ui.Info -and $ui.Info.ComputerName) { ([string]$ui.Info.ComputerName).Trim().TrimEnd('_').ToUpperInvariant() }
        else { '' }

    $empId = if ($src -and $src.NetClientEmpId) { [string]$src.NetClientEmpId }
        elseif ($ui.Registration -and $ui.Registration.EmpId) { [string]$ui.Registration.EmpId }
        elseif ($ncLive -and $ncLive.NetClientEmpId) { [string]$ncLive.NetClientEmpId }
        else { '' }
    $userName = if ($src -and $src.PSObject.Properties['NetClientUserName'] -and $src.NetClientUserName) { [string]$src.NetClientUserName }
        elseif ($ncLive -and $ncLive.PSObject.Properties['NetClientUserName'] -and $ncLive.NetClientUserName) { [string]$ncLive.NetClientUserName }
        else { '' }
    $dept = if ($src -and $src.PSObject.Properties['NetClientDept'] -and $src.NetClientDept) { [string]$src.NetClientDept }
        elseif ($rec -and $rec.Dept) { [string]$rec.Dept }
        elseif ($ncLive -and $ncLive.PSObject.Properties['NetClientDept'] -and $ncLive.NetClientDept) { [string]$ncLive.NetClientDept }
        else { '' }
    $userDept = if ($src -and $src.PSObject.Properties['NetClientUserDept'] -and $src.NetClientUserDept) { [string]$src.NetClientUserDept }
        elseif ($src -and $src.PSObject.Properties['NetClientDept'] -and $src.NetClientDept) { [string]$src.NetClientDept }
        elseif ($ncLive -and $ncLive.PSObject.Properties['NetClientUserDept'] -and $ncLive.NetClientUserDept) { [string]$ncLive.NetClientUserDept }
        else { '' }
    $location = if ($src -and $src.PSObject.Properties['NetClientLocation'] -and $src.NetClientLocation) { [string]$src.NetClientLocation }
        elseif ($rec -and $rec.Location) { [string]$rec.Location }
        elseif ($ncLive -and $ncLive.PSObject.Properties['NetClientLocation'] -and $ncLive.NetClientLocation) { [string]$ncLive.NetClientLocation }
        else { '' }
    $detailLoc = if ($src -and $src.NetClientDetailLoc) { [string]$src.NetClientDetailLoc }
        elseif ($ui.Registration -and $ui.Registration.DetailLocation) { [string]$ui.Registration.DetailLocation }
        elseif ($ncLive -and $ncLive.NetClientDetailLoc) { [string]$ncLive.NetClientDetailLoc }
        else { '' }
    $equipId = if ($src -and $src.PSObject.Properties['NetClientEquipId'] -and $src.NetClientEquipId) { [string]$src.NetClientEquipId }
        elseif ($ncLive -and $ncLive.PSObject.Properties['NetClientEquipId'] -and $ncLive.NetClientEquipId) { [string]$ncLive.NetClientEquipId }
        else { '' }

    $ipVal = if ($ui.Fields.Ip -and (Test-ValidIPv4 $ui.Fields.Ip.Text) -and $ui.Fields.Ip.Text.Trim() -ne '0.0.0.0') { $ui.Fields.Ip.Text.Trim() }
        elseif ($src -and $src.PSObject.Properties['IPAddress'] -and $src.IPAddress -and $src.IPAddress -ne '0.0.0.0') { [string]$src.IPAddress }
        elseif ($ui.Info -and $ui.Info.IPAddress -and $ui.Info.IPAddress -ne '0.0.0.0') { [string]$ui.Info.IPAddress }
        else { '' }
    $gwVal = if ($ui.Fields.Gateway -and (Test-ValidIPv4 $ui.Fields.Gateway.Text) -and $ui.Fields.Gateway.Text.Trim() -ne '0.0.0.0') { $ui.Fields.Gateway.Text.Trim() }
        elseif ($src -and $src.PSObject.Properties['Gateway'] -and $src.Gateway -and $src.Gateway -ne '0.0.0.0') { [string]$src.Gateway }
        elseif ($ui.Info -and $ui.Info.Gateway -and $ui.Info.Gateway -ne '0.0.0.0') { [string]$ui.Info.Gateway }
        else { '' }
    $dnsVal = if ($FixedDnsPrimary -and $FixedDnsSecond) { "$FixedDnsPrimary, $FixedDnsSecond" }
        elseif ($FixedDnsPrimary) { $FixedDnsPrimary }
        else { '' }
    $netRefParts = @($ipVal, $gwVal, $dnsVal) | Where-Object { $_ }
    $netRef = $netRefParts -join ' / '

    $items = @(
        [pscustomobject]@{ Order = 0; Id = 1070; Label = '신규 관리번호 1070'; Value = $assetId.Trim();   Normalize = $true;  IsRef = $false }
        [pscustomobject]@{ Order = 1; Id = 1050; Label = '사번 1050';          Value = $empId.Trim();     Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 2; Id = 1051; Label = '사용자명 1051';      Value = $userName.Trim();  Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 3; Id = 1085; Label = '사용부서 1085';      Value = $dept.Trim();      Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 4; Id = 1053; Label = '부서명 1053';        Value = $userDept.Trim();  Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 5; Id = 1087; Label = '설치장소 1087';      Value = $location.Trim();  Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 6; Id = 1089; Label = '세부위치 1089';      Value = $detailLoc.Trim(); Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 7; Id = 1063; Label = '장비번호 1063';      Value = $equipId.Trim();   Normalize = $false; IsRef = $false }
        [pscustomobject]@{ Order = 8; Id = 0;    Label = 'IP · GW · DNS 참고'; Value = $netRef.Trim();    Normalize = $false; IsRef = $true  }
    )

    $fieldMap = @{}
    foreach ($item in $items) {
        if (-not $item.IsRef -and $item.Value) {
            $fieldMap[[int]$item.Id] = $item.Value
        }
    }

    [pscustomobject]@{
        Items    = $items
        FieldMap = $fieldMap
    }
}

function Update-AsanUiNetClientSidePanel {
    $ui = $script:AsanGui
    if (-not $ui -or -not $ui.SidePanel -or $ui.SidePanel.Form.IsDisposed) { return }
    $panel = $ui.SidePanel
    $t = $ui.Theme
    $ctx = Get-AsanUiNetClientContext
    $result = $ui.NetClientResult

    $autoCount = 0
    $manualCount = 0
    $enriched = @(foreach ($item in $ctx.Items) {
        $hasValue = -not [string]::IsNullOrWhiteSpace($item.Value)
        $isAuto = $false
        if (-not $item.IsRef -and $hasValue -and $result -and $result.AutoFilled -and $result.AutoFilled.ContainsKey([int]$item.Id)) {
            if ([string]$result.AutoFilled[[int]$item.Id] -ceq $item.Value) { $isAuto = $true }
        }
        $state = if ($item.IsRef) { 'Reference' }
            elseif ($isAuto) { 'AutoFilled' }
            elseif ($hasValue) { 'ManualRequired' }
            else { 'Empty' }
        if ($state -eq 'AutoFilled') { $autoCount++ }
        elseif ($state -eq 'ManualRequired') { $manualCount++ }

        $sortGroup = switch ($state) {
            'ManualRequired' { 0 }
            'AutoFilled'     { 1 }
            'Empty'          { 2 }
            default          { 3 }
        }
        [pscustomobject]@{
            SortGroup = $sortGroup
            Order     = $item.Order
            Id        = $item.Id
            Label     = $item.Label
            Value     = $item.Value
            Normalize = $item.Normalize
            IsRef     = $item.IsRef
            State     = $state
        }
    })

    $sorted = @($enriched | Sort-Object SortGroup, Order)
    $panel.SummaryLabel.Text = "자동 입력 완료 $($autoCount)건 · 수동 확인/입력 필요 $($manualCount)건"
    $ui.Tooltip.SetToolTip($panel.SummaryLabel, $panel.SummaryLabel.Text)
    if ($manualCount -gt 0) {
        $panel.SummaryBar.BackColor = $t.WarnBg
        $panel.SummaryStripe.BackColor = $t.Orange
        $panel.SummaryLabel.ForeColor = $t.WarnInk
    } else {
        $panel.SummaryBar.BackColor = $t.GoodBg
        $panel.SummaryStripe.BackColor = $t.Primary
        $panel.SummaryLabel.ForeColor = $t.Deep
    }

    for ($i = 0; $i -lt $panel.Slots.Count; $i++) {
        $slot = $panel.Slots[$i]
        $entry = $sorted[$i]
        $slot.Caption.Text = $entry.Label
        $slot.CopyBtn.Tag.Normalize = [bool]$entry.Normalize
        $slot.ValueBox.ReadOnly = [bool]($entry.Id -ne 1070 -or $ui.Registration)
        if ($slot.ValueBox.Text -cne $entry.Value) {
            $slot.ValueBox.Text = $entry.Value
        }
        $ui.Tooltip.SetToolTip($slot.ValueBox, $(if ($entry.Value) { $entry.Value } else { '백업 또는 입력된 값이 없습니다.' }))

        $emptyVal = -not $entry.Value.Trim().TrimEnd('_')
        Set-AsanUiButtonState $slot.CopyBtn $(if ($emptyVal) { '복사할 등록 값이 없습니다.' })

        if ($entry.State -eq 'AutoFilled') {
            $slot.Badge.Text = '자동입력됨'
            $slot.Badge.BackColor = $t.GoodBg
            $slot.Badge.ForeColor = $t.Deep
            $slot.Stripe.BackColor = $t.Primary
            $slot.Inner.BackColor = $t.White
            $slot.Card.BackColor = $t.White
        } elseif ($entry.State -eq 'ManualRequired') {
            $slot.Badge.Text = '수동입력'
            $slot.Badge.BackColor = $t.WarnBg
            $slot.Badge.ForeColor = $t.WarnInk
            $slot.Stripe.BackColor = $t.Orange
            $slot.Inner.BackColor = $t.White
            $slot.Card.BackColor = $t.White
        } elseif ($entry.State -eq 'Reference') {
            $slot.Badge.Text = '수동입력'
            $slot.Badge.BackColor = $t.InfoBg
            $slot.Badge.ForeColor = $t.InfoInk
            $slot.Stripe.BackColor = $t.GoodBorder
            $slot.Inner.BackColor = $t.White
            $slot.Card.BackColor = $t.White
        } else {
            $slot.Badge.Text = '수동입력'
            $slot.Badge.BackColor = $t.Disabled
            $slot.Badge.ForeColor = $t.Muted
            $slot.Stripe.BackColor = $t.Border
            $slot.Inner.BackColor = $t.Alternate
            $slot.Card.BackColor = $t.Alternate
        }
    }
    Sync-AsanUiAction
}

function Show-AsanUiNetClientSidePanel {
    param([Drawing.Rectangle]$WorkingArea = [Drawing.Rectangle]::Empty)
    $ui = $script:AsanGui
    if (-not $ui -or $ui.Form.IsDisposed) { return $null }
    if (-not $ui.SidePanel -or $ui.SidePanel.Form.IsDisposed) {
        $ui.SidePanel = New-AsanUiNetClientSidePanel
    }
    Update-AsanUiNetClientSidePanel
    Set-AsanUiSidePanelBounds -SideForm $ui.SidePanel.Form -WorkingArea $WorkingArea
    if (-not $ui.SidePanel.Form.Visible) {
        $ui.SidePanel.Form.Show()
    } else {
        if ($ui.SidePanel.Form.WindowState -eq 'Minimized') { $ui.SidePanel.Form.WindowState = 'Normal' }
        $ui.SidePanel.Form.BringToFront()
    }
    return $ui.SidePanel.Form
}

function Show-AsanUiRegistration {
    [void](Show-AsanUiNetClientSidePanel)
}

function Select-AsanUiNetClientInstaller {
    @(Select-AsanUiFile 'NetClient6 설치 파일 선택' 'NetClient6 설치 파일 (n6iclient*.exe)|n6iclient*.exe|실행 파일 (*.exe)|*.exe')[0]
}

function Confirm-AsanUiNetClientExisting {
    param([bool]$IsRunning)
    $message = if ($IsRunning) {
        '이미 NetClient6가 실행 중입니다. 재설치하지 않고 바로 자동 입력으로 이어갈까요?'
    } else {
        '이 PC에 이미 NetClient6가 설치되어 있습니다. 창을 실행해 바로 자동 입력으로 이어갈까요?'
    }
    $options = [ordered]@{ Cancel = '취소'; Retry = '재설치 후 자동입력'; Yes = '바로 자동입력' }
    Show-AsanUiDecision 'NetClient6 감지' $message $options
}

function Start-AsanUiNetClientSetup {
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob -or -not $ui.ActivationPassed) { return }
    Start-AsanUiTask 'NetClient6 상태 및 설치 파일을 확인하는 중입니다.' 'Get-AsanGuiNetClientPlan' @{} {
        param($plan)
        $ui = $script:AsanGui
        $skipInstall = $false
        if ($plan.Window.IsRunning -or $plan.Window.InstalledExe) {
            $choice = Confirm-AsanUiNetClientExisting -IsRunning:([bool]$plan.Window.IsRunning)
            if ($choice -eq 'Cancel') {
                Set-AsanUiStatus 'NetClient6 작업을 취소했습니다.' -Log
                return
            }
            if ($choice -eq 'Yes') { $skipInstall = $true }
        }
        if ($skipInstall) {
            Start-AsanUiNetClientAutofill
            return
        }
        $installer = $plan.Installer
        if (-not $installer) { $installer = Select-AsanUiNetClientInstaller }
        if (-not $installer) {
            Set-AsanUiStatus 'NetClient6 설치 파일을 선택하지 않았습니다.' -Log
            return
        }
        Start-AsanUiNetClientAutofill -InstallerPath $installer
    }
}

function Start-AsanUiNetClientAutofill {
    param([string]$InstallerPath = '')
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob) { return }
    $ctx = Get-AsanUiNetClientContext
    $skipInstall = -not [bool]$InstallerPath
    $cancelState = [hashtable]::Synchronized(@{ Cancelled = $false })
    $ui.NetClientCancelState = $cancelState
    $ui.NetClientInstalling = $true
    $title = if ($skipInstall) {
        'NetClient6 창을 확인하고 등록 정보를 자동 입력하는 중입니다.'
    } else {
        'NetClient6 설치 완료 및 창 출현을 기다리는 중입니다.'
    }
    Start-AsanUiTask $title 'Invoke-AsanNetClientInstallAndAutofill' @{
        InstallerPath  = $InstallerPath
        SkipInstall    = $skipInstall
        FieldValues    = $ctx.FieldMap
        TimeoutSeconds = 90
        CancelState    = $cancelState
    } {
        param($result)
        Complete-AsanUiNetClientAutofill $result
    }
}

function Stop-AsanUiNetClientSetup {
    $ui = $script:AsanGui
    if ($ui.NetClientCancelState) {
        $ui.NetClientCancelState['Cancelled'] = $true
        Set-AsanUiStatus 'NetClient6 자동입력 대기를 취소하는 중입니다.' -Tone Working -Log
    }
}

function Complete-AsanUiNetClientAutofill {
    param($Result)
    $ui = $script:AsanGui
    $ui.NetClientInstalling = $false
    $ui.NetClientCancelState = $null
    $ui.NetClientResult = $Result
    switch ($Result.Status) {
        'Completed' {
            Set-AsanUiStatus "NetClient6 자동 입력 완료 $($Result.AutoFilled.Count)건 · 수동 확인 $($Result.ManualRequired.Count)건" -Log
        }
        'Cancelled' {
            Set-AsanUiStatus 'NetClient6 자동입력 대기를 취소했습니다. 보조 창에서 값을 복사할 수 있습니다.' -Log
        }
        default {
            Set-AsanUiStatus 'NetClient6 창을 확인하지 못했습니다. 보조 창에서 복사하거나 다시 시도해 주세요.' -Tone Error -Log
        }
    }
    Sync-AsanUiAction
    [void](Show-AsanUiNetClientSidePanel)
}

function Select-AsanUiWifiInstaller {
    @(Select-AsanUiFile '무선 자동설정 파일 선택' '무선 자동설정 (*.exe, *.xml)|WiFi(ASAN)_자동설정.exe;자동설정.exe;*자동설정*.exe;Wi-Fi-ASAN.xml')[0]
}

function Start-AsanUiWifiSetup {
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob -or -not $ui.Wifi) { return }
    $missing = @(Get-AsanMissingSiteSetting -Feature Wifi)
    if ($missing.Count) {
        Show-AsanUiMissingConfig -Missing $missing
        return
    }
    $selected = $ui.Fields.Adapter.SelectedItem
    $nic = if ($selected.Type -eq 'WIFI') { $selected.Nic } else { $ui.Wifi }
    $ui.WifiSetupJob = @{ Index = [int]$nic.ifIndex; Guid = $nic.InterfaceGuid; Type = 'WIFI' }
    $ui.RestoreProgress = ''
    Start-AsanUiTask '무선 자동설정 파일을 찾는 중입니다.' 'Find-AsanWifiSetupExe' @{ AllowProfile = $true } {
        param($installer)
        $ui = $script:AsanGui
        if (-not $installer) { $installer = Select-AsanUiWifiInstaller }
        if (-not $installer) {
            $ui.WifiSetupJob = $null
            Set-AsanUiStatus '무선 자동설정 파일을 선택하지 않았습니다.' -Log
            return
        }
        $ui.RestoreProgress = '무선 어댑터를 활성화하고 지정 SSID 연결을 시도하는 중입니다.'
        Start-AsanUiTask $ui.RestoreProgress 'Get-AsanGuiLinkGate' @{
            Job = $ui.WifiSetupJob; PrepareWifi = $true; Installer = $installer
        } {
            param($result)
            $ui = $script:AsanGui
            if ($result.Status -eq 'Ready') { Complete-AsanUiWifiSetup $result; return }
            $ui.WifiAuthenticating = $true
            $ui.RestoreProgress = 'Windows Wi-Fi에서 802.1X 사번과 암호를 입력하세요.'
            Start-AsanUiTask "[$TargetWifiSSID] 연결 확인 중 · $($ui.RestoreProgress)" 'Get-AsanGuiLinkGate' @{
                Job = $ui.WifiSetupJob; WaitForWifi = $true; WifiWaitSeconds = 60
            } { param($result) Complete-AsanUiWifiSetup $result }
        }
    }
}

function Complete-AsanUiWifiSetup {
    param($Result)
    $ui = $script:AsanGui
    $guid = $ui.WifiSetupJob.Guid
    $ui.WifiSetupJob = $null
    $ui.WifiAuthenticating = $false
    $ui.RestoreProgress = if ($Result.Status -eq 'Ready') { "Wi-Fi 연결 확인 · $($Result.Link)" }
        else { "[$TargetWifiSSID] 연결을 확인하지 못했습니다. Windows Wi-Fi에서 인증을 완료하고 다시 확인하세요." }
    Start-AsanUiRefresh -WifiGuid $guid -Status $ui.RestoreProgress
}

function Start-AsanUiRestore {
    $ui = $script:AsanGui
    if ($ui.Active -or $ui.RestoreJob) { return }
    $f = $ui.Fields
    $adapter = $f.Adapter.SelectedItem
    if (-not $adapter) { return }
    $reqFeatures = if ($adapter.Type -eq 'WIFI') { @('Dns', 'Wifi', 'Ping') } else { @('Dns', 'Ping') }
    $missingCfg = @(Get-AsanMissingSiteSetting -Feature $reqFeatures)
    if ($missingCfg.Count -gt 0) {
        Show-AsanUiMissingConfig -Missing $missingCfg
        return
    }
    $name = $f.Name.Text.Trim().TrimEnd('_').ToUpperInvariant()
    $group = $f.Group.Text.Trim().ToUpperInvariant()
    $ip = $f.Ip.Text.Trim()
    $gw = $f.Gateway.Text.Trim()
    $keeping = $f.WorkType.SelectedItem -like '*관리번호 유지' -and $name -eq $ui.RestoreModel.Normalized
    $check = Test-AsanAssetName $name -StrictNew:(-not $keeping)
    $warning = if (-not $check.IsValidFormat) { '관리번호가 아산 표준 양식과 다릅니다.' }
        elseif ($check.Category -eq 'DISPOSAL') { '관리번호가 폐기 대상 기종입니다.' }
    if ($warning -and -not (Confirm-AsanUi '관리번호 확인' "$warning $name 이름을 사용할까요?")) { return }
    $details = @(
        "관리번호 $name  ·  작업그룹 $group"
        "IPv4 $ip  ·  게이트웨이 $gw"
        "어댑터 $($adapter.Label)"
        '선택한 어댑터의 기존 IPv4와 DNS 설정을 교체할까요?'
    ) -join [Environment]::NewLine
    if (-not (Confirm-AsanUi '설정 적용 확인' $details)) { return }
    if ($f.Name.Text.Trim().EndsWith('_')) { Add-AsanUiLog "관리번호의 끝자리 _ 제거 · $name" }
    $f.Name.Text = $name
    $ui.ActivationPassed = $false
    $ui.NetClientResult = $null
    $ui.RestoreJob = @{
        Name = $name; Group = $group; IP = $ip; Gateway = $gw; Type = $adapter.Type
        Index = [int]$adapter.Nic.ifIndex; Guid = $adapter.Nic.InterfaceGuid
        OldName = if ($ui.RestoreModel.Normalized) { $ui.RestoreModel.Normalized } else { $ui.Info.ComputerName }
        File = if ($ui.BackupSource) { $ui.BackupSource.File } else { $null }
        Data = if ($ui.BackupSource) { $ui.BackupSource.Data } else { $ui.NetClient }
    }
    $ui.WifiInstaller = ''
    Start-AsanUiLinkGate -PrepareWifi:($adapter.Type -eq 'WIFI')
}

function Stop-AsanUiRestoreStep {
    param([string]$Text)
    $ui = $script:AsanGui
    $ui.RestoreJob = $null
    $ui.RestoreProgress = $Text
    Set-AsanUiStatus $Text -Log
    Sync-AsanUiAction
}

function Start-AsanUiLinkGate {
    param([switch]$PrepareWifi,[switch]$Reconnect,[switch]$WaitForWifi,[string]$Installer)
    $ui = $script:AsanGui
    $ui.RestoreProgress = '물리 링크 및 지정 SSID 연결을 확인하는 중입니다.'
    $title = if ($Installer) { '자동설정.exe 완료 및 지정 SSID 연결을 기다리는 중입니다.' } else { $ui.RestoreProgress }
    Start-AsanUiTask $title 'Get-AsanGuiLinkGate' @{
        Job = $ui.RestoreJob; PrepareWifi = $PrepareWifi; Reconnect = $Reconnect; WaitForWifi = $WaitForWifi; Installer = $Installer
    } { param($result) Resolve-AsanUiLinkGate $result }
}

function Resolve-AsanUiLinkGate {
    param($Gate)
    $ui = $script:AsanGui
    switch ($Gate.Status) {
        'Ready' { Start-AsanUiIPv4; return }
        'Cable' {
            $options = [ordered]@{ Cancel='취소'; Ignore='영구 설정 기록'; Retry='랜선 다시 확인' }
            $choice = Show-AsanUiDecision '유선 랜선 미연결' '랜선을 연결하고 다시 확인하세요. 지금은 영구 IPv4 설정만 기록해 둘 수도 있습니다.' $options
            if ($choice -eq 'Retry') { Start-AsanUiLinkGate; return }
            if ($choice -eq 'Ignore') { Start-AsanUiIPv4 -AllowDisconnected; return }
        }
        'Wifi' {
            if ($Gate.Setup) { $ui.WifiInstaller = $Gate.Setup }
            $ssidLabel = if ($TargetWifiSSID) { $TargetWifiSSID } else { '지정 SSID' }
            $message = @(
                "무선 설정 프로그램을 실행한 뒤 Wi-Fi 목록에서 [$ssidLabel]을(를) 선택하고 인증하세요."
                '이미 설치했다면 지정 SSID 연결을 시도하거나 현재 연결을 다시 확인하세요.'
                $(if ($Gate.Link) { "현재 SSID   $($Gate.Link)" })
                $(if ($ui.WifiInstaller) { "자동설정.exe   $($ui.WifiInstaller)" })
            ) -join [Environment]::NewLine
            $options = [ordered]@{ Cancel='취소'; Yes='자동설정.exe'; No='설치 파일 선택'; Retry='지정 SSID 연결 시도'; OK='연결 확인' }
            $choice = Show-AsanUiDecision "$ssidLabel 무선 연결" $message $options
            if ($choice -in 'Yes','No') {
                if ($choice -eq 'No' -or -not $ui.WifiInstaller) {
                    $selected = Select-AsanUiWifiInstaller
                    if ($selected) { $ui.WifiInstaller = $selected }
                    else { Start-AsanUiLinkGate; return }
                }
                Start-AsanUiLinkGate -Installer $ui.WifiInstaller -WaitForWifi
                return
            }
            if ($choice -in 'Retry','OK') { Start-AsanUiLinkGate -Reconnect:($choice -eq 'Retry') -WaitForWifi; return }
        }
        default {
            $options = [ordered]@{ Cancel='취소'; Retry='다시 확인'; OK='네트워크 연결 열기' }
            $choice = Show-AsanUiDecision '유선 어댑터 연결 확인' "선택한 어댑터 상태는 $($Gate.Link)입니다. 네트워크 연결에서 어댑터와 랜선을 확인하세요." $options
            if ($choice -eq 'OK') { Start-Process 'ncpa.cpl'; Start-AsanUiLinkGate; return }
            if ($choice -eq 'Retry') { Start-AsanUiLinkGate; return }
        }
    }
    Stop-AsanUiRestoreStep '복원 전에 연결을 다시 확인하세요.'
}

function Start-AsanUiIPv4 {
    param([switch]$AllowDisconnected)
    $ui = $script:AsanGui
    $ui.RestoreProgress = 'IPv4 4중 적용 및 영구·활성 설정을 확인하는 중입니다.'
    Start-AsanUiTask $ui.RestoreProgress 'Invoke-AsanGuiIPv4' @{ Job = $ui.RestoreJob; AllowDisconnected = $AllowDisconnected } {
        param($result)
        if ($result.Gate) { Resolve-AsanUiLinkGate $result.Gate; return }
        $script:AsanGui.ActivationPassed = [bool]$result.Passed
        Sync-AsanUiAction
        if ($result.Passed) { Start-AsanUiIdentity; return }
        Show-AsanUiActivationResult $result -Restore
    }
}

function Start-AsanUiMaintenance {
    param([switch]$Reset)
    if ($script:AsanGui.Active -or $script:AsanGui.RestoreJob) { return }
    $missingPing = @(Get-AsanMissingSiteSetting -Feature 'Ping')
    if ($missingPing.Count -gt 0) {
        Show-AsanUiMissingConfig -Missing $missingPing
        return
    }
    if ($Reset -and -not (Confirm-AsanUi '유선 어댑터 리셋' '유선 어댑터를 리셋하고 개통을 점검할까요? 연결이 잠시 끊깁니다.')) { return }
    $title = if ($Reset) { '유선 어댑터를 리셋하고 Ping을 확인하는 중입니다.' } else { '게이트웨이, DNS, 백업 서버 Ping을 확인하는 중입니다.' }
    Start-AsanUiTask $title 'Invoke-AsanGuiActivation' @{ Reset = $Reset } {
        param($result)
        $script:AsanGui.ActivationPassed = [bool]$result.Passed
        Sync-AsanUiAction
        if ($result.Passed) { Set-AsanUiStatus '개통 Ping 점검 완료 · 게이트웨이, DNS, 백업 서버 응답 확인' -Log }
        else { Show-AsanUiActivationResult $result }
    }
}

function Show-AsanUiActivationResult {
    param($Result,[switch]$Restore)
    $ui = $script:AsanGui
    $job = $ui.RestoreJob
    $wired = if ($Restore) { $job.Type -eq 'WIRED' } else { $Result.Type -eq 'WIRED' }
    $headline = switch ($Result.Status) {
        'Duplicate' { 'IP 충돌 감지 · Duplicate' }
        'PersistentOnly' { '영구 설정 기록됨 · 랜선 연결 후 개통 확인 필요' }
        'Failed' { '영구 또는 활성 IPv4 설정을 확인할 수 없습니다.' }
        default { '개통 Ping 점검에서 응답하지 않는 대상이 있습니다.' }
    }
    $report = $Result.Report
    $extLabel = if ($SupportExt) { $SupportExt } else { '미설정(ASAN_SUPPORT_EXTENSION)' }
    $copy = @("내선 $extLabel", "IPv4   $($report.IPAddress)", "물리 MAC   $($report.MacAddress)", "구·신 관리번호   $($report.OldName) → $($report.NewName)") -join [Environment]::NewLine
    $message = @($headline, $copy, '유지보수실에 MAC 등록 또는 IP 차단 해제를 요청한 뒤 다시 점검하세요.') -join [Environment]::NewLine
    Set-AsanUiStatus $headline -Tone Error -Log
    $options = [ordered]@{ Cancel = '닫기' }
    $options['Retry'] = if ($wired) { '유선 리셋 및 재검증' } else { 'Ping 재검증' }
    if ($Restore -and $Result.Status -in 'Duplicate','Failed') {
        $options['Abort'] = '네트워크 연결'
        $options['OK'] = 'IPv4 재적용'
    }
    if ($Restore -and $Result.Status -in 'Active','PersistentOnly') { $options['Ignore'] = '이름 설정 계속' }
    $choice = Show-AsanUiDecision "내선 $extLabel 보고 카드" $message $options $copy
    if ($choice -eq 'Ignore') { Start-AsanUiIdentity; return }
    if ($choice -eq 'OK') { Start-AsanUiLinkGate; return }
    if ($choice -eq 'Abort') { Start-Process 'ncpa.cpl'; $choice = 'Retry'; $wired = $false }
    if ($choice -eq 'Retry') {
        Start-AsanUiTask '어댑터 상태 및 개통 Ping을 다시 확인하는 중입니다.' 'Invoke-AsanGuiActivation' @{ Job = $job; Reset = $wired } {
            param($checked)
            $script:AsanGui.ActivationPassed = [bool]$checked.Passed
            Sync-AsanUiAction
            if (-not $checked.Passed) { Show-AsanUiActivationResult $checked -Restore:([bool]$script:AsanGui.RestoreJob); return }
            if ($script:AsanGui.RestoreJob) { Start-AsanUiIdentity }
            else { Set-AsanUiStatus '개통 Ping 재검증 완료' -Log }
        }
        return
    }
    if ($Restore) { Stop-AsanUiRestoreStep $headline }
}

function Start-AsanUiIdentity {
    $ui = $script:AsanGui
    $job = $ui.RestoreJob
    $ui.RestoreProgress = '작업그룹을 적용하고 컴퓨터 이름 예약을 검증하는 중입니다.'
    Start-AsanUiTask $ui.RestoreProgress 'Set-AsanComputerIdentity' @{ TargetWorkgroup = $job.Group; TargetName = $job.Name; Detailed = $true } {
        param($result)
        $ui = $script:AsanGui
        $job = $ui.RestoreJob
        $ui.RestoreJob = $null
        $reboot = $result.NeedReboot
        if ($result.ManualRequired) {
            $message = "시스템 속성에서 컴퓨터 이름 $($job.Name) 및 작업그룹 $($job.Group)을 확인하세요."
            if (Confirm-AsanUi '컴퓨터 이름 및 작업그룹 확인' "$message 시스템 속성을 열까요?") {
                Start-Process 'sysdm.cpl'
                $reboot = (Confirm-AsanUi '수동 설정 확인' '시스템 속성에서 변경을 저장했나요?') -or $reboot
            }
        }
        $ui.Registration = [pscustomobject]@{
            Name           = $job.Name
            EmpId          = $job.Data.NetClientEmpId
            DetailLocation = $job.Data.NetClientDetailLoc
            SourceData     = $job.Data
        }
        $ui.PendingCompletion = @{ Reboot = $reboot }
        $ui.RestoreProgress = if ($result.ManualRequired) { '시스템 속성에서 이름과 작업그룹을 확인하세요.' }
            else { 'IPv4·작업그룹 적용 및 컴퓨터 이름 예약 확인 완료' }
        if ($reboot -and -not $result.ManualRequired) {
            $ui.Computer.Text = "$($ui.Info.ComputerName)   → $($job.Name) 예약  ·  $($job.Group)"
        }
        Sync-AsanUiAction
        Set-AsanUiStatus $ui.RestoreProgress -Log
        [void](Show-AsanUiNetClientSidePanel)
        if (-not $result.ManualRequired -and $job.File -and $job.File.Name -like 'AsanNetBackup_*.json' -and
            (Confirm-AsanUi '임시 백업 정리' "복원에 사용한 이 PC의 백업 파일을 삭제할까요?$([Environment]::NewLine)$($job.File.FullName)")) {
            Start-AsanUiTask '복원에 사용한 로컬 백업 파일을 정리하는 중입니다.' 'Remove-AsanBackupJsonFile' @{ File = $job.File } {
                $script:AsanGui.BackupSource = $null
                Set-AsanUiStatus '임시 백업을 삭제했습니다.' -Log
                Start-AsanUiTask '로컬 백업 목록을 갱신하는 중입니다.' 'Get-AsanGuiBackupList' @{} {
                    param($remaining)
                    Set-AsanUiBackupList $remaining.Files
                    Complete-AsanUiRestore
                }
            }
        } else { Complete-AsanUiRestore }
    }
}

function Complete-AsanUiRestore {
    $ui = $script:AsanGui
    $pending = $ui.PendingCompletion
    $ui.PendingCompletion = $null
    if ($pending.Reboot -and (Confirm-AsanUi '재부팅 확인' '변경 사항을 반영하려면 재부팅해야 합니다. 지금 재부팅할까요?')) {
        $ui.RebootRequested = $true
        $ui.Form.Close()
    } elseif ($pending.Reboot) {
        Set-AsanUiStatus '이름과 작업그룹을 반영하려면 작업을 마친 뒤 재부팅하세요.' -Log
    }
}

function Start-AsanWinFormsHost {
    param($Definitions)
    Initialize-AsanWinFormsHost
    $form = New-AsanGuiForm
    try {
        $script:AsanGui.WorkerDefinitions = $Definitions
        $form.Add_Shown({
            try { Start-AsanUiWorker $script:AsanGui.WorkerDefinitions }
            catch { $script:AsanGui.StartupError = $_; $script:AsanGui.Form.Close() }
        })
        [void]$form.ShowDialog()
        if ($script:AsanGui.StartupError) { throw $script:AsanGui.StartupError }
        return [bool]$script:AsanGui.RebootRequested
    } finally {
        Close-AsanGui
    }
}
