# 실환경 PC 넷클라이언트6(NetClient6) 값 추출 조사 가이드

실제 사내망에 연결되어 값이 채워진 PC에서 아래 3가지를 한 번에 점검하여, `Asan_PC_NetConfig`에 어떤 방식(평문 파일 / Win32 컨트롤 ID / UI Automation)으로 추출 로직을 넣는 것이 가장 확실한지 판정합니다.

1. **신규 생성 평문 파일·레지스트리 탐지:** 빈 VM에는 없던 파일(`n6hw.dat`, `common.ini` 등)이 실환경에 생성되어 관리번호가 평문으로 저장되는지 읽기 전용 공유 모드로 확인
2. **Win32 컨트롤 ID(`DlgCtrlID`) + `WM_GETTEXT` 탐지:** `n6clientui.exe`는 MFC 기반 프로그램이므로, 각 입력 칸(읽기 전용 회색 칸 포함)의 고유 숫자 ID와 좌표를 직접 추출
3. **Windows UI Automation(UIA) 트리 탐지:** Win32로 안 잡히는 웹뷰/커스텀 컨트롤이 있을 경우를 대비한 보조 확인

> **보안/개인정보 자동 보호:** 실행 결과 파일(`NC6_LiveProbe_Masked.txt`)을 만들 때 실제 **사번, 성명, 부서명, 세부위치, 관리번호 중간 6자리, IP 끝 2옥텟을 자동으로 마스킹**(`C******H1`, `[값 읽힘! 길이=15, 첫글자=신***]` 등)하여 기록하므로, 병원 외부 반출 부담 없이 구조 정보만 안전하게 확인·공유할 수 있습니다.

## 진행 절차

### 1단계. 넷클라이언트 '기본정보' 창 띄우기
* 작업 표시줄 우측 하단 트레이의 **넷클라이언트 아이콘을 더블클릭**하여, **사번·사용자 명·전산비품관리번호·세부위치·IP 주소가 보이는 `기본정보` 화면이 모니터에 열려 있는 상태**로 둡니다. *(최소화하거나 닫지 마세요.)*

### 2단계. PowerShell(관리자)에서 조사 스크립트 실행
* `Win + X` → **Windows PowerShell(관리자)** 또는 터미널(관리자)을 실행합니다.
* 아래 코드 전체를 복사해 붙여넣고 `Enter`를 누릅니다.
* 프롬프트가 뜨면 현재 넷클라 화면에 보이는 **전산비품관리번호**(예: `C230060H1`)를 입력하고 `Enter`를 누릅니다. *(파일 평문 존재 여부 확인용이며, 결과 파일에는 원본 번호가 기록되지 않습니다.)*

