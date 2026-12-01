[CmdletBinding()]
param(
    [ValidateSet('cpu','vulkan')][string]$Backend = 'cpu',
    [ValidateRange(1024,65535)][int]$Port = 17840,
    [ValidateRange(1024,65535)][int]$ModelPort = 17841,
    [ValidateRange(1,32)][int]$Threads = 8,
    [ValidateRange(1024,32768)][int]$ContextSize = 4096,
    [string]$Workspace,
    [switch]$NoBrowser
)
. (Join-Path $PSScriptRoot 'common.ps1')
$root = Get-PocketRoot
$base = Join-Path $root 'platforms\windows'
$manifest = Get-PocketManifest
$data = Join-Path $base 'data'
$statePath = Join-Path $data 'processes.json'
$utf8 = New-Object Text.UTF8Encoding($false)
if ($Port -eq $ModelPort) { throw 'Host and model ports must differ.' }
if (Test-Path -LiteralPath $statePath) {
    $previous = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($record in $previous.processes) {
        if (Test-PocketOwnedProcess $record) { throw "PocketAI is already running (PID $($record.pid)). Run scripts\windows\stop.ps1 first." }
    }
}
$activePorts = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | ForEach-Object { $_.Port }
if ($activePorts -contains $Port -or $activePorts -contains $ModelPort) { throw "Port $Port or $ModelPort is occupied. No existing process has been stopped." }
$node = Join-Path $base ('runtime\' + $manifest.node.directory + '\node.exe')
$llamaEntry = $manifest.llamaCpu
if ($Backend -eq 'vulkan') { $llamaEntry = $manifest.llamaVulkan }
$llama = Join-Path $base ('runtime\' + $llamaEntry.directory + '\llama-server.exe')
$model = Join-Path $base ('models\' + $manifest.model.filename)
$ui = Join-Path $root 'packages\shared-ui\dist'
foreach ($required in @($node, $llama, $model, (Join-Path $ui 'index.html'), (Join-Path $ui 'pocketai.js'))) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Missing: $required. Run download_runtime.ps1, download_model.ps1, and npm run build (or use a prepared portable package)." }
}
$missingVc = @('MSVCP140.dll','VCRUNTIME140.dll','VCRUNTIME140_1.dll') | Where-Object {
    -not ((Test-Path -LiteralPath (Join-Path (Split-Path -Parent $llama) $_)) -or (Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('System')) $_)))
}
if ($missingVc) {
    $installer = Join-Path $base ('runtime\' + $manifest.vcRedist.directory + '\' + $manifest.vcRedist.executable)
    throw "Microsoft VC x64 runtime is missing ($($missingVc -join ', ')). Install the bundled official runtime once, then retry: & '$installer' /install /passive /norestart . PocketAI did not execute it or change the system."
}
if ((Get-PocketSha $model) -ne $manifest.model.sha256) { throw 'Model SHA256 does not match the pinned manifest.' }
if (-not $Workspace) { $Workspace = Join-Path $data 'workspace' }
[void][IO.Directory]::CreateDirectory($Workspace)
$Workspace = (Get-Item -LiteralPath $Workspace).FullName
[void][IO.Directory]::CreateDirectory((Join-Path $data 'logs'))
$config = @{ port = $Port; modelPort = $ModelPort; workspace = $Workspace; uiRoot = $ui; modelName = $manifest.model.name; backend = $Backend }
$configPath = Join-Path $data 'host-config.json'
[IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json), $utf8)
$owned = New-Object 'System.Collections.Generic.List[object]'
function Save-PocketState {
    $state = @{ schemaVersion = 1; hostPort = $Port; modelPort = $ModelPort; root = $root; processes = @($owned.ToArray()) }
    [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 6), $utf8)
}
try {
    $gpuLayers = '0'
    if ($Backend -eq 'vulkan') { $gpuLayers = '99'; Write-Host 'Vulkan was explicitly selected. Hardware/driver support and speed must be verified on this PC.' }
    $arguments = @('--model', $model, '--alias', 'pocketai-local', '--host', '127.0.0.1', '--port', "$ModelPort", '--ctx-size', "$ContextSize", '--threads', "$Threads", '--threads-batch', "$Threads", '--n-gpu-layers', $gpuLayers, '--parallel', '1', '--jinja', '--no-webui', '--reasoning-budget', '0')
    Write-Host "Starting local model at http://127.0.0.1:$ModelPort (backend=$Backend)."
    $record = Start-PocketProcess $llama $arguments (Split-Path -Parent $llama) (Join-Path $data 'logs\llama')
    $owned.Add($record); Save-PocketState
    $ready = $false
    for ($attempt = 0; $attempt -lt 120; $attempt++) {
        if (-not (Test-PocketOwnedProcess $record)) { throw 'llama-server exited while loading. Inspect data\logs\llama.stderr.log.' }
        try {
            $health = Get-PocketLocalJson "http://127.0.0.1:$ModelPort/health"
            if ($health.statusCode -eq 200) { $ready = $true; break }
        } catch { }
        if ($attempt % 10 -eq 0) { Write-Host 'Waiting for the local model to load...' }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { throw 'Local model loading timed out. Inspect data\logs\llama.stderr.log.' }
    $record = Start-PocketProcess $node @((Join-Path $base 'server.mjs'), '--config', $configPath) $root (Join-Path $data 'logs\host')
    $owned.Add($record); Save-PocketState
    $hostReady = $false
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        try { $status = Get-PocketLocalJson "http://127.0.0.1:$Port/api/status"; if ($status.data.ready) { $hostReady = $true; break } } catch { }
        Start-Sleep -Milliseconds 500
    }
    if (-not $hostReady) { throw 'PocketAI host did not become ready. Inspect data\logs\host.stderr.log.' }
    Write-Host "PocketAI ready: http://127.0.0.1:$Port/"
    Write-Host "Workspace: $Workspace"
    Write-Host 'Stop with scripts\windows\stop.ps1. File tools only access the selected workspace.'
    if (-not $NoBrowser) { Start-Process "http://127.0.0.1:$Port/" -WindowStyle Hidden }
} catch {
    foreach ($record in $owned.ToArray()) { if (Test-PocketOwnedProcess $record) { Stop-Process -Id $record.pid -Force } }
    Save-PocketState
    throw
}
