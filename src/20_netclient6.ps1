function Initialize-Nc6Win32Probe {
    if ('Nc6Win32Probe' -as [type]) { return }

    $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
    $compiler.CompilerOptions = '/langversion:5'
    [void]$compiler.ReferencedAssemblies.Add('System.dll')
    Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public sealed class Nc6WriteResult
{
    public Dictionary<int, string> AutoFilled { get; private set; }
    public Dictionary<int, string> ManualRequired { get; private set; }
    public Dictionary<int, string> Reasons { get; private set; }
    public Dictionary<int, string> ReadBack { get; private set; }

    public Nc6WriteResult()
    {
        AutoFilled = new Dictionary<int, string>();
        ManualRequired = new Dictionary<int, string>();
        Reasons = new Dictionary<int, string>();
        ReadBack = new Dictionary<int, string>();
    }
}

public static class Nc6Win32Probe
{
    private const uint SetText = 0x000C;
    private const uint Text = 0x000D;
    private const uint TextLength = 0x000E;
    private const uint Command = 0x0111;
    private const uint AbortIfHung = 0x0002;
    private const int GwlStyle = -16;
    private const int EsReadOnly = 0x0800;
    private const int EnChange = 0x0300;
    private const int EnUpdate = 0x0400;
    private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr data);

    [DllImport("user32.dll")]
    private static extern bool EnumChildWindows(IntPtr root, EnumWindowsProc callback, IntPtr data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hwnd, StringBuilder name, int capacity);

    [DllImport("user32.dll")]
    private static extern int GetDlgCtrlID(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetParent(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hwnd);

    [DllImport("user32.dll")]
    private static extern bool IsWindowEnabled(IntPtr hwnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern int GetWindowLong(IntPtr hwnd, int index);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam,
        IntPtr lParam, uint flags, uint timeout, out UIntPtr result);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam,
        StringBuilder lParam, uint flags, uint timeout, out UIntPtr result);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam,
        string lParam, uint flags, uint timeout, out UIntPtr result);

    public static Dictionary<int, string> ReadControls(IntPtr root, int[] ids, int timeout)
    {
        var values = new Dictionary<int, string>();
        var ranks = new Dictionary<int, int>();
        var clock = Stopwatch.StartNew();
        var className = new StringBuilder(128);

        EnumChildWindows(root, delegate(IntPtr hwnd, IntPtr data)
        {
            if (clock.ElapsedMilliseconds >= timeout) return false;
            int id = GetDlgCtrlID(hwnd);
            if (Array.IndexOf(ids, id) < 0) return true;
            if (GetClassName(hwnd, className, className.Capacity) == 0 || className.ToString() != "Edit") return true;

            bool basicPage = IsOnBasicPage(hwnd, root);
            bool visible = IsWindowVisible(hwnd);
            if (!visible && !basicPage) return true;
            int rank = (visible ? 4 : 0) + (basicPage ? 2 : 0);
            int previousRank;
            if (ranks.TryGetValue(id, out previousRank) && previousRank >= rank + 1) return true;

            string value = ReadText(hwnd, clock, timeout, true);
            if (value.Length > 0) rank++;
            if (!ranks.TryGetValue(id, out previousRank) || rank > previousRank)
            {
                ranks[id] = rank;
                values[id] = value;
            }
            return true;
        }, IntPtr.Zero);
        return values;
    }

    public static Nc6WriteResult WriteControls(IntPtr root, IDictionary values, int timeout)
    {
        var typed = new Dictionary<int, string>();
        if (values != null)
        {
            foreach (DictionaryEntry entry in values)
            {
                if (entry.Key == null) continue;
                int id = Convert.ToInt32(entry.Key);
                string text = entry.Value == null ? String.Empty : Convert.ToString(entry.Value);
                typed[id] = text;
            }
        }
        return WriteControlsCore(root, typed, timeout);
    }

    private static Nc6WriteResult WriteControlsCore(IntPtr root, IDictionary<int, string> values, int timeout)
    {
        var result = new Nc6WriteResult();
        if (values == null || values.Count == 0) return result;

        var targets = new Dictionary<int, string>();
        foreach (KeyValuePair<int, string> pair in values)
        {
            string expected = (pair.Value ?? String.Empty).Trim();
            if (expected.Length > 0) targets[pair.Key] = expected;
        }
        if (targets.Count == 0) return result;

        if (root == IntPtr.Zero || timeout <= 0)
        {
            foreach (KeyValuePair<int, string> pair in targets)
            {
                result.ManualRequired[pair.Key] = pair.Value;
                result.Reasons[pair.Key] = "WindowUnavailable";
            }
            return result;
        }

        var clock = Stopwatch.StartNew();
        var className = new StringBuilder(128);
        var bestHandles = new Dictionary<int, IntPtr>();
        var bestRanks = new Dictionary<int, int>();
        bool rootVisible = IsWindowVisible(root);

        EnumChildWindows(root, delegate(IntPtr hwnd, IntPtr data)
        {
            if (clock.ElapsedMilliseconds >= timeout) return false;
            int id = GetDlgCtrlID(hwnd);
            if (!targets.ContainsKey(id)) return true;
            if (GetClassName(hwnd, className, className.Capacity) == 0 || className.ToString() != "Edit") return true;

            bool basicPage = IsOnBasicPage(hwnd, root);
            bool visible = IsWindowVisible(hwnd);
            if (rootVisible && !visible && !basicPage) return true;

            bool writable = IsWindowEnabled(hwnd) && ((GetWindowLong(hwnd, GwlStyle) & EsReadOnly) == 0);
            int rank = (writable ? 8 : 0) + (visible ? 4 : 0) + (basicPage ? 2 : 0) + 1;
            int previousRank;
            if (!bestRanks.TryGetValue(id, out previousRank) || rank > previousRank)
            {
                bestRanks[id] = rank;
                bestHandles[id] = hwnd;
            }
            return true;
        }, IntPtr.Zero);

        foreach (KeyValuePair<int, string> pair in targets)
        {
            int id = pair.Key;
            string expected = pair.Value;
            IntPtr hwnd;
            if (!bestHandles.TryGetValue(id, out hwnd) || hwnd == IntPtr.Zero)
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "NotFound";
                continue;
            }

            if (GetClassName(hwnd, className, className.Capacity) == 0 || className.ToString() != "Edit")
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "NotEdit";
                continue;
            }
            if (!IsWindowEnabled(hwnd))
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "Disabled";
                continue;
            }
            int style = GetWindowLong(hwnd, GwlStyle);
            if ((style & EsReadOnly) != 0)
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "ReadOnly";
                continue;
            }

            long remaining = timeout - clock.ElapsedMilliseconds;
            if (remaining <= 0)
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "Timeout";
                continue;
            }

            uint stepTimeout = (uint)Math.Min(Math.Max(remaining, 1L), 250L);
            UIntPtr sendResult;
            if (SendMessageTimeout(hwnd, SetText, IntPtr.Zero, expected, AbortIfHung, stepTimeout, out sendResult) == IntPtr.Zero)
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "SendFailed";
                continue;
            }

            IntPtr parent = GetParent(hwnd);
            if (parent != IntPtr.Zero)
            {
                UIntPtr notifyResult;
                IntPtr updateParam = (IntPtr)((EnUpdate << 16) | (id & 0xFFFF));
                IntPtr changeParam = (IntPtr)((EnChange << 16) | (id & 0xFFFF));
                SendMessageTimeout(parent, Command, updateParam, hwnd, AbortIfHung, stepTimeout, out notifyResult);
                SendMessageTimeout(parent, Command, changeParam, hwnd, AbortIfHung, stepTimeout, out notifyResult);
            }

            string actual = ReadText(hwnd, clock, timeout, false);
            result.ReadBack[id] = actual;
            if (String.Equals(actual, expected, StringComparison.Ordinal))
            {
                result.AutoFilled[id] = actual;
            }
            else
            {
                result.ManualRequired[id] = expected;
                result.Reasons[id] = "ReadBackMismatch";
            }
        }
        return result;
    }

    private static bool IsOnBasicPage(IntPtr hwnd, IntPtr root)
    {
        for (IntPtr parent = GetParent(hwnd); parent != IntPtr.Zero && parent != root; parent = GetParent(parent))
        {
            if (GetDlgCtrlID(parent) == 5034) return true;
        }
        return false;
    }

    private static string ReadText(IntPtr hwnd, Stopwatch clock, int timeout, bool trimResult)
    {
        UIntPtr length;
        long remaining = timeout - clock.ElapsedMilliseconds;
        if (remaining <= 0 || SendMessageTimeout(hwnd, TextLength, IntPtr.Zero, IntPtr.Zero,
            AbortIfHung, (uint)Math.Min(remaining, 150), out length) == IntPtr.Zero ||
            length == UIntPtr.Zero) return String.Empty;

        int capacity = (int)Math.Min(length.ToUInt64(), 2048UL) + 1;
        var buffer = new StringBuilder(capacity);
        UIntPtr copied;
        remaining = timeout - clock.ElapsedMilliseconds;
        if (remaining <= 0 || SendMessageTimeout(hwnd, Text, (IntPtr)capacity, buffer,
            AbortIfHung, (uint)Math.Min(remaining, 150), out copied) == IntPtr.Zero) return String.Empty;
        string raw = buffer.ToString();
        return trimResult ? raw.Trim() : raw;
    }
}
'@
}

