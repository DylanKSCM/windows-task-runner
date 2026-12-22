# Proves, on a throwaway scheduled task, what a Task Scheduler Stop and an
# ExecutionTimeLimit do to the program behind run_no_window.py, with and without
# --no-tree-kill. Never touches a live task. Registers a throwaway task with an
# InteractiveToken / Limited principal and the IgnoreNew setting, runs
# tree_kill_probe.py through the launcher (python.exe -u, --log, --latest), then
# deletes the task.
#
#   test_tree_kill.ps1 -TaskName "Demo TreeKill Probe" [-Cases FixStop] [-WhatIf]
#
# -TaskName is required and must not exist yet. -WhatIf stops before any change.
# This public copy was not run against the real Task Scheduler.
#
# Cases (default: all except Excel):
#   GapStop    --no-tree-kill + Stop          -> program keeps running (the gap)
#   GapLimit   --no-tree-kill + 1 min limit   -> program keeps running, and the
#              next start runs a SECOND copy on top of it (IgnoreNew is blind)
#   FixStop    tree kill + Stop               -> program ended
#   FixLimit   tree kill + 1 min limit        -> program ended
#   FixNormal  tree kill, normal finish       -> exit code, log and a deliberate
#              leftover all survive
#   Excel      tree kill + Stop while the program drives a COM Excel: is Excel
#              ended too, or stranded? Needs Excel and pywin32.
# ASCII only: Windows PowerShell 5.1 misreads a no-BOM file with non-ASCII text.
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $TaskName,
  [string] $PythonExe,
  [string[]] $Cases = @('GapStop', 'GapLimit', 'FixStop', 'FixLimit', 'FixNormal'),
  [switch] $KeepTask
)

$ErrorActionPreference = 'Stop'

# The test registers and deletes this task, so it must not exist yet.
if ($TaskName -match '[*?\[\]\\/]') { throw '-TaskName must be a plain task name' }
if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) { throw "a task named '$TaskName' already exists; pick a new throwaway name" }
if (-not $PSCmdlet.ShouldProcess($TaskName, 'Register, run, stop and delete a throwaway scheduled task')) { exit 0 }
if (-not $PythonExe) { $PythonExe = & python.exe -c 'import sys; print(sys.executable)' }
$PythonwExe = Join-Path (Split-Path -Parent $PythonExe) 'pythonw.exe'
$here     = $PSScriptRoot
$launcher = Join-Path (Split-Path -Parent $here) 'launcher\run_no_window.py'
$probe    = Join-Path $here 'tree_kill_probe.py'
$outDir   = Join-Path $here 'test_output\tree_kill'
$results  = Join-Path $outDir 'results.jsonl'
$pyBin    = $PythonExe
$pywCore  = $PythonwExe
$name     = $TaskName
$failed   = 0
$cleanup  = New-Object System.Collections.ArrayList

function Report($ok, $what) {
  if ($ok) { Write-Output "PASS  $what" } else { Write-Output "FAIL  $what"; $script:failed++ }
}
function Hex($n) { if ($null -eq $n) { return 'null' }; return ('0x{0:X}' -f [uint32]$n) }

function Set-Probe([string]$inner, [int]$limitMin) {
  $argString = '-I "{0}" {1}' -f $launcher, $inner
  $a = New-ScheduledTaskAction -Execute $pywCore -Argument $argString -WorkingDirectory $here
  $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes $limitMin)
  Set-ScheduledTask -TaskName $name -Action $a -Settings $s | Out-Null
}
function ProbeArgs([string]$opts, [string]$tag, [int]$code, [int]$secs, [string]$extra = '') {
  return ('{0} --log "test_output\tree_kill\run_{{stamp}}.log" --latest "test_output\tree_kill\latest.txt" -- "{1}" -u "{2}" {3} {4} {5} {6}' -f $opts, $pyBin, $probe, $tag, $code, $secs, $extra).Trim()
}

function Get-Records($tag, $event) {
  if (-not (Test-Path -LiteralPath $results)) { return @() }
  $out = @()
  foreach ($line in [System.IO.File]::ReadAllLines($results)) {
    $r = $line | ConvertFrom-Json
    if ($r.tag -eq $tag -and $r.event -eq $event) { $out += $r }
  }
  return $out
}
function Wait-Started($tag, [int]$count = 1, [int]$timeoutSec = 60) {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    $r = @(Get-Records $tag 'started')
    if ($r.Count -ge $count) { return $r[$count - 1] }
    Start-Sleep -Milliseconds 500
  }
  return $null
}
function Wait-NotRunning([int]$timeoutSec) {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    if ((Get-ScheduledTask -TaskName $name).State -ne 'Running') { return (Get-ScheduledTaskInfo -TaskName $name).LastTaskResult }
    Start-Sleep -Seconds 1
  }
  return 'TIMEOUT'
}
function Start-Probe {
  Start-Sleep -Milliseconds 1100
  Start-ScheduledTask -TaskName $name
}
function Alive($procId) { return ($null -ne $procId) -and ($null -ne (Get-Process -Id $procId -ErrorAction SilentlyContinue)) }
function Launchers {
  return @(Get-CimInstance Win32_Process -Filter "Name='pythonw.exe'" | Where-Object { $_.CommandLine -like '*run_no_window.py*tree_kill_probe.py*' })
}
# Only ever ends a python process that is running tree_kill_probe.py or the probe's own sleeper.
function Stop-Mine($procId) {
  if (-not (Alive $procId)) { return }
  $p = Get-CimInstance Win32_Process -Filter "ProcessId=$procId"
  if ($p -and ($p.CommandLine -like '*tree_kill_probe.py*' -or $p.CommandLine -like '*time.sleep(60)*')) {
    Stop-Process -Id $procId -Force -Confirm:$false -ErrorAction SilentlyContinue
  }
}

