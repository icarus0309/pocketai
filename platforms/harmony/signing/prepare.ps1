#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$StageRoot = (Join-Path $env:LOCALAPPDATA 'Temp\pocketai-harmony-stage'),
    [string]$UnsignedHap = '',
    [switch]$LibraryOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# sign.ps1 dot-sources this file with LibraryOnly to reuse these helpers.
# LibraryOnly does not inspect state, create directories, or generate keys.
function Get-PocketFile {
    param([string]$Path, [string]$Description)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Description is required and must be an existing file."
    }
    $item = Get-Item -LiteralPath $Path
    if ($item.Length -eq 0) { throw "$Description is empty." }
    return $item.FullName
}

function Get-PocketSigningPaths {
    param([string]$Root)
    if (-not $IsWindows) { throw 'These scripts require Windows DPAPI and PowerShell 7.' }
    $stage = (Resolve-Path -LiteralPath $Root -ErrorAction Stop).ProviderPath.TrimEnd('\', '/')
    if ($stage -match '[^\x20-\x7E]') { throw 'StageRoot must use an ASCII path for the Java signing tool.' }
    $sourceRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')).TrimEnd('\', '/')
    if ($stage.Equals($sourceRoot, [StringComparison]::OrdinalIgnoreCase) -or
        $stage.StartsWith($sourceRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'StageRoot must be outside the source project; signing secrets must not enter source or source archives.'
    }
    $java = Get-PocketFile (Join-Path $stage 'jre21\bin\java.exe') 'Stage JRE 21 java.exe'
    $jarPath = Join-Path $stage 'sdk\20\toolchains\lib\hap-sign-tool.jar'
    if (!(Test-Path -LiteralPath $jarPath -PathType Leaf)) {
        $jarPath = Join-Path $stage 'tools\sdk-public\20\toolchains\lib\hap-sign-tool.jar'
    }
    $jar = Get-PocketFile $jarPath 'Official hap-sign-tool.jar'
    return [pscustomobject]@{
        Stage = $stage; Java = $java; Jar = $jar
        Private = Join-Path $stage 'private'
        Key = Join-Path $stage 'private\PocketAiDebug.p12'
        Password = Join-Path $stage 'private\PocketAiDebug.password.dpapi'
        Metadata = Join-Path $stage 'private\PocketAiDebug.metadata.json'
        Csr = Join-Path $stage 'public\signing\PocketAiDebug.csr'
        Alias = 'PocketAiDebug'
        Subject = 'CN=PocketAiDebug,OU=Personal,O=Personal,L=Xian,ST=Shaanxi,C=CN'
    }
}

function Assert-PocketHap {
    param([string]$Path)
    $hap = Get-PocketFile $Path 'Verified unsigned HAP'
    if ([IO.Path]::GetExtension($hap) -ine '.hap') { throw 'UnsignedHap must be a .hap file.' }
    $archive = $null
    try {
        $archive = [IO.Compression.ZipFile]::OpenRead($hap)
        if (-not $archive.GetEntry('module.json') -or -not $archive.GetEntry('ets/modules.abc')) {
            throw 'Expected a built Stage HAP containing module.json and ets/modules.abc.'
        }
    } finally {
        if ($archive) { $archive.Dispose() }
    }
    # ZIP contents alone do not prove absence of a HAP signing block. The caller
    # must supply the unsigned artifact already confirmed by the build task.
    return $hap
}

function Initialize-PocketPrivateDirectory {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'The private path must be a physical directory, not a file or link.'
        }
    } else {
        [void][IO.Directory]::CreateDirectory($Path)
    }
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
    $sections = [Security.AccessControl.AccessControlSections]::Access -bor
        [Security.AccessControl.AccessControlSections]::Owner
    $directory = [IO.DirectoryInfo]::new([IO.Path]::GetFullPath($Path))
    # Read only the DACL and owner. Reading/persisting the SACL requires a
    # security privilege that is unnecessary for this private directory.
    $acl = [IO.FileSystemAclExtensions]::GetAccessControl($directory, $sections)
    $isExpectedAcl = {
        param([Security.AccessControl.DirectorySecurity]$Candidate)
        if (-not $Candidate.AreAccessRulesProtected -or
            $Candidate.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid.Value) {
            return $false
        }
        $rules = @($Candidate.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
        if ($rules.Count -ne 2) { return $false }
        foreach ($principal in @($sid, $systemSid)) {
            $matching = @($rules | Where-Object {
                $_.IdentityReference.Value -eq $principal.Value -and
                $_.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
                $_.FileSystemRights -eq [Security.AccessControl.FileSystemRights]::FullControl -and
                $_.InheritanceFlags -eq $inherit -and
                $_.PropagationFlags -eq [Security.AccessControl.PropagationFlags]::None -and
                -not $_.IsInherited
            })
            if ($matching.Count -ne 1) { return $false }
        }
        return $true
    }
    # Reusing existing signing materials must not rewrite an already strict ACL.
    if (& $isExpectedAcl $acl) { return }
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))) {
        $acl.RemoveAccessRuleSpecific($rule)
    }
    foreach ($identity in @($sid, $systemSid)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $identity, [Security.AccessControl.FileSystemRights]::FullControl,
            $inherit, [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule)
    }
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid.Value) {
        $acl.SetOwner($sid)
    }
    # This .NET overload persists the modified Access/Owner sections, leaving
    # audit information untouched; do not replace this with Set-Acl.
    [IO.FileSystemAclExtensions]::SetAccessControl($directory, $acl)
    $verified = [IO.FileSystemAclExtensions]::GetAccessControl($directory, $sections)
    if (-not (& $isExpectedAcl $verified)) {
        throw 'The private directory DACL/owner does not meet the required current-user and SYSTEM-only policy.'
    }
}