function Find-AsanNetClientInstaller {
    param([string[]]$SearchRoots = @())
    $candidates = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    if ($SearchRoots -and $SearchRoots.Count -gt 0) {
        foreach ($customRoot in $SearchRoots) {
            if ($customRoot -and $seen.Add($customRoot)) { $candidates.Add($customRoot) }
        }
    } else {
        $profileRoot = $env:USERPROFILE
        if (-not $profileRoot) { $profileRoot = [Environment]::GetFolderPath('UserProfile') }
        $desktop = [Environment]::GetFolderPath('Desktop')
        $sysDrive = if ($env:SystemDrive) { "$($env:SystemDrive)\" } else { 'C:\' }

        $primaryDirs = @(
            'C:\Users\admin\드라이버(win10_x64)'
            $(if ($profileRoot) { Join-Path $profileRoot '드라이버(win10_x64)' })
            'C:\User\admin\드라이버(win10_x64)'
            'C:\Users\admin\드라이버(win11_x64)'
            'C:\드라이버(win10_x64)'
            $(if ($profileRoot) { Join-Path $profileRoot '드라이버(win11_x64)' })
            'C:\User\admin\드라이버(win11_x64)'
            'C:\드라이버(win11_x64)'
        )
        foreach ($dir in $primaryDirs) {
            if ($dir -and $seen.Add($dir)) { $candidates.Add($dir) }
        }

        $scanParents = @('C:\Users\admin', $profileRoot, 'C:\User\admin', $sysDrive, $OriginalLaunchDir, $desktop) |
            Where-Object { $_ } | Select-Object -Unique
        foreach ($parent in $scanParents) {
            if ($parent.StartsWith('\\')) { continue }
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) { continue }
            $subDirs = @(Get-ChildItem -LiteralPath $parent -Directory -ErrorAction SilentlyContinue |
                Where-Object {
                    $_.Name -match '^(드라이버|driver|netclient|nc6|win10|win11)' -and
                    -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
                })
            foreach ($sub in $subDirs) {
                if ($seen.Add($sub.FullName)) { $candidates.Add($sub.FullName) }
            }
        }
    }

    foreach ($rootDir in $candidates) {
        if (-not $rootDir -or $rootDir.StartsWith('\\')) { continue }
        if (-not (Test-Path -LiteralPath $rootDir -PathType Container)) { continue }
        $hits = @(Get-ChildItem -LiteralPath $rootDir -Filter 'n6iclient_*.exe' -File -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
            Sort-Object LastWriteTimeUtc, FullName -Descending)
        if ($hits.Count -gt 0) { return $hits[0].FullName }
    }
    return $null
}