New-Item -ItemType Directory -Force -Path $outDir | Out-Null
if (Test-Path -LiteralPath $results) { Remove-Item -LiteralPath $results -Confirm:$false }

$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$first     = New-ScheduledTaskAction -Execute $pywCore -Argument '-c "pass"' -WorkingDirectory $here
Register-ScheduledTask -TaskName $name -Action $first -Settings $settings -Principal $principal -Force | Out-Null
Write-Output ("Registered '{0}' at {1:HH:mm:ss}; cases: {2}" -f $name, (Get-Date), ($Cases -join ', '))

try {
  if ($Cases -contains 'GapStop') {
    Write-Output '--- GapStop: --no-tree-kill, Stop-ScheduledTask ---'
    Set-Probe (ProbeArgs '--no-tree-kill' 'GS' 0 300) 10
    Start-Probe
    $r = Wait-Started 'GS'
    Report ($null -ne $r) "GS probe started (pid $($r.pid))"
    Stop-ScheduledTask -TaskName $name
    Start-Sleep -Seconds 4
    $i = Get-ScheduledTaskInfo -TaskName $name
    Write-Output ("      task State={0} LastTaskResult={1}" -f (Get-ScheduledTask -TaskName $name).State, (Hex $i.LastTaskResult))
    Report ((Get-ScheduledTask -TaskName $name).State -ne 'Running') 'GS task no longer Running after Stop'
    Report (Alive $r.pid) "GS GAP: probe pid $($r.pid) still running after the task was stopped"
    Stop-Mine $r.pid
  }

  if ($Cases -contains 'GapLimit') {
    Write-Output '--- GapLimit: --no-tree-kill, 1 minute ExecutionTimeLimit, then the next start ---'
    Set-Probe (ProbeArgs '--no-tree-kill' 'GL' 0 400) 1
    $t0 = Get-Date
    Start-Probe
    $r = Wait-Started 'GL'
    Report ($null -ne $r) "GL probe started (pid $($r.pid))"
    $rc = Wait-NotRunning 240
    Write-Output ("      task ended by its limit after {0:N0} s, LastTaskResult={1}" -f ((Get-Date) - $t0).TotalSeconds, (Hex $rc))
    Report ("$rc" -ne 'TIMEOUT') 'GL task ended by the time limit'
    Start-Sleep -Seconds 3
    Report (Alive $r.pid) "GL GAP: probe pid $($r.pid) still running after the time limit"
    Report ((Launchers).Count -eq 0) 'GL launcher itself was ended'
    Write-Output '      starting the task again, as the next trigger would ...'
    Start-Probe
    $r2 = Wait-Started 'GL' 2
    $both = ($null -ne $r2) -and (Alive $r.pid) -and (Alive $r2.pid)
    Report $both "GL GAP: next start ran a second copy (pid $($r2.pid)) on top of the first (pid $($r.pid))"
    Stop-ScheduledTask -TaskName $name
    Start-Sleep -Seconds 2
    Stop-Mine $r.pid; if ($r2) { Stop-Mine $r2.pid }
  }

  if ($Cases -contains 'FixStop') {
    Write-Output '--- FixStop: tree kill, Stop-ScheduledTask ---'
    Set-Probe (ProbeArgs '' 'FS' 0 300) 10
    Start-Probe
    $r = Wait-Started 'FS'
    Report (($null -ne $r) -and $r.in_job) "FS probe started inside a job (pid $($r.pid), in_job=$($r.in_job))"
    Stop-ScheduledTask -TaskName $name
    Start-Sleep -Seconds 4
    $i = Get-ScheduledTaskInfo -TaskName $name
    Write-Output ("      task State={0} LastTaskResult={1}" -f (Get-ScheduledTask -TaskName $name).State, (Hex $i.LastTaskResult))
    Report (-not (Alive $r.pid)) "FS probe pid $($r.pid) ended by the Stop"
    Report ((Launchers).Count -eq 0) 'FS no launcher left'
    Report (@(Get-Records 'FS' 'finished').Count -eq 0) 'FS probe never reached its normal finish'
    Stop-Mine $r.pid
  }

  if ($Cases -contains 'FixLimit') {
    Write-Output '--- FixLimit: tree kill, 1 minute ExecutionTimeLimit ---'
    Set-Probe (ProbeArgs '' 'FL' 0 400) 1
    $t0 = Get-Date
    Start-Probe
    $r = Wait-Started 'FL'
    Report ($null -ne $r) "FL probe started (pid $($r.pid))"
    $rc = Wait-NotRunning 240
    Write-Output ("      task ended by its limit after {0:N0} s, LastTaskResult={1}" -f ((Get-Date) - $t0).TotalSeconds, (Hex $rc))
    Report ("$rc" -ne 'TIMEOUT') 'FL task ended by the time limit'
    Start-Sleep -Seconds 3
    Report (-not (Alive $r.pid)) "FL probe pid $($r.pid) ended by the time limit"
    Report ((Launchers).Count -eq 0) 'FL no launcher left'
    Report (@(Get-Records 'FL' 'finished').Count -eq 0) 'FL probe never reached its normal finish'
    Stop-Mine $r.pid
  }

  if ($Cases -contains 'FixNormal') {
    Write-Output '--- FixNormal: tree kill, normal finish with exit 7 and a deliberate leftover ---'
    Set-Probe (ProbeArgs '' 'FN' 7 3 '--spawn-detached') 10
    Start-Probe
    $r = Wait-Started 'FN'
    $rc = Wait-NotRunning 60
    Report ("$rc" -eq '7') "FN exit code passes through: $rc"
    Report (@(Get-Records 'FN' 'finished').Count -eq 1) 'FN probe reached its normal finish'
    $latest = Join-Path $outDir 'latest.txt'
    $logPath = if (Test-Path -LiteralPath $latest) { ([System.IO.File]::ReadAllText($latest)).Trim() } else { '' }
    $logText = if ($logPath -and (Test-Path -LiteralPath $logPath)) { [System.IO.File]::ReadAllText($logPath) } else { '' }
    Report ($logText -like '*probe FN finished rc=7*') "FN per-run log written: $logPath"
    Report (Alive $r.detached_pid) "FN deliberate leftover pid $($r.detached_pid) survives a normal finish"
    Stop-Mine $r.detached_pid
  }

  if ($Cases -contains 'Excel') {
    Write-Output '--- Excel: tree kill, Stop while the program holds a COM Excel workbook ---'
    Set-Probe (ProbeArgs '' 'FX' 0 300 '--excel') 10
    Start-Probe
    $r = Wait-Started 'FX' 1 120
    Report (($null -ne $r) -and $r.excel_pid) "FX probe started (pid $($r.pid)) with Excel pid $($r.excel_pid)"
    $xl0 = Get-CimInstance Win32_Process -Filter "ProcessId=$($r.excel_pid)"
    $xlParent = Get-CimInstance Win32_Process -Filter "ProcessId=$($xl0.ParentProcessId)"
    Write-Output ("      Excel parent: pid {0} {1}; command line: {2}" -f $xl0.ParentProcessId, $xlParent.Name, $xl0.CommandLine)
    Stop-ScheduledTask -TaskName $name
    Start-Sleep -Seconds 5
    Report (-not (Alive $r.pid)) "FX probe pid $($r.pid) ended by the Stop"
    $xl = Get-Process -Id $r.excel_pid -ErrorAction SilentlyContinue
    if ($xl) {
      Write-Output ("      Excel pid {0} STRANDED: alive, MainWindowHandle={1}, -Embedding={2}" -f $xl.Id, $xl.MainWindowHandle, ($xl0.CommandLine -like '*-Embedding*'))
      $locked = $false
      try { $fs = [System.IO.File]::Open($r.workbook, 'Open', 'Read', 'ReadWrite'); $fs.Close() } catch { $locked = $true }
      Write-Output ("      workbook read-open while stranded: {0}" -f $(if ($locked) { 'DENIED (locked)' } else { 'allowed' }))
      [void]$cleanup.Add($r)
    } else {
      Write-Output '      Excel pid ended along with the tree'
    }
    Report $true 'FX recorded what happens to COM Excel (see lines above)'
  }
}
finally {
  if (-not $KeepTask) { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue }
  foreach ($r in $cleanup) {
    # End the probe's own stranded Excel by the pid the probe recorded, and only
    # if it is still that headless automation instance started after the test began.
    $xp = Get-CimInstance Win32_Process -Filter "ProcessId=$($r.excel_pid)"
    $xg = Get-Process -Id $r.excel_pid -ErrorAction SilentlyContinue
    if ($xp -and $xg -and $xp.Name -eq 'EXCEL.EXE' -and $xp.CommandLine -like '*-Embedding*' -and $xg.MainWindowHandle -eq 0 -and $xg.StartTime -ge [datetime]$r.at) {
      Stop-Process -Id $r.excel_pid -Force -Confirm:$false -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 2
    }
    Write-Output ("      probe Excel pid {0} after cleanup: {1}" -f $r.excel_pid, $(if (Alive $r.excel_pid) { 'STILL ALIVE - end it by hand' } else { 'gone' }))
  }
  Write-Output ("Done at {0:HH:mm:ss}; task removed: {1}; failures: {2}" -f (Get-Date), (-not $KeepTask), $failed)
}
