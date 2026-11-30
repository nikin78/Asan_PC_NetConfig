[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification='Colored interactive output and status messages belong on the host stream.')]
param()

$script:AsanRebootRequested = $false
$script:AsanGuiWasVisible = $false
$runConsole = $args -contains '--cli'
try {
    if (-not $runConsole) {
        try {
            $definitions = @($MyInvocation.MyCommand.ScriptBlock.Ast.EndBlock.Statements | Where-Object {
                $_ -is [Management.Automation.Language.FunctionDefinitionAst]
            })
            $script:AsanRebootRequested = Start-AsanWinFormsHost $definitions
        } catch {
            if ($script:AsanGuiWasVisible) { throw }
            Write-Warning "WinForms 시작 실패. 콘솔 모드로 전환합니다. $($_.Exception.Message)"
            $runConsole = $true
        }
    }
    if ($runConsole) { Start-AsanConsole }
} catch {
    Write-Host "작업 종료 · $($_.Exception.Message)" -ForegroundColor Red
    [void](([string](Read-Host 'Enter를 누르면 종료됩니다')).Trim())
    exit 1
}
if ($script:AsanRebootRequested) { exit 10 }
