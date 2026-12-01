@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "ASAN_LAUNCH_SOURCE=%~f0"
set "ASAN_LAUNCH_CLI="
if /i "%~1"=="--cli" set "ASAN_LAUNCH_CLI=--cli"
set "ASAN_LAUNCH_ELEVATED="
set "ASAN_STARTUP_BANNER=[Asan_PC_NetConfig v6.1.1 Startup]"
set "ASAN_BOOTSTRAP_LOADER=try { [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); $ErrorActionPreference='Stop'; $r=[IO.StreamReader]::new($env:ASAN_LAUNCH_SOURCE,[Text.UTF8Encoding]::new($false,$true)); try { $m='##__BOOTSTRAP_'+'ENTRY__'; $p='##__POWERSHELL_'+'PAYLOAD__'; while ($null -ne ($l=$r.ReadLine()) -and $l -cne $m) {}; if ($null -eq $l) { throw 'Bootstrap marker missing.' }; $s=[Text.StringBuilder]::new(); while ($null -ne ($l=$r.ReadLine()) -and $l -cne $p) { [void]$s.AppendLine($l) }; if ($null -eq $l -or $s.Length -eq 0) { throw 'Bootstrap section incomplete.' } } finally { $r.Dispose() }; $rc=0; & ([scriptblock]::Create($s.ToString())); $rc=$LASTEXITCODE } catch { [Console]::Error.WriteLine(('[ERROR] Bootstrap [{0}]: {1}; code={2}' -f $env:ASAN_LAUNCH_SOURCE,$_.Exception.Message,$_.Exception.HResult)); $rc=1 }; if ($rc -ne 0 -and $env:ASAN_LAUNCH_ELEVATED -eq '1' -and -not [Console]::IsInputRedirected) { [void](([string](Read-Host 'Press Enter to close')).Trim()) }; exit $rc"
cd /d "%SystemRoot%"
if errorlevel 1 goto host_failed
set "ASAN_HOST=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%ASAN_HOST%" goto host_failed
"%ASAN_HOST%" -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -Command "& ([scriptblock]::Create($env:ASAN_BOOTSTRAP_LOADER))"
set "ASAN_RC=%ERRORLEVEL%"
goto cleanup

:host_failed
echo [ERROR] Could not start Windows PowerShell from "%SystemRoot%". Code 1.
set "ASAN_RC=1"

:cleanup
cd /d "%SystemRoot%"
if not "%ASAN_RC%"=="0" pause
exit /b %ASAN_RC%