function Get-AsanNetClientWindow {
    $controlIds = [int[]]@(1070, 1050, 1051, 1085, 1053, 1087, 1089, 1063)
    $installedCandidates = @(
        $(if (${env:ProgramFiles(x86)}) { Join-Path ${env:ProgramFiles(x86)} 'NetClient6\n6clientui.exe' })
        $(if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'NetClient6\n6clientui.exe' })
        'C:\Program Files (x86)\NetClient6\n6clientui.exe'
        'C:\Program Files\NetClient6\n6clientui.exe'
    ) | Where-Object { $_ } | Select-Object -Unique
    $installedExe = ''
    foreach ($exePath in $installedCandidates) {
        if (Test-Path -LiteralPath $exePath -PathType Leaf) { $installedExe = $exePath; break }
    }

    $processes = @()
    $isRunning = $false
    $bestHandle = [IntPtr]::Zero
    $bestControlCount = -1
    try {
        $current = [Diagnostics.Process]::GetCurrentProcess()
        try { $sessionId = $current.SessionId } finally { $current.Dispose() }
        $processes = @(Get-Process -Name n6clientui -ErrorAction SilentlyContinue)
        foreach ($process in $processes) {
            try {
                if ($process.SessionId -ne $sessionId) { continue }
                $process.Refresh()
                if ($process.HasExited) { continue }
                $isRunning = $true
                if ($process.MainWindowHandle -eq [IntPtr]::Zero) { continue }
                Initialize-Nc6Win32Probe
                $values = [Nc6Win32Probe]::ReadControls($process.MainWindowHandle, $controlIds, 900)
                $count = if ($values) { $values.Count } else { 0 }
                if ($count -gt $bestControlCount) {
                    $bestControlCount = $count
                    $bestHandle = $process.MainWindowHandle
                }
            } catch { Write-Verbose $_.Exception.Message }
        }
    } catch {
        Write-Verbose $_.Exception.Message
    } finally {
        foreach ($process in $processes) { $process.Dispose() }
    }

    return [pscustomobject]@{
        IsRunning    = $isRunning
        WindowHandle = $bestHandle
        ControlCount = [Math]::Max(0, $bestControlCount)
        InstalledExe = $installedExe
    }
}