```powershell
& {
    $ErrorActionPreference = 'Continue'
    $OutFile = "$env:USERPROFILE\Desktop\NC6_LiveProbe_Masked.txt"
    $AssetId = ([string](Read-Host '현재 넷클라 화면의 전산비품관리번호 입력 (예: C230060H1 / 생략: Enter)')).Trim().ToUpperInvariant()

    $sb = New-Object System.Text.StringBuilder

    # 개인정보 자동 마스킹 함수 (라벨은 보존, 실제 값만 형식/길이로 치환)
    function Protect-ProbeText {
        param([string]$Text)
        if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
        $t = $Text.Trim()

        # 고정 UI 라벨 및 버튼 텍스트는 그대로 유지
        $labelPattern = '^(기본정보|SW\s*설치정보|SW\s*자료실|HW\s*정보|수신\s*메시지|사용자\s*정보|자산\s*정보|네트워크|공지사항|사\s*번:?|사용자\s*명:?|부\s*서\s*명:?|전산비품관리번호:?|사용부서:?|설치장소:?|세부위치:?|IP\s*주소:?|서브넷\s*마스크:?|게이트웨이:?|DNS\s*서버:?|장비\s*ID:?|사용자변경|제목|일자|보기|불법\s*SW|Status|ON|OFF|NETCLIENT.*)$'
        if ($t -match $labelPattern) { return "LABEL[$t]" }

        # 관리번호 패턴 (앞 C와 뒤 2자리 기종만 남기고 6자리 마스킹)
        if ($t -match '^C\d{6}([A-Z][A-Z0-9])$') {
            return "VALUE[관리번호 OK: C******$($matches[1])]"
        }
        # IPv4 패턴 (앞 2옥텟만 남기고 마스킹)
        if ($t -match '^(\d{1,3}\.\d{1,3})\.\d{1,3}\.\d{1,3}$') {
            return "VALUE[IPv4 OK: $($matches[1]).*.*]"
        }
        # 장비 ID (예: PA3CAA730A7C)
        if ($t -match '^P[0-9A-Fa-f]{11}$') {
            return "VALUE[장비ID OK: P*********** (len=$($t.Length))]"
        }
        # 사번 추정 (영문 0~2자 + 숫자 5~8자)
        if ($t -match '^[A-Za-z]{0,2}\d{5,8}$') {
            return "VALUE[사번 추정: $($t.Substring(0,1))*** (len=$($t.Length))]"
        }
        # 숫자만 (불법 SW 건수 등)
        if ($t -match '^\d{1,4}$') {
            return "VALUE[숫자: $t]"
        }
        # 그 외 일반 텍스트 (성명, 부서명, 설치장소, 세부위치 등) -> 첫 글자와 길이만 기록
        $first = $t.Substring(0, 1)
        return "VALUE[텍스트 읽힘: '${first}***' (len=$($t.Length))]"
    }

    function Read-BytesShared {
        param([string]$Path)
        $fs = $null; $ms = $null
        try {
            $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
            $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
            $ms = New-Object System.IO.MemoryStream
            $fs.CopyTo($ms)
            return $ms.ToArray()
        } catch {
            return $null
        } finally {
            if ($fs) { $fs.Dispose() }
            if ($ms) { $ms.Dispose() }
        }
    }

    # [1] 실환경 파일 및 레지스트리 내 평문 관리번호 존재 여부 확인
    [void]$sb.AppendLine('=== [1] 실환경 NetClient6 파일 목록(비바이너리) 및 관리번호 평문 검색 ===')
    $scanDirs = @(
        'C:\ProgramData\Dr.Soft\NetClient6',
        'C:\Program Files (x86)\NetClient6\cfg',
        'C:\Program Files (x86)\NetClient6'
    ) | Where-Object { Test-Path -LiteralPath $_ }

    $checkedFiles = New-Object System.Collections.Generic.HashSet[string]
    foreach ($dir in $scanDirs) {
        $recurse = ($dir -ne 'C:\Program Files (x86)\NetClient6')
        $files = if ($recurse) {
            Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue
        } else {
            Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue
        }

        foreach ($f in $files) {
            if (-not $checkedFiles.Add($f.FullName.ToLowerInvariant())) { continue }
            if ($f.Extension -match '(?i)^\.(exe|dll|sys|ocx|cat|crt|p12|png|jpg|bmp|gif|ico|woff|ttf|otf)$') { continue }

            $hitTag = ''
            if ($AssetId -and $f.Length -gt 0 -and $f.Length -lt 10MB) {
                $bytes = Read-BytesShared -Path $f.FullName
                if ($bytes) {
                    $hits = New-Object System.Collections.Generic.List[string]
                    if ([Text.Encoding]::UTF8.GetString($bytes).IndexOf($AssetId, [StringComparison]::OrdinalIgnoreCase) -ge 0)    { $hits.Add('UTF8') }
                    if ([Text.Encoding]::Unicode.GetString($bytes).IndexOf($AssetId, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits.Add('UTF16') }
                    if ([Text.Encoding]::Default.GetString($bytes).IndexOf($AssetId, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits.Add('CP949') }
                    if ($hits.Count -gt 0) { $hitTag = "  <-- [평문 적중! ($($hits -join '/'))]" }
                }
            }
            [void]$sb.AppendLine(("{0,-9} {1}{2}" -f $f.Length, $f.FullName, $hitTag))
        }
    }

    [void]$sb.AppendLine("`n=== [1-B] 레지스트리 Dr.Soft 키 값 이름 확인 (값은 마스킹) ===")
    foreach ($rk in @('HKLM:\SOFTWARE\WOW6432Node\Dr.Soft\NetClient6', 'HKLM:\SOFTWARE\Dr.Soft\NetClient6', 'HKCU:\Software\Dr.Soft\NetClient6')) {
        if (Test-Path -LiteralPath $rk) {
            [void]$sb.AppendLine("KEY: $rk")
            $props = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
            foreach ($p in ($props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' })) {
                $valStr = [string]$p.Value
                $matchNote = if ($AssetId -and $valStr.IndexOf($AssetId, [StringComparison]::OrdinalIgnoreCase) -ge 0) { ' <-- [관리번호 적중!]' } else { '' }
                [void]$sb.AppendLine("  $($p.Name) = $(Protect-ProbeText -Text $valStr)$matchNote")
            }
        }
    }

    # [2] Win32 EnumChildWindows + DlgCtrlID + WM_GETTEXT (MFC 정밀 분석)
    [void]$sb.AppendLine("`n=== [2] 실행 중인 NetClient6 프로세스 및 Win32 컨트롤 맵 ===")
    $ncProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.MainWindowHandle -ne [IntPtr]::Zero -and ($_.ProcessName -match '(?i)^n6|^nc6' -or $_.Path -like '*NetClient6*' -or $_.MainWindowTitle -match '(?i)NetClient')
    })

    if ($ncProcs.Count -eq 0) {
        [void]$sb.AppendLine('[경고] 열린 NetClient6 창을 찾지 못했습니다! 트레이 아이콘을 더블클릭해 기본정보 창을 띄운 뒤 다시 실행하세요.')
        Write-Host '[경고] 열린 NetClient6 창을 찾지 못했습니다. 기본정보 창을 화면에 띄운 뒤 다시 실행해 주세요!' -ForegroundColor Red
    } else {
        if (-not ('Nc6Win32Probe' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public class Nc6CtrlInfo {
    public int CtrlId;
    public string ClassName;
    public bool Visible;
    public int X;
    public int Y;
    public int W;
    public int H;
    public string Text;
}

public static class Nc6Win32Probe {
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    [DllImport("user32.dll")]
    private static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll")]
    private static extern int GetDlgCtrlID(IntPtr hWnd);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, StringBuilder lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    public static List<Nc6CtrlInfo> DumpControls(IntPtr rootHwnd) {
        List<Nc6CtrlInfo> list = new List<Nc6CtrlInfo>();
        RECT rootRect;
        GetWindowRect(rootHwnd, out rootRect);

        EnumWindowsProc cb = delegate(IntPtr hWnd, IntPtr lParam) {
            StringBuilder cls = new StringBuilder(128);
            GetClassName(hWnd, cls, cls.Capacity);

            int len = SendMessage(hWnd, 0x000E, IntPtr.Zero, IntPtr.Zero).ToInt32();
            string txt = "";
            if (len > 0) {
                if (len > 2048) len = 2048;
                StringBuilder buf = new StringBuilder(len + 2);
                SendMessage(hWnd, 0x000D, (IntPtr)(len + 1), buf);
                txt = buf.ToString();
            }

            RECT r;
            GetWindowRect(hWnd, out r);

            Nc6CtrlInfo info = new Nc6CtrlInfo();
            info.CtrlId = GetDlgCtrlID(hWnd);
            info.ClassName = cls.ToString();
            info.Visible = IsWindowVisible(hWnd);
            info.X = r.Left - rootRect.Left;
            info.Y = r.Top - rootRect.Top;
            info.W = r.Right - r.Left;
            info.H = r.Bottom - r.Top;
            info.Text = txt;
            list.Add(info);
            return true;
        };

        EnumChildWindows(rootHwnd, cb, IntPtr.Zero);
        return list;
    }
}
'@
        }

        foreach ($p in $ncProcs) {
            [void]$sb.AppendLine("PROCESS: $($p.ProcessName) (PID=$($p.Id)) | Title=$($p.MainWindowTitle)")
            $ctrls = [Nc6Win32Probe]::DumpControls($p.MainWindowHandle)
            [void]$sb.AppendLine("  Total Child Controls: $($ctrls.Count)")
            foreach ($c in $ctrls) {
                if (-not $c.Visible -and [string]::IsNullOrWhiteSpace($c.Text)) { continue }
                $visTag = if ($c.Visible) { 'VIS' } else { 'HID' }
                $masked = Protect-ProbeText -Text $c.Text
                [void]$sb.AppendLine(("  [{0}] CtrlId={1,-6} | Class={2,-18} | X={3,4},Y={4,4},W={5,4},H={6,3} | {7}" -f `
                    $visTag, $c.CtrlId, $c.ClassName, $c.X, $c.Y, $c.W, $c.H, $masked))
            }
        }

        # [3] Windows UI Automation (UIA) 컨트롤 트리 확인
        [void]$sb.AppendLine("`n=== [3] UI Automation (UIA) 컨트롤 맵 ===")
        try {
            Add-Type -AssemblyName UIAutomationClient
            Add-Type -AssemblyName UIAutomationTypes

            foreach ($p in $ncProcs) {
                [void]$sb.AppendLine("UIA PROCESS: $($p.ProcessName)")
                $root = [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
                $all  = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
                foreach ($el in $all) {
                    $cur = $el.Current
                    $ctype = $cur.ControlType.ProgrammaticName -replace '^ControlType\.', ''
                    if ($ctype -notin @('Edit', 'Text', 'Document', 'ComboBox')) { continue }
                    $val = ''
                    try {
                        $vp = $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
                        if ($vp) { $val = [string]$vp.Current.Value }
                    } catch {}
                    $rect = $cur.BoundingRectangle
                    $rx = if ([double]::IsInfinity($rect.X)) { -1 } else { [int]$rect.X }
                    $ry = if ([double]::IsInfinity($rect.Y)) { -1 } else { [int]$rect.Y }
                    $mName = Protect-ProbeText -Text ([string]$cur.Name)
                    $mVal  = Protect-ProbeText -Text $val
                    if (-not $mName -and -not $mVal) { continue }
                    [void]$sb.AppendLine(("  {0,-8} | AutoId={1,-8} | Class={2,-14} | X={3,4},Y={4,4} | Name={5} | Val={6}" -f `
                        $ctype, $cur.AutomationId, $cur.ClassName, $rx, $ry, $mName, $mVal))
                }
            }
        } catch {
            [void]$sb.AppendLine("  (UIA 조회 오류: $($_.Exception.Message))")
        }
    }

    $utf8 = New-Object System.Text.UTF8Encoding -ArgumentList $true
    [IO.File]::WriteAllText($OutFile, $sb.ToString(), $utf8)
    Write-Host "`n[완료] 바탕화면에 NC6_LiveProbe_Masked.txt 파일이 생성되었습니다!" -ForegroundColor Green
    Write-Host "       개인정보가 자동 마스킹되었는지 가볍게 눈으로 확인한 뒤 공유해 주세요." -ForegroundColor Yellow
}
```