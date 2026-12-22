# Switches ONE scheduled task's action to a no-window launch, safely.
#
#   switch_task.ps1 -TaskName <name> -Execute <exe> -Arguments <args> [-Apply]
#   switch_task.ps1 -TaskName <name> -Rollback [-Apply]
#
# 1. Refuses if the task is running or has more than one action.
# 2. Exports the task XML to task_backups\<name>.xml (first export kept;
#    a later one gets a time suffix, so the pre-change original is never lost).
# 3. Changes ONLY Execute and Arguments (Start In, triggers, settings and the
#    principal are untouched).
# 4. Verifies the rest of the definition is byte-identical to the backup, Start
#    In is kept, and NextRunTime did not move. Appends the result to
#    migration_log.tsv.
# Without -Apply it only prints what it would do.
# -WhatIf prints the same preview and changes nothing, even together with -Apply.
# This public copy was not run against a real scheduled task: try it on a
# throwaway task first.
# -Rollback re-registers the task from its first backup.
# ASCII only: Windows PowerShell 5.1 misreads a no-BOM file with non-ASCII text.
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $TaskName,
  [string] $Execute,
  [string] $Arguments,
  [switch] $Rollback,
  [switch] $Apply
)

$ErrorActionPreference = 'Stop'
$here    = $PSScriptRoot
$backups = Join-Path $here 'task_backups'
$logTsv  = Join-Path $here 'migration_log.tsv'
$safe    = ($TaskName -replace '[\\/:*?"<>|]', '_')
$backup  = Join-Path $backups ($safe + '.xml')

function Get-XmlWithoutExec([string]$xml) {
  return ([regex]::Replace($xml, '(?s)<Exec>.*?</Exec>', '<Exec/>')).Trim()
}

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

if (-not $Execute) { throw '-Execute is required' }
if (@($t.Actions).Count -ne 1) { throw "$TaskName has $(@($t.Actions).Count) actions; expected 1" }
if ($t.State -eq 'Running') { throw "$TaskName is running now; try again after it finishes" }

$a = $t.Actions[0]
$oldExe = $a.Execute; $oldArgs = $a.Arguments; $wd = $a.WorkingDirectory
Write-Output "$TaskName"
Write-Output "  was : $oldExe $oldArgs"
Write-Output "  now : $Execute $Arguments"
Write-Output "  Start In: $wd"
if (-not $Apply) { exit 0 }
if (-not $PSCmdlet.ShouldProcess($TaskName, 'Replace the task action')) { exit 0 }

New-Item -ItemType Directory -Force -Path $backups | Out-Null
$xmlBefore = Export-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath
$written = $backup
if (Test-Path -LiteralPath $backup) { $written = Join-Path $backups ($safe + '_' + (Get-Date -Format 'HHmmss') + '.xml') }
[System.IO.File]::WriteAllText($written, $xmlBefore, [System.Text.Encoding]::Unicode)

$nextBefore = (Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $t.TaskPath).NextRunTime

# Re-register from the pre-change XML with ONLY <Exec> Command/Arguments replaced.
function Register-WithNewExec {
  [xml]$doc = $xmlBefore
  $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
  $ns.AddNamespace('t', $doc.DocumentElement.NamespaceURI)
  $exec = $doc.SelectSingleNode('//t:Actions/t:Exec', $ns)
  $exec.SelectSingleNode('t:Command', $ns).InnerText = $Execute
  $argNode = $exec.SelectSingleNode('t:Arguments', $ns)
  if (-not $argNode) {
    $argNode = $doc.CreateElement('Arguments', $doc.DocumentElement.NamespaceURI)
    $exec.InsertAfter($argNode, $exec.SelectSingleNode('t:Command', $ns)) | Out-Null
  }
  $argNode.InnerText = $Arguments
  Register-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath -Xml $doc.OuterXml -Force | Out-Null
}

$t.Actions[0].Execute = $Execute
$t.Actions[0].Arguments = $Arguments
try {
  Set-ScheduledTask -InputObject $t -ErrorAction Stop | Out-Null
} catch {
  # Set-ScheduledTask cannot round-trip some triggers (a monthly trigger gives
  # 0x80070057 "The parameter is incorrect").
  Write-Output "  Set-ScheduledTask refused ($($_.Exception.Message.Trim())); re-registering from the XML with only <Exec> changed"
  Register-WithNewExec
}
# Set-ScheduledTask can also ADD defaults the original XML lacked (it once wrote
# <IdleSettings> Duration/WaitTimeout into a task that had none).
# If anything besides <Exec> moved, redo it from the original XML.
if ((Get-XmlWithoutExec $xmlBefore) -cne (Get-XmlWithoutExec (Export-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath))) {
  Write-Output "  definition drifted beyond <Exec>; re-registering from the original XML with only <Exec> changed"
  Register-WithNewExec
}

$after = Get-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath
$nextAfter = (Get-ScheduledTaskInfo -TaskName $TaskName -TaskPath $t.TaskPath).NextRunTime
$same  = ((Get-XmlWithoutExec $xmlBefore) -ceq (Get-XmlWithoutExec (Export-ScheduledTask -TaskName $TaskName -TaskPath $t.TaskPath)))
$wdOk  = ("$($after.Actions[0].WorkingDirectory)" -ceq "$wd")
$actOk = ($after.Actions[0].Execute -ceq $Execute) -and ("$($after.Actions[0].Arguments)" -ceq "$Arguments")
$nextOk = ($nextBefore -eq $nextAfter)
$ok = $same -and $wdOk -and $actOk -and $nextOk
Write-Output "  backup: $written"
Write-Output "  rest of definition identical: $same   Start In kept: $wdOk   action set: $actOk   next run: $nextBefore -> $nextAfter ($nextOk)"
Write-Output ("  RESULT: " + $(if ($ok) { 'OK' } else { 'CHECK FAILED' }))

if (-not (Test-Path -LiteralPath $logTsv)) {
  [System.IO.File]::WriteAllText($logTsv, "changed_at`ttask`told_execute`told_arguments`tnew_execute`tnew_arguments`tbackup`tchecks`r`n")
}
$line = (@((Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $TaskName, $oldExe, $oldArgs, $Execute, $Arguments, $written, $(if ($ok) { 'OK' } else { "same=$same wd=$wdOk act=$actOk next=$nextOk" })) -join "`t") + "`r`n"
[System.IO.File]::AppendAllText($logTsv, $line)
if (-not $ok) { exit 1 }
