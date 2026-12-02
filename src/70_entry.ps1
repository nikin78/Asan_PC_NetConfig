[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
param()

$script:AsanRebootRequested = $false
$runConsole = $args -contains '--cli'
try {
    if ($runConsole) {
        Start-AsanConsole
    } else {
        Hide-AsanGuiConsole
        Write-Host "[기동] Asan PC NetConfig $AppVersion GUI 준비"
        $definitions = @($MyInvocation.MyCommand.ScriptBlock.Ast.EndBlock.Statements | Where-Object {
            $_ -is [Management.Automation.Language.FunctionDefinitionAst]
        })
        $script:AsanRebootRequested = Start-AsanWinFormsHost $definitions
    }
} catch {
    if ($runConsole) { Write-Host "작업 종료 · $($_.Exception.Message)" -ForegroundColor Red }
    else { Show-AsanGuiFatalError "GUI 실행 오류 · $($_.Exception.Message)" }
    exit 1
}
if ($script:AsanRebootRequested) { exit 10 }
exit 0
