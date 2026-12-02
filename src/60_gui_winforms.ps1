[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='These functions construct or update in-memory WinForms controls.', Scope='Function', Target='^(New-Asan(Ui.*|GuiForm)|Set-AsanUi(ButtonState|ControlScale|SidePanelLocation))$')]
param()

function Initialize-AsanWinFormsHost {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing -ErrorAction Stop
    if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA' -or -not [Environment]::UserInteractive) {
        throw 'WinForms를 시작하려면 대화형 STA 세션이 필요합니다.'
    }
    if (-not ('AsanDesktopDpi' -as [type])) {
        $compiler = [System.CodeDom.Compiler.CompilerParameters]::new()
        $compiler.CompilerOptions = '/langversion:5'
        Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System.Runtime.InteropServices;
public static class AsanDesktopDpi
{
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

}
'@
    }
    [void][AsanDesktopDpi]::SetProcessDPIAware()
    [Windows.Forms.Application]::EnableVisualStyles()
}

function Hide-AsanGuiConsole {
    try {
        if (-not ('AsanGuiConsole' -as [type])) {
            $compiler = [CodeDom.Compiler.CompilerParameters]::new()
            $compiler.CompilerOptions = '/langversion:5'
            Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class AsanGuiConsole
{
    [DllImport("kernel32.dll")]
    public static extern IntPtr GetConsoleWindow();

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr window, int command);
}
'@
        }
        $window = [AsanGuiConsole]::GetConsoleWindow()
        if ($window -ne [IntPtr]::Zero) { [void][AsanGuiConsole]::ShowWindow($window, 0) }
    } catch { Write-Verbose $_.Exception.Message }
}

function Show-AsanGuiFatalError {
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
    if (-not [Environment]::UserInteractive) { return }
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [void][Windows.Forms.MessageBox]::Show($Message, 'Asan PC NetConfig', 'OK', 'Error')
    } catch {
        Write-Verbose $_.Exception.Message
    }
}

function New-AsanUiColor {
    param([string]$Hex)
    [Drawing.ColorTranslator]::FromHtml("#$Hex")
}

function New-AsanUiTheme {
    $colors = @{
        Header='005658'; HeaderSub='CAE8E7'; HeaderButton='107072'; HeaderBorder='5FAAA9'
        Primary='006769'; Deep='004D4F'; OrangeLine='F68B1F'; Orange='E07008'; GridHead='0B4F51'
        Canvas='E7EEEE'; White='FFFFFF'; Alternate='F4F8F8'; Meta='EDF3F3'; Tab='D9E7E6'
        Border='C6D4D3'; GridLine='D3DFDF'; ButtonBorder='8EA5A4'; Ink='142223'; Secondary='2F4244'; Muted='506365'
        Disabled='F1F3F3'; DisabledText='94A0A2'; DisabledBorder='C0CCCC'; Log='162223'; LogText='E2ECEB'
        GoodBg='E4F2F1'; GoodBorder='5FA09E'; InfoBg='E2F3F9'; InfoInk='0280A8'
        WarnBg='FFF1DE'; WarnInk='9A4700'; WarnBorder='E09C52'; BadBg='FDECEA'; BadInk='9E261C'; Bad='C0392B'
    }
    foreach ($key in @($colors.Keys)) { $colors[$key] = New-AsanUiColor $colors[$key] }
    $colors
}

function New-AsanUiTable {
    param([int]$Columns, [int[]]$Rows, [int[]]$Widths)
    $table = [Windows.Forms.TableLayoutPanel]::new()
    # Prevent WinForms from expanding the last absolute row to the default 100px
    # before the table has been docked and DPI scaling runs.
    $initialHeight = 0
    foreach ($row in $Rows) { if ($row -gt 0) { $initialHeight += $row } }
    $table.Height = [Math]::Max(1,$initialHeight)
    $table.Dock = 'Fill'
    $table.Margin = [Windows.Forms.Padding]::new(0)
    $table.ColumnCount = $Columns
    $table.RowCount = $Rows.Count
    $table.GrowStyle = 'FixedSize'
    foreach ($width in $Widths) {
        $style = if ($width -lt 0) { [Windows.Forms.ColumnStyle]::new('Percent', -$width) }
            elseif ($width -eq 0) { [Windows.Forms.ColumnStyle]::new('AutoSize') }
            else { [Windows.Forms.ColumnStyle]::new('Absolute', $width) }
        [void]$table.ColumnStyles.Add($style)
    }
    foreach ($height in $Rows) {
        $style = if ($height -lt 0) { [Windows.Forms.RowStyle]::new('Percent', -$height) }
            else { [Windows.Forms.RowStyle]::new('Absolute', $height) }
        [void]$table.RowStyles.Add($style)
    }
    $table
}

function New-AsanUiLabel {
    param([string]$Text, [switch]$Bold)
    $label = [Windows.Forms.Label]::new()
    $label.Text = $Text
    $label.Dock = 'Fill'
    $label.Margin = [Windows.Forms.Padding]::new(0)
    $label.TextAlign = 'MiddleLeft'
    $label.AutoEllipsis = $true
    if ($Bold) { $label.Font = $script:AsanGui.FontBold }
    $label
}

function New-AsanUiFlow {
    param([switch]$Right)
    $flow = [Windows.Forms.FlowLayoutPanel]::new()
    $flow.Dock = 'Fill'
    $flow.WrapContents = $false
    $flow.Margin = [Windows.Forms.Padding]::new(0)
    if ($Right) { $flow.FlowDirection = 'RightToLeft' }
    $flow
}

function Set-AsanUiButtonState {
    param($Button, [string]$DisabledReason)
    $Button.Tag.Reason = $DisabledReason
    $Button.Enabled = -not $DisabledReason
    $Button.Font = if ($Button.Enabled) { $script:AsanGui.FontBold } else { $script:AsanGui.FontBody }
    $tipText = if ($DisabledReason) { $DisabledReason } else { $Button.Tag.Hint }
    $script:AsanGui.Tooltip.SetToolTip($Button, $tipText)
    $Button.Invalidate()
}

