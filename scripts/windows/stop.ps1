[CmdletBinding()]
param()
. (Join-Path $PSScriptRoot 'common.ps1')
$statePath = Join-Path (Get-PocketRoot) 'platforms\windows\data\processes.json'
if (-not (Test-Path -LiteralPath $statePath)) { Write-Host 'No PocketAI process state exists.'; return }
$state = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($state.root -ne (Get-PocketRoot)) { throw 'Process state belongs to another installation. No process has been stopped.' }
$processes = @($state.processes)
[array]::Reverse($processes)
foreach ($record in $processes) {
    if (Test-PocketOwnedProcess $record) { Stop-Process -Id $record.pid -Force; Write-Host "Stopped owned process $($record.pid)." }
    else { Write-Host "PID $($record.pid) is absent or does not match its saved executable/start time; left untouched." }
}
Write-Host 'PocketAI stop completed. No processes were selected by name or by occupied port.'
