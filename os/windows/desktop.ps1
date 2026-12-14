# Runs a cmd.exe command in the desktop session of the user running this script, from a
# session that has none (SSH), waits until it ends, prints what it wrote, and exits with its
# exit code. A one-time scheduled task carries the command into the desktop session. It goes
# through the Task Scheduler's COM interface, because a standard user's SSH session can't reach
# the ScheduledTasks cmdlets' CIM server. The user must be the one logged on to the desktop.
#
#   .\desktop.ps1 -Command 'whoami' -Seconds 600
param(
    [Parameter(Mandatory)][string]$Command,
    [int]$Seconds = 600
)
$ErrorActionPreference = 'Stop'

$taskAction = 0                # TASK_ACTION_EXEC
$interactiveToken = 3          # TASK_LOGON_INTERACTIVE_TOKEN: the user's desktop session
$createOrUpdate = 6
$notYetRun = 0x41303           # SCHED_S_TASK_HAS_NOT_RUN
$running = 4                   # TASK_STATE_RUNNING

# Each run gets its own output file: a program the command leaves running in the background
# keeps the file open.
$id = [guid]::NewGuid()
$log = Join-Path $env:TEMP "sandbox-desktop-$id.log"
$scheduler = New-Object -ComObject Schedule.Service
$scheduler.Connect()
$folder = $scheduler.GetFolder('\')
$definition = $scheduler.NewTask(0)
$definition.Principal.LogonType = $interactiveToken
$definition.Settings.ExecutionTimeLimit = "PT$($Seconds)S"
$definition.Settings.DisallowStartIfOnBatteries = $false
$action = $definition.Actions.Create($taskAction)
$action.Path = "$env:SystemRoot\System32\cmd.exe"
# `/s /c "…"` runs what is between the outer quotes as it is.
$action.Arguments = "/s /c `"$Command > `"$log`" 2>&1`""
$action.WorkingDirectory = $env:USERPROFILE

$name = "sandbox-desktop-$id"
$task = $folder.RegisterTaskDefinition($name, $definition, $createOrUpdate, $null, $null, $interactiveToken)
$timedOut = $false
try {
    $task.Run($null) | Out-Null
    $deadline = (Get-Date).AddSeconds($Seconds + 30)
    while ($folder.GetTask($name).LastTaskResult -eq $notYetRun -or $folder.GetTask($name).State -eq $running) {
        if ((Get-Date) -gt $deadline) {
            $folder.GetTask($name).Stop(0)
            $timedOut = $true
            break
        }
        Start-Sleep -Milliseconds 500
    }
    $result = $folder.GetTask($name).LastTaskResult
}
finally {
    $folder.DeleteTask($name, 0)
}
if (Test-Path $log) {
    Get-Content $log
    Remove-Item $log -ErrorAction SilentlyContinue
}
if ($timedOut) {
    Write-Error "The command didn't end within $Seconds seconds."
    exit 124
}
exit $result