function Write-PocketNewText {
    param([string]$Path, [string]$Text)
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}

function Invoke-PocketSigner {
    param($Paths, [string[]]$Arguments, [string]$Phase)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Paths.Java
    $start.WorkingDirectory = $Paths.Private
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($arg in @('-jar', $Paths.Jar) + $Arguments) { [void]$start.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        try { [void]$process.Start() } catch { throw "$Phase could not start; no command arguments or tool output are displayed." }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) {
            $process.Kill($true)
            $process.WaitForExit()
            throw "$Phase timed out. Existing key/password files were preserved; inspect state before retrying."
        }
        # The tool may echo supplied options on errors. Never print or persist
        # either captured stream, including on failures.
        [void]$stdout.GetAwaiter().GetResult()
        [void]$stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "$Phase failed (exit $($process.ExitCode)); tool output is suppressed to protect signing secrets. No key is regenerated automatically."
        }
    } finally {
        $start.ArgumentList.Clear()
        $process.Dispose()
    }
}

function Get-PocketPassword {
    param([string]$Path)
    $protected = [IO.File]::ReadAllText((Get-PocketFile $Path 'DPAPI password file')).Trim()
    try { return ConvertTo-SecureString -String $protected }
    catch { throw 'The DPAPI password cannot be decrypted by this Windows user on this machine. No key was changed.' }
}

