param(
    [string]$AndroidSdkLinux = '/opt/pocket-ai-tools/android-sdk',
    [string]$JavaHomeLinux = '/usr/lib/jvm/java-17-openjdk-amd64',
    [switch]$SkipSharedBuild
)
$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
Push-Location $repo
try {
    if (!$SkipSharedBuild) {
        & npm.cmd ci
        if ($LASTEXITCODE -ne 0) { throw 'npm ci failed' }
        & npm.cmd run build
        if ($LASTEXITCODE -ne 0) { throw 'Shared Pi bundle build failed' }
    }
    $app = Join-Path $repo 'platforms/android'
    $linuxApp = (& wsl.exe --exec wslpath -a $app).Trim()
    if ($LASTEXITCODE -ne 0 -or !$linuxApp.StartsWith('/')) { throw 'Install/configure WSL before building Android on Windows' }
    & wsl.exe --exec env "ANDROID_SDK_ROOT=$AndroidSdkLinux" "JAVA_HOME=$JavaHomeLinux" bash "$linuxApp/build.sh"
    if ($LASTEXITCODE -ne 0) { throw 'Android build failed' }
    $output = Join-Path $repo 'artifacts/android'
    New-Item -ItemType Directory -Path $output -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $app 'build/pocket-ai-debug.apk') -Destination (Join-Path $output 'pocketai-android-0.2.0.apk') -Force
    Get-FileHash -LiteralPath (Join-Path $output 'pocketai-android-0.2.0.apk') -Algorithm SHA256
} finally { Pop-Location }