function New-AsanUiButton {
    param([string]$Text, [scriptblock]$Click, [string]$Variant = 'Secondary', [string]$Hint = '')
    $ui = $script:AsanGui
    $button = [Windows.Forms.Button]::new()
    $button.Text = $Text
    $button.Font = $ui.FontBold
    $button.AutoSize = $true
    $button.AutoSizeMode = 'GrowAndShrink'
    $button.Height = 30
    $button.MinimumSize = [Drawing.Size]::new(0, 28)
    $button.Margin = [Windows.Forms.Padding]::new(3, 2, 3, 0)
    $button.Padding = [Windows.Forms.Padding]::new(12, 0, 12, 0)
    $button.UseVisualStyleBackColor = $false
    $button.FlatStyle = 'Flat'
    $t = $ui.Theme
    $fg = $t.Ink
    $bg = $t.White
    $border = $t.ButtonBorder
    switch ($Variant) {
        'Primary' { $fg = $t.White; $bg = $t.Primary; $border = $t.Primary }
        'Header'  { $fg = $t.White; $bg = $t.HeaderButton; $border = $t.HeaderBorder }
        'Soft'    { $fg = $t.Deep; $bg = $t.GoodBg; $border = $t.GoodBorder }
        'Orange'  { $fg = $t.WarnInk; $bg = $t.WarnBg; $border = $t.WarnBorder }
    }
    $button.ForeColor = $fg
    $button.BackColor = $bg
    $button.FlatAppearance.BorderColor = $border
    $button.Tag = @{ Hint = $Hint; Reason = ''; Action = $Click; Invoking = $false }
    $button.Add_Click({
        param($src)
        if ($src.Tag.Invoking -or -not $src.Enabled) { return }
        $src.Tag.Invoking = $true
        try { & $src.Tag.Action $src }
        catch { Show-AsanUiError $_ }
        finally { $src.Tag.Invoking = $false }
    })
    $button.Add_Paint({
        param($src, $ev)
        if ($src.Enabled) { return }
        $t = $script:AsanGui.Theme
        $brush = [Drawing.SolidBrush]::new($t.Disabled)
        $pen = [Drawing.Pen]::new($t.DisabledBorder)
        try {
            $pen.DashStyle = 'Dash'
            $ev.Graphics.FillRectangle($brush, $src.ClientRectangle)
            $ev.Graphics.DrawRectangle($pen, 0, 0, ($src.ClientSize.Width - 1), ($src.ClientSize.Height - 1))
            $flags = [Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPadding, SingleLine'
            [Windows.Forms.TextRenderer]::DrawText($ev.Graphics, $src.Text, $src.Font, $src.ClientRectangle, $t.DisabledText, $flags)
        } finally {
            $brush.Dispose()
            $pen.Dispose()
        }
    })
    $ui.Tooltip.SetToolTip($button, $Hint)
    $button
}

function Register-AsanUiDisabledTip {
    param($Container)
    if ($Container -is [Windows.Forms.Button]) { return }
    $Container.Add_MouseMove({
        param($src, $ev)
        $ui = $script:AsanGui
        $hit = $src.GetChildAtPoint($ev.Location)
        if ($hit -eq $ui.HoverButton) { return }
        if ($ui.HoverButton) { $ui.Tooltip.Hide($ui.HoverButton.Parent); $ui.HoverButton = $null }
        if ($hit -is [Windows.Forms.Button] -and -not $hit.Enabled -and $hit.Tag.Reason) {
            $ui.HoverButton = $hit
            $ui.Tooltip.Show($hit.Tag.Reason, $src, $hit.Left, $hit.Bottom, 4200)
        }
    })
    $Container.Add_MouseLeave({
        param($src)
        $ui = $script:AsanGui
        if ($ui.HoverButton -and $ui.HoverButton.Parent -eq $src) {
            $ui.Tooltip.Hide($src)
            $ui.HoverButton = $null
        }
    })
    foreach ($child in $Container.Controls) { Register-AsanUiDisabledTip $child }
}

function New-AsanUiInput {
    param([switch]$Choice)
    $inputControl = if ($Choice) { [Windows.Forms.ComboBox]::new() } else { [Windows.Forms.TextBox]::new() }
    $inputControl.Dock = 'Fill'
    $inputControl.Margin = [Windows.Forms.Padding]::new(0, 4, 4, 3)
    if ($Choice) {
        $inputControl.DropDownStyle = 'DropDownList'
        $inputControl.DropDownWidth = 470
    }
    $inputControl
}

function New-AsanUiTextPanel {
    param([switch]$Log)
    $t = $script:AsanGui.Theme
    $panel = [Windows.Forms.Panel]::new()
    $panel.Dock = 'Fill'
    $panel.BorderStyle = 'FixedSingle'
    $panel.Padding = [Windows.Forms.Padding]::new(10, 5, 8, 5)
    $panel.Margin = [Windows.Forms.Padding]::new(0)
    $panel.BackColor = if ($Log) { $t.Log } else { $t.White }
    $box = [Windows.Forms.TextBox]::new()
    $box.Dock = 'Fill'
    $box.BorderStyle = 'None'
    $box.BackColor = $panel.BackColor
    $box.ForeColor = if ($Log) { $t.LogText } else { $t.Secondary }
    if ($Log) { $box.Font = $script:AsanGui.FontLog }
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Vertical'
    $panel.Controls.Add($box)
    @{ Panel = $panel; Text = $box }
}

function New-AsanUiGrid {
    param([string[]]$Headers, [int[]]$Widths)
    $ui = $script:AsanGui
    $t = $ui.Theme
    $grid = [Windows.Forms.DataGridView]::new()
    $grid.Dock = 'Fill'
    $grid.Margin = [Windows.Forms.Padding]::new(0)
    $grid.BackgroundColor = $t.White
    $grid.GridColor = $t.GridLine
    $grid.BorderStyle = 'FixedSingle'
    $grid.CellBorderStyle = 'SingleHorizontal'
    $grid.ReadOnly = $true
    $grid.RowHeadersVisible = $false
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.MultiSelect = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.EnableHeadersVisualStyles = $false
    $grid.ColumnHeadersHeightSizeMode = 'DisableResizing'
    $grid.ColumnHeadersHeight = 34
    $grid.ColumnHeadersDefaultCellStyle.BackColor = $t.GridHead
    $grid.ColumnHeadersDefaultCellStyle.ForeColor = $t.White
    $grid.ColumnHeadersDefaultCellStyle.SelectionBackColor = $t.GridHead
    $grid.ColumnHeadersDefaultCellStyle.Font = $ui.FontBold
    $grid.ColumnHeadersDefaultCellStyle.WrapMode = 'False'
    $grid.ColumnHeadersDefaultCellStyle.Padding = [Windows.Forms.Padding]::new(8, 2, 8, 2)
    $grid.DefaultCellStyle.Padding = [Windows.Forms.Padding]::new(8, 2, 8, 2)
    $grid.DefaultCellStyle.SelectionBackColor = $t.GoodBg
    $grid.DefaultCellStyle.SelectionForeColor = $t.Deep
    $grid.AlternatingRowsDefaultCellStyle.BackColor = $t.Alternate
    $grid.RowTemplate.Height = 32
    for ($i = 0; $i -lt $Headers.Count; $i++) {
        $column = [Windows.Forms.DataGridViewTextBoxColumn]::new()
        $column.HeaderText = $Headers[$i]
        $column.Tag = $Widths[$i]
        $column.SortMode = 'NotSortable'
        if ($Widths[$i] -eq 0) {
            $column.MinimumWidth = 54
            $column.AutoSizeMode = 'Fill'
        } else { $column.Width = $Widths[$i] }
        [void]$grid.Columns.Add($column)
    }
    $grid
}

function Set-AsanUiControlScale {
    param([float]$Scale)
    $ui = $script:AsanGui
    $ui.LayoutScale = $Scale
    $ui.Tabs.ItemSize = [Drawing.Size]::new([int](177 * $Scale),[int](34 * $Scale))
    foreach ($grid in $ui.Preview,$ui.DbGrid) {
        $grid.ColumnHeadersHeight = [int](34 * $Scale)
        $grid.RowTemplate.Height = [int](32 * $Scale)
        $padding = [Windows.Forms.Padding]::new([int](8 * $Scale),[int](2 * $Scale),[int](8 * $Scale),[int](2 * $Scale))
        $grid.DefaultCellStyle.Padding = $padding
        $grid.ColumnHeadersDefaultCellStyle.Padding = $padding
        foreach ($column in $grid.Columns) {
            if ($column.Tag) { $column.Width = [int]($column.Tag * $Scale) }
            else { $column.MinimumWidth = [int](54 * $Scale) }
        }
    }
    foreach ($combo in $ui.BackupCandidate,$ui.SaveLocation,$ui.BackupFiles,$ui.RestoreCandidate,$ui.Fields.Adapter,$ui.Fields.WorkType) {
        $combo.DropDownWidth = [int](470 * $Scale)
    }
}

function New-AsanUiCard {
    param([int]$Columns, [int[]]$Rows, [int[]]$Widths)
    $card = New-AsanUiTable $Columns $Rows $Widths
    $card.BackColor = $script:AsanGui.Theme.White
    $card.CellBorderStyle = 'None'
    $card.Margin = [Windows.Forms.Padding]::new(0, 0, 8, 0)
    $card.Padding = [Windows.Forms.Padding]::new(12, 5, 12, 5)
    $card
}

function New-AsanUiStepHeading {
    param([string]$Step, [string]$Text)
    $ui = $script:AsanGui
    $row = New-AsanUiTable 2 @(28) @(59,-100)
    $badge = New-AsanUiLabel $Step -Bold
    $badge.Font = $ui.FontSmallBold
    $badge.TextAlign = 'MiddleCenter'
    $badge.BackColor = $ui.Theme.Primary
    $badge.ForeColor = $ui.Theme.White
    $badge.Margin = [Windows.Forms.Padding]::new(0, 3, 8, 3)
    $row.Controls.Add($badge,0,0)
    $row.Controls.Add((New-AsanUiLabel $Text -Bold),1,0)
    $row
}

function Add-AsanUiTab {
    param([string]$Text)
    $page = [Windows.Forms.TabPage]::new($Text)
    $page.Padding = [Windows.Forms.Padding]::new(10)
    $page.BackColor = $script:AsanGui.Theme.Canvas
    $script:AsanGui.Tabs.TabPages.Add($page)
    $page
}

function Add-AsanUiHeader {
    $ui = $script:AsanGui
    $t = $ui.Theme
    $header = New-AsanUiTable 3 @(52) @(46,-100,160)
    $header.BackColor = $t.Header
    $header.Padding = [Windows.Forms.Padding]::new(16, 0, 16, 0)
    $symbol = [Windows.Forms.Panel]::new()
    $symbol.Dock = 'Fill'
    $symbol.Margin = [Windows.Forms.Padding]::new(0)
    $symbol.Add_Paint({
        param($src, $ev)
        $t = $script:AsanGui.Theme
        $scale = [float]($src.ClientSize.Height / 52.0)
        $ev.Graphics.ScaleTransform($scale, $scale)
        $accent = [Drawing.Pen]::new($t.OrangeLine, 2)
        $white = [Drawing.Pen]::new($t.White, 2)
        try {
            $ev.Graphics.SmoothingMode = 'AntiAlias'
            $ev.Graphics.DrawRectangle($white, 2, 14, 31, 19)
            $ev.Graphics.DrawLine($white, 17, 33, 17, 39)
            $ev.Graphics.DrawLine($white, 9, 39, 25, 39)
            $ev.Graphics.DrawLines($accent, [Drawing.Point[]]@(
                [Drawing.Point]::new(6,24), [Drawing.Point]::new(12,24), [Drawing.Point]::new(16,19),
                [Drawing.Point]::new(20,28), [Drawing.Point]::new(24,23), [Drawing.Point]::new(30,23)))
        } finally {
            $ev.Graphics.ResetTransform()
            $accent.Dispose()
            $white.Dispose()
        }
    })
    $headText = New-AsanUiTable 1 @(28,24) @(-100)
    $title = New-AsanUiLabel '아산병원 PC 네트워크 설정'
    $title.Font = $ui.FontTitle
    $title.ForeColor = $t.White
    $subtitle = New-AsanUiLabel "네트워크 및 자산 관리  ·  $AppVersion"
    $subtitle.ForeColor = $t.HeaderSub
    $subtitle.Font = $ui.FontSmall
    $headText.Controls.Add($title,0,0)
    $headText.Controls.Add($subtitle,0,1)
    $utilities = New-AsanUiFlow -Right
    $utilities.Padding = [Windows.Forms.Padding]::new(0, 9, 0, 0)
    $ui.Refresh = New-AsanUiButton '새로고침 F5' { Start-AsanUiRefresh } Header 'PC, 어댑터 및 백업 목록을 다시 확인합니다.'
    $utilities.Controls.Add($ui.Refresh)
    $header.Controls.Add($symbol,0,0)
    $header.Controls.Add($headText,1,0)
    $header.Controls.Add($utilities,2,0)
    $ui.Root.Controls.Add($header,0,0)

    $line = [Windows.Forms.Panel]::new()
    $line.Dock = 'Fill'
    $line.Margin = [Windows.Forms.Padding]::new(0)
    $line.BackColor = $t.OrangeLine
    $ui.Root.Controls.Add($line,0,1)

    $meta = New-AsanUiTable 3 @(29,29) @(-46,-36,-18)
    $meta.BackColor = $t.Meta
    $meta.Padding = [Windows.Forms.Padding]::new(16, 0, 16, 0)
    $ui.Computer = New-AsanUiLabel 'PC 정보를 읽는 중입니다' -Bold
    $ui.Model = New-AsanUiLabel '' -Bold
    $ui.Address = New-AsanUiLabel ''
    $ui.Links = New-AsanUiLabel ''
    $ui.DbStatus = New-AsanUiLabel '자산 DB 확인 중'
    $ui.DbStatus.Font = $ui.FontSmall
    $ui.Dhcp = New-AsanUiLabel '' -Bold
    foreach ($badge in $ui.Model, $ui.Dhcp) {
        $badge.TextAlign = 'MiddleCenter'
        $badge.Margin = [Windows.Forms.Padding]::new(5, 3, 0, 3)
        $badge.Font = $ui.FontSmallBold
    }
    $meta.Controls.Add($ui.Computer,0,0)
    $meta.Controls.Add($ui.Address,1,0)
    $meta.Controls.Add($ui.Model,2,0)
    $meta.Controls.Add($ui.Links,0,1)
    $meta.Controls.Add($ui.DbStatus,1,1)
    $meta.Controls.Add($ui.Dhcp,2,1)
    $ui.Root.Controls.Add($meta,0,2)

    $warning = New-AsanUiTable 2 @(40) @(4,-100)
    $warning.BackColor = $t.BadBg
    $stripe = [Windows.Forms.Panel]::new()
    $stripe.Dock = 'Fill'
    $stripe.Margin = [Windows.Forms.Padding]::new(0)
    $stripe.BackColor = $t.Bad
    $ui.CableWarning = New-AsanUiLabel '유선 랜선이 연결되어 있지 않습니다. 랜선을 연결한 뒤 새로고침하세요.' -Bold
    $ui.CableWarning.ForeColor = $t.BadInk
    $ui.CableWarning.Padding = [Windows.Forms.Padding]::new(12,0,12,0)
    $warning.Controls.Add($stripe,0,0)
    $warning.Controls.Add($ui.CableWarning,1,0)
    $ui.WarningStripe = $stripe
    $ui.Warning = $warning
    $warning.Visible = $false
    $ui.Root.Controls.Add($warning,0,3)
}

function Add-AsanUiFooter {
    $ui = $script:AsanGui
    $footer = New-AsanUiTable 2 @(38) @(-100,175)
    $footer.BackColor = $ui.Theme.Meta
    $footer.Padding = [Windows.Forms.Padding]::new(16, 0, 16, 0)
    $ui.Status = New-AsanUiLabel '대기 중'
    $flow = New-AsanUiFlow -Right
    $flow.Padding = [Windows.Forms.Padding]::new(0, 3, 0, 0)
    $ui.LogToggle = New-AsanUiButton '상세 로그 보기' { Switch-AsanUiLog }
    $flow.Controls.Add($ui.LogToggle)
    $footer.Controls.Add($ui.Status,0,0)
    $footer.Controls.Add($flow,1,0)
    $ui.Root.Controls.Add($footer,0,5)
    $log = New-AsanUiTextPanel -Log
    $ui.Log = $log.Text
    $ui.LogPanel = $log.Panel
    $ui.LogPanel.Visible = $false
    $ui.Root.Controls.Add($log.Panel,0,6)
}

function Add-AsanUiBackupTab {
    $ui = $script:AsanGui
    $page = Add-AsanUiTab '1. 기존 PC 백업'
    $body = New-AsanUiTable 2 @(-100,40) @(-53,-47)
    $left = New-AsanUiCard 1 @(30,32,-100) @(-100)
    $left.Controls.Add((New-AsanUiLabel '백업 기준 물리 어댑터' -Bold),0,0)
    $ui.BackupAdapter = New-AsanUiInput -Choice
    $ui.BackupAdapter.AccessibleName = '백업 기준 물리 어댑터'
    $ui.BackupAdapter.DisplayMember = 'Label'
    $ui.BackupAdapter.Add_SelectionChangeCommitted({ Start-AsanUiBackupAdapterRead })
    $left.Controls.Add($ui.BackupAdapter,0,1)
    $ui.Preview = New-AsanUiGrid @('항목','현재 PC 및 NetClient6') @(156,0)
    $left.Controls.Add($ui.Preview,0,2)
    $body.Controls.Add($left,0,0)

    $right = New-AsanUiCard 1 @(30,-100,26,36) @(-100)
    $right.Margin = [Windows.Forms.Padding]::new(0)
    $right.Controls.Add((New-AsanUiLabel '자산 DB 사전 매칭' -Bold),0,0)
    $match = New-AsanUiTextPanel
    $ui.BackupMatch = $match.Text
    $right.Controls.Add($match.Panel,0,1)
    $right.Controls.Add((New-AsanUiLabel '동일 IP 자산 선택'),0,2)
    $ui.BackupCandidate = New-AsanUiInput -Choice
    $ui.BackupCandidate.AccessibleName = '백업 DB 중복 후보'
    $ui.BackupCandidate.Add_SelectionChangeCommitted({ Set-AsanUiBackupMatch })
    $right.Controls.Add($ui.BackupCandidate,0,3)
    $body.Controls.Add($right,1,0)

    $ui.SaveLocation = New-AsanUiInput -Choice
    $ui.SaveLocation.AccessibleName = '로컬 저장 위치'
    $ui.SaveLocation.DisplayMember = 'Label'
    $ui.SaveLocation.Add_SelectedIndexChanged({ Sync-AsanUiAction })
    $dest = New-AsanUiTable 2 @(34) @(105,-100)
    $dest.Margin = [Windows.Forms.Padding]::new(12, 4, 8, 0)
    $dest.Controls.Add((New-AsanUiLabel '로컬 저장 위치'),0,0)
    $dest.Controls.Add($ui.SaveLocation,1,0)
    $body.Controls.Add($dest,0,1)
    $buttons = New-AsanUiFlow -Right
    $buttons.Padding = [Windows.Forms.Padding]::new(0, 4, 0, 0)
    $ui.SaveBackup = New-AsanUiButton '백업 JSON 저장' { Save-AsanUiBackup } Primary
    $buttons.Controls.Add($ui.SaveBackup)
    $body.Controls.Add($buttons,1,1)
    $page.Controls.Add($body)
}

function Add-AsanUiRestoreTab {
    $ui = $script:AsanGui
    $page = Add-AsanUiTab '2. 새 PC 복원 및 수정'
    $body = New-AsanUiTable 2 @(-100) @(-48,-52)
    $source = New-AsanUiCard 2 @(28,34,28,34,27,34,-100,36) @(-100,112)
    $source.Controls.Add((New-AsanUiStepHeading '1단계' '복원 원본 및 자산 확인'),0,0)
    $source.SetColumnSpan($source.GetControlFromPosition(0,0),2)
    $ui.BackupFiles = New-AsanUiInput -Choice
    $ui.BackupFiles.DisplayMember = 'Label'
    $ui.BackupFiles.AccessibleName = '백업 JSON 또는 수동 입력'
    $ui.BackupFiles.Add_SelectionChangeCommitted({ Open-AsanUiRestoreSource })
    $source.Controls.Add($ui.BackupFiles,0,1)
    $ui.BrowseBackup = New-AsanUiButton 'JSON 열기' { Open-AsanUiBackupDialog }
    $source.Controls.Add($ui.BrowseBackup,1,1)
    $source.Controls.Add((New-AsanUiLabel '구 관리번호 또는 IP 주소'),0,2)
    $ui.Lookup = New-AsanUiInput
    $ui.Lookup.AccessibleName = '구 관리번호 또는 IP 주소'
    $ui.Lookup.Add_KeyDown({
        param($src, $ev)
        if ($ev.KeyCode -eq 'Enter' -and $src.Enabled -and $script:AsanGui.MatchAsset.Enabled) {
            $ev.SuppressKeyPress = $true
            $script:AsanGui.MatchAsset.PerformClick()
        }
    })
    $source.Controls.Add($ui.Lookup,0,3)
    $ui.MatchAsset = New-AsanUiButton 'DB 매칭' { Find-AsanUiRestoreMatch }
    $source.Controls.Add($ui.MatchAsset,1,3)
    $source.Controls.Add((New-AsanUiLabel '동일 IP 자산 선택'),0,4)
    $ui.RestoreCandidate = New-AsanUiInput -Choice
    $ui.RestoreCandidate.AccessibleName = '복원 DB 중복 후보'
    $ui.RestoreCandidate.Add_SelectionChangeCommitted({ Set-AsanUiRestoreMatch })
    $source.Controls.Add($ui.RestoreCandidate,0,5)
    $source.SetColumnSpan($ui.RestoreCandidate,2)
    $summary = New-AsanUiTextPanel
    $ui.RestoreMatch = $summary.Text
    $source.Controls.Add($summary.Panel,0,6)
    $source.SetColumnSpan($summary.Panel,2)
    $wifiButtons = New-AsanUiFlow -Right
    $wifiButtons.Padding = [Windows.Forms.Padding]::new(0, 3, 0, 0)
    $ui.WifiSetupButton = New-AsanUiButton 'Wi-Fi 자동설정 실행' { Start-AsanUiWifiSetup }
    $ui.WifiCopyId = New-AsanUiButton '사번 복사' { Copy-AsanUiText $script:AsanGui.BackupSource.Data.NetClientEmpId }
    $ui.WifiCopyId.Visible = $false
    $wifiButtons.Controls.Add($ui.WifiSetupButton)
    $wifiButtons.Controls.Add($ui.WifiCopyId)
    $source.Controls.Add($wifiButtons,0,7)
    $source.SetColumnSpan($wifiButtons,2)
    $body.Controls.Add($source,0,0)

    $target = New-AsanUiCard 2 @(28,31,31,31,31,31,29,24,-100,36) @(103,-100)
    $target.Margin = [Windows.Forms.Padding]::new(0)
    $target.Controls.Add((New-AsanUiStepHeading '2단계' '적용할 설정'),0,0)
    $target.SetColumnSpan($target.GetControlFromPosition(0,0),2)
    $keys = @('Name','Group','Ip','Gateway','Adapter','WorkType')
    $labels = @('관리번호','작업그룹','IPv4 주소','게이트웨이','물리 어댑터','작업 유형')
    for ($i = 0; $i -lt $keys.Count; $i++) {
        $target.Controls.Add((New-AsanUiLabel $labels[$i]),0,($i + 1))
        $control = New-AsanUiInput -Choice:($i -ge 4)
        $control.AccessibleName = $labels[$i]
        $target.Controls.Add($control,1,($i + 1))
        $ui.Fields[$keys[$i]] = $control
    }
    $ui.Fields.Adapter.DisplayMember = 'Label'
    $ui.Fields.Adapter.Add_SelectedIndexChanged({ Sync-AsanUiAction })
    $ui.Fields.WorkType.Add_SelectionChangeCommitted({ Set-AsanUiTargetName })
    $ui.Fields.Ip.Add_TextChanged({ Set-AsanUiGatewaySuggestion })
    $ui.Fields.Gateway.Add_TextChanged({
        param($src)
        if (-not $script:AsanGui.SuggestingGateway) { $script:AsanGui.AutoGateway = -not $src.Text.Trim() }
        Sync-AsanUiAction
    })
    $ui.Fields.Gateway.Add_Leave({
        param($src)
        if (-not $src.Text.Trim()) { Set-AsanUiGatewaySuggestion }
    })
    foreach ($key in 'Name','Group') {
        $ui.Fields[$key].Add_TextChanged({ Sync-AsanUiAction })
    }
    $dnsSummary = if ($FixedDnsPrimary -and $FixedDnsSecond) { "$FixedDnsPrimary / $FixedDnsSecond" } else { '미설정 (환경변수·site.local.json)' }
    $fixed = New-AsanUiLabel "고정 /24  ·  DNS $dnsSummary"
    $fixed.Font = $ui.FontSmall
    $fixed.ForeColor = $ui.Theme.Muted
    $ui.FixedDnsLabel = $fixed
    $target.Controls.Add($fixed,0,7)
    $target.SetColumnSpan($fixed,2)
    $ui.RestoreNotice = New-AsanUiLabel ''
    $ui.RestoreNotice.Font = $ui.FontSmall
    $target.Controls.Add($ui.RestoreNotice,0,8)
    $target.SetColumnSpan($ui.RestoreNotice,2)
    $ui.Tooltip.SetToolTip($ui.RestoreNotice, '선택한 물리 어댑터의 상태와 복원 진행 단계가 표시됩니다.')
    $buttons = New-AsanUiFlow -Right
    $buttons.Padding = [Windows.Forms.Padding]::new(0, 3, 0, 0)
    $ui.Apply = New-AsanUiButton '설정 적용' { Start-AsanUiRestore } Primary
    $ui.NetClientButton = New-AsanUiButton '넷클라 설치 · 자동입력' { Start-AsanUiNetClientSetup } Soft '네트워크 개통 확인 후 NetClient6를 설치하고 자동 입력합니다.'
    $ui.NetClientCancel = New-AsanUiButton '대기 취소' { Stop-AsanUiNetClientSetup } Orange 'NetClient6 창 대기 및 자동 입력을 취소합니다.'
    $ui.NetClientCancel.Visible = $false
    $ui.Scan = New-AsanUiButton '어댑터 재탐색' { Start-AsanUiRefresh } Secondary 'Alt+R'
    foreach ($actionButton in $ui.Apply, $ui.NetClientButton, $ui.NetClientCancel, $ui.Scan) {
        $actionButton.Padding = [Windows.Forms.Padding]::new(10, 0, 10, 0)
    }
    $buttons.Controls.Add($ui.Apply)
    $buttons.Controls.Add($ui.NetClientButton)
    $buttons.Controls.Add($ui.NetClientCancel)
    $buttons.Controls.Add($ui.Scan)
    $target.Controls.Add($buttons,0,9)
    $target.SetColumnSpan($buttons,2)
    $body.Controls.Add($target,1,0)
    $page.Controls.Add($body)
}

function Add-AsanUiDbTab {
    $ui = $script:AsanGui
    $page = Add-AsanUiTab '3. DB 검색 및 갱신'
    $body = New-AsanUiCard 1 @(35,30,-100) @(-100)
    $body.Margin = [Windows.Forms.Padding]::new(0)
    $tools = New-AsanUiTable 4 @(34) @(154,-100,94,112)
    $tools.Controls.Add((New-AsanUiLabel '구·신 관리번호 또는 IP'),0,0)
    $ui.Search = New-AsanUiInput
    $ui.Search.AccessibleName = '구·신 관리번호 또는 IP 검색'
    $ui.Search.Add_TextChanged({
        $ui = $script:AsanGui
        $ui.FilterTimer.Stop()
        $ui.FilterTimer.Start()
        Sync-AsanUiAction
    })
    $tools.Controls.Add($ui.Search,1,0)
    $ui.ClearSearch = New-AsanUiButton '지우기' { $script:AsanGui.Search.Clear() }
    $ui.ClearSearch.Dock = 'Fill'
    $ui.ClearSearch.Margin = [Windows.Forms.Padding]::new(3, 2, 5, 2)
    $tools.Controls.Add($ui.ClearSearch,2,0)
    $ui.UpdateDb = New-AsanUiButton 'DB 갱신' { Open-AsanUiDbDialog } Primary 'Alt+U'
    $tools.Controls.Add($ui.UpdateDb,3,0)
    $body.Controls.Add($tools,0,0)
    $ui.SearchStatus = New-AsanUiLabel '자산 DB를 읽는 중입니다.'
    $body.Controls.Add($ui.SearchStatus,0,1)
    $ui.DbGrid = New-AsanUiGrid @('구 관리번호','신규 관리번호','재출고','구분','DB IPv4','부서 및 설치장소') @(114,122,67,83,133,0)
    $ui.DbGrid.VirtualMode = $true
    $ui.DbGrid.Tag = @()
    $ui.DbGrid.Add_CellValueNeeded({
        param($src, $ev)
        if ($ev.RowIndex -ge $src.Tag.Count) { return }
        $record = $src.Tag[$ev.RowIndex]
        $ev.Value = switch ($ev.ColumnIndex) {
            0 { $record.OldID }
            1 { $record.NewID }
            2 { if ($record.ReissuedFlag) { '재출고' } }
            3 { $record.WorkType }
            4 { $record.DB_IP }
            5 { "$($record.Dept) / $($record.Location)" }
        }
    })
    $ui.DbGrid.Add_CellToolTipTextNeeded({
        param($src, $ev)
        if ($ev.RowIndex -ge 0 -and $ev.RowIndex -lt $src.Tag.Count -and $ev.ColumnIndex -eq 5) {
            $record = $src.Tag[$ev.RowIndex]
            $ev.ToolTipText = "$($record.Dept) / $($record.Location)"
        }
    })
    $ui.DbGrid.Add_CellDoubleClick({
        param($src, $ev)
        if ($ev.RowIndex -lt 0 -or $ev.RowIndex -ge $src.Tag.Count -or $script:AsanGui.Active -or $script:AsanGui.RestoreJob -or -not $script:AsanGui.Info) { return }
        $script:AsanGui.Tabs.SelectedIndex = 1
        $script:AsanGui.Lookup.Text = $src.Tag[$ev.RowIndex].OldID
        Find-AsanUiRestoreMatch
    })
    $body.Controls.Add($ui.DbGrid,0,2)
    $page.Controls.Add($body)
}

function Add-AsanUiToolsTab {
    $ui = $script:AsanGui
    $page = Add-AsanUiTab '4. 유지보수 및 빠른 도구'
    $body = New-AsanUiTable 2 @(-100) @(-52,-48)
    $network = New-AsanUiCard 1 @(34,37,34,34,34,-100) @(-100)
    $network.Controls.Add((New-AsanUiLabel '네트워크 점검' -Bold),0,0)
    $network.Controls.Add((New-AsanUiLabel '게이트웨이, DNS, 백업 서버의 Ping을 확인합니다.'),0,1)
    $row = New-AsanUiFlow
    $ui.Reset = New-AsanUiButton '유선 리셋 및 개통 점검' { Start-AsanUiMaintenance -Reset } Orange 'Alt+B'
    $ui.Ping = New-AsanUiButton '개통 점검(Ping)' { Start-AsanUiMaintenance } Secondary '게이트웨이, DNS, 백업 서버 응답을 확인합니다.'
    $row.Controls.AddRange(@($ui.Reset,$ui.Ping))
    $network.Controls.Add($row,0,2)
    $network.Controls.Add((New-AsanUiLabel 'Windows 설정' -Bold),0,3)
    $row = New-AsanUiFlow
    $row.Controls.Add((New-AsanUiButton '네트워크 연결 열기' { Start-Process 'ncpa.cpl' }))
    $row.Controls.Add((New-AsanUiButton '시스템 속성 열기' { Start-Process 'sysdm.cpl' }))
    $network.Controls.Add($row,0,4)
    $body.Controls.Add($network,0,0)

    $help = New-AsanUiCard 1 @(34,37,35,38,-100) @(-100)
    $help.Margin = [Windows.Forms.Padding]::new(0)
    $help.Controls.Add((New-AsanUiLabel '등록 및 작업 기록' -Bold),0,0)
    $help.Controls.Add((New-AsanUiLabel '신규 관리번호, 사번, 부서, 위치를 확인·복사합니다.'),0,1)
    $row = New-AsanUiFlow
    $ui.Register = New-AsanUiButton '넷클라 등록 도우미' { [void](Show-AsanUiNetClientSidePanel) } Soft 'Alt+C'
    $row.Controls.Add($ui.Register)
    $help.Controls.Add($row,0,2)
    $row = New-AsanUiFlow
    $row.Controls.Add((New-AsanUiButton '작업 로그 열기' { Switch-AsanUiLog -Show }))
    $help.Controls.Add($row,0,3)
    $body.Controls.Add($help,1,0)
    $page.Controls.Add($body)
}

function New-AsanGuiForm {
    $form = [Windows.Forms.Form]::new()
    $ui = @{
        Form = $form
        Theme = New-AsanUiTheme
        Fields = @{}
        FontBody = [Drawing.Font]::new('Malgun Gothic', [float]9)
        FontBold = [Drawing.Font]::new('Malgun Gothic', [float]9, [Drawing.FontStyle]::Bold)
        FontTitle = [Drawing.Font]::new('Malgun Gothic', [float]12.5, [Drawing.FontStyle]::Bold)
        FontTab = [Drawing.Font]::new('Malgun Gothic', [float]9.5)
        FontTabBold = [Drawing.Font]::new('Malgun Gothic', [float]9.5, [Drawing.FontStyle]::Bold)
        FontSmall = [Drawing.Font]::new('Malgun Gothic', [float]8.5)
        FontSmallBold = [Drawing.Font]::new('Malgun Gothic', [float]8.5, [Drawing.FontStyle]::Bold)
        FontLog = [Drawing.Font]::new('Consolas', [float]8.5)
        Tooltip = [Windows.Forms.ToolTip]::new()
        TaskTimer = [Windows.Forms.Timer]::new()
        FilterTimer = [Windows.Forms.Timer]::new()
        Records = @()
        AutoGateway = $true
        ActivationPassed = $false
        LayoutScale = 1
    }
    $script:AsanGui = $ui
    try {
        $form.SuspendLayout()
        $form.Text = "Asan PC NetConfig $AppVersion"
        $form.StartPosition = 'CenterScreen'
        $form.AutoScaleDimensions = [Drawing.SizeF]::new(96,96)
        $form.AutoScaleMode = 'Dpi'
        $form.Font = $ui.FontBody
        $form.BackColor = $ui.Theme.Canvas
        $form.ForeColor = $ui.Theme.Ink
        $form.MinimumSize = [Drawing.Size]::new(960,640)
        $form.Size = [Drawing.Size]::new(1040,720)
        $form.KeyPreview = $true
        $ui.Root = New-AsanUiTable 1 @(52,2,58,0,-100,38,0) @(-100)
        $form.Controls.Add($ui.Root)
        Add-AsanUiHeader
        Add-AsanUiFooter
        $ui.Tabs = [Windows.Forms.TabControl]::new()
        $ui.Tabs.Dock = 'Fill'
        $ui.Tabs.Margin = [Windows.Forms.Padding]::new(12,8,12,6)
        $ui.Tabs.Font = $ui.FontTab
        $ui.Tabs.DrawMode = 'OwnerDrawFixed'
        $ui.Tabs.SizeMode = 'Fixed'
        $ui.Tabs.Add_SelectedIndexChanged({ Update-AsanUiLogLayout })
        $ui.Tabs.Add_DrawItem({
            param($src, $ev)
            $ui = $script:AsanGui
            $selected = $ev.Index -eq $src.SelectedIndex
            $bg = if ($selected) { $ui.Theme.White } else { $ui.Theme.Tab }
            $font = if ($selected) { $ui.FontTabBold } else { $ui.FontTab }
            $brush = [Drawing.SolidBrush]::new($bg)
            try { $ev.Graphics.FillRectangle($brush,$ev.Bounds) } finally { $brush.Dispose() }
            if ($selected) {
                $bar = [Drawing.SolidBrush]::new($ui.Theme.Primary)
                try { $ev.Graphics.FillRectangle($bar,$ev.Bounds.X,$ev.Bounds.Y,$ev.Bounds.Width,[int](4 * $ui.LayoutScale)) }
                finally { $bar.Dispose() }
            }
            $flags = [Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, SingleLine, EndEllipsis'
            [Windows.Forms.TextRenderer]::DrawText($ev.Graphics, $src.TabPages[$ev.Index].Text, $font, $ev.Bounds, $ui.Theme.Ink, $flags)
        })
        $ui.Root.Controls.Add($ui.Tabs,0,4)
        Add-AsanUiBackupTab
        Add-AsanUiRestoreTab
        Add-AsanUiDbTab
        Add-AsanUiToolsTab
        Set-AsanUiControlScale ($form.CurrentAutoScaleDimensions.Height / 96)
        $ui.TaskTimer.Interval = 120
        $ui.TaskTimer.Add_Tick({ Receive-AsanUiTask })
        $ui.FilterTimer.Interval = 160
        $ui.FilterTimer.Add_Tick({
            param($src)
            $src.Stop()
            Update-AsanUiSearch
        })
        $form.Add_KeyDown({
            param($src, $ev)
            if ($src -eq $script:AsanGui.Form) { Invoke-AsanUiShortcut $ev }
        })
        $form.Add_Resize({ Update-AsanUiLogLayout })
        $form.Add_FormClosing({
            param($src, $ev)
            if ($src -eq $script:AsanGui.Form -and $script:AsanGui.Active) {
                $ev.Cancel = $true
                Set-AsanUiStatus '현재 작업이 끝나면 창을 닫을 수 있습니다.'
            }
        })
        $form.Add_FormClosed({
            param($src)
            if ($src -eq $script:AsanGui.Form) {
                $script:AsanGui.TaskTimer.Stop()
                $script:AsanGui.FilterTimer.Stop()
                Close-AsanUiNetClientSidePanel
            }
        })
        Register-AsanUiDisabledTip $form
        $form.ResumeLayout($true)
        Set-AsanUiControlScale ($form.CurrentAutoScaleDimensions.Height / 96)
        Update-AsanUiBannerState
        Sync-AsanUiAction
        return $form
    } catch {
        Close-AsanGui
        throw
    }
}

function Get-AsanUiSidePanelLocation {
    param(
        [Drawing.Rectangle]$MainBounds,
        [Drawing.Size]$PanelSize,
        [Drawing.Rectangle]$WorkingArea
    )
    $gap = 8
    $rightX = $MainBounds.Right + $gap
    $leftX = $MainBounds.Left - $PanelSize.Width - $gap
    $x = if (($rightX + $PanelSize.Width) -le $WorkingArea.Right) {
        $rightX
    } elseif ($leftX -ge $WorkingArea.Left) {
        $leftX
    } else {
        [Math]::Max($WorkingArea.Left, $WorkingArea.Right - $PanelSize.Width)
    }
    $maxY = [Math]::Max($WorkingArea.Top, $WorkingArea.Bottom - $PanelSize.Height)
    $y = [Math]::Max($WorkingArea.Top, [Math]::Min($MainBounds.Top, $maxY))
    return [Drawing.Point]::new([int]$x, [int]$y)
}

function Set-AsanUiSidePanelLocation {
    param($SideForm, [Drawing.Rectangle]$WorkingArea = [Drawing.Rectangle]::Empty)
    $ui = $script:AsanGui
    if (-not $ui -or -not $SideForm -or $SideForm.IsDisposed) { return }
    $area = if ($WorkingArea.Width -gt 0 -and $WorkingArea.Height -gt 0) {
        $WorkingArea
    } else {
        ([Windows.Forms.Screen]::FromControl($ui.Form)).WorkingArea
    }
    $SideForm.Location = Get-AsanUiSidePanelLocation -MainBounds $ui.Form.Bounds -PanelSize $SideForm.Size -WorkingArea $area
}

function New-AsanUiNetClientSidePanel {
    $ui = $script:AsanGui
    $t = $ui.Theme
    $side = [Windows.Forms.Form]::new()
    $timers = [Collections.Generic.List[Windows.Forms.Timer]]::new()
    $slots = [Collections.Generic.List[hashtable]]::new()

    $side.SuspendLayout()
    $side.Text = '넷클라 등록 도우미'
    $side.StartPosition = 'Manual'
    $side.FormBorderStyle = 'FixedSingle'
    $side.MaximizeBox = $false
    $side.MinimizeBox = $false
    $side.ControlBox = $true
    $side.ShowInTaskbar = $false
    $side.TopMost = $true
    $side.KeyPreview = $true
    $side.Font = $ui.FontBody
    $side.BackColor = $t.Canvas
    $side.ForeColor = $t.Ink
    $side.AutoScaleDimensions = [Drawing.SizeF]::new(96, 96)
    $side.AutoScaleMode = 'Dpi'
    $side.ClientSize = [Drawing.Size]::new(332, 558)

    $root = New-AsanUiTable 1 @(38, 2, 36, -100, 42) @(-100)
    $side.Controls.Add($root)

    $header = New-AsanUiTable 2 @(38) @(-100, 78)
    $header.BackColor = $t.Header
    $header.Padding = [Windows.Forms.Padding]::new(12, 0, 8, 0)
    $headTitle = New-AsanUiLabel '넷클라 보조 도우미' -Bold
    $headTitle.ForeColor = $t.White
    $topToggle = [Windows.Forms.CheckBox]::new()
    $topToggle.Text = '항상 위'
    $topToggle.Checked = $true
    $topToggle.Dock = 'Fill'
    $topToggle.Margin = [Windows.Forms.Padding]::new(0)
    $topToggle.Font = $ui.FontSmallBold
    $topToggle.ForeColor = $t.White
    $topToggle.BackColor = $t.Header
    $topToggle.CheckAlign = 'MiddleLeft'
    $topToggle.TextAlign = 'MiddleLeft'
    $topToggle.Add_CheckedChanged({
        param($src)
        if ($script:AsanGui -and $script:AsanGui.SidePanel -and -not $script:AsanGui.SidePanel.Form.IsDisposed) {
            $script:AsanGui.SidePanel.Form.TopMost = $src.Checked
        }
    })
    $header.Controls.Add($headTitle, 0, 0)
    $header.Controls.Add($topToggle, 1, 0)
    $root.Controls.Add($header, 0, 0)

    $accentLine = [Windows.Forms.Panel]::new()
    $accentLine.Dock = 'Fill'
    $accentLine.Margin = [Windows.Forms.Padding]::new(0)
    $accentLine.BackColor = $t.OrangeLine
    $root.Controls.Add($accentLine, 0, 1)

    $summaryBar = New-AsanUiTable 2 @(36) @(4, -100)
    $summaryBar.BackColor = $t.WarnBg
    $summaryStripe = [Windows.Forms.Panel]::new()
    $summaryStripe.Dock = 'Fill'
    $summaryStripe.Margin = [Windows.Forms.Padding]::new(0)
    $summaryStripe.BackColor = $t.Orange
    $summaryLabel = New-AsanUiLabel '자동 입력 완료 0건 · 수동 확인/입력 필요 0건' -Bold
    $summaryLabel.Font = $ui.FontSmallBold
    $summaryLabel.ForeColor = $t.WarnInk
    $summaryLabel.Padding = [Windows.Forms.Padding]::new(10, 0, 8, 0)
    $summaryBar.Controls.Add($summaryStripe, 0, 0)
    $summaryBar.Controls.Add($summaryLabel, 1, 0)
    $root.Controls.Add($summaryBar, 0, 2)

    $listTable = New-AsanUiTable 1 @(47, 47, 47, 47, 47, 47, 47, 47, -100) @(-100)
    $listTable.Padding = [Windows.Forms.Padding]::new(8, 6, 8, 4)
    $listTable.BackColor = $t.Canvas

    for ($i = 0; $i -lt 9; $i++) {
        $rowCard = New-AsanUiTable 2 @(45) @(4, -100)
        $rowCard.BackColor = $t.White
        $rowCard.Margin = [Windows.Forms.Padding]::new(0, 0, 0, 2)
        $stripe = [Windows.Forms.Panel]::new()
        $stripe.Dock = 'Fill'
        $stripe.Margin = [Windows.Forms.Padding]::new(0)
        $stripe.BackColor = $t.Border

        $inner = New-AsanUiTable 2 @(19, 26) @(-100, 68)
        $inner.BackColor = $t.White
        $inner.Padding = [Windows.Forms.Padding]::new(6, 0, 6, 0)

        $caption = New-AsanUiLabel '' -Bold
        $caption.Font = $ui.FontSmallBold
        $badge = New-AsanUiLabel '수동입력' -Bold
        $badge.Font = $ui.FontSmallBold
        $badge.TextAlign = 'MiddleCenter'
        $badge.Margin = [Windows.Forms.Padding]::new(2, 1, 0, 1)

        $valueBox = [Windows.Forms.TextBox]::new()
        $valueBox.Dock = 'Fill'
        $valueBox.Margin = [Windows.Forms.Padding]::new(0, 2, 4, 1)
        $valueBox.Font = $ui.FontSmall
        $valueBox.ReadOnly = $true
        $valueBox.BackColor = $t.White
        $valueBox.ForeColor = $t.Ink

        $copyBtn = New-AsanUiButton '복사' {
            param($control)
            $raw = $control.Tag.ValueBox.Text.Trim()
            if ($control.Tag.Normalize) { $raw = $raw.TrimEnd('_').ToUpperInvariant() }
            Copy-AsanUiText $raw $control
        } Soft '해당 항목 값을 클립보드에 복사합니다.'
        $copyBtn.AutoSize = $false
        $copyBtn.Dock = 'Fill'
        $copyBtn.Height = 23
        $copyBtn.MinimumSize = [Drawing.Size]::new(0, 21)
        $copyBtn.Margin = [Windows.Forms.Padding]::new(2, 1, 0, 1)
        $copyBtn.Padding = [Windows.Forms.Padding]::new(2, 0, 2, 0)
        $copyBtn.Font = $ui.FontSmallBold
        $copyBtn.Tag.ValueBox = $valueBox
        $copyBtn.Tag.Normalize = $false
        $valueBox.Tag = $copyBtn
        $valueBox.Add_TextChanged({
            param($src)
            if ($src.Tag) {
                $empty = -not $src.Text.Trim().TrimEnd('_')
                Set-AsanUiButtonState $src.Tag $(if ($empty) { '복사할 등록 값이 없습니다.' })
            }
        })
        Add-AsanUiCopyFeedback $copyBtn $timers

        $inner.Controls.Add($caption, 0, 0)
        $inner.Controls.Add($badge, 1, 0)
        $inner.Controls.Add($valueBox, 0, 1)
        $inner.Controls.Add($copyBtn, 1, 1)
        $rowCard.Controls.Add($stripe, 0, 0)
        $rowCard.Controls.Add($inner, 1, 0)
        $listTable.Controls.Add($rowCard, 0, $i)

        $slots.Add(@{
            Card     = $rowCard
            Inner    = $inner
            Stripe   = $stripe
            Caption  = $caption
            Badge    = $badge
            ValueBox = $valueBox
            CopyBtn  = $copyBtn
        })
    }
    $root.Controls.Add($listTable, 0, 3)

    $footer = New-AsanUiTable 2 @(42) @(-100, 82)
    $footer.BackColor = $t.Meta
    $footer.Padding = [Windows.Forms.Padding]::new(8, 0, 8, 0)
    $leftFlow = New-AsanUiFlow
    $leftFlow.Padding = [Windows.Forms.Padding]::new(0, 4, 0, 0)
    $retryBtn = New-AsanUiButton '다시 자동입력 시도' { Start-AsanUiNetClientAutofill } Soft '실행 중인 NetClient6 창에 백업 정보를 다시 자동 입력합니다.'
    $retryBtn.Padding = [Windows.Forms.Padding]::new(10, 0, 10, 0)
    $leftFlow.Controls.Add($retryBtn)
    $rightFlow = New-AsanUiFlow -Right
    $rightFlow.Padding = [Windows.Forms.Padding]::new(0, 4, 0, 0)
    $closeBtn = New-AsanUiButton '닫기' { Close-AsanUiNetClientSidePanel } Secondary
    $closeBtn.Padding = [Windows.Forms.Padding]::new(10, 0, 10, 0)
    $rightFlow.Controls.Add($closeBtn)
    $footer.Controls.Add($leftFlow, 0, 0)
    $footer.Controls.Add($rightFlow, 1, 0)
    $root.Controls.Add($footer, 0, 4)

    $side.CancelButton = $closeBtn
    $side.Add_FormClosed({
        if ($script:AsanGui -and $script:AsanGui.SidePanel -and $script:AsanGui.SidePanel.Form -eq $this) {
            if ($script:AsanGui.HoverButton -and $script:AsanGui.HoverButton.FindForm() -eq $this) {
                $script:AsanGui.HoverButton = $null
            }
            foreach ($timer in $script:AsanGui.SidePanel.Timers) { $timer.Stop(); $timer.Dispose() }
            $script:AsanGui.SidePanel = $null
        }
    })
    Register-AsanUiDisabledTip $side
    $side.ResumeLayout($true)
    if ($ui.LayoutScale -gt 1 -and $side.Width -lt [int](320 * $ui.LayoutScale)) {
        $side.Scale([Drawing.SizeF]::new($ui.LayoutScale, $ui.LayoutScale))
    }

    return @{
        Form          = $side
        TopToggle     = $topToggle
        SummaryBar    = $summaryBar
        SummaryStripe = $summaryStripe
        SummaryLabel  = $summaryLabel
        Slots         = $slots
        RetryButton   = $retryBtn
        CloseButton   = $closeBtn
        Timers        = $timers
    }
}

function Close-AsanUiNetClientSidePanel {
    $ui = $script:AsanGui
    if (-not $ui -or -not $ui.SidePanel) { return }
    $panel = $ui.SidePanel
    $ui.SidePanel = $null
    if ($ui.HoverButton -and -not $panel.Form.IsDisposed -and $ui.HoverButton.FindForm() -eq $panel.Form) {
        $ui.HoverButton = $null
    }
    foreach ($timer in $panel.Timers) {
        $timer.Stop()
        $timer.Dispose()
    }
    if (-not $panel.Form.IsDisposed) {
        $panel.Form.Close()
        $panel.Form.Dispose()
    }
}

function Close-AsanGui {
    $ui = $script:AsanGui
    if (-not $ui) { return }
    Close-AsanUiNetClientSidePanel
    $ui.TaskTimer.Dispose()
    $ui.FilterTimer.Dispose()
    $ui.Tooltip.Dispose()
    if ($ui.Active) {
        try { $ui.Active.PowerShell.Stop() } catch { Write-Verbose $_.Exception.Message }
        $ui.Active.PowerShell.Dispose()
    }
    if ($ui.Worker) { $ui.Worker.Dispose() }
    $ui.Form.Dispose()
    foreach ($key in @($ui.Keys | Where-Object { $_ -like 'Font*' })) { $ui[$key].Dispose() }
    $script:AsanGui = $null
}
