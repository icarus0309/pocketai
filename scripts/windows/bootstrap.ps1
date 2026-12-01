[CmdletBinding()]
param([ValidateSet('cpu','vulkan','both')][string]$Backend = 'cpu', [switch]$SkipModel, [switch]$SkipBuild)
. (Join-Path $PSScriptRoot 'common.ps1')
& (Join-Path $PSScriptRoot 'download_runtime.ps1') -Backend $Backend
if (-not $SkipModel) { & (Join-Path $PSScriptRoot 'download_model.ps1') }
if (-not $SkipBuild) {
    $root = Get-PocketRoot
    $nodeDirectory = Join-Path $root ('platforms\windows\runtime\' + (Get-PocketManifest).node.directory)
    $originalPath = $env:PATH
    try {
        $env:PATH = $nodeDirectory + ';' + $originalPath
        Push-Location $root
        try {
            if (Test-Path -LiteralPath (Join-Path $root 'package-lock.json')) { & (Join-Path $nodeDirectory 'npm.cmd') ci --ignore-scripts }
            else { & (Join-Path $nodeDirectory 'npm.cmd') install --ignore-scripts }
            if ($LASTEXITCODE -ne 0) { throw 'npm dependency installation failed.' }
            & (Join-Path $nodeDirectory 'npm.cmd') run build
            if ($LASTEXITCODE -ne 0) { throw 'Shared Pi UI build failed.' }
        } finally { Pop-Location }
    } finally { $env:PATH = $originalPath }
}
Write-Host 'Bootstrap complete. Launch scripts\windows\start.cmd. Subsequent launch and inference work offline.'
