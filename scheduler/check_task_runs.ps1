# After-the-fact check for tasks that were moved to the no-window launcher.
#
#   check_task_runs.ps1 -TaskNameLike 'Demo*' -Since '2026-01-05 09:00' [-All]
#                       [-WatchFolder <folder with window_watch*.jsonl>]
#
# 1. Every matching task: its action style, last run, result and whether it has run
#    since the switch.
# 2. Every console/terminal window the watchers recorded since -Since. A window
#    whose console client was started by Task Scheduler (parent svchost.exe) is a
#    task that still opens a console; one under pythonw.exe means a launcher child
#    asked for a new console. Windows Terminal frames are listed separately.
# Read-only. ASCII only (Windows PowerShell 5.1 misreads non-ASCII in a no-BOM file).
param(
  [Parameter(Mandatory)] [string] $TaskNameLike,
  [Parameter(Mandatory)] [datetime] $Since,
  [string] $WatchFolder = (Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\watch_output'),
  [switch] $All
)

$okResults = @(0, 267009, 267011)   # 0 ok, 267009 running, 267011 never run yet

Write-Output "=== tasks like $TaskNameLike (switched at or after $Since) ==="
$rows = foreach ($t in (Get-ScheduledTask | Where-Object { $_.TaskName -like $TaskNameLike } | Sort-Object TaskName)) {
  $i = $t | Get-ScheduledTaskInfo
  $a = $t.Actions[0]
  $style = if ($a.Execute -notmatch 'pythonw') { 'OLD ' + (Split-Path $a.Execute -Leaf) }
           elseif ($a.Arguments -match 'run_no_window\.py') { 'launcher' } else { 'pythonw' }
  [pscustomobject]@{
    Task   = $t.TaskName
    Style  = $style
    State  = $t.State
    Last   = $i.LastRunTime
    Result = $i.LastTaskResult
    RanSinceSwitch = ($i.LastRunTime -ge $Since)
    Next   = $i.NextRunTime
  }
}
if ($All) { $rows | Format-Table -AutoSize | Out-String -Width 250 }
else { $rows | Where-Object RanSinceSwitch | Format-Table Task, Style, State, Last, Result -AutoSize | Out-String -Width 250 }

$bad = @($rows | Where-Object { $_.RanSinceSwitch -and $okResults -notcontains $_.Result })
Write-Output "ran since switch: $(@($rows | Where-Object RanSinceSwitch).Count)   non-zero results since switch: $($bad.Count)"
$bad | ForEach-Object { "   CHECK: $($_.Task) result $($_.Result)" }

Write-Output ''
Write-Output "=== console windows recorded since $Since ==="
$logs = @(Get-ChildItem -LiteralPath $WatchFolder -Filter 'window_watch*.jsonl' -ErrorAction SilentlyContinue)
$events = foreach ($f in $logs) {
  foreach ($line in [System.IO.File]::ReadAllLines($f.FullName)) {
    $r = $line | ConvertFrom-Json
    if ($r.class -and ([datetime]$r.at) -ge $Since) { $r | Add-Member -NotePropertyName file -NotePropertyValue $f.Name -PassThru }
  }
}
$clients = @($events | Where-Object { $_.class -ne 'CASCADIA_HOSTING_WINDOW_CLASS' } | Sort-Object at -Unique)
$frames  = @($events | Where-Object { $_.class -eq 'CASCADIA_HOSTING_WINDOW_CLASS' -and $_.source -eq 'show-event' } | Sort-Object at -Unique)
Write-Output "console clients (who owned a console): $($clients.Count)"
$clients | ForEach-Object {
  $who = if ($_.parent_exe -match '^pythonw') { 'FROM A pythonw TASK - investigate' }
         elseif ($_.parent_exe -eq 'svchost.exe') { 'started directly by Task Scheduler (a task still on a console action)' }
         else { 'not from Task Scheduler (user / other app)' }
  '   {0}  {1,-14} parent={2,-14} {3}' -f $_.at, $_.exe, $_.parent_exe, $who
}
Write-Output "Windows Terminal frames shown: $($frames.Count)"
$frames | ForEach-Object { '   {0}  title="{1}" [{2}]' -f $_.at, $_.title, $_.file }
