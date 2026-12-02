[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='The fixture changes form fonts and substitutes a computer identity mock.', Scope='Function', Target='^(Set-GuiTestFontScale|Set-AsanComputerIdentity)$')]
param([string]$ScreenshotDirectory = '')

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in '00_config','01_storage','10_db_engine','20_netclient6','30_network_wifi','40_ipv4_activation','50_workflows','60_gui_winforms','61_gui_actions') {
    $source = [IO.File]::ReadAllText((Join-Path $root "src\$module.ps1"),[Text.Encoding]::UTF8)
    . ([scriptblock]::Create($source))
}
$script:FixedDnsPrimary = '192.0.2.53'
$script:FixedDnsSecond = '198.51.100.53'
$script:TargetWifiSSID = 'Example-WiFi'
$script:BackupServerIp = '203.0.113.80'
$script:SupportExt = '1000'


function Assert-Gui {
    param([bool]$Condition,[string]$Message)
    if (-not $Condition) { throw $Message }
    Write-Host "[PASS] $Message"
}

function Test-GuiLayout {
    param($Parent)
    if ($Parent -is [Windows.Forms.DataGridView] -or $Parent -is [Windows.Forms.ComboBox]) { return }
    $visible = @($Parent.Controls | Where-Object Visible)
    $bounds = if ($Parent -is [Windows.Forms.TabControl]) { $Parent.DisplayRectangle } else { $Parent.ClientRectangle }
    $bounds.Inflate(2,2)
    if ($Parent -is [Windows.Forms.TabControl]) {
        for ($tab = 0; $tab -lt $Parent.TabCount; $tab++) {
            $width = [Windows.Forms.TextRenderer]::MeasureText($Parent.TabPages[$tab].Text,$script:AsanGui.FontTabBold).Width
            if ($width -gt $Parent.GetTabRect($tab).Width) { throw "Tab caption clipped: $($Parent.TabPages[$tab].Text)" }
        }
    }
    for ($i = 0; $i -lt $visible.Count; $i++) {
        $child = $visible[$i]
        $identity = "$($child.GetType().Name) $($child.Text)"
        if ($child.Width -le 0 -or $child.Height -le 0 -or -not $bounds.Contains($child.Bounds)) {
            throw "$identity at $($child.Bounds) exceeds $($Parent.GetType().Name) $bounds"
        }
        if ($child.Text -and ($child -is [Windows.Forms.Button] -or $child -is [Windows.Forms.Label])) {
            $text = [Windows.Forms.TextRenderer]::MeasureText($child.Text,$child.Font)
            if ($text.Width + $child.Padding.Horizontal -gt ($child.ClientSize.Width + 3) -or
                $text.Height + $child.Padding.Vertical -gt ($child.ClientSize.Height + 2)) {
                throw "$identity needs $text but has $($child.ClientSize)"
            }
        }
        for ($j = $i + 1; $j -lt $visible.Count; $j++) {
            $overlap = [Drawing.Rectangle]::Intersect($child.Bounds,$visible[$j].Bounds)
            if ($overlap.Width -gt 1 -and $overlap.Height -gt 1) {
                throw "$identity overlaps $($visible[$j].GetType().Name) $($visible[$j].Text) at $overlap"
            }
        }
        Test-GuiLayout $child
    }
}

function Set-GuiTestFontScale {
    param($Control,$Fonts)
    foreach ($pair in $Fonts) {
        if ($Control.Font.Equals($pair.Old)) { $Control.Font = $pair.New; break }
    }
    foreach ($child in $Control.Controls) { Set-GuiTestFontScale $child $Fonts }
}

