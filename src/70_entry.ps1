[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
param()

$script:AsanRebootRequested = $false
$script:AsanHiddenConsole = $null
$runConsole = $args -contains '--cli'
try {
    if (-not (Test-ValidIPv4 $FixedDnsPrimary) -or -not (Test-ValidIPv4 $FixedDnsSecond) -or
        -not (Test-ValidIPv4 $BackupServerIp) -or $TargetWifiSSID -notmatch '\A[^"\p{Cc}]+\z' -or
        $SupportExt -notmatch '\A[0-9]{1,8}\z') {
        throw '시스템 환경 변수 ASAN_DNS_PRIMARY, ASAN_DNS_SECONDARY, ASAN_WIFI_SSID, ASAN_BACKUP_SERVER, ASAN_SUPPORT_EXTENSION을 확인하세요.'
    }
    if ($runConsole) {
        Start-AsanConsole
    } else {
        $definitions = @($MyInvocation.MyCommand.ScriptBlock.Ast.EndBlock.Statements | Where-Object {
            $_ -is [Management.Automation.Language.FunctionDefinitionAst]
        })
        $script:AsanRebootRequested = Start-AsanWinFormsHost $definitions
    }
} catch {
    if ($runConsole) { Write-Host "작업 종료 · $($_.Exception.Message)" -ForegroundColor Red }
    else { Show-AsanGuiFatalError "GUI 실행 오류 · $($_.Exception.Message)" }
    exit 1
} finally {
    if ($script:AsanHiddenConsole) { Show-AsanGuiConsole $script:AsanHiddenConsole }
}
if ($script:AsanRebootRequested) { exit 10 }
exit 0
