function Initialize-Nc6Win32Probe {
    if ('Nc6Win32Probe' -as [type]) { return }

    $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
    $compiler.CompilerOptions = '/langversion:5'
    [void]$compiler.ReferencedAssemblies.Add('System.dll')
    Add-Type -CompilerParameters $compiler -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class Nc6Win32Probe
{
    private const uint TextLength = 0x000E;
    private const uint Text = 0x000D;
    private const uint AbortIfHung = 0x0002;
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

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam,
        IntPtr lParam, uint flags, uint timeout, out UIntPtr result);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam,
        StringBuilder lParam, uint flags, uint timeout, out UIntPtr result);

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

            bool basicPage = false;
            for (IntPtr parent = GetParent(hwnd); parent != IntPtr.Zero && parent != root; parent = GetParent(parent))
            {
                if (GetDlgCtrlID(parent) != 5034) continue;
                basicPage = true;
                break;
            }
            bool visible = IsWindowVisible(hwnd);
            if (!visible && !basicPage) return true;
            int rank = (visible ? 4 : 0) + (basicPage ? 2 : 0);
            int previousRank;
            if (ranks.TryGetValue(id, out previousRank) && previousRank >= rank + 1) return true;

            string value = ReadText(hwnd, clock, timeout);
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

    private static string ReadText(IntPtr hwnd, Stopwatch clock, int timeout)
    {
        UIntPtr length;
        long remaining = timeout - clock.ElapsedMilliseconds;
        if (remaining <= 0 || SendMessageTimeout(hwnd, TextLength, IntPtr.Zero, IntPtr.Zero,
            AbortIfHung, (uint)Math.Min(remaining, 100), out length) == IntPtr.Zero ||
            length == UIntPtr.Zero) return String.Empty;

        int capacity = (int)Math.Min(length.ToUInt64(), 2048UL) + 1;
        var buffer = new StringBuilder(capacity);
        UIntPtr copied;
        remaining = timeout - clock.ElapsedMilliseconds;
        if (remaining <= 0 || SendMessageTimeout(hwnd, Text, (IntPtr)capacity, buffer,
            AbortIfHung, (uint)Math.Min(remaining, 100), out copied) == IntPtr.Zero) return String.Empty;
        return buffer.ToString().Trim();
    }
}
'@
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

    $started = $null
    $processes = @(Get-Process -Name n6clientui -ErrorAction SilentlyContinue)
    $exe = 'C:\Program Files (x86)\NetClient6\n6clientui.exe'
    try {
        if ($processes.Count -eq 0 -and -not [IO.File]::Exists($exe)) { return [pscustomobject]$info }
        Initialize-Nc6Win32Probe
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if ($processes.Count -eq 0) {
            $started = Start-Process -FilePath $exe -PassThru -ErrorAction Stop
            $processes = @($started)
        }
        do {
            foreach ($process in $processes) {
                $remaining = 5000 - $clock.ElapsedMilliseconds
                if ($remaining -le 0) { break }
                $process.Refresh()
                if ($process.HasExited -or $process.MainWindowHandle -eq [IntPtr]::Zero) { continue }
                $values = [Nc6Win32Probe]::ReadControls($process.MainWindowHandle, [int[]]@($fields.Values), [int]$remaining)
                foreach ($key in $fields.Keys) {
                    if ($values.ContainsKey($fields[$key]) -and $values[$fields[$key]]) {
                        $info[$key] = $values[$fields[$key]]
                    }
                }
                if ($info.NetClientAssetId -or $info.NetClientEmpId) { break }
            }
            $remaining = 5000 - $clock.ElapsedMilliseconds
            if (-not $started -or $started.HasExited -or $info.NetClientAssetId -or $info.NetClientEmpId -or $remaining -le 0) { break }
            Start-Sleep -Milliseconds ([int][Math]::Min(150, $remaining))
        } while ($clock.ElapsedMilliseconds -lt 5000)
    } catch {
        Write-Verbose "NetClient6 조회 실패: $($_.Exception.Message)"
    } finally {
        if ($started) {
            try { [void]$started.CloseMainWindow() } catch { Write-Verbose $_.Exception.Message }
        }
        foreach ($process in $processes) { $process.Dispose() }
    }
    return [pscustomobject]$info
}