function Test-GuiDpiScale {
    param($Ui, [float]$TargetScale, [float]$PreviousScale)
    $ratio = $TargetScale / $PreviousScale
    $ui.Form.Scale([Drawing.SizeF]::new($ratio,$ratio))
    $fonts = @(foreach ($key in @($ui.Keys | Where-Object { $_ -like 'Font*' })) {
        $font = $ui[$key]
        $script:guiTest.OldFonts.Add($font)
        $ui[$key] = [Drawing.Font]::new($font.FontFamily,[float]($font.SizeInPoints * $ratio),$font.Style)
        @{ Old = $font; New = $ui[$key] }
    })
    Set-GuiTestFontScale $ui.Form $fonts
    foreach ($grid in $ui.Preview,$ui.DbGrid) { $grid.ColumnHeadersDefaultCellStyle.Font = $ui.FontBold }
    Set-AsanUiControlScale $TargetScale
    Update-AsanUiLogLayout
    foreach ($dimensions in @(@(1040,720),@(960,640))) {
        $ui.Form.Size = [Drawing.Size]::new([int]($dimensions[0]*$TargetScale),[int]($dimensions[1]*$TargetScale))
        for ($tab = 0; $tab -lt 4; $tab++) {
            $ui.Tabs.SelectedIndex = $tab
            $ui.LogExpanded = $tab -eq 3
            Update-AsanUiLogLayout
            $ui.Form.PerformLayout()
            Test-GuiLayout $ui.Form
        }
    }
    Assert-Gui $true "All tabs fit at both window sizes with simulated $([int]($TargetScale*100))% DPI"
}

