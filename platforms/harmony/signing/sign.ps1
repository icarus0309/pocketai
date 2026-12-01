#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$StageRoot = (Join-Path $env:LOCALAPPDATA 'Temp\pocketai-harmony-stage'),
    [Parameter(Mandatory)][string]$UnsignedHap,
    [Parameter(Mandatory)][string]$CertificateFile,
    [Parameter(Mandatory)][string]$ProfileFile,
    [string]$OutputFile = '',
    [ValidateRange(9, 99)][int]$CompatibleVersion = 20
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Import functions without creating keys or touching signing state.
. (Join-Path $PSScriptRoot 'prepare.ps1') -StageRoot $StageRoot -UnsignedHap $UnsignedHap -LibraryOnly

$paths = Get-PocketSigningPaths $StageRoot
$hap = Assert-PocketHap $UnsignedHap
$certificate = Get-PocketFile $CertificateFile 'Official Huawei application debug certificate'
$debugProfile = Get-PocketFile $ProfileFile 'Official Huawei signed debug profile'
if ([IO.Path]::GetExtension($certificate) -ine '.cer' -or [IO.Path]::GetExtension($debugProfile) -ine '.p7b') {
    throw 'Provide the actual .cer and signed .p7b downloaded for this application/device.'
}
[void](Get-PocketFile $paths.Key 'Existing prepare.ps1 p12')
[void](Get-PocketFile $paths.Password 'Existing DPAPI password')
[void](Get-PocketFile $paths.Metadata 'Existing signing identity metadata')
$metadata = [IO.File]::ReadAllText($paths.Metadata) | ConvertFrom-Json
if ($metadata.keyAlias -ne $paths.Alias -or $metadata.subject -ne $paths.Subject) {
    throw 'Signing identity differs from prepare.ps1; no replacement key is generated.'
}
if ((Get-FileHash -LiteralPath $paths.Key -Algorithm SHA256).Hash.ToLowerInvariant() -ne $metadata.keystoreSha256) {
    throw 'The existing p12 differs from its recorded checksum; it was not changed or replaced.'
}
if (-not $OutputFile) { $OutputFile = Join-Path $paths.Stage 'artifacts\pocketai-harmony-probe-signed.hap' }
$output = [IO.Path]::GetFullPath($OutputFile)
if ($output -match '[^\x20-\x7E]' -or [IO.Path]::GetExtension($output) -ine '.hap') {
    throw 'OutputFile must be an ASCII .hap path.'
}
if (Test-Path -LiteralPath $output) { throw 'OutputFile already exists and will not be overwritten; choose a new path.' }
if ($output.Equals($hap, [StringComparison]::OrdinalIgnoreCase)) { throw 'Signed output must differ from the unsigned input.' }

Initialize-PocketPrivateDirectory $paths.Private
# Copies use content hashes and ASCII names so Chinese download paths are safe.
$stagedHap = Copy-PocketSigningInput $hap $paths.Private 'unsigned' '.hap'
$stagedCert = Copy-PocketSigningInput $certificate $paths.Private 'official-app-cert' '.cer'
$stagedProfile = Copy-PocketSigningInput $debugProfile $paths.Private 'official-debug-profile' '.p7b'
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $output))
$secure = $null
$plain = $null
$storeCert = $null
$certificates = $null
try {
    $secure = Get-PocketPassword $paths.Password
    $plain = Get-PocketPlainPassword $secure
    # Ephemeral loading avoids installing or persisting a second copy of the key.
    $storeCert = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $paths.Key, $plain, [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    if (-not $storeCert.HasPrivateKey) { throw 'The existing p12 does not contain its private key.' }
    $certificates = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    $certText = [IO.File]::ReadAllText($stagedCert)
    if ($certText.Contains('-----BEGIN CERTIFICATE-----')) { $certificates.ImportFromPemFile($stagedCert) }
    else { $certificates.Import($stagedCert) }
    $matchingCertificate = $false
    foreach ($cert in $certificates) {
        if ($cert.GetKeyAlgorithm() -eq $storeCert.GetKeyAlgorithm() -and
            $cert.GetPublicKeyString() -eq $storeCert.GetPublicKeyString()) { $matchingCertificate = $true }
    }
    if (-not $matchingCertificate) { throw 'The supplied official certificate does not match the existing p12 key/CSR.' }

    $verification = Join-Path $paths.Private ('verification-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($verification)
    Invoke-PocketSigner $paths @(
        'verify-profile', '-inFile', $stagedProfile, '-outFile', (Join-Path $verification 'profile-verification.json')
    ) 'verify-profile'
    Invoke-PocketSigner $paths @(
        'sign-app', '-mode', 'localSign', '-keystoreFile', $paths.Key, '-keystorePwd', $plain,
        '-keyAlias', $paths.Alias, '-keyPwd', $plain, '-signAlg', 'SHA256withECDSA',
        '-profileFile', $stagedProfile, '-profileSigned', '1', '-appCertFile', $stagedCert,
        '-inFile', $stagedHap, '-outFile', $output, '-compatibleVersion', [string]$CompatibleVersion,
        '-signCode', '1'
    ) 'sign-app'
    [void](Get-PocketFile $output 'Signed HAP')
    Invoke-PocketSigner $paths @(
        'verify-app', '-inFile', $output, '-outCertChain', (Join-Path $verification 'app-cert-chain.cer'),
        '-outProfile', (Join-Path $verification 'embedded-profile.p7b')
    ) 'verify-app'
    [pscustomobject]@{
        SignedHap = $output
        Sha256 = (Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash.ToLowerInvariant()
        CertificateSha256 = (Get-FileHash -LiteralPath $certificate -Algorithm SHA256).Hash.ToLowerInvariant()
        ProfileSha256 = (Get-FileHash -LiteralPath $debugProfile -Algorithm SHA256).Hash.ToLowerInvariant()
        ToolVerification = 'verify-profile and verify-app exited successfully; device installation remains untested'
    }
} finally {
    $plain = $null
    if ($storeCert) { $storeCert.Dispose() }
    if ($certificates) { foreach ($cert in $certificates) { $cert.Dispose() } }
    if ($secure) { $secure.Dispose() }
}
