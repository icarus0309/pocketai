#requires -Version 7.0
<#
.SYNOPSIS
Downloads a pinned, SHA-256 verified MNN bundle from model-registry.
.EXAMPLE
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-2b-mnn.json -Source ms
.EXAMPLE
pwsh -File scripts/models/download-mnn.ps1 -ManifestPath model-registry/qwen3.5-0.8b-mnn.json -Source auto -HuggingFaceProxy http://127.0.0.1:7888
.NOTES
Source auto tries Hugging Face, then ModelScope. Each source has separate resumable
partial files. A source change never appends bytes to the other source's partial.
Only a completely downloaded file with the registry SHA-256 is installed.
Models are stored under the repository root models/ directory by default.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$ManifestPath,
    [string]$DestinationRoot = '',
    [ValidateSet('auto','hf','ms')][string]$Source = 'auto',
    [string]$HuggingFaceProxy = '',
    [string]$ModelScopeProxy = ''
)
$ErrorActionPreference = 'Stop'
Get-Command curl.exe -ErrorAction Stop | Out-Null
$manifestFile = (Resolve-Path -LiteralPath $ManifestPath).Path
$manifestText = [IO.File]::ReadAllText($manifestFile)
$manifest = $manifestText | ConvertFrom-Json
if ($manifest.format -ne 'mnn' -or $manifest.modelId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$') {
    throw 'Invalid MNN registry model ID or format.'
}
if (@($manifest.files).Count -lt 5 -or @($manifest.files).Count -gt 100) { throw 'Invalid model file count.' }
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$sum = 0L
foreach ($file in $manifest.files) {
    if ($file.name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$' -or -not $seen.Add($file.name)) { throw 'Unsafe or duplicate file name.' }
    if ($file.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or [long]$file.size -le 0) { throw "Missing size or SHA-256: $($file.name)" }
    $sum += [long]$file.size
    foreach ($provider in @('hf','ms')) {
        $url = $file.urls.$provider
        if (-not $url) { continue }
        $uri = [Uri]$url
        $hosts = if ($provider -eq 'hf') { @('huggingface.co') } else { @('modelscope.cn','www.modelscope.cn') }
        if (-not $uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.Host -notin $hosts -or $uri.UserInfo) { throw "Unexpected source URL: $($file.name)" }
    }
}
foreach ($required in @('config.json','llm_config.json','llm.mnn','llm.mnn.weight','tokenizer.txt')) {
    if (-not $seen.Contains($required)) { throw "Missing required model file: $required" }
}
if ($manifest.vision -and (-not $seen.Contains('visual.mnn') -or -not $seen.Contains('visual.mnn.weight'))) { throw 'Missing vision model files.' }
if ($sum -ne [long]$manifest.totalBytes) { throw 'Registry total byte count mismatch.' }
if (-not $DestinationRoot) { $DestinationRoot = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'models' }
$destinationBase = [IO.Path]::GetFullPath($DestinationRoot)
$modelRoot = [IO.Path]::GetFullPath((Join-Path $destinationBase $manifest.modelId))
if (-not $modelRoot.StartsWith($destinationBase.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Model directory escapes destination root.' }
New-Item -ItemType Directory -Force -Path $modelRoot | Out-Null
$partials = Join-Path $modelRoot '.downloads'
New-Item -ItemType Directory -Force -Path $partials | Out-Null

function Test-ModelFile([string]$Path, $Entry) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    if ((Get-Item -LiteralPath $Path).Length -ne [long]$Entry.size) { return $false }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ieq $Entry.sha256
}
function Save-JsonAtomic([string]$Path,[string]$Text) {
    $temp = $Path + '.tmp'
    [IO.File]::WriteAllText($temp,$Text,[Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $temp -Destination $Path -Force
}
function Preserve-BadPartial([string]$Path) {
    $suffix = '.bad.' + [Guid]::NewGuid().ToString('N')
    Move-Item -LiteralPath $Path -Destination ($Path+$suffix)
}

$providers = if ($Source -eq 'auto') { @('hf','ms') } else { @($Source) }
foreach ($file in $manifest.files) {
    $target = Join-Path $modelRoot $file.name
    if (Test-ModelFile $target $file) { Write-Host "Verified existing $($file.name)"; continue }
    $completed = $false
    $errors = [Collections.Generic.List[string]]::new()
    foreach ($provider in $providers) {
        $url = $file.urls.$provider
        if (-not $url) { $errors.Add("${provider}: no pinned mirror URL"); continue }
        $identity = "$url`n$($file.size)`n$($file.sha256.ToLowerInvariant())"
        $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($identity))).ToLowerInvariant()
        $partial = Join-Path $partials ("$($file.name).$provider.$key.part")
        if (Test-Path -LiteralPath $partial) {
            if ((Get-Item -LiteralPath $partial).Length -gt [long]$file.size) { Preserve-BadPartial $partial }
        }
        if (-not (Test-ModelFile $partial $file)) {
            if ((Test-Path -LiteralPath $partial) -and (Get-Item -LiteralPath $partial).Length -eq [long]$file.size) { Preserve-BadPartial $partial }
            $resumeBytes = if (Test-Path -LiteralPath $partial) { (Get-Item -LiteralPath $partial).Length } else { 0 }
            Write-Host "Downloading $($file.name) via $provider; resume $resumeBytes/$($file.size) bytes"
            $arguments = @('--fail','--location','--silent','--show-error','--proto','=https','--proto-redir','=https',
                '--max-redirs','10','--connect-timeout','10','--retry','2','--retry-all-errors','--retry-delay','2',
                '--speed-time','60','--speed-limit','1024','--continue-at','-','--output',$partial)
            $proxy = if ($provider -eq 'hf') { $HuggingFaceProxy } else { $ModelScopeProxy }
            if ($proxy) { $arguments += @('--proxy',$proxy) } else { $arguments += @('--noproxy','*') }
            $arguments += $url
            & curl.exe @arguments
            $exitCode = $LASTEXITCODE
            if ($exitCode -ne 0) {
                $errors.Add("${provider}: curl exit $exitCode; partial retained for resume")
                continue
            }
        }
        if (-not (Test-Path -LiteralPath $partial) -or (Get-Item -LiteralPath $partial).Length -ne [long]$file.size) {
            $errors.Add("${provider}: interrupted download; partial retained for resume")
            continue
        }
        if (-not (Test-ModelFile $partial $file)) {
            Preserve-BadPartial $partial
            $errors.Add("${provider}: SHA-256 mismatch; invalid complete file quarantined")
            continue
        }
        Move-Item -LiteralPath $partial -Destination $target -Force
        $completed = $true
        Write-Host "Installed verified $($file.name)"
        break
    }
    if (-not $completed) { throw "Could not download $($file.name): $($errors -join '; ')" }
}
# Re-check the whole bundle before writing the completion markers consumed by Android.
foreach ($file in $manifest.files) {
    if (-not (Test-ModelFile (Join-Path $modelRoot $file.name) $file)) { throw "Final verification failed: $($file.name)" }
}
Save-JsonAtomic (Join-Path $modelRoot '.manifest.json') $manifestText
Save-JsonAtomic (Join-Path $modelRoot '.installed.json') $manifestText
Write-Host "READY: $modelRoot ($sum bytes; all files checked against registry SHA-256)"
