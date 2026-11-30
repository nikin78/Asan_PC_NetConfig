@echo off
setlocal EnableExtensions DisableDelayedExpansion

set "ORIGINAL_SELF=%~f0"
set "ORIGINAL_DIR=%~dp0"
set "STAGE_DIR=C:\Users\Public\AsanNetCfg"

set "STAGED_SELF=%STAGE_DIR%\Asan_PC_NetConfig.bat"
set "ORIGDIR_FILE=%STAGE_DIR%\orig_dir.txt"
set "ORIGSELF_FILE=%STAGE_DIR%\orig_self.txt"
set "STARTLOG=%STAGE_DIR%\startup.log"

if /i "%~1"=="__INLINE__" goto STAGED_ENTRY
if /i "%~1"=="__ELEVATED__" goto STAGED_ENTRY

mkdir "%STAGE_DIR%" >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Cannot reserve staging directory: "%STAGE_DIR%"
    echo Close any active Asan NetConfig session. If no session is running, check the staging directory before retrying.
    pause
    exit /b 1
)
cd /d "%STAGE_DIR%" >nul 2>&1

set "ASAN_APP_ARGS="
if /i "%~1"=="--cli" set "ASAN_APP_ARGS=--cli"

echo [Asan_PC_NetConfig v6.1.1 Startup] %DATE% %TIME% > "%STARTLOG%"
echo Original: "%ORIGINAL_SELF%" >> "%STARTLOG%"
echo StageDir: "%STAGE_DIR%" >> "%STARTLOG%"

copy /y "%ORIGINAL_SELF%" "%STAGED_SELF%" >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Failed to stage script to: "%STAGE_DIR%"
    goto STARTUP_FAILED
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $enc=New-Object System.Text.UTF8Encoding -ArgumentList $true; [IO.File]::WriteAllText($env:ORIGDIR_FILE,$env:ORIGINAL_DIR,$enc); [IO.File]::WriteAllText($env:ORIGSELF_FILE,$env:ORIGINAL_SELF,$enc); $dbName='Asan_AssetDB'+'.csv'; $srcDb=Join-Path $env:ORIGINAL_DIR $dbName; $dstDb=Join-Path $env:STAGE_DIR $dbName; if(Test-Path -LiteralPath $dstDb){Remove-Item -LiteralPath $dstDb -Force -ErrorAction SilentlyContinue}; if(Test-Path -LiteralPath $srcDb){Copy-Item -LiteralPath $srcDb -Destination $dstDb -Force}; exit 0 } catch { Write-Host $_; exit 1 }" >> "%STARTLOG%" 2>&1

if errorlevel 1 goto STARTUP_FAILED

fltmc >nul 2>&1
if not errorlevel 1 (
    echo Already elevated. Running inline. >> "%STARTLOG%"
    call "%STAGED_SELF%" __INLINE__ %ASAN_APP_ARGS%
    exit /b
)

echo [INFO] Requesting Administrator privileges (UAC)...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $q=[char]34; $arg='/d /k call ' + $q + $env:STAGED_SELF + $q + ' __ELEVATED__ ' + $env:ASAN_APP_ARGS; [void](Start-Process -FilePath $env:ComSpec -Verb RunAs -ArgumentList $arg); exit 0 } catch { Write-Host ('[ERROR] ' + $_.Exception.Message); exit 1 }"
if errorlevel 1 (
    echo [ERROR] UAC elevation failed or cancelled.
    goto STARTUP_FAILED
)
exit /b 0

:STARTUP_FAILED
if exist "%STARTLOG%" type "%STARTLOG%"
cd /d "%SystemDrive%\" >nul 2>&1
rmdir /s /q "%STAGE_DIR%" >nul 2>&1
pause
exit /b 1

:STAGED_ENTRY
if /i not "%~f0"=="%STAGED_SELF%" exit /b 1
set "RUN_MODE=%~1"
set "ASAN_APP_ARGS="
if /i "%~2"=="--cli" set "ASAN_APP_ARGS=--cli"
set "SELF=%~f0"
set "ASAN_SELF_PATH=%~f0"
set "ASAN_STAGE_DIR=%~dp0"
set "PSTEMP=%~dp0AsanNetCfg_%RANDOM%_%RANDOM%.ps1"
set "STARTLOG=%~dp0startup.log"
cd /d "%~dp0" >nul 2>&1
chcp 65001 >nul 2>&1

echo Staged entry (%RUN_MODE%): "%SELF%" >> "%STARTLOG%"

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; try { $raw=[IO.File]::ReadAllText($env:SELF,[Text.Encoding]::UTF8); if($raw.IndexOf([char]0xFFFD) -ge 0){ $raw=[IO.File]::ReadAllText($env:SELF,[Text.Encoding]::Default) }; $m='##__POWERSHELL_'+'PAYLOAD__'; $idx=$raw.LastIndexOf($m); if($idx -lt 0){throw 'Payload marker not found.'}; $start=$idx+$m.Length; $dbm='##__EMBEDDED_'+'ASSET_DB__'; $dbIdx=$raw.LastIndexOf($dbm); if($dbIdx -gt $start){ $ps=$raw.Substring($start,$dbIdx-$start) } else { $ps=$raw.Substring($start) }; if($ps.Trim().Length -lt 50){throw 'PowerShell payload is empty or truncated.'}; $enc=New-Object System.Text.UTF8Encoding -ArgumentList $true; [IO.File]::WriteAllText($env:PSTEMP,$ps,$enc); exit 0 } catch { Write-Host ('[EXTRACT ERROR] ' + $_.Exception.Message); exit 1 }"

if errorlevel 1 (
    echo [ERROR] PowerShell payload extraction failed.
    echo [INFO] Log: %STARTLOG%
    if exist "%STARTLOG%" type "%STARTLOG%"
    set "RC=1"
    set "ASAN_REBOOT="
    pause
    goto STAGED_CLEANUP
)

powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%PSTEMP%" %ASAN_APP_ARGS%
set "RC=%ERRORLEVEL%"
echo PowerShell exit code: %RC% >> "%STARTLOG%"

if exist "%PSTEMP%" del /q "%PSTEMP%" >nul 2>&1

set "ASAN_REBOOT="
if "%RC%"=="10" (
    set "ASAN_REBOOT=1"
    set "RC=0"
)

if not "%RC%"=="0" (
    echo.
    echo [ERROR] Script exited abnormally (ErrorLevel=%RC%).
    echo [INFO] Log: %STARTLOG%
    if exist "%STARTLOG%" type "%STARTLOG%"
    pause
)

:STAGED_CLEANUP
cd /d "%SystemDrive%\" >nul 2>&1
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "if([IO.Path]::GetFullPath($env:ASAN_STAGE_DIR).TrimEnd('\') -ne 'C:\Users\Public\AsanNetCfg'){exit 1}; $cmd='Start-Sleep -Seconds 2; $d=''C:\Users\Public\AsanNetCfg''; for($i=0; $i -lt 10; $i++){try{Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction Stop; break}catch{if(-not [IO.Directory]::Exists($d)){break}; if($i -eq 9){throw}; Start-Sleep -Seconds 1}}; if($env:ASAN_REBOOT -eq ''1''){shutdown.exe /r /t 0}'; Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-Command',$cmd)" >nul 2>&1

if /i "%RUN_MODE%"=="__ELEVATED__" exit %RC%
exit /b %RC%