function Save-GuiScreenshot {
    param($Form,[string]$Name)
    if (-not $ScreenshotDirectory) { return }
    $bitmap = [Drawing.Bitmap]::new($Form.Width,$Form.Height)
    try {
        $Form.DrawToBitmap($bitmap,[Drawing.Rectangle]::new(0,0,$Form.Width,$Form.Height))
        $bitmap.Save((Join-Path $ScreenshotDirectory "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
}

$mock = {
    function Get-AsanGuiSnapshot {
        param([switch]$LoadDb, [string]$BackupGuid, [string]$WifiGuid)
        Start-Sleep -Milliseconds 450
        if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'STA snapshot dispatch failed.' }
        Write-Host 'Mock NetClient6 probe finished'
        $wired = [pscustomobject]@{ Name = 'Ethernet'; Status = 'Disconnected'; ifIndex = 7; InterfaceGuid = 'df27852f-5afd-4371-8b4d-e9517991fba0'; InterfaceDescription = 'Intel LAN'; NdisPhysicalMedium = '802.3' }
        $wifi = [pscustomobject]@{ Name = 'Wi-Fi'; Status = 'Up'; ifIndex = 8; InterfaceGuid = '2b5b255a-7c6c-44e4-a9df-f3dc8d980100'; InterfaceDescription = 'Intel Wireless'; NdisPhysicalMedium = 'Native 802.11' }
        $secondWifi = [pscustomobject]@{ Name = 'Wi-Fi 2'; Status = 'Disconnected'; ifIndex = 9; InterfaceGuid = 'd1740490-2a6c-47e0-b6a8-860607fd567e'; InterfaceDescription = 'Example Wireless'; InterfaceType = 71 }
        if ($WifiGuid -and $WifiGuid -ne $secondWifi.InterfaceGuid) { throw 'Wrong Wi-Fi adapter refreshed.' }
        $recordA = [pscustomobject]@{ OldID = 'C249800H3'; NewID = 'C269803D8'; DB_IP = '192.0.2.42'; Dept = '예시부서 A'; Location = '예시장소 A'; WorkType = '교체'; Shift = '주간'; ReissuedFlag = $true }
        $recordB = [pscustomobject]@{ OldID = 'C149811HD'; NewID = 'C269808D8'; DB_IP = '192.0.2.42'; Dept = '예시부서 B'; Location = '예시장소 B'; WorkType = '교체'; Shift = '야간'; ReissuedFlag = $false }
        $recordList = [Collections.Generic.List[object]]::new()
        $recordList.Add($recordA)
        $recordList.Add($recordB)
        [pscustomobject]@{
            Info = [pscustomobject]@{
                ComputerName = 'C249800H3'; PendingName = 'C269803D8'; Workgroup = 'EXAMPLE-WG'
                ConnectionType = 'WIRED'; IsCableUnplugged = $true; IsDHCP = $true; AdapterIndex = 7; AdapterModel = 'Intel LAN'
                IPAddress = '192.0.2.42'; Gateway = '192.0.2.1'; ActualSubnetMask = $FixedSubnetMask; AdapterName = 'Ethernet'; WifiSSID = ''
            }
            Devices = @($wired,$wifi,$secondWifi); Wired = $wired
            Wifi = if ($WifiGuid) { $secondWifi } else { $wifi }
            WifiStatus = [pscustomobject]@{ Connected = [bool]$WifiGuid; SSID = if ($WifiGuid) { 'Example-WiFi' } }
            ExcludedAdapters = [pscustomobject]@{
                Bluetooth = [pscustomobject]@{ Count = 1; Names = @('Bluetooth LAN') }
                Virtual = [pscustomobject]@{ Count = 0; Names = @() }
                VPN = [pscustomobject]@{ Count = 0; Names = @() }
                Other = [pscustomobject]@{ Count = 0; Names = @() }
            }
            BackupInfo = if ($BackupGuid -eq $secondWifi.InterfaceGuid) {
                [pscustomobject]@{ ComputerName = 'C249800H3'; AdapterIndex = 9; AdapterModel = 'Example Wireless'; IPAddress = '192.0.2.44' }
            } else { $null }
            NetClient = [pscustomobject]@{ NetClientAssetId='C249800H3'; NetClientEmpId='90000001'; NetClientDetailLoc='예시 상세 위치' }
            Locations = @([pscustomobject]@{ Label = '바탕화면'; Path = 'C:\Test' })
            Backups = @()
            Db = if ($LoadDb) { [pscustomobject]@{
                Records = @($recordA,$recordB); ByOldId = @{ C249800H3=$recordA; C149811HD=$recordB }; ByIp = @{ '192.0.2.42'=$recordList }
                Status = '내장 DB 연결됨 (RAM / 총 2대 / 교체매칭 2건)'
            } } else { $null }
        }
    }

    function Find-AsanWifiSetupExe {
        param([switch]$AllowProfile)
        if (-not $AllowProfile) { throw 'Wi-Fi discovery must consider XML fallback.' }
    }

    function Read-AsanGuiBackupAdapter {
        param($Job, $ComputerInfo)
        if ($Job.Index -ne 9) { throw 'Wrong adapter read for backup.' }
        [pscustomobject]@{ AdapterIndex = 9; AdapterModel = 'Example Wireless'; IPAddress = '192.0.2.44'; ComputerName = $ComputerInfo.ComputerName }
    }

    function Get-AsanGuiLinkGate {
        param($Job, [switch]$PrepareWifi, [switch]$Reconnect, [switch]$WaitForWifi, [string]$Installer, [int]$WifiWaitSeconds)
        if ($Job.Type -eq 'WIFI') {
            if ($Job.Index -ne 9) { throw 'Wrong adapter prepared for Wi-Fi.' }
            if ($WaitForWifi -and $WifiWaitSeconds -eq 60 -and -not $Installer) {
                Start-Sleep -Milliseconds 450
                return [pscustomobject]@{ Status = 'Ready'; Link = 'Example-WiFi' }
            }
            if ($PrepareWifi -and $Installer -like '*WiFi(ASAN)_자동설정.exe') { return [pscustomobject]@{ Status = 'Wifi' } }
            throw 'Unexpected standalone Wi-Fi sequence.'
        }
        if ($PrepareWifi -or $Reconnect -or $WaitForWifi -or $Installer) { throw 'Wired restore entered Wi-Fi setup.' }
        if ($Job.Name -ne 'C269803D8' -or $Job.Gateway -ne '192.0.2.1' -or $Job.Type -ne 'WIRED') { throw 'Incorrect restore job.' }
        [pscustomobject]@{ Status='Ready' }
    }

    function Invoke-AsanGuiIPv4 {
        param($Job, [switch]$AllowDisconnected)
        if ($AllowDisconnected) { throw 'Unexpected disconnected apply.' }
        [pscustomobject]@{
            Status='Active'; Passed=$false
            Report=[pscustomobject]@{ IPAddress=$Job.IP; MacAddress='00-11-22-33-44-55'; OldName=$Job.OldName; NewName=$Job.Name }
        }
    }

    function Invoke-AsanGuiActivation {
        param($Job,[switch]$Reset)
        if ($Job) {
            if (-not $Reset -or $Job.Index -ne 7) { throw 'Revalidation did not target the same wired adapter.' }
            return [pscustomobject]@{ Passed=$true }
        }
        if ($Reset) { throw 'Standalone Ping check should not reset the adapter.' }
        [pscustomobject]@{ Passed=$true; Status='Active'; Type='WIRED' }
    }

    function Get-AsanGuiNetClientPlan {
        param()
        [pscustomobject]@{
            Window    = [pscustomobject]@{ IsRunning = $false; WindowHandle = [IntPtr]::Zero; ControlCount = 0; InstalledExe = '' }
            Installer = $null
        }
    }

    function Invoke-AsanNetClientInstallAndAutofill {
        param([string]$InstallerPath = '', [switch]$SkipInstall, [hashtable]$FieldValues = @{}, [int]$TimeoutSeconds = 90, [hashtable]$CancelState)
        $null = $TimeoutSeconds, $CancelState
        Start-Sleep -Milliseconds 120
        if (-not $SkipInstall -and $InstallerPath -notlike '*n6iclient_*.exe') {
            throw "Unexpected NetClient6 installer path: $InstallerPath"
        }
        $auto = @{}
        $manual = @{}
        $reasons = @{}
        foreach ($id in $FieldValues.Keys) {
            $intId = [int]$id
            if ($intId -in 1070, 1050, 1089) {
                $auto[$intId] = [string]$FieldValues[$id]
            } else {
                $manual[$intId] = [string]$FieldValues[$id]
                $reasons[$intId] = 'ReadOnly'
            }
        }
        [pscustomobject]@{
            Status         = 'Completed'
            AutoFilled     = $auto
            ManualRequired = $manual
            Reasons        = $reasons
            ReadBack       = $auto
        }
    }

    function Set-AsanComputerIdentity {
        param([string]$TargetWorkgroup,[string]$TargetName,[switch]$Detailed)
        if (-not $Detailed -or $TargetWorkgroup -ne 'EXAMPLE-WG' -or $TargetName -ne 'C269803D8') { throw 'Identity destination mismatch.' }
        [pscustomobject]@{ NeedReboot=$true; ManualRequired=$false }
    }
}

# Record worker errors instead of waiting for a user to dismiss a message box.
function Show-AsanUiError {
    param($Failure)
    $script:guiTest.Error = $Failure
}

function Select-AsanUiWifiInstaller {
    $script:guiTest.ManualWifiFile = $true
    'C:\Fixture\WiFi(ASAN)_자동설정.exe'
}

function Select-AsanUiNetClientInstaller {
    $script:guiTest.ManualNc6File = $true
    'C:\Fixture\n6iclient_mock.exe'
}

function Copy-AsanUiText {
    param([string]$Text)
    $script:guiTest.LastCopied = $Text
    if (-not $script:guiTest.CopiedEmployee) { $script:guiTest.CopiedEmployee = $Text }
}

function Hide-AsanGuiConsole {
    throw 'The WinForms smoke test must leave the console visible.'
}

function Confirm-AsanUi {
    param([string]$Title,[string]$Message)
    if ($Title -eq '설정 적용 확인' -and $Message -match '192\.0\.2\.42') { return $true }
    if ($Title -eq '재부팅 확인') { $script:guiTest.RebootPrompt = $true; return $false }
    throw "Unexpected confirmation: $Title"
}

Initialize-AsanWinFormsHost
if ($ScreenshotDirectory) {
    $ScreenshotDirectory = [IO.Path]::GetFullPath($ScreenshotDirectory)
    $workspacePrefix = $root.TrimEnd('\') + '\'
    if (-not $ScreenshotDirectory.StartsWith($workspacePrefix,[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Screenshots must be saved within the workspace.'
    }
    [void][IO.Directory]::CreateDirectory($ScreenshotDirectory)
}

$script:guiTest = @{
    Error = $null; Closed = $false; Ticks = 0; Finished = $false; Deadline = (Get-Date).AddSeconds(25)
    OldFonts = [Collections.Generic.List[Drawing.Font]]::new()
}
$form = New-AsanGuiForm
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 45
$form.Add_Shown({
    try {
        Assert-Gui (-not $script:AsanGui.Worker) 'Form reaches Shown before the worker is created'
        Start-AsanUiWorker $mock.Ast.EndBlock.Statements
    } catch { $script:guiTest.Error = $_ }
    $timer.Start()
})
$form.Add_FormClosed({ $script:guiTest.Closed = $true })
$timer.Add_Tick({
    param($src)
    $ui = $script:AsanGui
    try {
        if ($script:guiTest.Error) { throw $script:guiTest.Error }
        if ($ui.StartupError) { throw $ui.StartupError }
        if ((Get-Date) -gt $script:guiTest.Deadline) { throw 'GUI test timed out.' }
        if ($ui.Active) {
            $script:guiTest.Ticks++
            if ($ui.WifiAuthenticating -and -not $script:guiTest.CopiedEmployee) {
                Assert-Gui ($ui.WifiCopyId.Visible -and $ui.RestoreNotice.Text -match '802\.1X') 'Wi-Fi shows Windows authentication and the copy button during polling'
                $ui.WifiCopyId.PerformClick()
            }
            return
        }
        if (-not $ui.Info) { return }
        if (-not $script:guiTest.BackupAdapterStarted) {
            $script:guiTest.BackupAdapterStarted = $true
            Assert-Gui (-not $ui.NetClientButton.Enabled -and
                $ui.NetClientButton.Tag.Reason -eq '네트워크 개통 확인 후 활성화됩니다' -and
                $ui.Tooltip.GetToolTip($ui.NetClientButton) -eq '네트워크 개통 확인 후 활성화됩니다') 'NetClient6 button starts disabled with activation requirement tooltip'
            Assert-Gui ($ui.BackupAdapter.Enabled -and $ui.BackupAdapter.SelectedItem.Nic.ifIndex -eq 7 -and
                @($ui.Preview.Rows | Where-Object { $_.Cells[1].Value -like '*Bluetooth LAN*' }).Count -eq 1) 'Backup displays the primary adapter and excluded Bluetooth summary'
            $ui.BackupAdapter.SelectedIndex = 2
            Start-AsanUiBackupAdapterRead
            return
        }
        if (-not $script:guiTest.WifiStarted) {
            $script:guiTest.WifiStarted = $true
            Assert-Gui ($ui.BackupInfo.IPAddress -eq '192.0.2.44' -and $ui.BackupInfo.AdapterIndex -eq 9) 'Changing the backup adapter updates the captured IPv4'
            $ui.Tabs.SelectedIndex = 1
            $ui.BackupSource = [pscustomobject]@{
                File = [pscustomobject]@{ FullName = 'C:\Fixture\backup.json'; Name = 'backup.json' }
                Data = [pscustomobject]@{
                ComputerName = 'C249800H3'; Workgroup = 'EXAMPLE-WG'; IPAddress = '192.0.2.42'; Gateway = '192.0.2.1'
                ConnectionType = 'WIFI'; OldAdapterModel = 'Example Wireless'; NetClientEmpId = '90000001'
            } }
            Initialize-AsanUiRestoreField
            Assert-Gui ($ui.Fields.Adapter.SelectedItem.Label -eq '[무선] Wi-Fi 2 · Example Wireless · 미연결' -and
                $ui.RestoreMatch.Text -like '*백업 어댑터 무선 · Example Wireless*' -and $ui.WifiSetupButton.Enabled) 'Restore recommends the backup model and enables Wi-Fi preparation'
            $ui.WifiSetupButton.PerformClick()
            return
        }
        if (-not $script:guiTest.WifiChecked) {
            $script:guiTest.WifiChecked = $true
            Assert-Gui ($script:guiTest.ManualWifiFile -and $script:guiTest.CopiedEmployee -eq '90000001' -and
                $ui.Links.Text -like '*Example-WiFi*' -and $ui.RestoreNotice.Text -like 'Wi-Fi 연결 확인*' -and -not $ui.WifiCopyId.Visible) 'Manual Wi-Fi file selection, employee copy and automatic status refresh complete'
            $ui.BackupSource = $null
            Initialize-AsanUiRestoreField
            $ui.Tabs.SelectedIndex = 3
            $ui.Ping.PerformClick()
            return
        }
        if (-not $script:guiTest.Nc6InstallStarted) {
            $script:guiTest.Nc6InstallStarted = $true
            Assert-Gui ($ui.ActivationPassed -and $ui.NetClientButton.Enabled -and -not $ui.NetClientButton.Tag.Reason) 'Ping check pass enables the NetClient6 install and autofill button'
            $ui.Tabs.SelectedIndex = 1
            $ui.Lookup.Text = 'C249800H3'
            Find-AsanUiRestoreMatch
            $ui.NetClientButton.PerformClick()
            return
        }
        if (-not $script:guiTest.Nc6SidePanelRetried) {
            $script:guiTest.Nc6SidePanelRetried = $true
            Assert-Gui ($script:guiTest.ManualNc6File -and $null -ne $ui.SidePanel -and $ui.SidePanel.Form.Visible) 'NetClient6 autofill opens non-modal side panel automatically'
            $sideForm = $ui.SidePanel.Form
            Test-GuiLayout $sideForm
            if ($ui.LayoutScale -eq 1) {
                Assert-Gui ($sideForm.Width -ge 320 -and $sideForm.Width -le 360) 'Side panel width stays within 320..360px at 100% DPI'
            }
            Assert-Gui ($ui.SidePanel.SummaryLabel.Text -eq '자동 입력 완료 3건 · 수동 확인/입력 필요 2건') 'Side panel summary shows AutoFilled and ManualRequired counts'
            Assert-Gui ($ui.SidePanel.Slots[0].Badge.Text -eq '수동입력' -and
                $ui.SidePanel.Slots[1].Badge.Text -eq '수동입력' -and
                $ui.SidePanel.Slots[2].Badge.Text -eq '자동입력됨') 'ManualRequired fields are prioritized at the top above AutoFilled items'

            $ui.SidePanel.Slots[0].CopyBtn.PerformClick()
            Assert-Gui ($script:guiTest.LastCopied -eq $ui.SidePanel.Slots[0].ValueBox.Text) 'One-click copy works on side panel item'

            $ui.SidePanel.TopToggle.Checked = $false
            Assert-Gui (-not $sideForm.TopMost) 'TopMost toggle disables always-on-top'
            $ui.SidePanel.TopToggle.Checked = $true
            Assert-Gui $sideForm.TopMost 'TopMost toggle re-enables always-on-top'

            $testArea = [Drawing.Rectangle]::new(0, 0, 1920, 1040)
            $savedLoc = $ui.Form.Location
            $ui.Form.Location = [Drawing.Point]::new(80, 60)
            $dockRight = Show-AsanUiNetClientSidePanel -WorkingArea $testArea
            Assert-Gui ([object]::ReferenceEquals($sideForm, $dockRight) -and $dockRight.Left -eq ($ui.Form.Right + 8)) 'Side panel reuses window and docks to the right (Main.Right + 8)'

            $ui.Form.Location = [Drawing.Point]::new((1920 - $ui.Form.Width - 40), 60)
            $dockLeft = Show-AsanUiNetClientSidePanel -WorkingArea $testArea
            Assert-Gui ([object]::ReferenceEquals($sideForm, $dockLeft) -and $dockLeft.Left -eq ($ui.Form.Left - $dockLeft.Width - 8)) 'Side panel docks to the left (Main.Left - Panel.Width - 8) near right boundary'
            $ui.Form.Location = $savedLoc
            [void](Show-AsanUiNetClientSidePanel)

            $ui.Register.PerformClick()
            Assert-Gui ([object]::ReferenceEquals($sideForm, $ui.SidePanel.Form)) 'Alt+C helper button reuses the same unified side panel'
            Save-GuiScreenshot $sideForm 'netclient6-sidepanel'

            $ui.SidePanel.RetryButton.PerformClick()
            return
        }
        if (-not $script:guiTest.Nc6SidePanelClosed) {
            $script:guiTest.Nc6SidePanelClosed = $true
            $closingRef = $ui.SidePanel.Form
            $ui.SidePanel.CloseButton.PerformClick()
            Assert-Gui ($closingRef.IsDisposed -and $null -eq $ui.SidePanel) 'Side panel Close button disposes the panel cleanly'
        }
        if ($script:guiTest.Restore) {
            $modal = @([Windows.Forms.Application]::OpenForms | Where-Object { $_.Owner -eq $ui.Form })[0]
            if ($modal -and $modal.Text -match $SupportExt) {
                Test-GuiLayout $modal
                Save-GuiScreenshot $modal 'activation-report'
                $card = $modal.Controls[0]
                $copy = $card.GetControlFromPosition(0,3).Controls[0]
                Assert-Gui ($copy.Tag.Copy -match '192\.0\.2\.42' -and $copy.Tag.Copy -match '00-11-22-33-44-55') 'Activation report exposes IP and MAC for one-click copy'
                $retry = @($card.GetControlFromPosition(0,2).Controls | Where-Object DialogResult -eq Retry)[0]
                $retry.PerformClick()
                return
            }
            if (-not $script:guiTest.RebootPrompt) { return }
            Assert-Gui ($ui.ActivationPassed -and $ui.NetClientButton.Enabled -and $null -ne $ui.SidePanel -and $ui.SidePanel.Form.Visible) 'Post-restore opens non-modal side panel without blocking completion and enables NetClient6 button'
            $restoredSlots = @($ui.SidePanel.Slots | ForEach-Object { $_.ValueBox.Text })
            Assert-Gui ($restoredSlots -contains 'C269803D8' -and $restoredSlots -contains '90000001' -and $restoredSlots -contains '예시 상세 위치') 'Restored side panel exposes new ID, employee number and detail location'
            $script:guiTest.FinalSideForm = $ui.SidePanel.Form
            Assert-Gui (-not $ui.RebootRequested) 'Mock restoration reached reboot confirmation and declined'
            $src.Stop()
            $actualScale = $ui.LayoutScale
            if ($actualScale -eq 1) {
                Test-GuiDpiScale $ui 1.25 1
                Test-GuiDpiScale $ui 1.5 1.25
            } else { Assert-Gui $true "Both window sizes laid out at native $([int]($actualScale*100))% DPI" }
            $script:guiTest.Finished = $true
            $ui.Form.Close()
            return
        }
        $src.Stop()
        Assert-Gui ($script:guiTest.Ticks -gt 1 -and $ui.Log.Text.Contains('Mock NetClient6 probe finished')) 'Worker runs on STA and the UI timer keeps ticking'
        Assert-Gui ($ui.Tabs.TabPages.Count -eq 4 -and $ui.Preview.Rows.Count -eq 27) 'Four tabs and NetClient6 preview populated'
        Assert-Gui ($ui.Model.Text -like 'H3*재활용' -and $ui.Warning.Visible -and $ui.Dhcp.Text -like 'DHCP*') 'Model, disconnected LAN and DHCP badges render'
        $ui.Tabs.SelectedIndex = 1
        $ui.Lookup.Text = '192.0.2.42'
        Find-AsanUiRestoreMatch
        Assert-Gui ($ui.RestoreCandidate.Items.Count -eq 3 -and $ui.RestoreCandidate.SelectedIndex -eq -1 -and -not $ui.Apply.Enabled -and $ui.Apply.Tag.Reason) 'Duplicate IP requires an explicit selection and has a disabled reason'
        Save-GuiScreenshot $ui.Form 'duplicate-ip-disabled'
        $ui.RestoreCandidate.SelectedIndex = 1
        Set-AsanUiRestoreMatch
        Assert-Gui ($ui.Fields.Name.Text -eq 'C269808D8' -and $ui.RestoreModel.Category -eq 'DISPOSAL') 'Selected HD candidate proposes its own replacement ID'
        $ui.Fields.Ip.Text = '192.0.2.43'
        Assert-Gui (-not $ui.Apply.Enabled -and $ui.Apply.Tag.Reason -like '*IPv4*') 'Editing the matched IP blocks applying a stale asset'
        $ui.Fields.Ip.Text = '192.0.2.42'
        Assert-Gui $ui.Apply.Enabled 'Restoring the matched IP re-enables apply'
        $ui.Lookup.Text = 'C249800H3_'
        Find-AsanUiRestoreMatch
        Assert-Gui ($ui.Lookup.Text -eq 'C249800H3' -and $ui.RestoreMatch.Text.Contains('_') -and $ui.Fields.WorkType.Items.Count -eq 3) 'Trailing underscore notice and C24 H3 upgrade option'
        $ui.Search.Text = '269808'
        $ui.FilterTimer.Stop()
        Update-AsanUiSearch
        Assert-Gui ($ui.DbGrid.RowCount -eq 1 -and $ui.DbGrid.Rows[0].Cells[0].Value -eq 'C149811HD') 'DB filter displays the matching asset'

        foreach ($dimensions in @(@(1040,720),@(960,640))) {
            $dpi = [float]($ui.Form.CurrentAutoScaleDimensions.Width / 96)
            $ui.Form.Size = [Drawing.Size]::new([int]($dimensions[0]*$dpi),[int]($dimensions[1]*$dpi))
            for ($tab = 0; $tab -lt 4; $tab++) {
                $ui.Tabs.SelectedIndex = $tab
                $ui.LogExpanded = $tab -eq 3
                Update-AsanUiLogLayout
                $ui.Form.PerformLayout()
                $ui.Form.Refresh()
                Test-GuiLayout $ui.Form
                Save-GuiScreenshot $ui.Form "$($dimensions -join 'x')-tab$($tab+1)"
            }
            $ui.Tabs.SelectedIndex = 1
            $ui.LogExpanded = $true
            Update-AsanUiLogLayout
            $ui.Form.PerformLayout()
            Test-GuiLayout $ui.Form
            Assert-Gui $true "All tabs and expanded log fit at $($dimensions -join 'x')"
        }
        $ui.LogExpanded = $false
        Update-AsanUiLogLayout
        $script:guiTest.Restore = $true
        $ui.Apply.PerformClick()
        $src.Start()
    } catch {
        $script:guiTest.Error = $_
        foreach ($modal in @([Windows.Forms.Application]::OpenForms | Where-Object { $_.Owner -eq $ui.Form })) { $modal.Close() }
        if (-not $ui.Active) { $src.Stop(); $ui.Form.Close() }
    }
})
try {
    [void]$form.ShowDialog()
    if ($script:guiTest.Error) { throw $script:guiTest.Error }
    if ($script:AsanGui.StartupError) { throw $script:AsanGui.StartupError }
    Assert-Gui ($script:guiTest.Finished -and $script:guiTest.Closed -and $script:guiTest.FinalSideForm.IsDisposed) 'ShowDialog returns after normal FormClosed and disposes the side panel with the main form'
} finally {
    $timer.Dispose()
    Close-AsanGui
    foreach ($font in $script:guiTest.OldFonts) { $font.Dispose() }
}
