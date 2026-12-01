[CmdletBinding()]
param([switch]$WithModel, [switch]$WithVulkan, [switch]$Compress, [string]$Destination)
. (Join-Path $PSScriptRoot 'common.ps1')
$root = Get-PocketRoot
$base = Join-Path $root 'platforms\windows'
$manifest = Get-PocketManifest
$version = (Get-Content -LiteralPath (Join-Path $root 'package.json') -Raw | ConvertFrom-Json).version
if (-not $Destination) { $Destination = Join-Path $base ("artifacts\PocketAI-Windows-x64-$version") }
$Destination = [IO.Path]::GetFullPath($Destination)
if (Test-Path -LiteralPath $Destination) { throw "Destination already exists; no files were overwritten: $Destination" }
$entries = @($manifest.node, $manifest.llamaCpu)
if ($WithVulkan) { $entries += $manifest.llamaVulkan }
foreach ($entry in $entries) {
    $runtimePath = Join-Path $base ('runtime\' + $entry.directory)
    if (-not (Test-Path -LiteralPath (Join-Path $runtimePath $entry.executable))) { throw "Missing runtime: $runtimePath" }
    $marker = Join-Path $runtimePath '.pocketai-archive-sha256'
    if (-not (Test-Path -LiteralPath $marker) -or (Get-Content -LiteralPath $marker -Raw).Trim() -ne $entry.sha256) { throw "Runtime verification marker missing: $runtimePath" }
}
$vcPath = Join-Path $base ('runtime\' + $manifest.vcRedist.directory + '\' + $manifest.vcRedist.executable)
if (-not (Test-Path -LiteralPath $vcPath) -or (Get-PocketSha $vcPath) -ne $manifest.vcRedist.sha256) { throw 'The verified official Microsoft VC runtime installer must be downloaded before packaging.' }
$model = Join-Path $base ('models\' + $manifest.model.filename)
if ($WithModel -and (-not (Test-Path -LiteralPath $model))) { throw 'Download the pinned model before packaging with -WithModel.' }
if ($WithModel -and (Get-PocketSha $model) -ne $manifest.model.sha256) { throw 'Model SHA256 verification failed.' }
$ui = Join-Path $root 'packages\shared-ui\dist'
foreach ($file in @('index.html','pocketai.js')) { if (-not (Test-Path -LiteralPath (Join-Path $ui $file))) { throw 'Build the shared UI before packaging.' } }
[void][IO.Directory]::CreateDirectory((Join-Path $Destination 'platforms\windows\runtime'))
[void][IO.Directory]::CreateDirectory((Join-Path $Destination 'packages\shared-ui'))
[void][IO.Directory]::CreateDirectory((Join-Path $Destination 'scripts'))
foreach ($file in @('server.mjs','file-tools.mjs','runtime-manifest.json','README.md')) { Copy-Item -LiteralPath (Join-Path $base $file) -Destination (Join-Path $Destination 'platforms\windows') }
Copy-Item -LiteralPath $PSScriptRoot -Destination (Join-Path $Destination 'scripts') -Recurse
Copy-Item -LiteralPath $ui -Destination (Join-Path $Destination 'packages\shared-ui') -Recurse
Copy-Item -LiteralPath (Join-Path $base 'licenses') -Destination (Join-Path $Destination 'platforms\windows') -Recurse
foreach ($entry in $entries) { Copy-Item -LiteralPath (Join-Path $base ('runtime\' + $entry.directory)) -Destination (Join-Path $Destination 'platforms\windows\runtime') -Recurse }
Copy-Item -LiteralPath (Split-Path -Parent $vcPath) -Destination (Join-Path $Destination 'platforms\windows\runtime') -Recurse
if ($WithModel) {
    [void][IO.Directory]::CreateDirectory((Join-Path $Destination 'platforms\windows\models'))
    Copy-Item -LiteralPath $model -Destination (Join-Path $Destination 'platforms\windows\models')
}
foreach ($file in @('package.json','package-lock.json')) { if (Test-Path -LiteralPath (Join-Path $root $file)) { Copy-Item -LiteralPath (Join-Path $root $file) -Destination $Destination } }
$ascii = [Text.Encoding]::ASCII
[IO.File]::WriteAllText((Join-Path $Destination 'start.cmd'), "@echo off`r`ncall `"%~dp0scripts\windows\start.cmd`" %*`r`n", $ascii)
[IO.File]::WriteAllText((Join-Path $Destination 'stop.cmd'), "@echo off`r`ncall `"%~dp0scripts\windows\stop.cmd`" %*`r`n", $ascii)
[IO.File]::WriteAllText((Join-Path $Destination 'download.cmd'), "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0scripts\windows\bootstrap.ps1`" -SkipBuild`r`nif errorlevel 1 pause`r`n", $ascii)
$provenance = @{ version = $version; platform = 'windows-x64'; includesModel = [bool]$WithModel; includesVulkan = [bool]$WithVulkan; createdUtc = [DateTime]::UtcNow.ToString('o'); runtimeManifestSha256 = Get-PocketSha (Join-Path $base 'runtime-manifest.json'); uiSha256 = Get-PocketSha (Join-Path $ui 'pocketai.js'); bundledDependencies = 'Pi and shared UI dependencies are bundled in pocketai.js; Node/npm are from the pinned official ZIP. No global Node/npm required to launch.' }
[IO.File]::WriteAllText((Join-Path $Destination 'portable-manifest.json'), ($provenance | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
Write-Host "Portable folder ready: $Destination"
Write-Host 'No workspace, conversation, logs, accounts, or private signing material were included.'
if ($Compress) {
    $archive = "$Destination.zip"
    if (Test-Path -LiteralPath $archive) { throw "ZIP already exists: $archive" }
    Compress-Archive -LiteralPath $Destination -DestinationPath $archive -CompressionLevel Fastest
    Write-Host "ZIP ready: $archive"
}
