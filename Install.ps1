#Requires -Version 5.1
[CmdletBinding()]
param([switch]$StartNow)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Run in Windows PowerShell 5.1 (powershell.exe), not pwsh.' }
$folder = Join-Path $env:LOCALAPPDATA 'AutoDisplay'
$destination = Join-Path $folder 'AutoDisplay.ps1'
$source = Join-Path $PSScriptRoot 'AutoDisplay.ps1'
$taskName = 'AutoDisplay'
$taskPath = '\'
if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw 'AutoDisplay.ps1 must be beside Install.ps1.' }
if ((Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $destination)) {
    throw 'An AutoDisplay task or script already exists. This installer will not replace it. See README for migration guidance.'
}
# Parse the source without executing it before installing anything.
$tokens = $null; $parseErrors = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors -join "`n") }
if (-not (Get-Module -ListAvailable DisplayConfig | Where-Object Version -eq ([version]'6.1.0'))) {
    Write-Host 'Installing DisplayConfig 6.1.0 from PowerShell Gallery for the current user. Review any repository prompts.'
    Install-Module -Name DisplayConfig -RequiredVersion 6.1.0 -Repository PSGallery -Scope CurrentUser
}
Import-Module DisplayConfig -RequiredVersion 6.1.0 -ErrorAction Stop
$null = New-Item -ItemType Directory -Path $folder -Force
$user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$arguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "{0}" -Apply -Background' -f $destination
$action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Copy-Item -LiteralPath $source -Destination $destination
try {
    Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'AutoDisplay: adaptive display optimization with external monitor priority.' | Out-Null
} catch {
    Remove-Item -LiteralPath $destination -ErrorAction SilentlyContinue
    throw
}
Write-Host 'Installed. The task applies display policy at next interactive sign-in.'
if ($StartNow) {
    Start-ScheduledTask -TaskName $taskName -TaskPath $taskPath
    Write-Host 'Start requested. Check task status and AutoDisplay.log to verify.'
} else {
    Write-Host 'To start now: Start-ScheduledTask -TaskName AutoDisplay'
}
