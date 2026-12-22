# Stand-in for a task's PowerShell wrapper: Write-Host, a nested powershell, and a python step.
# Uses the python.exe on PATH.
param([switch] $Quiet)
Write-Host "probe_ps start quiet=$Quiet" -ForegroundColor Cyan
$py = 'python.exe'
& powershell.exe -NoProfile -Command "Write-Host 'nested powershell'"
& $py (Join-Path $PSScriptRoot '..\probe.py') "ps1 quiet=$Quiet" 0 0
exit 6
