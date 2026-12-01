param(
    [Parameter(Mandatory)][string]$Adb,
    [Parameter(Mandatory)][string]$Serial,
    [Parameter(Mandatory)][string]$ManifestPath,
    [string]$ModelDirectory = '',
    [switch]$SkipFixtures
)
$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$registryFile = (Resolve-Path -LiteralPath $ManifestPath).Path
$registry = Get-Content -LiteralPath $registryFile -Raw | ConvertFrom-Json
if ($registry.modelId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$') { throw 'Invalid model ID' }
if (!$ModelDirectory) { $ModelDirectory = Join-Path $repo ('models/' + $registry.modelId) }
function Device([string[]]$Arguments) {
    & $Adb -s $Serial @Arguments
    if ($LASTEXITCODE -ne 0) { throw 'ADB command failed' }
}
foreach ($file in $registry.files) {
    if ($file.name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$') { throw 'Invalid filename' }
    $local = Join-Path $ModelDirectory $file.name
    if (!(Test-Path -LiteralPath $local) -or (Get-Item -LiteralPath $local).Length -ne $file.size -or
        (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash -ine $file.sha256) {
        throw "Missing or corrupt model file: $($file.name)"
    }
}
$base = '/sdcard/Android/data/cn.pocketai.offline/files'
$remote = "$base/models/$($registry.modelId)"
Device @('shell','mkdir','-p',$remote)
foreach ($file in $registry.files) {
    Device @('push',(Join-Path $ModelDirectory $file.name),"$remote/$($file.name)")
    $hashLine = (Device @('shell','sha256sum',"$remote/$($file.name)")) -join ''
    if (!$hashLine.StartsWith([string]$file.sha256, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Phone model SHA256 mismatch: $($file.name)"
    }
}
Device @('push',$registryFile,"$remote/.manifest.json")
Device @('push',$registryFile,"$remote/.installed.json")
if (!$SkipFixtures) {
    foreach ($fixture in @('red.png','red-video.mp4')) {
        $localFixture = Join-Path $repo ('tests/fixtures/' + $fixture)
        if (Test-Path -LiteralPath $localFixture) { Device @('push',$localFixture,"$base/$fixture") }
    }
}
Write-Output "Verified and installed $($registry.modelId). Open PocketAI and refresh its model list."
