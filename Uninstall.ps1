#Requires -Version 5.1
[CmdletBinding()]
param([switch]$RemoveData)
$ErrorActionPreference = 'Stop'
$folder = Join-Path $env:LOCALAPPDATA 'AutoDisplay'
$destination = Join-Path $folder 'AutoDisplay.ps1'
$taskName = 'AutoDisplay'
$taskPath = '\'
$task = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
if ($task) {
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $expected = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Apply -Background' -f $destination
    $actions = @($task.Actions)
    if ($actions.Count -ne 1 -or $actions[0].Execute -ne $exe -or $actions[0].Arguments -ne $expected) {
        throw 'Task action does not match AutoDisplay installation. Refusing to remove an unrelated task.'
    }
    if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName -TaskPath $taskPath }
    Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false
}
if (Test-Path -LiteralPath $destination -PathType Leaf) {
    $header = Get-Content -LiteralPath $destination -TotalCount 1
    if ($header -notmatch '^# AutoDisplay (v\d+|\d+\.\d+\.\d+-preview)\b') { throw 'Unexpected script header; refusing to delete an unrelated file.' }
    Remove-Item -LiteralPath $destination
}
if ($RemoveData) {
    foreach ($name in @('AutoDisplay.log','AutoDisplay.log.1','AutoDisplay-scales.xml')) {
        $path = Join-Path $folder $name
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
}
Write-Host 'AutoDisplay removed. DisplayConfig is retained for other tools. Current display settings are unchanged.'
