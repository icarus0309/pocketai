param(
    [string]$StageRoot = (Join-Path $env:LOCALAPPDATA 'Temp\pocketai-harmony-stage'),
    [string]$SdkRoot = 'D:\pocketai-harmony-sdk',
    [string]$ToolsRoot = $(if ($env:POCKETAI_HARMONY_TOOLS) { $env:POCKETAI_HARMONY_TOOLS } else { Join-Path $env:LOCALAPPDATA 'PocketAI\tools\harmony' })
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$toolsRoot = (Resolve-Path -LiteralPath $ToolsRoot).Path
$sourceRoot = Join-Path $PSScriptRoot 'app'
$buildRoot = Join-Path $StageRoot 'build-app-sdk-ascii'

$sharedBundle = Join-Path $projectRoot 'packages\shared-ui\dist'
$harmonyRawFiles = Join-Path $sourceRoot 'entry\src\main\resources\rawfile\pi'
New-Item -ItemType Directory -Path $harmonyRawFiles -Force | Out-Null
foreach ($bundleFile in @('index.html', 'pocketai.js', 'pocketai.css', 'THIRD-PARTY-NOTICES.txt')) {
    $bundlePath = Join-Path $sharedBundle $bundleFile
    if (!(Test-Path -LiteralPath $bundlePath)) { throw 'Build the shared Pi UI first with npm ci and npm run build.' }
    Copy-Item -LiteralPath $bundlePath -Destination (Join-Path $harmonyRawFiles $bundleFile) -Force
}

function Ensure-BuildJunction([string]$linkPath, [string]$targetPath) {
    if (Test-Path -LiteralPath $linkPath) {
        $existing = Get-Item -LiteralPath $linkPath
        if ($existing.LinkType -ne 'Junction' -or $existing.Target -ne $targetPath) {
            throw "Existing path is not the expected build junction: $linkPath"
        }
        return
    }
    New-Item -ItemType Junction -Path $linkPath -Target $targetPath | Out-Null
}

# Hvigor rejects a project whose resolved path contains Chinese characters.
# Keep the source in the workspace and compile an ordinary ASCII-path copy.
New-Item -ItemType Directory -Path $StageRoot, $buildRoot -Force | Out-Null
$sourceManifest = @()
Get-ChildItem -LiteralPath $sourceRoot -Recurse -File |
    Where-Object { $_.FullName -notmatch '\\(node_modules|\.hvigor|build|oh_modules)\\' } |
    ForEach-Object {
        $relative = $_.FullName.Substring($sourceRoot.Length + 1)
        $destination = Join-Path $buildRoot $relative
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        Copy-Item -LiteralPath $_.FullName -Destination $destination -Force
        $sourceManifest += @{ path = $relative; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    }

$javaRuntime = Get-ChildItem -LiteralPath (Join-Path $toolsRoot 'jre21') -Directory |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe') } |
    Select-Object -First 1
if (!$javaRuntime) { throw 'The verified Windows Java runtime has not been prepared.' }

Ensure-BuildJunction (Join-Path $StageRoot 'jre21') $javaRuntime.FullName
Ensure-BuildJunction (Join-Path $StageRoot 'tools') $toolsRoot
Ensure-BuildJunction (Join-Path $buildRoot 'node_modules') (Join-Path $toolsRoot 'hvigor\node_modules')

$env:JAVA_HOME = Join-Path $StageRoot 'jre21'
$env:PATH = (Join-Path $env:JAVA_HOME 'bin') + ';' + $env:PATH
$env:NODE_PATH = Join-Path $StageRoot 'tools\hvigor\node_modules'
if (!(Test-Path -LiteralPath (Join-Path $SdkRoot '20\native\build-tools\cmake\bin\cmake.exe'))) {
    throw 'Prepare the physical ASCII-path OHOS SDK first, or pass -SdkRoot.'
}
Ensure-BuildJunction (Join-Path $StageRoot 'sdk') (Resolve-Path -LiteralPath $SdkRoot).Path
$env:OHOS_BASE_SDK_HOME = $SdkRoot
$hvigor = Join-Path $env:NODE_PATH '@ohos\hvigor\bin\hvigor.js'

$sourceManifest | ConvertTo-Json -Depth 3 |
    Set-Content -LiteralPath (Join-Path $StageRoot 'source-manifest.json') -Encoding utf8

Push-Location $buildRoot
try {
    & node $hvigor assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "Hvigor failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}

$unsignedHap = Get-ChildItem -LiteralPath (Join-Path $buildRoot 'entry\build\default\outputs\default') -Filter '*unsigned.hap' |
    Select-Object -First 1
if (!$unsignedHap) { throw 'No unsigned HAP was produced.' }
$artifactDir = Join-Path $projectRoot 'artifacts\harmony'
New-Item -ItemType Directory -Path $artifactDir -Force | Out-Null
$appVersion = (Get-Content -LiteralPath (Join-Path $sourceRoot 'AppScope\app.json5') -Raw | ConvertFrom-Json).app.versionName
if ($appVersion -notmatch '^\d+\.\d+\.\d+$') { throw 'Unexpected application version in AppScope/app.json5.' }
$artifactPath = Join-Path $artifactDir "pocketai-harmony-pi-$appVersion-unsigned.hap"
Copy-Item -LiteralPath $unsignedHap.FullName -Destination $artifactPath -Force
Get-FileHash -LiteralPath $artifactPath -Algorithm SHA256