function Get-NetClient6Info {
    $fields = [ordered]@{
        NetClientAssetId   = 1070
        NetClientEmpId     = 1050
        NetClientUserName  = 1051
        NetClientDept      = 1085
        NetClientUserDept  = 1053
        NetClientLocation  = 1087
        NetClientDetailLoc = 1089
        NetClientEquipId   = 1063
        NetClientIP        = 1055
        NetClientSubnet    = 1057
        NetClientGateway   = 1059
        NetClientDns       = 1061
    }
    $info = [ordered]@{}
    foreach ($key in $fields.Keys) { $info[$key] = '' }

    $processes = @()
    try {
        $current = [Diagnostics.Process]::GetCurrentProcess()
        try { $sessionId = $current.SessionId } finally { $current.Dispose() }
        $processes = @(Get-Process -Name n6clientui -ErrorAction SilentlyContinue)
        $localProcesses = @(foreach ($process in $processes) {
            try { if ($process.SessionId -eq $sessionId) { $process } }
            catch { Write-Verbose $_.Exception.Message }
        })
        if ($localProcesses.Count -eq 0) { return [pscustomobject]$info }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $bestScore = 0
        foreach ($process in $localProcesses) {
            if ($clock.ElapsedMilliseconds -ge 5000) { break }
            try {
                $process.Refresh()
                if ($process.HasExited -or $process.MainWindowHandle -eq [IntPtr]::Zero) { continue }
                Initialize-Nc6Win32Probe
                $remaining = 5000 - $clock.ElapsedMilliseconds
                if ($remaining -le 0) { break }
                $values = [Nc6Win32Probe]::ReadControls($process.MainWindowHandle, [int[]]@($fields.Values), [int]$remaining)
            } catch { Write-Verbose $_.Exception.Message; continue }
            $score = @($values.Values | Where-Object { $_ }).Count
            if ($values.ContainsKey(1070) -and $values[1070]) { $score += $fields.Count }
            if ($values.ContainsKey(1050) -and $values[1050]) { $score += $fields.Count }
            if ($score -le $bestScore) { continue }
            $bestScore = $score
            foreach ($key in $fields.Keys) {
                $info[$key] = if ($values.ContainsKey($fields[$key])) { $values[$fields[$key]] } else { '' }
            }
        }
    } catch {
        Write-Verbose "NetClient6 조회 실패: $($_.Exception.Message)"
    } finally {
        foreach ($process in $processes) { $process.Dispose() }
    }
    return [pscustomobject]$info
}

