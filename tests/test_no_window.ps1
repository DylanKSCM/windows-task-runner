# Proves run_no_window.py and direct pythonw actions in the real scheduled context,
# using a throwaway task (never a live one). Registers it with an InteractiveToken
# principal, runs probe.py through each launch style, reads the results back from
# Task Scheduler, then deletes the task.
#
#   test_no_window.ps1 -TaskName "Demo NoWindow Probe" [-PythonExe <python.exe>] [-WhatIf]
#
# -TaskName is required and must not exist yet. -WhatIf stops before any change.
# This public copy was not run against the real Task Scheduler.
#
# Checks: no visible console, exit codes survive, arguments and Start In arrive
# unchanged, .cmd and .ps1 wrappers work, --log/--latest work, Stop kills the
# whole tree, a normal finish leaves deliberate leftovers alone, a bad program
# exits 9009, and a pythonw parent's CREATE_NO_WINDOW child stays hidden.
# ASCII only: Windows PowerShell 5.1 misreads a no-BOM file with non-ASCII text.
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $TaskName,
  [string] $PythonExe,
  [string] $ShimPythonw,          # optional second pythonw.exe to check (case K)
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
$probe    = Join-Path $here 'probe.py'
$results  = Join-Path $here 'test_output\probe_results.jsonl'
$pyCore   = $PythonExe
$pywCore  = $PythonwExe
$pywBin   = $ShimPythonw
$name     = $TaskName
$failed   = 0

function Report($ok, $what) {
  if ($ok) { Write-Output "PASS  $what" } else { Write-Output "FAIL  $what"; $script:failed++ }
}

function Set-ProbeAction($exe, $argString) {
  $a = New-ScheduledTaskAction -Execute $exe -Argument $argString -WorkingDirectory $here
  Set-ScheduledTask -TaskName $name -Action $a | Out-Null
}

function Launch($inner) { return ('-I "{0}" {1}' -f $launcher, $inner) }

function Invoke-Probe($timeoutSec = 60) {
  Start-Sleep -Milliseconds 1100
  $before = (Get-ScheduledTaskInfo -TaskName $name).LastRunTime
  Start-ScheduledTask -TaskName $name
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 300
    $i = Get-ScheduledTaskInfo -TaskName $name
    $s = (Get-ScheduledTask -TaskName $name).State
    if ($s -ne 'Running' -and $i.LastRunTime -ne $before -and $i.LastTaskResult -ne 267009) { return $i.LastTaskResult }
  }
  return 'TIMEOUT'
}

function Get-ProbeRecord($tag) {
  if (-not (Test-Path -LiteralPath $results)) { return $null }
  $hit = $null
  foreach ($line in [System.IO.File]::ReadAllLines($results)) {
    $r = $line | ConvertFrom-Json
    if ($r.tag -eq $tag) { $hit = $r }
  }
  return $hit
}

function Hidden($r) { return ($null -ne $r) -and (-not $r.console.visible) }

if (Test-Path -LiteralPath $results) { Remove-Item -LiteralPath $results -Confirm:$false }

$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$first     = New-ScheduledTaskAction -Execute $pywCore -Argument ('"{0}" first 0 0' -f $probe) -WorkingDirectory $here
Register-ScheduledTask -TaskName $name -Action $first -Settings $settings -Principal $principal -Force | Out-Null
$t = Get-ScheduledTask -TaskName $name
Report ($t.Principal.LogonType -eq 'Interactive') ("probe task LogonType = " + $t.Principal.LogonType)