function Get-PocketPlainPassword {
    param([Security.SecureString]$Secure)
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function Copy-PocketSigningInput {
    param([string]$Source, [string]$PrivateDirectory, [string]$Prefix, [string]$Extension)
    $hash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash.ToLowerInvariant()
    $dest = Join-Path $PrivateDirectory "$Prefix-$hash$Extension"
    if (Test-Path -LiteralPath $dest) {
        if ((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant() -ne $hash) {
            throw 'An existing staged signing input has unexpected content; it was not overwritten.'
        }
    } else {
        [IO.File]::Copy($Source, $dest, $false)
    }
    return $dest
}

if ($LibraryOnly) { return }

$paths = Get-PocketSigningPaths $StageRoot
$hap = Assert-PocketHap $UnsignedHap
$hapHash = (Get-FileHash -LiteralPath $hap -Algorithm SHA256).Hash.ToLowerInvariant()
$keyExists = Test-Path -LiteralPath $paths.Key -PathType Leaf
$passwordExists = Test-Path -LiteralPath $paths.Password -PathType Leaf
if ($keyExists -ne $passwordExists) {
    throw 'Incomplete existing signing state: p12 and DPAPI password must both exist. Neither is overwritten or regenerated.'
}
if ($keyExists) { [void](Get-PocketFile $paths.Key 'Existing p12') }
if (-not $keyExists -and (Test-Path -LiteralPath $paths.Metadata)) {
    throw 'Existing signing metadata records an earlier identity but its key is missing. Refusing to create a replacement key.'
}
if (-not $keyExists -and (Test-Path -LiteralPath $paths.Csr)) {
    throw 'A CSR already exists without its signing key. Refusing to create a different key.'
}
if ((Test-Path -LiteralPath $paths.Csr) -and -not (Test-Path -LiteralPath $paths.Metadata)) {
    throw 'An existing CSR lacks matching local metadata. Refusing to replace or claim it.'
}
if (Test-Path -LiteralPath $paths.Metadata) {
    $previous = [IO.File]::ReadAllText($paths.Metadata) | ConvertFrom-Json
    if ($previous.keyAlias -ne $paths.Alias -or $previous.subject -ne $paths.Subject) {
        throw 'Existing signing metadata has a different identity; no files were changed.'
    }
    if ((Get-FileHash -LiteralPath $paths.Key -Algorithm SHA256).Hash.ToLowerInvariant() -ne $previous.keystoreSha256) {
        throw 'The existing p12 does not match its recorded checksum; no key was changed.'
    }
    if ((Test-Path -LiteralPath $paths.Csr) -and
        (Get-FileHash -LiteralPath $paths.Csr -Algorithm SHA256).Hash.ToLowerInvariant() -ne $previous.csrSha256) {
        throw 'The existing CSR does not match its recorded checksum; it was not overwritten.'
    }
}

Initialize-PocketPrivateDirectory $paths.Private
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $paths.Csr))
$secure = $null
$plain = $null
try {
    if ($keyExists) {
        $secure = Get-PocketPassword $paths.Password
    } else {
        $randomBytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $plain = 'Pa1!' + [Convert]::ToBase64String($randomBytes)
        [Array]::Clear($randomBytes, 0, $randomBytes.Length)
        $secure = ConvertTo-SecureString -String $plain -AsPlainText -Force
        $encrypted = ConvertFrom-SecureString -SecureString $secure
        Write-PocketNewText $paths.Password $encrypted
    }
    if (-not $plain) { $plain = Get-PocketPlainPassword $secure }
    if (-not $keyExists) {
        Invoke-PocketSigner $paths @(
            'generate-keypair', '-keyAlias', $paths.Alias, '-keyAlg', 'ECC', '-keySize', 'NIST-P-256',
            '-keystoreFile', $paths.Key, '-keyPwd', $plain, '-keystorePwd', $plain
        ) 'generate-keypair'
        [void](Get-PocketFile $paths.Key 'Generated p12')
    }
    if (-not (Test-Path -LiteralPath $paths.Csr)) {
        Invoke-PocketSigner $paths @(
            'generate-csr', '-keyAlias', $paths.Alias, '-signAlg', 'SHA256withECDSA',
            '-subject', $paths.Subject, '-keystoreFile', $paths.Key, '-outFile', $paths.Csr,
            '-keyPwd', $plain, '-keystorePwd', $plain
        ) 'generate-csr'
    }
    [void](Get-PocketFile $paths.Csr 'Public CSR')
    $metadata = [ordered]@{
        keyAlias = $paths.Alias; subject = $paths.Subject
        keyAlgorithm = 'ECC'; curve = 'NIST-P-256'; csrSignature = 'SHA256withECDSA'
        keystoreSha256 = (Get-FileHash -LiteralPath $paths.Key -Algorithm SHA256).Hash.ToLowerInvariant()
        csrSha256 = (Get-FileHash -LiteralPath $paths.Csr -Algorithm SHA256).Hash.ToLowerInvariant()
        unsignedHapSha256 = $hapHash; passwordProtection = 'Windows DPAPI CurrentUser'
    }
    [IO.File]::WriteAllText($paths.Metadata, ($metadata | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    [pscustomobject]@{
        PublicCsr = $paths.Csr; CsrSha256 = $metadata.csrSha256
        KeyAlias = $paths.Alias; Subject = $paths.Subject; ExistingKeyReused = $keyExists
        UnsignedHapSha256 = $hapHash
    }
} finally {
    $plain = $null
    if ($secure) { $secure.Dispose() }
}
