[CmdletBinding()]
param([ValidateSet('cpu','vulkan','both')][string]$Backend = 'cpu')
. (Join-Path $PSScriptRoot 'common.ps1')
if (-not [Environment]::Is64BitOperatingSystem) { throw 'Windows x64 is required.' }
$manifest = Get-PocketManifest
$runtime = Join-Path (Get-PocketRoot) 'platforms\windows\runtime'
Install-PocketArchive $manifest.node $runtime -NodeArchive
if ($Backend -in @('cpu','both')) { Install-PocketArchive $manifest.llamaCpu $runtime }
if ($Backend -in @('vulkan','both')) { Install-PocketArchive $manifest.llamaVulkan $runtime }
$vc = $manifest.vcRedist
$vcDestination = Join-Path $runtime ($vc.directory + '\' + $vc.executable)
Receive-PocketFile $vc.url $vc.sha256 $vcDestination
$signature = Get-AuthenticodeSignature -LiteralPath $vcDestination
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') { throw 'Microsoft VC runtime installer signature validation failed.' }
Write-Host 'Microsoft VC runtime installer SHA256 and Authenticode signature verified; installer was NOT executed.'
Write-Host 'Pinned runtimes installed. No service has been started.'
