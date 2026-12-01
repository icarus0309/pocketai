Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-PocketRoot { return [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..')) }
function Get-PocketManifest {
    $file = Join-Path (Get-PocketRoot) 'platforms\windows\runtime-manifest.json'
    return (Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Assert-PocketDescendant([string]$Path, [string]$Parent) {
    $full = [IO.Path]::GetFullPath($Path)
    $base = [IO.Path]::GetFullPath($Parent).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the expected directory: $full"
    }
    return $full
}
function Get-PocketSha([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Receive-PocketFile([string]$Url, [string]$Sha256, [string]$Destination, [switch]$Direct) {
    if (Test-Path -LiteralPath $Destination) {
        if ((Get-PocketSha $Destination) -ne $Sha256) { throw "Existing file has a different SHA256; refusing to replace: $Destination" }
        Write-Host "Verified: $Destination"
        return
    }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Destination))
    $partial = "$Destination.partial"
    Write-Host "Downloading pinned HTTPS artifact: $Url"
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        $proxyArguments = @()
        # curl.exe does not automatically use Windows Internet Settings. Reuse
        # the user's configured route, without logging its URL or credentials.
        if ($Direct) { $proxyArguments = @('--noproxy', '*') }
        elseif (-not $env:HTTPS_PROXY -and -not $env:ALL_PROXY) {
            try {
                $destinationUri = [Uri]$Url
                $systemProxy = [Net.WebRequest]::GetSystemWebProxy().GetProxy($destinationUri)
                if ($systemProxy -and $systemProxy -ne $destinationUri) { $proxyArguments = @('--proxy', $systemProxy.AbsoluteUri) }
            } catch { }
        }
        & $curl.Source --silent --show-error --fail --location --retry 3 --connect-timeout 30 --speed-limit 1024 --speed-time 90 --continue-at - @proxyArguments --output $partial $Url
        if ($LASTEXITCODE -ne 0) { throw "Download failed ($LASTEXITCODE). Partial file retained for retry." }
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $partial
    }
    $actual = Get-PocketSha $partial
    if ($actual -ne $Sha256) { throw "SHA256 mismatch: expected $Sha256, got $actual. File not installed: $partial" }
    [IO.File]::Move($partial, $Destination)
    Write-Host "SHA256 verified: $Destination"
}
function Install-PocketArchive($Entry, [string]$RuntimeRoot, [switch]$NodeArchive) {
    [void][IO.Directory]::CreateDirectory($RuntimeRoot)
    $cache = Join-Path $RuntimeRoot 'cache'
    $archive = Join-Path $cache $Entry.archive
    $destination = Assert-PocketDescendant (Join-Path $RuntimeRoot $Entry.directory) $RuntimeRoot
    $marker = Join-Path $destination '.pocketai-archive-sha256'
    $executable = Join-Path $destination $Entry.executable
    if (Test-Path -LiteralPath $destination) {
        if ((Test-Path -LiteralPath $marker) -and (Test-Path -LiteralPath $executable) -and ((Get-Content -LiteralPath $marker -Raw).Trim() -eq $Entry.sha256)) {
            Write-Host "Runtime already installed: $destination"
            return
        }
        throw "Runtime directory exists without the matching verification marker; refusing to overwrite: $destination"
    }
    Receive-PocketFile $Entry.url $Entry.sha256 $archive
    $staging = Assert-PocketDescendant (Join-Path $RuntimeRoot ('extract-' + [Guid]::NewGuid().ToString('N'))) $RuntimeRoot
    [void][IO.Directory]::CreateDirectory($staging)
    Expand-Archive -LiteralPath $archive -DestinationPath $staging
    $extracted = $staging
    if ($NodeArchive) { $extracted = Join-Path $staging $Entry.directory }
    if (-not (Test-Path -LiteralPath (Join-Path $extracted $Entry.executable))) {
        throw "Expected executable missing from verified archive. Inspect: $staging"
    }
    [IO.Directory]::Move($extracted, $destination)
    if ($NodeArchive) { [IO.Directory]::Delete($staging, $false) }
    [IO.File]::WriteAllText($marker, $Entry.sha256 + "`n", [Text.Encoding]::ASCII)
    Write-Host "Installed: $destination"
}
function ConvertTo-PocketArgument([string]$Value) {
    # Windows CommandLineToArgvW quoting; do not invoke a shell with data arguments.
    if ($Value -notmatch '[\s"]' -and $Value.Length -gt 0) { return $Value }
    $quoted = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $quoted = [regex]::Replace($quoted, '(\\+)$', '$1$1')
    return '"' + $quoted + '"'
}
function Start-PocketProcess([string]$Executable, [string[]]$ProcessArguments, [string]$WorkingDirectory, [string]$LogPrefix) {
    $line = (($ProcessArguments | ForEach-Object { ConvertTo-PocketArgument $_ }) -join ' ')
    $process = Start-Process -FilePath $Executable -ArgumentList $line -WorkingDirectory $WorkingDirectory -WindowStyle Hidden -PassThru -RedirectStandardOutput "$LogPrefix.stdout.log" -RedirectStandardError "$LogPrefix.stderr.log"
    Start-Sleep -Milliseconds 250
    $process.Refresh()
    if ($process.HasExited) { throw "Process exited with $($process.ExitCode); inspect $LogPrefix.stderr.log" }
    return [PSCustomObject]@{ pid = $process.Id; startTimeUtc = $process.StartTime.ToUniversalTime().ToString('o'); executable = [IO.Path]::GetFullPath($Executable) }
}
function Test-PocketOwnedProcess($Record) {
    $process = Get-Process -Id $Record.pid -ErrorAction SilentlyContinue
    if (-not $process) { return $false }
    try {
        # PowerShell 7.5+ ConvertFrom-Json parses ISO timestamps as DateTime;
        # Windows PowerShell 5 keeps strings. Compare full-precision UTC ticks.
        if ($Record.startTimeUtc -is [DateTime]) { $expectedTicks = $Record.startTimeUtc.ToUniversalTime().Ticks }
        elseif ($Record.startTimeUtc -is [DateTimeOffset]) { $expectedTicks = $Record.startTimeUtc.UtcDateTime.Ticks }
        else { $expectedTicks = [DateTime]::Parse($Record.startTimeUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime().Ticks }
        return ($process.Path -eq $Record.executable -and $process.StartTime.ToUniversalTime().Ticks -eq $expectedTicks)
    } catch { return $false }
}
function Get-PocketLocalJson([string]$Url) {
    $uri = [Uri]$Url
    if ($uri.Scheme -ne 'http' -or $uri.Host -ne '127.0.0.1') { throw 'Health checks must target local HTTP only.' }
    $request = [Net.HttpWebRequest]::Create($uri)
    $request.Proxy = $null
    $request.Timeout = 2000
    $request.ReadWriteTimeout = 2000
    $response = $null
    $reader = $null
    try {
        $response = $request.GetResponse()
        $reader = New-Object IO.StreamReader($response.GetResponseStream())
        return [PSCustomObject]@{ statusCode = [int]$response.StatusCode; data = ($reader.ReadToEnd() | ConvertFrom-Json) }
    } finally { if ($reader) { $reader.Dispose() }; if ($response) { $response.Dispose() } }
}