function Invoke-AsanNetClientInstallAndAutofill {
    param(
        [string]$InstallerPath = '',
        [switch]$SkipInstall,
        [hashtable]$FieldValues = @{},
        [int]$TimeoutSeconds = 90,
        [hashtable]$CancelState
    )

    $targets = [Collections.Generic.Dictionary[int, string]]::new()
    if ($FieldValues) {
        foreach ($key in $FieldValues.Keys) {
            $ctrlId = [int]$key
            $text = ([string]$FieldValues[$key]).Trim()
            if ($ctrlId -eq 1070) { $text = $text.TrimEnd('_').ToUpperInvariant() }
            if ($text) { $targets[$ctrlId] = $text }
        }
    }

    $buildFallback = {
        param([string]$StatusName, [string]$ReasonName)
        $autoMap = @{}
        $manualMap = @{}
        $reasonMap = @{}
        foreach ($pair in $targets.GetEnumerator()) {
            $manualMap[[int]$pair.Key] = $pair.Value
            $reasonMap[[int]$pair.Key] = $ReasonName
        }
        [pscustomobject]@{
            Status         = $StatusName
            AutoFilled     = $autoMap
            ManualRequired = $manualMap
            Reasons        = $reasonMap
            ReadBack       = @{}
        }
    }

    $installerProc = $null
    $launchedUiProc = $null
    try {
        if (-not $SkipInstall) {
            if (-not $InstallerPath -or -not (Test-Path -LiteralPath $InstallerPath -PathType Leaf)) {
                throw 'NetClient6 설치 파일(n6iclient_*.exe)을 찾을 수 없습니다.'
            }
            if ([IO.Path]::GetExtension($InstallerPath) -ine '.exe') {
                throw '유효한 NetClient6 설치 실행 파일(.exe)을 선택해 주세요.'
            }
            $workDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($InstallerPath))
            Write-Information ("NetClient6 설치 실행 · {0}" -f [IO.Path]::GetFileName($InstallerPath))
            $installerProc = Start-Process -FilePath $InstallerPath -WorkingDirectory $workDir -PassThru -ErrorAction Stop
        }

        $clock = [Diagnostics.Stopwatch]::StartNew()
        $deadlineMs = [Math]::Max(1000, $TimeoutSeconds * 1000)
        $delayMs = 250
        $uiLaunched = $false
        $firstWindowMs = -1L
        $targetHandle = [IntPtr]::Zero

        while ($true) {
            if ($CancelState -and $CancelState['Cancelled']) {
                Write-Information '사용자 요청으로 NetClient6 자동입력 대기를 취소했습니다.'
                return (& $buildFallback 'Cancelled' 'Cancelled')
            }

            $installerDone = $SkipInstall -or (-not $installerProc) -or $installerProc.HasExited
            $ncState = Get-AsanNetClientWindow

            if ($installerDone -and -not $ncState.IsRunning -and $ncState.InstalledExe -and -not $uiLaunched) {
                $uiLaunched = $true
                $exeDir = [IO.Path]::GetDirectoryName($ncState.InstalledExe)
                Write-Information '설치된 NetClient6 창을 실행합니다.'
                try {
                    $launchedUiProc = Start-Process -FilePath $ncState.InstalledExe -WorkingDirectory $exeDir -PassThru -ErrorAction Stop
                } catch { Write-Verbose $_.Exception.Message }
            }

            if ($ncState.WindowHandle -ne [IntPtr]::Zero -and ($SkipInstall -or $installerDone -or $ncState.ControlCount -gt 0)) {
                if ($firstWindowMs -lt 0) { $firstWindowMs = $clock.ElapsedMilliseconds }
                if ($ncState.ControlCount -gt 0 -or ($clock.ElapsedMilliseconds - $firstWindowMs) -ge 1000) {
                    $targetHandle = $ncState.WindowHandle
                    break
                }
            }

            if ($clock.ElapsedMilliseconds -ge $deadlineMs) {
                Write-Warning '제한 시간 내에 NetClient6 창을 확인하지 못했습니다. 보조 창에서 수동 복사할 수 있습니다.'
                return (& $buildFallback 'Timeout' 'Timeout')
            }

            $remainingMs = $deadlineMs - $clock.ElapsedMilliseconds
            $sleepMs = [int][Math]::Min($delayMs, [Math]::Max(50, $remainingMs))
            Start-Sleep -Milliseconds $sleepMs
            $delayMs = [Math]::Min(1000, [int]($delayMs * 1.35))
        }

        if ($targets.Count -eq 0) {
            return [pscustomobject]@{
                Status         = 'Completed'
                AutoFilled     = @{}
                ManualRequired = @{}
                Reasons        = @{}
                ReadBack       = @{}
            }
        }

        Initialize-Nc6Win32Probe
        $probeResult = [Nc6Win32Probe]::WriteControls($targetHandle, $targets, 4000)
        $autoOut = @{}
        $manualOut = @{}
        $reasonOut = @{}
        $readBackOut = @{}
        foreach ($pair in $probeResult.AutoFilled.GetEnumerator()) { $autoOut[[int]$pair.Key] = $pair.Value }
        foreach ($pair in $probeResult.ManualRequired.GetEnumerator()) { $manualOut[[int]$pair.Key] = $pair.Value }
        foreach ($pair in $probeResult.Reasons.GetEnumerator()) { $reasonOut[[int]$pair.Key] = $pair.Value }
        foreach ($pair in $probeResult.ReadBack.GetEnumerator()) { $readBackOut[[int]$pair.Key] = $pair.Value }

        Write-Information ("NetClient6 자동입력 완료 · 성공 {0}건 / 수동 확인 {1}건" -f $autoOut.Count, $manualOut.Count)
        return [pscustomobject]@{
            Status         = 'Completed'
            AutoFilled     = $autoOut
            ManualRequired = $manualOut
            Reasons        = $reasonOut
            ReadBack       = $readBackOut
        }
    } finally {
        if ($installerProc) { $installerProc.Dispose() }
        if ($launchedUiProc) { $launchedUiProc.Dispose() }
    }
}