try {
  Write-Output '--- A: direct pythonw, args + Start In ---'
  Set-ProbeAction $pywCore ('"{0}" A 0 2 x "y z"' -f $probe)
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'A'
  Report ("$rc" -eq '0') "A exit 0 -> $rc"
  Report (($null -ne $r) -and $r.console.hwnd -eq 0) ("A no console at all: " + ($r.console | ConvertTo-Json -Compress))
  Report (($null -ne $r) -and $r.stdout_none) "A sys.stdout is None under pythonw"
  Report (($null -ne $r) -and (($r.passed -join '|') -eq 'x|y z')) ("A args: " + ($r.passed -join '|'))
  Report (($null -ne $r) -and $r.cwd -eq $here) ("A cwd: " + $r.cwd)

  if ($ShimPythonw) {
  Write-Output '--- K: direct pythonw (second pythonw.exe) ---'
  Set-ProbeAction $pywBin ('"{0}" K 3 0' -f $probe)
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'K'
  Report ("$rc" -eq '3') "K exit 3 -> $rc"
  Report (($null -ne $r) -and $r.console.hwnd -eq 0) ("K no console: " + ($r.console | ConvertTo-Json -Compress))
  }

  Write-Output '--- G: pythonw parent, CREATE_NO_WINDOW console child ---'
  Set-ProbeAction $pywCore ('"{0}" G 0 0 --spawn-child' -f $probe)
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'G'; $c = Get-ProbeRecord 'G-child'
  Report ("$rc" -eq '0') "G exit 0 -> $rc"
  Report (($null -ne $r) -and $r.child_rc -eq 0) "G child exit 0"
  Report (Hidden $c) ("G child console hidden: " + ($c.console | ConvertTo-Json -Compress))

  Write-Output '--- B: launcher -> python.exe ---'
  Set-ProbeAction $pywCore (Launch ('-- "{0}" "{1}" B 7 2 a "b c"' -f $pyCore, $probe))
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'B'
  Report ("$rc" -eq '7') "B exit 7 -> $rc"
  Report (Hidden $r) ("B console hidden: " + ($r.console | ConvertTo-Json -Compress))
  Report (($null -ne $r) -and $r.stdout_isatty) "B stdout is the (invisible) console"
  Report (($null -ne $r) -and $r.in_job) "B child is in the launcher's job"
  Report (($null -ne $r) -and (($r.passed -join '|') -eq 'a|b c')) ("B args: " + ($r.passed -join '|'))
  Report (($null -ne $r) -and $r.cwd -eq $here) ("B cwd: " + $r.cwd)

  Write-Output '--- C: launcher -> .cmd wrapper with a space in its name ---'
  Set-ProbeAction $pywCore (Launch ('-- "{0}" q "r s"' -f (Join-Path $here 'fixtures\probe batch.cmd')))
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'batch probe batch.cmd'
  Report ("$rc" -eq '5') "C exit 5 (exit /b 5) -> $rc"
  Report (Hidden $r) ("C python step hidden: " + ($r.console | ConvertTo-Json -Compress))
  Report (($null -ne $r) -and (($r.passed -join '|') -eq 'q|r s')) ("C args through %*: " + ($r.passed -join '|'))

  Write-Output '--- D: launcher -> powershell -File, nested powershell + python ---'
  Set-ProbeAction $pywCore (Launch ('-- powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -Quiet' -f (Join-Path $here 'fixtures\probe_ps.ps1')))
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'ps1 quiet=True'
  Report ("$rc" -eq '6') "D exit 6 -> $rc"
  Report (Hidden $r) ("D python step hidden: " + ($r.console | ConvertTo-Json -Compress))

  Write-Output '--- E: launcher --log / --latest ---'
  Set-ProbeAction $pywCore (Launch ('--log "test_output\logs\probe_{{stamp}}.log" --latest "test_output\logs\probe_latest.txt" -- "{0}" -u "{1}" E 0 1' -f $pyCore, $probe))
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'E'
  Report ("$rc" -eq '0') "E exit 0 -> $rc"
  $ptr = Join-Path $here 'test_output\logs\probe_latest.txt'
  $logPath = if (Test-Path -LiteralPath $ptr) { ([System.IO.File]::ReadAllText($ptr)).Trim() } else { '' }
  Report (($logPath -ne '') -and (Test-Path -LiteralPath $logPath)) "E pointer -> $logPath"
  $logText = if ($logPath -and (Test-Path -LiteralPath $logPath)) { [System.IO.File]::ReadAllText($logPath) } else { '' }
  Report ($logText -match 'probe E pid=') ("E log has the program's stdout: " + $logText.Trim())
  Report (Hidden $r) ("E console hidden: " + ($r.console | ConvertTo-Json -Compress))

  Write-Output '--- H: 0xC000013A survives as the task result ---'
  Set-ProbeAction $pywCore (Launch '-- cmd.exe /c exit -1073741510')
  $rc = Invoke-Probe
  Report ("$rc" -eq '3221225786') "H exit 3221225786 -> $rc"

  Write-Output '--- J: missing program -> 9009 + launch_errors.log ---'
  Set-ProbeAction $pywCore (Launch '-- "C:\does\not\exist.exe" 1')
  $rc = Invoke-Probe
  Report ("$rc" -eq '9009') "J exit 9009 -> $rc"
  $err = Join-Path (Split-Path -Parent $launcher) 'logs\launch_errors.log'
  Report ((Test-Path -LiteralPath $err) -and ([System.IO.File]::ReadAllText($err) -match 'exist\.exe')) "J launch_errors.log entry"

  Write-Output '--- I: normal finish leaves a deliberate leftover running ---'
  Set-ProbeAction $pywCore (Launch ('-- "{0}" "{1}" I 0 0 --spawn-detached' -f $pyCore, $probe))
  $rc = Invoke-Probe; $r = Get-ProbeRecord 'I'
  Report ("$rc" -eq '0') "I exit 0 -> $rc"
  $alive = ($null -ne $r) -and ($null -ne (Get-Process -Id $r.detached_pid -ErrorAction SilentlyContinue))
  Report $alive ("I leftover pid " + $r.detached_pid + " still alive after the task ended")
  if ($alive) { Stop-Process -Id $r.detached_pid -Confirm:$false -ErrorAction SilentlyContinue }

  Write-Output '--- F: Stop-ScheduledTask kills the whole tree ---'
  Set-ProbeAction $pywCore (Launch ('-- "{0}" "{1}" F 0 90' -f $pyCore, $probe))
  Start-Sleep -Milliseconds 1100
  Start-ScheduledTask -TaskName $name
  $r = $null; $deadline = (Get-Date).AddSeconds(30)
  while (-not $r -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500; $r = Get-ProbeRecord 'F' }
  Report ($null -ne $r) "F probe started (pid $($r.pid))"
  Stop-ScheduledTask -TaskName $name
  Start-Sleep -Seconds 3
  $left = if ($r) { Get-Process -Id $r.pid -ErrorAction SilentlyContinue } else { $null }
  Report ($null -eq $left) "F probe pid $($r.pid) gone after Stop-ScheduledTask"
  $launchers = @(Get-CimInstance Win32_Process -Filter "Name='pythonw.exe'" | Where-Object { $_.CommandLine -like '*run_no_window.py*probe.py*F 0 90*' })
  Report ($launchers.Count -eq 0) "F no launcher left ($($launchers.Count))"

  Write-Output '--- F2: --no-tree-kill (program outlives a Stop) ---'
  Set-ProbeAction $pywCore (Launch ('--no-tree-kill -- "{0}" "{1}" F2 0 90' -f $pyCore, $probe))
  Start-Sleep -Milliseconds 1100
  Start-ScheduledTask -TaskName $name
  $r = $null; $deadline = (Get-Date).AddSeconds(30)
  while (-not $r -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500; $r = Get-ProbeRecord 'F2' }
  # (in_job is true here too: Task Scheduler puts every task process in a job of its
  # own, which is not kill-on-close. Survival after Stop is the real test.)
  Report (($null -ne $r) -and (Hidden $r)) "F2 probe started hidden (pid $($r.pid))"
  Stop-ScheduledTask -TaskName $name
  Start-Sleep -Seconds 3
  $left = if ($r) { Get-Process -Id $r.pid -ErrorAction SilentlyContinue } else { $null }
  Report ($null -ne $left) "F2 probe pid $($r.pid) still running after Stop-ScheduledTask"
  if ($left) { Stop-Process -Id $r.pid -Confirm:$false -ErrorAction SilentlyContinue }
}
finally {
  if (-not $KeepTask) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
}

Write-Output ''
if ($failed -eq 0) { Write-Output 'ALL PASS' } else { Write-Output "$failed FAILED" }
