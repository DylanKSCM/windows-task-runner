# Turns tree kill ON for ONE scheduled task that runs through run_no_window.py,
# so a Task Scheduler Stop or ExecutionTimeLimit also ends the program behind the
# launcher. Optionally sets the task's ExecutionTimeLimit in the same step.
#
#   set_tree_kill.ps1 -TaskName <name> [-ExecutionTimeLimit PT2H45M] [-Apply]
#   set_tree_kill.ps1 -TaskName <name> -Rollback [-Apply]
#
# 1. Refuses if the task is running, has more than one action, or its arguments
#    do not contain exactly one "--no-tree-kill ".
# 2. Exports the task XML to task_backups\tree_kill\<name>.xml (first
#    export kept; a later one gets a time suffix).
# 3. Removes "--no-tree-kill " from <Arguments> and, if given, sets
#    <Settings><ExecutionTimeLimit>. Nothing else changes: the exit code and the
#    --log / --latest per-run logs are untouched.
# 4. Verifies the new definition equals the backup with exactly those edits,
#    Start In is kept and NextRunTime did not move. Appends to tree_kill_log.tsv.
# Without -Apply it only prints what it would do.
# -WhatIf prints the same preview and changes nothing, even together with -Apply.
# This public copy was not run against a real scheduled task: try it on a
# throwaway task first.
# -Rollback re-registers the task from its first tree_kill backup.
# ASCII only: Windows PowerShell 5.1 misreads a no-BOM file with non-ASCII text.
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $TaskName,
  [string] $ExecutionTimeLimit,
  [switch] $Rollback,
  [switch] $Apply
)

$ErrorActionPreference = 'Stop'
$here    = $PSScriptRoot
$backups = Join-Path $here 'task_backups\tree_kill'
$logTsv  = Join-Path $here 'tree_kill_log.tsv'
$safe    = ($TaskName -replace '[\\/:*?"<>|]', '_')
$backup  = Join-Path $backups ($safe + '.xml')
$flag    = '--no-tree-kill '

if ($TaskName -match '[*?\[\]]') { throw '-TaskName must be one exact name, not a pattern' }
$t = Get-ScheduledTask -TaskName $TaskName
if (@($t).Count -ne 1) { throw "$(@($t).Count) tasks are named $TaskName; expected exactly 1" }
if ($Rollback) {
  if (-not (Test-Path -LiteralPath $backup)) { throw "no backup: $backup" }
  if (-not $Apply) { Write-Output "would restore $TaskName from $backup"; exit 0 }
  if ($t.State -eq 'Running') { throw "$TaskName is running now; not restoring" }
  if (-not $PSCmdlet.ShouldProcess($TaskName, "Restore the task from $backup")) { exit 0 }
  Register-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath -Xml ([System.IO.File]::ReadAllText($backup)) -Force | Out-Null
  Write-Output "restored $TaskName from $backup"
  exit 0
}

if (@($t.Actions).Count -ne 1) { throw "$TaskName has $(@($t.Actions).Count) actions; expected 1" }
if ($t.State -eq 'Running') { throw "$TaskName is running now; try again after it finishes" }
if ($ExecutionTimeLimit -and $ExecutionTimeLimit -notmatch '^PT(\d+H)?(\d+M)?$') { throw "ExecutionTimeLimit must look like PT2H45M" }

$oldArgs  = "$($t.Actions[0].Arguments)"
$hits     = ([regex]::Matches($oldArgs, [regex]::Escape($flag))).Count
if ($hits -ne 1) { throw "$TaskName arguments contain '$flag' $hits times; expected exactly 1" }
$newArgs  = $oldArgs.Replace($flag, '')
$oldLimit = $t.Settings.ExecutionTimeLimit
$newLimit = if ($ExecutionTimeLimit) { $ExecutionTimeLimit } else { $oldLimit }
$wd       = $t.Actions[0].WorkingDirectory

Write-Output "$TaskName"
Write-Output "  args was : $oldArgs"
Write-Output "  args now : $newArgs"
Write-Output "  time limit: $oldLimit -> $newLimit"
if (-not $Apply) { exit 0 }
if (-not $PSCmdlet.ShouldProcess($TaskName, 'Turn tree kill on')) { exit 0 }

New-Item -ItemType Directory -Force -Path $backups | Out-Null
$xmlBefore = Export-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath
$written = $backup
if (Test-Path -LiteralPath $backup) { $written = Join-Path $backups ($safe + '_' + (Get-Date -Format 'HHmmss') + '.xml') }
[System.IO.File]::WriteAllText($written, $xmlBefore, [System.Text.Encoding]::Unicode)
$nextBefore = (Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $t.TaskPath).NextRunTime

function Edit-Xml([string]$xml) {
  [xml]$doc = $xml
  $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
  $ns.AddNamespace('t', $doc.DocumentElement.NamespaceURI)
  $argNode = $doc.SelectSingleNode('//t:Actions/t:Exec/t:Arguments', $ns)
  $argNode.InnerText = $argNode.InnerText.Replace($flag, '')
  if ($ExecutionTimeLimit) {
    $settings = $doc.SelectSingleNode('/t:Task/t:Settings', $ns)
    $limit = $settings.SelectSingleNode('t:ExecutionTimeLimit', $ns)
    if (-not $limit) { throw 'the task XML has no Settings/ExecutionTimeLimit to change' }
    $limit.InnerText = $ExecutionTimeLimit
  }
  return $doc.OuterXml
}
function Normal([string]$xml) { [xml]$d = $xml; return $d.OuterXml }

$expected = Edit-Xml $xmlBefore
Register-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath -Xml $expected -Force | Out-Null

$after     = Get-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath
$nextAfter = (Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $t.TaskPath).NextRunTime
$same   = ((Normal $expected) -ceq (Normal (Export-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath)))
$argOk  = ("$($after.Actions[0].Arguments)" -ceq $newArgs) -and ($after.Actions[0].Execute -ceq $t.Actions[0].Execute)
$wdOk   = ("$($after.Actions[0].WorkingDirectory)" -ceq "$wd")
$limOk  = ("$($after.Settings.ExecutionTimeLimit)" -ceq "$newLimit")
$nextOk = ($nextBefore -eq $nextAfter)
$ok = $same -and $argOk -and $wdOk -and $limOk -and $nextOk
Write-Output "  backup: $written"
Write-Output "  definition = backup + the edits only: $same   args: $argOk   Start In kept: $wdOk   limit: $limOk   next run: $nextBefore -> $nextAfter ($nextOk)"
Write-Output ("  RESULT: " + $(if ($ok) { 'OK' } else { 'CHECK FAILED' }))

if (-not (Test-Path -LiteralPath $logTsv)) {
  [System.IO.File]::WriteAllText($logTsv, "changed_at`ttask`told_arguments`tnew_arguments`told_limit`tnew_limit`tbackup`tchecks`r`n")
}
$line = (@((Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $TaskName, $oldArgs, $newArgs, $oldLimit, $newLimit, $written, $(if ($ok) { 'OK' } else { "same=$same args=$argOk wd=$wdOk limit=$limOk next=$nextOk" })) -join "`t") + "`r`n"
[System.IO.File]::AppendAllText($logTsv, $line)
if (-not $ok) { exit 1 }
