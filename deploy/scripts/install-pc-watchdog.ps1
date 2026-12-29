<#
Installs the PC watchdog of one host for the CURRENT user (no admin needed): the ops root tree (pc-ops-layout.ps1;
secrets\ owner-only ACL), the script + CA copies in bin\, Scheduled Task "Srisurart <Name> watchdog" every 5 minutes
running bin\pc-watchdog.ps1 -OpsRoot "<root>".
  mob04:  .\install-pc-watchdog.ps1
  the Pi: .\install-pc-watchdog.ps1 -Name pi5 -Url https://100.70.181.98/health/ready -Ca pos-ca-pi5.crt -BackupStaleHours 0
Both can be installed at once (own task, state and log; the same webhook). This PC must be in the tailnet for the Pi.
Also sets the user env var SRISURART_OPS_ROOT to the root, so a manual run of the script uses the same root.
Runs only while this user is logged on. Does NOT write the Discord webhook - it prints how.
Uninstall: -Uninstall [-Name pi5] (keeps the folder and the env var).
Moving from the old %USERPROFILE%\srisurart-ops\watchdog layout: run migrate-pc-ops.ps1 once.
#>
param(
    [switch]$Uninstall,
    [ValidatePattern('^[a-z0-9]+$')][string]$Name = 'mob04',
    [string]$Url = 'https://172.30.58.20/health/ready',
    [string]$Ca = 'pos-ca.crt',
    [int]$BackupStaleHours = 26,
    [string]$OpsRoot = $(if ($env:SRISURART_OPS_ROOT) { $env:SRISURART_OPS_ROOT } else { 'D:\Beestation\Sri_POS\ops' })
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'pc-ops-layout.ps1')
$task = "Srisurart $Name watchdog"
$sfx = if ($Name -eq 'mob04') { '' } else { "-$Name" }
$OpsRoot = [IO.Path]::GetFullPath($OpsRoot).TrimEnd('\')
if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Removed task '$task'. Folder kept: $OpsRoot (delete by hand if wanted)."
    return
}
# Not under %LOCALAPPDATA%: an MSIX-packaged launcher (e.g. the Claude desktop app) has its AppData writes
# virtualized into its own package folder, which Task Scheduler cannot see (found 2026-10-18).
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Initialize-PcOpsRoot $OpsRoot
$bin = Join-Path $OpsRoot 'bin'
Copy-Item (Join-Path $repo "frontend\assets\certs\$Ca") (Join-Path $bin "pos-ca$sfx.crt") -Force
# the task runs a copy, so it keeps working if the repo/worktree is moved or deleted
Copy-Item (Join-Path $PSScriptRoot 'pc-watchdog.ps1') (Join-Path $bin 'pc-watchdog.ps1') -Force
Set-PcOpsPinned (Get-PcOpsPinDirs $OpsRoot)

$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
# conhost --headless (Windows 11): powershell -WindowStyle Hidden still flashed a console window every run.
# conhost does NOT pass the script's exit code on (LastTaskResult is 0 even when the script fails) - read the log.
$act = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$bin\pc-watchdog.ps1`" -OpsRoot `"$OpsRoot`" -Name $Name -Url $Url -BackupStaleHours $BackupStaleHours"
$trg = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
$set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $task -Action $act -Trigger $trg -Settings $set -Force `
    -Description "Pings $Name /health/ready; Discord alert after 2 failures. See 07_CICD_DEPLOY.md 10.5" | Out-Null

Write-Host "Installed task '$task' (every 5 min, user $me). Ops root: $OpsRoot"
$hook = Join-Path $OpsRoot 'secrets\webhook.txt'
if (-not (Test-Path $hook)) {
    Write-Host "NEXT: put the Discord webhook URL (one line, nothing else) in:`n  $hook"
    Write-Host "Until that file exists the watchdog only logs a warning."
}
Write-Host "Log: $OpsRoot\logs\watchdog$sfx.log"
