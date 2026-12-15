Set-StrictMode -Version 2.0

# This module has one deliberately narrow responsibility: atomically prepare a
# boot-time replacement of the single Windows emoji font, while retaining an
# independently verifiable original.  It never edits the Fonts mapping.

$script:AesKnownLocalReferenceHash = '12c5253251f45c57fa57e2a1c748f821d3ca030a3e757e049a5da6316f213bcb'
$script:AesExpectedAppleSourceHash = '18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b'
$script:AesExpectedAppleSourceSize = [int64]256391076
$script:AesFontValueName = 'Segoe UI Emoji (TrueType)'
$script:AesMutexName = 'Global\AppleEmojiSwitcher.SystemTransaction.v1'
$script:AesTestBackend = $null

function Set-AesTestBackend {
    # Internal test seam.  It is intentionally not exported: production callers
    # cannot redirect system paths or privileged registry operations.
    param([Parameter(Mandatory = $true)][hashtable]$Backend)
    $script:AesTestBackend = $Backend
}

function Clear-AesTestBackend { $script:AesTestBackend = $null }

function Get-AesMemberValue {
    param($Object, [Parameter(Mandatory = $true)][string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $Default
}

function ConvertTo-AesHashtable {
    param($Value)
    if ($null -eq $Value) { return $null }
    # In Windows PowerShell 5.1, path strings can arrive as PSObject-wrapped
    # values and satisfy `-is [pscustomobject]`.  Preserve scalar values before
    # recursively expanding custom-object properties such as String.Length.
    if ($Value -is [string] -or $Value -is [ValueType]) { return $Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $result = @{}
        foreach ($key in $Value.Keys) { $result[[string]$key] = ConvertTo-AesHashtable $Value[$key] }
        return $result
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        $result = @()
        foreach ($item in $Value) { $result += ,(ConvertTo-AesHashtable $item) }
        # Preserve a one-item JSON array as an array.  A normal PowerShell
        # return enumerates it and would turn it into a scalar at its caller.
        return ,$result
    }
    if ($Value -is [pscustomobject]) {
        $result = @{}
        foreach ($property in $Value.PSObject.Properties) { $result[$property.Name] = ConvertTo-AesHashtable $property.Value }
        return $result
    }
    return $Value
}

function Get-AesNative {
    $existing = ('AppleEmojiSwitcher.NativeTransaction' -as [type])
    if ($null -ne $existing) { return $existing }
    $source = Join-Path $PSScriptRoot 'NativeTransaction.cs'
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing native helper: $source" }
    Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($source)) -Language CSharp -ErrorAction Stop
    return ('AppleEmojiSwitcher.NativeTransaction' -as [type])
}

function Get-AesEnvironment {
    if ($null -ne $script:AesTestBackend) {
        return @{
            Root = [System.IO.Path]::GetFullPath([string](Get-AesMemberValue $script:AesTestBackend 'Root'))
            TargetPath = [System.IO.Path]::GetFullPath([string](Get-AesMemberValue $script:AesTestBackend 'TargetPath'))
            WindowsVersion = [string](Get-AesMemberValue $script:AesTestBackend 'WindowsVersion' '10.0')
            Build = [int](Get-AesMemberValue $script:AesTestBackend 'Build' 22631)
            Architecture = [string](Get-AesMemberValue $script:AesTestBackend 'Architecture' 'x64')
            IsElevated = [bool](Get-AesMemberValue $script:AesTestBackend 'IsElevated' $true)
        }
    }
    $native = Get-AesNative
    $version = $native::GetRealWindowsVersion()
    $windowsRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
    $architecture = $native::GetNativeArchitecture()
    return @{
        Root = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) 'AppleEmojiSwitcher'
        TargetPath = Join-Path $windowsRoot 'Fonts\seguiemj.ttf'
        WindowsVersion = $version.ToDisplayString()
        Build = [int]$version.Build
        Architecture = $architecture.Name
        IsElevated = (Test-AesElevation)
    }
}

function Test-AesElevation {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Test-AesSupported {
    param([hashtable]$Environment)
    if ($Environment.Architecture -ne 'x64') { return @{ Supported = $false; Reason = 'Only 64-bit Windows is supported.' } }
    if ($Environment.Build -lt 14393) { return @{ Supported = $false; Reason = 'Windows build 14393 or later is required.' } }
    if ($Environment.WindowsVersion -notmatch '^10\.0') { return @{ Supported = $false; Reason = 'This is not a supported Windows 10/11 kernel.' } }
    return @{ Supported = $true; Reason = '' }
}

function Get-AesHardLinkCount {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetHardLinkCount'
    if ($null -ne $hook) { return [uint32](& $hook $Path) }
    return [uint32]((Get-AesNative)::GetHardLinkCount($Path))
}

function Protect-AesTransactionDirectory {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'ProtectDirectory'
    if ($null -ne $hook) { & $hook $Path; return }
    (Get-AesNative)::ProtectTransactionDirectory($Path)
}

function Protect-AesTransactionFile {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'ProtectFile'
    if ($null -ne $hook) { & $hook $Path; return }
    (Get-AesNative)::ProtectTransactionFile($Path)
}

function Test-AesReparsePoint {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'IsReparsePoint'
    if ($null -ne $hook) { return [bool](& $hook $Path) }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Assert-AesTrustedPath {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'AssertTrustedPath'
    if ($null -ne $hook) { & $hook $Path; return }
    if (Test-AesReparsePoint $Path) { throw "Transaction path is a reparse point: $Path" }
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $ownerSid = $acl.Owner
    try { $ownerSid = ([Security.Principal.NTAccount]$acl.Owner).Translate([Security.Principal.SecurityIdentifier]).Value } catch { }
    $trustedOwners = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    if ($trustedOwners -notcontains $ownerSid) { throw "Transaction path has an untrusted owner: $Path" }
    $writeMask = 2 -bor 4 -bor 16 -bor 64 -bor 256 -bor 65536 -bor 262144 -bor 524288
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        try { $sid = $rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value }
        catch {
            if ((([int]$rule.FileSystemRights) -band $writeMask) -ne 0) { throw "Transaction ACL contains an unresolved write-capable identity: $Path" }
            continue
        }
        if (($trustedOwners -notcontains $sid) -and ((([int]$rule.FileSystemRights) -band $writeMask) -ne 0)) { throw "Transaction path grants write-like access to an untrusted principal: $Path" }
    }
}

function Create-AesRestoreAnchor {
    param([string]$Anchor, [string]$Target)
    $hook = Get-AesMemberValue $script:AesTestBackend 'CreateRestoreAnchor'
    if ($null -ne $hook) { & $hook $Anchor $Target; return }
    (Get-AesNative)::CreateRestoreAnchor($Anchor, $Target)
}

function Test-AesSameFile {
    param([string]$First, [string]$Second)
    $hook = Get-AesMemberValue $script:AesTestBackend 'IsSameFile'
    if ($null -ne $hook) { return [bool](& $hook $First $Second) }
    return (Get-AesNative)::IsSameFile($First, $Second)
}

function Grant-AesSystemDeleteUntilReboot {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'GrantSystemDeleteUntilReboot'
    if ($null -ne $hook) { return [string](& $hook $Path) }
    return (Get-AesNative)::GrantSystemDeleteUntilReboot($Path)
}

function Get-AesPaths {
    param([hashtable]$Environment)
    $root = [System.IO.Path]::GetFullPath($Environment.Root)
    return @{
        Root = $root
        BackupDirectory = Join-Path $root 'backup'
        StageDirectory = Join-Path $root 'stage'
        AnchorDirectory = Join-Path $root 'anchor'
        FinalizerDirectory = Join-Path $root 'finalizer'
        BackupFont = Join-Path $root 'backup\seguiemj.ttf'
        BackupMetadata = Join-Path $root 'backup\original.json'
        Journal = Join-Path $root 'journal.json'
        State = Join-Path $root 'state.json'
    }
}

function Test-AesOwnedPath {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Root)
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    return $fullPath.StartsWith($fullRoot + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Ensure-AesDirectories {
    param([hashtable]$Paths, [switch]$ExistingOnly)
    foreach ($directory in @($Paths.Root, $Paths.BackupDirectory, $Paths.StageDirectory, $Paths.AnchorDirectory, $Paths.FinalizerDirectory)) {
        if (-not ([System.IO.Path]::GetFullPath($directory).Equals([System.IO.Path]::GetFullPath($Paths.Root), [StringComparison]::OrdinalIgnoreCase)) -and -not (Test-AesOwnedPath $directory $Paths.Root)) { throw "Unsafe transaction directory: $directory" }
        if (Test-Path -LiteralPath $directory) {
            # An existing directory is trusted only if it was already protected.
            # Do not bless a low-privilege pre-created directory by tightening it.
            Assert-AesTrustedPath $directory
        } elseif (-not $ExistingOnly) {
            [void][System.IO.Directory]::CreateDirectory($directory)
            Protect-AesTransactionDirectory $directory
        }
    }
    foreach ($file in @($Paths.BackupFont, $Paths.BackupMetadata, $Paths.Journal, $Paths.State)) {
        if (Test-Path -LiteralPath $file -PathType Leaf) { Assert-AesTrustedPath $file }
    }
}

function Read-AesJson {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $record = ConvertTo-AesHashtable (ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($Path)) -ErrorAction Stop)
        if ($record -isnot [hashtable]) { throw "Expected a JSON object in '$Path'." }
        return $record
    }
    catch { return @{ __AesCorrupt = $true; __AesError = $_.Exception.Message } }
}

function Write-AesJson {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Value, [Parameter(Mandatory = $true)][string]$Root)
    if (-not (Test-AesOwnedPath $Path $Root)) { throw "Refusing to write outside the transaction root: $Path" }
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { [void][System.IO.Directory]::CreateDirectory($directory) }
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $previous = "$Path.$([guid]::NewGuid().ToString('N')).bak"
    try {
        [System.IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
        Protect-AesTransactionFile $temporary
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($temporary, $Path, $previous) }
        else { [System.IO.File]::Move($temporary, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Force -ErrorAction SilentlyContinue }
    }
}

function Remove-AesOwnedFile {
    param([string]$Path, [hashtable]$Paths)
    if ((Test-AesOwnedPath $Path $Paths.Root) -and (Test-Path -LiteralPath $Path -PathType Leaf)) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
}

function Get-AesHash {
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    } catch { return $null }
}

function Get-AesFileSize {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return [int64]([System.IO.FileInfo]$Path).Length
}

function Invoke-AesCopy {
    param([Parameter(Mandatory = $true)][string]$Source, [Parameter(Mandatory = $true)][string]$Destination)
    $copyHook = Get-AesMemberValue $script:AesTestBackend 'CopyFile'
    if ($null -ne $copyHook) { & $copyHook $Source $Destination; return }
    Copy-Item -LiteralPath $Source -Destination $Destination -ErrorAction Stop
}

function Get-AesSecuritySddl {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetSecurity'
    if ($null -ne $hook) { return [string](& $hook $Path) }
    return (Get-AesNative)::GetFileSecuritySddl($Path)
}

function Set-AesSecuritySddl {
    param([string]$Path, [string]$Sddl)
    $hook = Get-AesMemberValue $script:AesTestBackend 'SetSecurity'
    if ($null -ne $hook) { & $hook $Path $Sddl; return }
    (Get-AesNative)::SetFileSecuritySddl($Path, $Sddl)
}

function Grant-AesTargetTemporaryAccess {
    param([string]$Path)
    $hook = Get-AesMemberValue $script:AesTestBackend 'GrantTemporaryAccess'
    if ($null -ne $hook) { return [string](& $hook $Path) }
    return (Get-AesNative)::GrantAdministratorsFullControlTemporarily($Path)
}

function Get-AesRegistrySnapshot {
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetFontRegistry'
    if ($null -ne $hook) { return ConvertTo-AesHashtable (& $hook) }
    $path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
    $key = Get-Item -LiteralPath $path -ErrorAction Stop
    $value = $key.GetValue($script:AesFontValueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $kind = if ($null -eq $value) { $null } else { $key.GetValueKind($script:AesFontValueName).ToString() }
    return @{ Path = $path; Name = $script:AesFontValueName; Exists = ($null -ne $value); Value = $value; Kind = $kind }
}

function Get-AesSddlOwner {
    param([string]$Sddl)
    if ([string]::IsNullOrWhiteSpace($Sddl)) { return $null }
    $match = [regex]::Match($Sddl, '^O:(.*?)(?=(?:G:|D:|S:)|$)')
    if (-not $match.Success -or [string]::IsNullOrWhiteSpace($match.Groups[1].Value)) { return $null }
    return $match.Groups[1].Value
}

function Test-AesFontRegistryTarget {
    # Windows normally stores a bare font file name, but valid installations can
    # use a String/ExpandString value that resolves to the exact Fonts target.
    # Do not accept any other relative spelling, registry kind, or target.
    param([hashtable]$Environment, $Registry)
    $value = Get-AesMemberValue $Registry 'Value'
    $kind = [string](Get-AesMemberValue $Registry 'Kind')
    if (-not [bool](Get-AesMemberValue $Registry 'Exists' $false)) {
        return @{ Accepted = $false; Reason = 'The Segoe UI Emoji registry value is missing.'; Value = $null; Kind = $kind; ResolvedPath = $null }
    }
    if ($kind -notin @('String', 'ExpandString') -or $value -isnot [string]) {
        return @{ Accepted = $false; Reason = "The Segoe UI Emoji registry value has unsupported kind '$kind'."; Value = if ($null -eq $value) { $null } else { [string]$value }; Kind = $kind; ResolvedPath = $null }
    }
    $text = [string]$value
    if ($text.Equals('seguiemj.ttf', [StringComparison]::OrdinalIgnoreCase)) {
        return @{ Accepted = $true; Reason = ''; Value = $text; Kind = $kind; ResolvedPath = $Environment.TargetPath }
    }
    $candidate = if ($kind -eq 'ExpandString') { [Environment]::ExpandEnvironmentVariables($text) } else { $text }
    $fullyQualified = ($candidate -match '^[a-zA-Z]:[\\/]' -or $candidate -match '^\\\\[^\\/]+[\\/][^\\/]+(?:[\\/]|$)')
    if (-not $fullyQualified) {
        return @{ Accepted = $false; Reason = 'The Segoe UI Emoji registry value is neither the bare file name nor a fully qualified drive or UNC path.'; Value = $text; Kind = $kind; ResolvedPath = $null }
    }
    try { $resolved = [System.IO.Path]::GetFullPath($candidate) }
    catch { return @{ Accepted = $false; Reason = 'The Segoe UI Emoji registry value is not a valid path.'; Value = $text; Kind = $kind; ResolvedPath = $null } }
    if (-not $resolved.Equals([System.IO.Path]::GetFullPath($Environment.TargetPath), [StringComparison]::OrdinalIgnoreCase)) {
        return @{ Accepted = $false; Reason = "The Segoe UI Emoji registry value resolves outside the system target: '$resolved'."; Value = $text; Kind = $kind; ResolvedPath = $resolved }
    }
    return @{ Accepted = $true; Reason = ''; Value = $text; Kind = $kind; ResolvedPath = $resolved }
}

function Get-AesMicrosoftFontSignature {
    param([hashtable]$Environment)
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetMicrosoftFontSignature'
    if ($null -ne $hook) { return ConvertTo-AesHashtable (& $hook $Environment) }
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Environment.TargetPath -ErrorAction Stop
        $subject = if ($null -ne $signature.SignerCertificate) { [string]$signature.SignerCertificate.Subject } else { '' }
        # Windows fonts are catalog-signed on supported systems.  Keep the
        # cheap local trust check narrow: an arbitrary TI-owned file with the
        # expected registry mapping is not enough to become a new baseline.
        $accepted = ($signature.Status -eq 'Valid' -and [string]$signature.SignatureType -eq 'Catalog' -and $subject -match '(?i)(CN=Microsoft Windows|O=Microsoft Corporation)')
        return @{ Accepted = $accepted; Status = [string]$signature.Status; SignatureType = [string]$signature.SignatureType; Subject = $subject }
    } catch {
        return @{ Accepted = $false; Status = 'Unavailable'; SignatureType = ''; Subject = ''; Reason = $_.Exception.Message }
    }
}

function Get-AesMicrosoftSourceIdentity {
    param([hashtable]$Environment, [string]$Hash = (Get-AesHash $Environment.TargetPath))
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetMicrosoftSourceIdentity'
    if ($null -ne $hook) { return ConvertTo-AesHashtable (& $hook $Environment) }
    $sddl = Get-AesSecuritySddl $Environment.TargetPath
    $registry = Get-AesRegistrySnapshot
    # The source is accepted only when the fixed Segoe UI Emoji mapping still
    # resolves to this protected system file and its owner is TrustedInstaller.
    # The exact bytes are then journaled as this machine/build's baseline.
    $owner = Get-AesSddlOwner $sddl
    $trustedInstaller = $owner -in @('TI', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $mapping = Test-AesFontRegistryTarget $Environment $registry
    $signature = Get-AesMicrosoftFontSignature $Environment
    # The pinned Apple release deliberately keeps the original file descriptor
    # when staged.  It must never become a new Windows-native baseline merely
    # because its copied descriptor and registry mapping look legitimate.
    $knownPinnedAppleOutput = ($hash -eq $script:AesExpectedAppleSourceHash)
    $knownReferenceMatch = ($hash -eq $script:AesKnownLocalReferenceHash)
    return @{ Accepted = ($hash -match '^[a-f0-9]{64}$' -and -not $knownPinnedAppleOutput -and $trustedInstaller -and [bool]$mapping.Accepted -and ([bool](Get-AesMemberValue $signature 'Accepted' $false) -or $knownReferenceMatch)); Hash = $hash; Sddl = $sddl; Registry = $registry; OwnerTrustedInstaller = $trustedInstaller; FontOwner = $owner; MappingRetained = [bool]$mapping.Accepted; MappingReason = [string]$mapping.Reason; FontRegistryValue = $mapping.Value; FontRegistryKind = $mapping.Kind; FontRegistryResolvedPath = $mapping.ResolvedPath; KnownPinnedAppleOutput = $knownPinnedAppleOutput; SignatureAccepted = [bool](Get-AesMemberValue $signature 'Accepted' $false); SignatureStatus = [string](Get-AesMemberValue $signature 'Status'); SignatureSubject = [string](Get-AesMemberValue $signature 'Subject'); Build = $Environment.Build; WindowsVersion = $Environment.WindowsVersion; KnownReferenceMatch = $knownReferenceMatch }
}

function Get-AesPendingEntries {
    $hook = Get-AesMemberValue $script:AesTestBackend 'GetPendingEntries'
    if ($null -ne $hook) { return @(& $hook) }
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
    $key = Get-Item -LiteralPath $path -ErrorAction Stop
    $value = $key.GetValue('PendingFileRenameOperations', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    if ($null -eq $value) { return @() }
    return @([string[]]$value)
}

function Set-AesPendingEntries {
    param([string[]]$Entries)
    $hook = Get-AesMemberValue $script:AesTestBackend 'SetPendingEntries'
    if ($null -ne $hook) { & $hook $Entries; return }
    # The registry provider's Get-Item handle can be read-only even when the
    # process is elevated. Open an explicitly writable handle for cancellation
    # and orphan cleanup; do not change the key's ACL or take ownership.
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager', $true)
    if ($null -eq $key) { throw 'The Session Manager registry key could not be opened for writing.' }
    try {
        if ($Entries.Count -eq 0) { $key.DeleteValue('PendingFileRenameOperations', $false) }
        else { $key.SetValue('PendingFileRenameOperations', [string[]]$Entries, [Microsoft.Win32.RegistryValueKind]::MultiString) }
    } finally { $key.Dispose() }
}

function ConvertFrom-AesPendingName {
    param([string]$Value)
    if ($null -eq $Value) { return '' }
    # MoveFileEx(..., MOVEFILE_DELAY_UNTIL_REBOOT | MOVEFILE_REPLACE_EXISTING)
    # is materialized by this Windows build as `*1\??\...` for the source
    # and `*1!\??\...` for the replacement destination.  The observed `*1`
    # marker is not part of the DOS path; its semantics are undocumented here.
    # Older/other entries can omit it, so normalize only this exact form.
    $name = $Value
    if ($name.StartsWith('*1')) { $name = $name.Substring(2) }
    if ($name.StartsWith('!')) { $name = $name.Substring(1) }
    if ($name.StartsWith('\??\')) { return $name.Substring(4) }
    return $name
}

function Test-AesPendingPair {
    param([string[]]$Entries, [string]$Source, [string]$Destination)
    $sourceFull = [System.IO.Path]::GetFullPath($Source)
    $destinationFull = [System.IO.Path]::GetFullPath($Destination)
    for ($index = 0; $index + 1 -lt $Entries.Count; $index += 2) {
        try {
            $candidateSource = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Entries[$index]))
            $candidateDestination = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Entries[$index + 1]))
            if ($candidateSource.Equals($sourceFull, [StringComparison]::OrdinalIgnoreCase) -and $candidateDestination.Equals($destinationFull, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        } catch { }
    }
    return $false
}

function Remove-AesPendingPair {
    param([string[]]$Entries, [string]$Source, [string]$Destination)
    $remaining = New-Object 'System.Collections.Generic.List[string]'
    $removed = $false
    $sourceFull = [System.IO.Path]::GetFullPath($Source)
    $destinationFull = [System.IO.Path]::GetFullPath($Destination)
    for ($index = 0; $index -lt $Entries.Count; $index += 2) {
        if ($index + 1 -ge $Entries.Count) { $remaining.Add($Entries[$index]); continue }
        $isMatch = $false
        try {
            $candidateSource = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Entries[$index]))
            $candidateDestination = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Entries[$index + 1]))
            $isMatch = $candidateSource.Equals($sourceFull, [StringComparison]::OrdinalIgnoreCase) -and $candidateDestination.Equals($destinationFull, [StringComparison]::OrdinalIgnoreCase)
        } catch { $isMatch = $false }
        if ($isMatch) { $removed = $true; continue }
        $remaining.Add($Entries[$index]); $remaining.Add($Entries[$index + 1])
    }
    return @{ Entries = @($remaining); Removed = $removed }
}

function Test-AesOrphanedStagePendingPair {
    param([string]$Source, [string]$Destination, [hashtable]$Paths, [hashtable]$Environment)
    try {
        $sourceFull = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Source))
        $destinationFull = [System.IO.Path]::GetFullPath((ConvertFrom-AesPendingName $Destination))
        $stageDirectory = [System.IO.Path]::GetFullPath($Paths.StageDirectory).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
        if (-not $destinationFull.Equals([System.IO.Path]::GetFullPath($Environment.TargetPath), [StringComparison]::OrdinalIgnoreCase)) { return $false }
        if (-not (Split-Path -Parent $sourceFull).Equals($stageDirectory, [StringComparison]::OrdinalIgnoreCase)) { return $false }
        if ((Split-Path -Leaf $sourceFull) -notmatch '^seguiemj\.[a-fA-F0-9]{32}\.ttf$') { return $false }
        return -not (Test-Path -LiteralPath $sourceFull -PathType Leaf)
    } catch { return $false }
}

function Clear-AesOrphanedStagePendingPairs {
    # A failed pre-verification queue can leave an already-dead MoveFileEx
    # pair behind only when a previous build could not recognize its `*1`
    # prefix.  Remove solely our own missing, UUID-named stage -> fixed target
    # pairs; preserve every byte of every other registry entry.
    param([hashtable]$Paths, [hashtable]$Environment)
    $entries = Get-AesPendingEntries
    $remaining = New-Object 'System.Collections.Generic.List[string]'
    $removed = 0
    for ($index = 0; $index -lt $entries.Count; $index += 2) {
        if ($index + 1 -ge $entries.Count) { $remaining.Add($entries[$index]); continue }
        if (Test-AesOrphanedStagePendingPair $entries[$index] $entries[$index + 1] $Paths $Environment) { $removed++; continue }
        $remaining.Add($entries[$index]); $remaining.Add($entries[$index + 1])
    }
    if ($removed -gt 0) { Set-AesPendingEntries ([string[]]$remaining) }
    return $removed
}

function Queue-AesReplace {
    param([string]$Source, [string]$Destination)
    $hook = Get-AesMemberValue $script:AesTestBackend 'QueueMove'
    if ($null -ne $hook) { & $hook $Source $Destination }
    else { (Get-AesNative)::QueueReplaceAtRestart($Source, $Destination) }
    if (-not (Test-AesPendingPair (Get-AesPendingEntries) $Source $Destination)) { throw 'The boot-time replacement could not be verified in PendingFileRenameOperations.' }
}

function Get-AesFinalizerTaskName {
    param([string]$OperationId)
    return "\AppleEmojiSwitcher-Finalize-$OperationId"
}

function Register-AesFinalizer {
    param([hashtable]$Paths, [hashtable]$Journal)
    $hook = Get-AesMemberValue $script:AesTestBackend 'RegisterFinalizer'
    if ($null -ne $hook) { return ConvertTo-AesHashtable (& $hook $Paths $Journal) }
    $scriptSource = Join-Path $PSScriptRoot 'Finalize-Transaction.ps1'
    $nativeSource = Join-Path $PSScriptRoot 'NativeTransaction.cs'
    if (-not (Test-Path -LiteralPath $scriptSource -PathType Leaf) -or -not (Test-Path -LiteralPath $nativeSource -PathType Leaf)) { throw 'Finalizer source files are missing.' }
    $scriptTarget = Join-Path $Paths.FinalizerDirectory ("Finalize-" + $Journal.operationId + '.ps1')
    $nativeTarget = Join-Path $Paths.FinalizerDirectory ("NativeTransaction-" + $Journal.operationId + '.cs')
    foreach ($path in @($scriptTarget, $nativeTarget)) { if (-not (Test-AesOwnedPath $path $Paths.Root) -or (Test-Path -LiteralPath $path)) { throw 'Unsafe or colliding finalizer file path.' } }
    $registeredByThisInvocation = $false
    $scheduleService = $null
    $rootFolder = $null
    $definition = $null; $action = $null; $registered = $null; $verified = $null; $verifiedDefinition = $null; $verifiedAction = $null; $verifiedTrigger = $null; $taskShortName = $null
    try {
        Invoke-AesCopy $scriptSource $scriptTarget; Invoke-AesCopy $nativeSource $nativeTarget
        Protect-AesTransactionFile $scriptTarget; Protect-AesTransactionFile $nativeTarget
        $scriptHash = Get-AesHash $scriptTarget; $nativeHash = Get-AesHash $nativeTarget
        if ($scriptHash -ne (Get-AesHash $scriptSource) -or $nativeHash -ne (Get-AesHash $nativeSource)) { throw 'Finalizer source copy hash verification failed.' }
        $taskName = Get-AesFinalizerTaskName $Journal.operationId
        $Journal.finalizerTaskName = $taskName; $Journal.finalizerScriptPath = $scriptTarget; $Journal.finalizerScriptHash = $scriptHash; $Journal.finalizerNativeSource = $nativeTarget; $Journal.finalizerNativeHash = $nativeHash
        # Persist and protect the invocation contract before registering an
        # ONSTART task.  A reboot cannot observe a task without its journal.
        Write-AesJson $Paths.Journal $Journal $Paths.Root
        $windowsPowerShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $taskArguments = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $scriptTarget + '" -Root "' + $Paths.Root + '" -OperationId "' + $Journal.operationId + '" -TaskName "' + $taskName + '"'
        # schtasks /TR has a 262-character command limit.  Task Scheduler COM
        # persists executable and arguments separately, so the long protected
        # ProgramData paths remain faithfully represented in the task XML.
        $scheduleService = New-Object -ComObject 'Schedule.Service'
        $scheduleService.Connect()
        $rootFolder = $scheduleService.GetFolder('\')
        $definition = $scheduleService.NewTask(0)
        $definition.RegistrationInfo.Description = 'AppleEmojiSwitcher one-shot font transaction finalizer.'
        $definition.Settings.Enabled = $true
        $definition.Settings.Hidden = $true
        $definition.Settings.StartWhenAvailable = $true
        $definition.Settings.RestartCount = 3
        $definition.Settings.RestartInterval = 'PT1M'
        $definition.Principal.UserId = 'SYSTEM'
        $definition.Principal.LogonType = 5 # TASK_LOGON_SERVICE_ACCOUNT
        $definition.Principal.RunLevel = 1  # TASK_RUNLEVEL_HIGHEST
        [void]$definition.Triggers.Create(8) # TASK_TRIGGER_BOOT
        $action = $definition.Actions.Create(0) # TASK_ACTION_EXEC
        $action.Path = $windowsPowerShell
        $action.Arguments = $taskArguments
        $taskShortName = $taskName.TrimStart('\')
        # Status inspection also runs under the unelevated desktop token.
        $taskSddl = 'D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GR;;;BU)'
        $registered = $rootFolder.RegisterTaskDefinition($taskShortName, $definition, 2, 'SYSTEM', $null, 5, $taskSddl) # TASK_CREATE
        $registeredByThisInvocation = $true
        $verified = $rootFolder.GetTask($taskShortName)
        $verifiedDefinition = $verified.Definition
        $verifiedAction = $verifiedDefinition.Actions.Item(1)
        $verifiedTrigger = $verifiedDefinition.Triggers.Item(1)
        $systemIds = @('SYSTEM', 'S-1-5-18', 'NT AUTHORITY\SYSTEM')
        if (-not $verified.Path.Equals($taskName, [StringComparison]::OrdinalIgnoreCase) -or $verifiedAction.Type -ne 0 -or -not $verifiedAction.Path.Equals($windowsPowerShell, [StringComparison]::OrdinalIgnoreCase) -or $verifiedAction.Arguments -ne $taskArguments -or $verifiedTrigger.Type -ne 8 -or $verifiedDefinition.Principal.LogonType -ne 5 -or $verifiedDefinition.Principal.RunLevel -ne 1 -or $systemIds -notcontains [string]$verifiedDefinition.Principal.UserId -or -not [bool]$verifiedDefinition.Settings.Hidden) { throw 'The registered startup finalizer does not match its required boot/SYSTEM/hidden action contract.' }
        return @{ TaskName = $taskName; ScriptPath = $scriptTarget; ScriptHash = $scriptHash; NativePath = $nativeTarget; NativeHash = $nativeHash }
    } catch {
        if (-not $registeredByThisInvocation) {
            $Journal.finalizerTaskName = $null
            foreach ($path in @($scriptTarget, $nativeTarget)) { Remove-AesOwnedFile $path $Paths }
        }
        throw
    } finally {
        foreach ($comObject in @($registered, $verified, $verifiedDefinition, $verifiedAction, $verifiedTrigger, $action, $definition, $rootFolder, $scheduleService)) {
            if ($null -ne $comObject -and [Runtime.InteropServices.Marshal]::IsComObject($comObject)) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($comObject) }
        }
    }
}

function Remove-AesFinalizer {
    param($Journal)
    $taskName = [string](Get-AesMemberValue $Journal 'finalizerTaskName')
    if (-not $taskName) { return }
    if ($taskName -ne (Get-AesFinalizerTaskName ([string]$Journal.operationId))) { throw 'Refusing to delete a task that does not belong to the transaction.' }
    $hook = Get-AesMemberValue $script:AesTestBackend 'RemoveFinalizer'
    if ($null -ne $hook) { & $hook $taskName }
    else { [void](Invoke-AesFinalizerTask $taskName -Remove) }
}

function New-AesRestoreAnchor {
    param([hashtable]$Paths, [hashtable]$Environment, [hashtable]$Journal)
    $anchor = Join-Path $Paths.AnchorDirectory ("old-inode-" + $Journal.operationId + '.ttf')
    if (-not (Test-AesOwnedPath $anchor $Paths.Root) -or (Test-Path -LiteralPath $anchor)) { throw 'Unsafe or colliding restore-anchor path.' }
    if ([System.IO.Path]::GetPathRoot($anchor) -ne [System.IO.Path]::GetPathRoot($Environment.TargetPath)) { throw 'ProgramData and the system font are on different volumes; a safe inode restore anchor cannot be created.' }
    # The anchor deliberately shares the original file SDDL.  Its protected
    # parent grants Administrators DeleteChild, which is how cancellation and
    # the SYSTEM finalizer remove it without weakening the shared inode ACL.
    # `originalSddl` is historical backup metadata.  A replacement can now be
    # approved without it, or after external drift.  Retain the descriptor of
    # the live target as a separate transaction invariant for rollback.
    $transactionSddl = [string]$Journal.transactionSddl
    if ((Get-AesHash $Environment.TargetPath) -ne $Journal.targetHash) { throw 'Target font bytes changed during transaction preparation.' }
    if ((Get-AesSecuritySddl $Environment.TargetPath) -ne $transactionSddl) { throw 'Target SDDL drifted during transaction preparation.' }
    $Journal.anchorPath = $anchor; $Journal.originalSddl = $transactionSddl; $Journal.transactionSddl = $transactionSddl; $Journal.anchorCreating = $true
    Write-AesJson $Paths.Journal $Journal $Paths.Root
    try { Create-AesRestoreAnchor $anchor $Environment.TargetPath }
    catch {
        # Hard-link creation can require source access even when backup copying
        # did not.  This temporary Administrators grant is restored immediately.
        $original = Grant-AesTargetTemporaryAccess $Environment.TargetPath
        try {
            if ($original -ne $transactionSddl) { throw 'Target SDDL drifted before restore-anchor creation.' }
            Create-AesRestoreAnchor $anchor $Environment.TargetPath
        } finally { Set-AesSecuritySddl $Environment.TargetPath $transactionSddl }
    }
    if (-not (Test-AesSameFile $anchor $Environment.TargetPath)) { throw 'Restore anchor does not point to the target inode.' }
    $Journal.anchorCreating = $false; Write-AesJson $Paths.Journal $Journal $Paths.Root
}

function Prepare-AesBootReplacement {
    param([hashtable]$Paths, [hashtable]$Environment, [hashtable]$Journal)
    New-AesRestoreAnchor $Paths $Environment $Journal
    $finalizer = Register-AesFinalizer $Paths $Journal
    $Journal.finalizerTaskName = $finalizer.TaskName; $Journal.finalizerScriptPath = $finalizer.ScriptPath; $Journal.finalizerScriptHash = $finalizer.ScriptHash; $Journal.finalizerNativeSource = $finalizer.NativePath; $Journal.finalizerNativeHash = $finalizer.NativeHash
    Write-AesJson $Paths.Journal $Journal $Paths.Root
    # The target can be a WinSxS hard link.  Retain only a SYSTEM Delete ACE on
    # that old inode until boot; the anchor lets the SYSTEM finalizer restore its
    # exact original SDDL after the target link is replaced.
    $Journal.targetSecurityChanged = $true; $Journal.permissionLifecycle = 'SystemDeleteUntilBoot'; Write-AesJson $Paths.Journal $Journal $Paths.Root
    $returnedSddl = Grant-AesSystemDeleteUntilReboot $Environment.TargetPath
    if ($returnedSddl -ne $Journal.transactionSddl) { throw 'Target SDDL drifted before SYSTEM Delete grant.' }
    Queue-AesReplace $Journal.stagePath $Environment.TargetPath
}

function Read-AesCoverageReport {
    param([string]$Path, [string]$CandidateHash, [string]$CurrentWindowsHash)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Coverage report does not exist.' }
    $coverage = Read-AesJson $Path
    if ($null -eq $coverage -or [bool](Get-AesMemberValue $coverage '__AesCorrupt' $false)) { throw 'Coverage report is not valid JSON.' }
    if ([int](Get-AesMemberValue $coverage 'schemaVersion' 0) -ne 1) { throw 'Coverage report schemaVersion must be 1.' }
    $coverageStatus = [string](Get-AesMemberValue $coverage 'status')
    if ($coverageStatus -notin @('passed', 'passed_with_warnings')) { throw 'Coverage report status is neither passed nor passed_with_warnings.' }
    $appleHash = [string](Get-AesMemberValue $coverage 'sourceAppleSha256')
    $windowsHash = [string](Get-AesMemberValue $coverage 'sourceWindowsSha256')
    $outputHash = [string](Get-AesMemberValue $coverage 'outputSha256')
    foreach ($hash in @($appleHash, $windowsHash, $outputHash)) { if ($hash -notmatch '^[a-fA-F0-9]{64}$') { throw 'Coverage report contains an invalid SHA-256 value.' } }
    $checks = Get-AesMemberValue $coverage 'checks'
    if ($null -eq $checks) { throw 'Coverage report does not contain check details.' }
    if ($appleHash.ToLowerInvariant() -ne $script:AesExpectedAppleSourceHash) { throw 'Coverage report was not built from the approved Apple source asset.' }
    # Structural and sequence correctness are hard gates.  The two local
    # rendering probes may report platform-specific display differences, but
    # only under the versioned compatibility policy and an explicit warning
    # report; a failed or omitted probe is never accepted.
    foreach ($checkName in @('sequenceRegression', 'fontStructure', 'textPresentation', 'indexedMetrics')) {
        if ([string](Get-AesMemberValue $checks $checkName) -ne 'passed') { throw "Coverage report check '$checkName' is missing or not passed." }
    }
    $nativeWarnings = $false
    foreach ($checkName in @('nativeSequenceRegression', 'nativeRenderSmoke')) {
        $checkStatus = [string](Get-AesMemberValue $checks $checkName)
        if ($checkStatus -notin @('passed', 'warning')) { throw "Coverage report check '$checkName' is missing, failed, or invalid." }
        if ($checkStatus -eq 'warning') { $nativeWarnings = $true }
    }
    $compatibilityPolicy = [string](Get-AesMemberValue $coverage 'compatibilityPolicy')
    # Do not retrieve the array through the generic helper: PowerShell emits a
    # one-item array as a scalar from a function pipeline.  Retain the stored
    # value so a real one-item JSON warnings array stays an array.
    $warnings = $null
    if ($coverage -is [System.Collections.IDictionary] -and $coverage.Contains('warnings')) { $warnings = $coverage['warnings'] }
    if ($coverageStatus -eq 'passed_with_warnings') {
        if ($compatibilityPolicy -ne 'warn-on-local-display-differences-v1') { throw 'Coverage report warning status lacks the approved compatibility policy.' }
        if ($null -eq $warnings -or $warnings -is [string] -or -not ($warnings -is [System.Collections.IEnumerable]) -or @($warnings).Count -lt 1) { throw 'Coverage report warning status lacks a non-empty warnings array.' }
    }
    if ($nativeWarnings -and $coverageStatus -ne 'passed_with_warnings') { throw 'Coverage report local-display warnings require passed_with_warnings status.' }
    if ($windowsHash.ToLowerInvariant() -ne $CurrentWindowsHash) { throw 'Installed Windows emoji font does not match the coverage report input.' }
    if ($outputHash.ToLowerInvariant() -ne $CandidateHash) { throw 'Selected font does not match the coverage report output hash.' }
    return $coverage
}

function Test-AesBackupMetadata {
    param([hashtable]$Paths, [hashtable]$Environment)
    try {
        $metadata = Read-AesJson $Paths.BackupMetadata
        $fontExists = Test-Path -LiteralPath $Paths.BackupFont -PathType Leaf
        if ($null -eq $metadata -and -not $fontExists) { return @{ Exists = $false; Valid = $false; Metadata = $null; Reason = '' } }
        if ($null -eq $metadata -or [bool](Get-AesMemberValue $metadata '__AesCorrupt' $false) -or -not $fontExists) { return @{ Exists = $true; Valid = $false; Metadata = $metadata; Reason = 'Backup metadata or bytes are missing/corrupt.' } }
        $originalHash = [string](Get-AesMemberValue $metadata 'originalHash')
        if ([int](Get-AesMemberValue $metadata 'schemaVersion' 0) -ne 1 -or $originalHash -notmatch '^[a-fA-F0-9]{64}$') { return @{ Exists = $true; Valid = $false; Metadata = $metadata; Reason = 'Backup metadata does not contain a valid source hash.' } }
        if ((Get-AesHash $Paths.BackupFont) -ne $originalHash.ToLowerInvariant()) { return @{ Exists = $true; Valid = $false; Metadata = $metadata; Reason = 'Backup font bytes do not match its recorded original.' } }
        if ([string](Get-AesMemberValue $metadata 'originalSddl') -eq '' -or $null -eq (Get-AesMemberValue $metadata 'fontRegistry')) { return @{ Exists = $true; Valid = $false; Metadata = $metadata; Reason = 'Backup security or registry snapshot is incomplete.' } }
        return @{ Exists = $true; Valid = $true; Metadata = $metadata; Reason = '' }
    } catch {
        # Status inspection must remain available when a pre-existing backup
        # cannot be read.  Mutation still validates its protected path and
        # never overwrites these bytes.
        return @{ Exists = $true; Valid = $false; Metadata = $null; Reason = "Backup metadata or bytes cannot be read: $($_.Exception.Message)" }
    }
}

function Get-AesInstallationMode {
    # Version 1 transaction records predate InstallationMode.  Their output
    # hashes remain authoritative: only the exact pinned release is Pinned;
    # every other recorded replacement is the verified built font.
    param($Record, [string]$FallbackHash = '', [string]$Status = '')
    $declared = [string](Get-AesMemberValue $Record 'installationMode')
    if ($declared -in @('Original', 'Built', 'Pinned', 'Unknown')) { return $declared }
    if ($Status -in @('Original', 'OriginalWithBackup')) { return 'Original' }
    $hash = $FallbackHash
    if ($hash -notmatch '^[a-fA-F0-9]{64}$') {
        foreach ($name in @('installedOutputHash', 'pendingOutputHash', 'outputHash')) {
            $candidate = [string](Get-AesMemberValue $Record $name)
            if ($candidate -match '^[a-fA-F0-9]{64}$') { $hash = $candidate; break }
        }
    }
    if ($hash -match '^[a-fA-F0-9]{64}$') {
        if ($hash.ToLowerInvariant() -eq $script:AesExpectedAppleSourceHash) { return 'Pinned' }
        return 'Built'
    }
    return 'Unknown'
}

function Test-AesPinnedAppleAsset {
    param([Parameter(Mandatory = $true)][string]$Path)
    $size = Get-AesFileSize $Path
    if ($size -ne $script:AesExpectedAppleSourceSize) {
        throw "Pinned Apple font has an unexpected size ($size bytes)."
    }
    $hash = Get-AesHash $Path
    if ($hash -ne $script:AesExpectedAppleSourceHash) {
        throw 'Pinned Apple font does not match the approved release SHA-256.'
    }
    return $hash
}

function Test-AesFinalizerRegistered {
    param([string]$TaskName)
    if (-not $TaskName) { return $false }
    $hook = Get-AesMemberValue $script:AesTestBackend 'IsFinalizerRegistered'
    if ($null -ne $hook) { return [bool](& $hook $TaskName) }
    return (Invoke-AesFinalizerTask $TaskName)
}

function Invoke-AesFinalizerTask {
    param([string]$TaskName, [switch]$Remove)
    # Query the scheduler directly: in Windows PowerShell 5.1, schtasks stderr
    # becomes a terminating error under ErrorActionPreference=Stop even when
    # redirected. Only a missing task means completed cleanup; access/service
    # errors must remain verification failures.
    $service = $null; $folder = $null; $task = $null
    try {
        $service = New-Object -ComObject 'Schedule.Service'
        $service.Connect()
        $folder = $service.GetFolder('\')
        try {
            if ($Remove) { $folder.DeleteTask($TaskName.TrimStart('\'), 0) }
            else { $task = $folder.GetTask($TaskName) }
            return $true
        }
        catch {
            $errorItem = $_.Exception
            while ($null -ne $errorItem) {
                if ($errorItem.HResult -eq -2147024894) { return $false } # HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND)
                $errorItem = $errorItem.InnerException
            }
            throw
        }
    } finally {
        foreach ($comObject in @($task, $folder, $service)) {
            if ($null -ne $comObject -and [Runtime.InteropServices.Marshal]::IsComObject($comObject)) {
                [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($comObject)
            }
        }
    }
}

function Get-AesJournalOutputHash {
    param([hashtable]$Journal)
    if ($Journal['pendingOutputHash']) { return [string]$Journal.pendingOutputHash }
    return [string]$Journal['outputHash']
}

function Test-AesJournalContract {
    param([hashtable]$Paths, [hashtable]$Environment, [hashtable]$Journal)
    if ($Journal['__AesCorrupt'] -or $Journal['schemaVersion'] -ne 1 -or $Journal['operationId'] -notmatch '^[a-f0-9]{32}$' -or
        $Journal['operation'] -notin @('Install', 'Restore') -or $Journal['targetPath'] -ne $Environment.TargetPath -or
        (Get-AesJournalOutputHash $Journal) -notmatch '^[a-f0-9]{64}$') { return $false }
    $id = $Journal.operationId
    $status = [string]$Journal['status']
    if ($status -in @('PendingInstall', 'PendingRestore', 'Cancelling') -and -not $Journal['stagePath']) { return $false }
    if ($status -like 'Pending*' -and $status -ne ('Pending' + $Journal.operation)) { return $false }
    if ($Journal['stagePath'] -and $Journal.stagePath -ne (Join-Path $Paths.StageDirectory "seguiemj.$id.ttf")) { return $false }
    if ($Journal['anchorPath'] -and $Journal.anchorPath -ne (Join-Path $Paths.AnchorDirectory "old-inode-$id.ttf")) { return $false }
    return (-not $Journal['finalizerTaskName'] -or $Journal.finalizerTaskName -eq (Get-AesFinalizerTaskName $id))
}

function Test-AesFinalizedRecord {
    param([hashtable]$Journal, [hashtable]$Persistent)
    if ($null -eq $Persistent -or $Persistent['__AesCorrupt'] -or $Persistent['schemaVersion'] -ne 1 -or $Persistent['operationId'] -ne $Journal.operationId -or
        [string]::IsNullOrWhiteSpace([string]$Persistent['finalizedUtc'])) { return $false }
    if ($Persistent['status'] -in @('NotApplied', 'Cancelled')) { return $true }
    if ($Journal.operation -eq 'Restore') { return $Persistent['status'] -eq 'Original' }
    $outputHash = if ($Persistent['installedOutputHash']) { $Persistent.installedOutputHash } else { $Persistent['outputHash'] }
    return ($Persistent['status'] -eq 'Installed' -and $outputHash -eq (Get-AesJournalOutputHash $Journal))
}

function New-AesBaseState {
    param(
        [hashtable]$Environment, [string]$Status = 'Unknown', [string]$Reason = '',
        [hashtable]$Paths = (Get-AesPaths $Environment),
        [hashtable]$Backup = (Test-AesBackupMetadata $Paths $Environment),
        $CurrentHash = (Get-AesHash $Environment.TargetPath)
    )
    $support = Test-AesSupported $Environment
    return @{
        Supported = [bool]$support.Supported; Reason = if ($Reason) { $Reason } elseif (-not $support.Supported) { $support.Reason } else { '' }
        WindowsVersion = $Environment.WindowsVersion; Build = $Environment.Build; Architecture = $Environment.Architecture; IsElevated = $Environment.IsElevated
        Status = $Status; CurrentFont = $Environment.TargetPath; CurrentHash = $currentHash
        OriginalFont = if ($backup.Exists) { $paths.BackupFont } else { $Environment.TargetPath }
        BackupExists = [bool]$backup.Exists; BackupValid = [bool]$backup.Valid; BackupStatus = if ($backup.Valid) { 'TrustedOriginalBackup' } elseif ($backup.Exists) { 'BackupInvalid' } else { 'NotCreated' }; BackupReason = [string]$backup.Reason; BackupPath = if ($backup.Exists) { $paths.BackupFont } else { $null }
        InstallationMode = 'Unknown'; RenderVerificationPending = $false; RestartRequired = $false; Operation = $null; Message = $Reason
        OperationId = $null; PendingOutputHash = $null
        DiagnosticCode = $null; OriginalHash = $null; RecordedOutputHash = $null; FontRegistryValue = $null; FontOwner = $null
        VerificationPassed = $false; VerificationReason = ''
    }
}

function Set-AesStateIdentityEvidence {
    param([hashtable]$State, $Identity)
    if ($null -eq $Identity) { return }
    $State.FontRegistryValue = Get-AesMemberValue $Identity 'FontRegistryValue'
    if ($null -eq $State.FontRegistryValue) {
        $registry = Get-AesMemberValue $Identity 'Registry'
        $State.FontRegistryValue = Get-AesMemberValue $registry 'Value'
    }
    $State.FontOwner = Get-AesMemberValue $Identity 'FontOwner'
}

function Set-AesExternalDriftDiagnostics {
    param(
        [hashtable]$State,
        $BackupInfo,
        [string]$OriginalHash,
        [string]$RecordedOutputHash,
        $Identity,
        [string]$IdentityError = ''
    )
    # Without a valid original backup this is a warning state, not an install
    # veto.  Modified bytes remain untrusted until the caller explicitly opts
    # in to replacing them without a restorable Windows-original backup.
    $State.Status = if ([bool](Get-AesMemberValue $BackupInfo 'Valid' $false)) { 'ExternalDrift' } else { 'NoTrustedOriginalBackup' }
    $State.OriginalHash = $OriginalHash
    $State.RecordedOutputHash = $RecordedOutputHash
    Set-AesStateIdentityEvidence $State $Identity
    $currentHash = [string]$State.CurrentHash
    if ($currentHash -notmatch '^[a-f0-9]{64}$') {
        $State.DiagnosticCode = 'FontMissing'
        $State.Reason = "The Segoe UI Emoji target '$($State.CurrentFont)' is missing or unreadable; no SHA-256 can be compared."
        return
    }
    if ([bool](Get-AesMemberValue $BackupInfo 'Valid' $false)) {
        if ($RecordedOutputHash -match '^[a-fA-F0-9]{64}$') {
            $State.DiagnosticCode = 'FontBytesChanged'
            $State.Reason = "Current font SHA-256 '$currentHash' differs from verified original backup '$OriginalHash' and recorded transaction output '$RecordedOutputHash'."
        } else {
            $State.DiagnosticCode = 'MissingInstallRecord'
            $State.Reason = "Current font SHA-256 '$currentHash' differs from verified original backup '$OriginalHash', and state.json has no valid installed output hash."
        }
        return
    }
    if ([bool](Get-AesMemberValue $Identity 'KnownPinnedAppleOutput' $false) -or $currentHash -eq $script:AesExpectedAppleSourceHash -or ($RecordedOutputHash -match '^[a-fA-F0-9]{64}$' -and $currentHash -eq $RecordedOutputHash.ToLowerInvariant())) {
        $State.DiagnosticCode = 'MissingOriginalBackup'
        $State.Reason = "Current font SHA-256 '$currentHash' is a known or recorded replacement, but no verified original backup exists."
        return
    }
    if ($null -ne $Identity) {
        if (-not [bool](Get-AesMemberValue $Identity 'OwnerTrustedInstaller' $false)) {
            $State.DiagnosticCode = 'NativeOwnerUnrecognized'
            $owner = [string](Get-AesMemberValue $Identity 'FontOwner')
            $State.Reason = "Current font SHA-256 '$currentHash' has owner '$owner', not TrustedInstaller; no verified original backup or output record exists."
            return
        }
        if (-not [bool](Get-AesMemberValue $Identity 'MappingRetained' $false)) {
            $State.DiagnosticCode = 'NativeRegistrationMismatch'
            $mappingReason = [string](Get-AesMemberValue $Identity 'MappingReason')
            $State.Reason = "Current font SHA-256 '$currentHash' cannot establish a native baseline: $mappingReason"
            return
        }
    }
    $State.DiagnosticCode = 'MissingOriginalBackup'
    $suffix = if ($IdentityError) { " Source identity inspection failed: $IdentityError" } else { '' }
    $State.Reason = "Current font SHA-256 '$currentHash' has no verified original backup or recorded output.$suffix"
}

function Get-AesStateSnapshot {
    param([hashtable]$Environment, [hashtable]$Paths)
    $backup = Test-AesBackupMetadata $Paths $Environment
    $state = New-AesBaseState $Environment -Paths $Paths -Backup $backup
    $snapshot = @{ State = $state; Backup = $backup; Persistent = $null; Journal = $null; Identity = $null; ExpectedSddl = '' }
    if (-not $state.Supported) { $state.Status = 'Unsupported'; return $snapshot }

    $journal = Read-AesJson $Paths.Journal
    $persistent = Read-AesJson $Paths.State
    $snapshot.Journal = $journal; $snapshot.Persistent = $persistent
    $originalHash = if ($backup.Valid) { [string]$backup.Metadata.originalHash } else { $null }
    $outputHash = [string](Get-AesMemberValue $persistent 'installedOutputHash')
    if (-not $outputHash) { $outputHash = [string](Get-AesMemberValue $persistent 'outputHash') }
    $state.OriginalHash = $originalHash; $state.RecordedOutputHash = $outputHash
    if (-not $backup.Valid) {
        $record = if ($null -ne $journal) { $journal } else { $persistent }
        if ((Get-AesMemberValue $record 'backupStatus') -eq 'BackupSkipped') {
            $state.BackupStatus = 'BackupSkipped'; $state.BackupReason = [string](Get-AesMemberValue $record 'backupReason')
        }
    }

    if ($null -ne $journal) {
        if (-not (Test-AesJournalContract $Paths $Environment $journal)) {
            $state.Status = 'InterruptedTransaction'; $state.DiagnosticCode = 'JournalCorrupt'
            $state.Reason = 'Transaction journal is corrupt or does not identify the exact transaction.'
            return $snapshot
        }
        $stage = [string]$journal['stagePath']
        $anchor = [string]$journal['anchorPath']
        $queued = $stage -and (Test-AesPendingPair (Get-AesPendingEntries) $stage $Environment.TargetPath)
        $finalized = Test-AesFinalizedRecord $journal $persistent
        $state.OperationId = $journal.operationId
        $state.Operation = $journal.operation
        $state.PendingOutputHash = Get-AesJournalOutputHash $journal
        $state.InstallationMode = Get-AesInstallationMode $journal
        $cancelling = $journal['status'] -eq 'Cancelling' -and (-not $finalized -or $persistent.status -eq 'Cancelled')
        $anchorPresent = $anchor -and (Test-Path -LiteralPath $anchor)
        if ($cancelling -and -not $queued -and -not $finalized -and $anchorPresent -and $stage -and
            -not (Test-Path -LiteralPath $stage) -and $state.CurrentHash -eq $state.PendingOutputHash -and
            -not (Test-AesSameFile $anchor $Environment.TargetPath)) { $cancelling = $false }
        if ($cancelling -and ($queued -or -not $finalized -or ($stage -and (Test-Path -LiteralPath $stage)))) {
            $state.Status = 'Cancelling'; $state.RestartRequired = $queued
            $state.Reason = 'Cancellation cleanup is incomplete. Retry cancellation to finish it.'
            return $snapshot
        }
        if ($queued) {
            $state.Status = 'Pending' + $journal.operation; $state.RestartRequired = $true
            return $snapshot
        }

        # The boot pair can disappear before the SYSTEM task restores either ACL.
        $taskPresent = $false
        if (-not $anchorPresent) {
            try { $taskPresent = Test-AesFinalizerRegistered ([string]$journal['finalizerTaskName']) }
            catch {
                $state.Status = if ($cancelling) { 'Cancelling' } else { 'Finalizing' }
                $state.Reason = "Startup finalizer registration could not be verified: $($_.Exception.Message)"
                return $snapshot
            }
        }
        if ($anchorPresent -or $taskPresent) {
            $state.Status = if ($cancelling) { 'Cancelling' } else { 'Finalizing' }
            $state.Reason = if ($state.Status -eq 'Cancelling') { 'Cancellation cleanup is incomplete. Retry cancellation to finish it.' } else { 'Startup finalizer has not finished restoring permissions and cleaning up the transaction.' }
            return $snapshot
        }
        if (-not $finalized) {
            $state.Status = 'InterruptedTransaction'; $state.DiagnosticCode = 'TransactionIncomplete'
            $state.Reason = 'Transaction journal has no exact queued operation or completed finalizer record.'
            return $snapshot
        }
        $state.Operation = $null; $state.PendingOutputHash = $null; $state.InstallationMode = 'Unknown'
        if (-not $originalHash -and $journal.operation -eq 'Restore' -and $persistent.status -eq 'Original') {
            $originalHash = Get-AesJournalOutputHash $journal
            $state.OriginalHash = $originalHash
        }
    } elseif ($null -ne $persistent -and ($persistent['__AesCorrupt'] -or $persistent['schemaVersion'] -ne 1 -or $persistent['pendingOperation'] -or $persistent['status'] -in @('PendingInstall', 'PendingRestore', 'PreparingInstall', 'PreparingRestore', 'Cancelling'))) {
        $state.Status = 'InterruptedTransaction'; $state.DiagnosticCode = 'StateIncomplete'
        $state.Reason = 'Transaction state is corrupt or records an operation without its journal.'
        return $snapshot
    }

    $identityError = ''
    $knownRecordedOutput = ($outputHash -match '^[a-f0-9]{64}$' -and $state.CurrentHash -eq $outputHash)
    if (-not $originalHash -and -not $knownRecordedOutput -and $state.CurrentHash -ne $script:AesExpectedAppleSourceHash) {
        try {
            $snapshot.Identity = Get-AesMicrosoftSourceIdentity $Environment $state.CurrentHash
            Set-AesStateIdentityEvidence $state $snapshot.Identity
            if ($snapshot.Identity.Accepted) { $originalHash = [string]$snapshot.Identity.Hash; $state.OriginalHash = $originalHash }
        } catch { $identityError = $_.Exception.Message }
    }
    if ($originalHash -and $state.CurrentHash -eq $originalHash) {
        $state.Status = if ($backup.Valid) { 'OriginalWithBackup' } elseif ($backup.Exists) { 'NoTrustedOriginalBackup' } else { 'Original' }
        $state.InstallationMode = 'Original'
        $snapshot.ExpectedSddl = if ($backup.Valid) { [string]$backup.Metadata.originalSddl } elseif ($null -ne $snapshot.Identity) { [string]$snapshot.Identity.Sddl } else { [string]$persistent['outputSddl'] }
    } elseif ($knownRecordedOutput) {
        $state.Status = 'Installed'
        $state.InstallationMode = Get-AesInstallationMode $persistent $outputHash 'Installed'
        $state.RenderVerificationPending = ($state.InstallationMode -eq 'Built')
        foreach ($record in @($persistent, $journal)) {
            foreach ($name in @('outputSddl', 'transactionSddl', 'originalSddl')) {
                $snapshot.ExpectedSddl = [string](Get-AesMemberValue $record $name)
                if ($snapshot.ExpectedSddl) { break }
            }
            if ($snapshot.ExpectedSddl) { break }
        }
        if (-not $snapshot.ExpectedSddl -and $backup.Valid) { $snapshot.ExpectedSddl = [string]$backup.Metadata.originalSddl }
    } else {
        if ($null -eq $snapshot.Identity -and -not $identityError) {
            try { $snapshot.Identity = Get-AesMicrosoftSourceIdentity $Environment $state.CurrentHash }
            catch { $identityError = $_.Exception.Message }
        }
        Set-AesExternalDriftDiagnostics $state $backup $originalHash $outputHash $snapshot.Identity $identityError
        return $snapshot
    }

    if ($snapshot.ExpectedSddl -and $null -eq $snapshot.Identity) {
        try {
            if ((Get-AesSecuritySddl $Environment.TargetPath) -ne $snapshot.ExpectedSddl) {
                throw 'Current font owner, group, or DACL does not match the recorded security descriptor.'
            }
        } catch {
            $state.Status = 'VerificationFailed'; $state.DiagnosticCode = 'FontSecurityMismatch'
            $state.Reason = $_.Exception.Message; $state.VerificationReason = $state.Reason; $state.RenderVerificationPending = $false
        }
    }
    return $snapshot
}

function Get-AesStateError {
    param([string]$Reason)
    return @{ Supported = $false; Reason = $Reason; WindowsVersion = $null; Build = $null; Architecture = $null; IsElevated = $false; Status = 'Error'; CurrentFont = $null; CurrentHash = $null; OriginalFont = $null; BackupExists = $false; BackupValid = $false; BackupStatus = 'NotCreated'; BackupReason = ''; BackupPath = $null; InstallationMode = 'Unknown'; RenderVerificationPending = $false; RestartRequired = $false; Operation = $null; OperationId = $null; PendingOutputHash = $null; Message = $Reason; VerificationPassed = $false; VerificationReason = $Reason }
}

function Get-AesSystemState {
    [CmdletBinding()]
    param()
    try {
        $environment = Get-AesEnvironment
        return (Get-AesStateSnapshot $environment (Get-AesPaths $environment)).State
    } catch { return (Get-AesStateError $_.Exception.Message) }
}

function Invoke-AesLocked {
    param([Parameter(Mandatory = $true)][scriptblock]$Action)
    $mutex = $null; $owned = $false
    try {
        $mutexName = Get-AesMemberValue $script:AesTestBackend 'MutexName' $script:AesMutexName
        $mutex = New-Object System.Threading.Mutex($false, $mutexName)
        try { $owned = $mutex.WaitOne([TimeSpan]::FromSeconds(15)) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { throw 'Another AppleEmojiSwitcher transaction is in progress.' }
        return & $Action
    } finally {
        if ($owned -and $null -ne $mutex) { $mutex.ReleaseMutex() }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}

function Get-AesMutationFailure {
    param([hashtable]$Environment)
    $support = Test-AesSupported $Environment
    if (-not $support.Supported) { return $support.Reason }
    if (-not $Environment.IsElevated) { return 'Administrator elevation is required for a system transaction.' }
    return $null
}

function Get-AesTransactionConflict {
    param([hashtable]$State, [string]$RequestedOperation)
    if ($State.Status -in @('Finalizing', 'Cancelling', 'VerificationFailed')) { return $State }
    if ($State.Status -eq 'InterruptedTransaction') { $State.Status = 'Failed'; return $State }
    if ($State.RestartRequired) {
        if ($State.Operation -ne $RequestedOperation) {
            $State.Status = 'Failed'; $State.DiagnosticCode = 'OppositePendingOperation'
            $State.Reason = "A $($State.Operation) operation is already queued. Cancel it or let it finish before requesting $RequestedOperation."
        }
        return $State
    }
    return $null
}

function Set-AesQueuedState {
    param([hashtable]$State, [hashtable]$Paths, [hashtable]$Journal, [string]$InstalledOutputHash)
    $State.Status = 'Pending' + $Journal.operation; $State.Operation = $Journal.operation
    $State.OperationId = $Journal.operationId; $State.PendingOutputHash = $Journal.pendingOutputHash; $State.RecordedOutputHash = $InstalledOutputHash
    $State.RestartRequired = $true; $State.InstallationMode = $Journal.installationMode; $State.RenderVerificationPending = $false
    $State.Reason = ''; $State.Message = ''; $State.DiagnosticCode = $null
    $State.BackupStatus = $Journal.backupStatus; $State.BackupReason = $Journal.backupReason
    if ($Journal.backupStatus -eq 'TrustedOriginalBackup') {
        $State.BackupExists = $true; $State.BackupValid = $true; $State.BackupPath = $Paths.BackupFont; $State.OriginalFont = $Paths.BackupFont
        $State.OriginalHash = $Journal.originalHash
    }
    return $State
}

function New-AesBackup {
    param([hashtable]$Paths, [hashtable]$Environment, [hashtable]$Journal, [hashtable]$SourceIdentity)
    if ((Test-Path -LiteralPath $Paths.BackupFont) -or (Test-Path -LiteralPath $Paths.BackupMetadata)) { throw 'A backup already exists and will not be overwritten.' }
    if (-not [bool]$SourceIdentity.Accepted) { throw 'The current Segoe UI Emoji source is not a verified Microsoft/TrustedInstaller baseline.' }
    $originalHash = [string]$SourceIdentity.Hash
    $originalSddl = [string]$SourceIdentity.Sddl
    $registry = $SourceIdentity.Registry
    $Journal.originalHash = $originalHash; $Journal.originalSddl = $originalSddl; $Journal.fontRegistry = $registry; $Journal.status = 'BackingUp'
    Write-AesJson $Paths.Journal $Journal $Paths.Root
    try { Invoke-AesCopy $Environment.TargetPath $Paths.BackupFont }
    catch {
        $Journal.targetSecurityChanged = $true; Write-AesJson $Paths.Journal $Journal $Paths.Root
        try {
            $grantedOriginal = Grant-AesTargetTemporaryAccess $Environment.TargetPath
            if ($grantedOriginal -ne $originalSddl) { throw 'Target security changed before backup and no longer matches the captured descriptor.' }
            Invoke-AesCopy $Environment.TargetPath $Paths.BackupFont
        } finally {
            Set-AesSecuritySddl $Environment.TargetPath $originalSddl
            $Journal.targetSecurityChanged = $false; Write-AesJson $Paths.Journal $Journal $Paths.Root
        }
    }
    if ((Get-AesHash $Paths.BackupFont) -ne $originalHash) { throw 'Backup byte verification failed.' }
    $metadata = @{ schemaVersion = 1; originalHash = $originalHash; originalSddl = $originalSddl; originalOwnerAndAclSddl = $originalSddl; fontRegistry = $registry; targetPath = $Environment.TargetPath; build = $Environment.Build; windowsVersion = $Environment.WindowsVersion; sourceIdentity = $SourceIdentity; createdUtc = [DateTime]::UtcNow.ToString('o'); operationId = $Journal.operationId }
    Write-AesJson $Paths.BackupMetadata $metadata $Paths.Root
    return $metadata
}

function New-AesStageFont {
    param([string]$Source, [hashtable]$Paths, [hashtable]$Journal)
    $stage = Join-Path $Paths.StageDirectory ("seguiemj." + $Journal.operationId + '.ttf')
    if (-not (Test-AesOwnedPath $stage $Paths.Root) -or (Test-Path -LiteralPath $stage)) { throw 'Unsafe or colliding staging path.' }
    try {
        $copyHook = Get-AesMemberValue $script:AesTestBackend 'CopyFile'
        if ($null -ne $copyHook) {
            & $copyHook $Source $stage
            Protect-AesTransactionFile $stage
        } else {
            (Get-AesNative)::CopyProtectedStageFont($Source, $stage)
        }
        # The candidate was approved before this transaction began.  Comparing
        # only stage and source here would accept a source file that changed
        # during copying, so always bind the staged bytes to the journaled hash.
        if ((Get-AesHash $stage) -ne $Journal.pendingOutputHash) { throw 'Staged font bytes no longer match the approved transaction hash.' }
        $Journal.stagePath = $stage; Write-AesJson $Paths.Journal $Journal $Paths.Root
        return $stage
    } catch { Remove-AesOwnedFile $stage $Paths; throw }
}

function Invoke-AesInstallRollback {
    param([hashtable]$Context, [hashtable]$Paths, [hashtable]$Environment, [hashtable]$Snapshot)
    if (-not $Context.ownsJournal) { return }
    $journal = $Context.journal
    if ($journal['finalizerTaskName']) {
        # The verified original is retained once boot preparation has begun.
        [void](Complete-AesCancellation $Paths $Environment $journal $Snapshot)
        return
    }

    if ($Context.targetSecurityChanged -or $journal['anchorCreating']) {
        Set-AesSecuritySddl $Environment.TargetPath $journal.transactionSddl
        if ((Get-AesSecuritySddl $Environment.TargetPath) -ne $journal.transactionSddl) { throw 'Rollback could not restore the captured owner, group, or DACL.' }
    }
    if ($Context.stagePath) { Remove-AesOwnedFile $Context.stagePath $Paths }
    if ($journal['anchorPath']) { Remove-AesOwnedFile $journal.anchorPath $Paths }
    if ($Context.createdBackup) {
        Remove-AesOwnedFile $Paths.BackupFont $Paths
        Remove-AesOwnedFile $Paths.BackupMetadata $Paths
    }
    Remove-AesOwnedFile $Paths.Journal $Paths
}

function Install-AesFont {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FontPath,
        [Parameter(ParameterSetName = 'Built', Mandatory = $true)][string]$ReportPath,
        [Parameter(ParameterSetName = 'Pinned', Mandatory = $true)][switch]$PinnedApple,
        [switch]$AllowNoOriginalBackup
    )
    # $PSCmdlet is not reliably retained through the mutex callback's dynamic
    # scope on Windows PowerShell 5.1.  Capture the selected set before it.
    $requestedParameterSet = $PSCmdlet.ParameterSetName
    return Invoke-AesLocked {
        $environment = Get-AesEnvironment; $paths = Get-AesPaths $environment
        $failure = Get-AesMutationFailure $environment
        if ($failure) { $result = New-AesBaseState $environment 'Denied' $failure; return $result }
        $context = @{ createdBackup = $false; stagePath = $null; targetSecurityChanged = $false; journal = $null; ownsJournal = $false }
        $snapshot = $null
        $consentRequired = $false
        $backupSkipReason = ''
        try {
            Ensure-AesDirectories $paths -ExistingOnly
            $snapshot = Get-AesStateSnapshot $environment $paths
            $knownState = $snapshot.State
            $conflict = Get-AesTransactionConflict $knownState 'Install'
            if ($null -ne $conflict) { return $conflict }
            if ($knownState.Status -eq 'Installed') { return $knownState }

            $source = [System.IO.Path]::GetFullPath($FontPath)
            if (-not (Test-Path -LiteralPath $source -PathType Leaf) -or [System.IO.Path]::GetExtension($source).ToLowerInvariant() -ne '.ttf') { throw 'FontPath must name an existing .ttf file.' }
            if ($source.Equals($environment.TargetPath, [StringComparison]::OrdinalIgnoreCase)) { throw 'The replacement font cannot be the system target.' }
            $currentHash = $knownState.CurrentHash
            if ($currentHash -notmatch '^[a-fA-F0-9]{64}$') { throw 'The current Segoe UI Emoji target is missing or unreadable; a safe boot-time replacement cannot be prepared.' }
            $transactionSddl = Get-AesSecuritySddl $environment.TargetPath
            if ([string]::IsNullOrWhiteSpace($transactionSddl)) { throw 'The current Segoe UI Emoji security descriptor could not be captured.' }
            $installationMode = if ($requestedParameterSet -eq 'Pinned') { 'Pinned' } else { 'Built' }
            # Pinned mode never takes a caller-supplied report as authority.  It
            # accepts exactly one release byte stream, before any backup, queue,
            # ACL, or transaction-directory mutation is attempted.
            $sourceHash = if ($installationMode -eq 'Pinned') { Test-AesPinnedAppleAsset $source } else { Get-AesHash $source }
            $existing = $snapshot.Backup
            $metadata = $null
            $identity = $snapshot.Identity
            if ($existing.Valid) {
                $metadata = $existing.Metadata
            } else {
                if ($existing.Exists) {
                    $backupSkipReason = "Existing original backup is invalid and will not be overwritten: $($existing.Reason)"
                } else {
                    $recordedOutputHash = $knownState.RecordedOutputHash
                    if ($currentHash -eq $script:AesExpectedAppleSourceHash -or ($recordedOutputHash -match '^[a-fA-F0-9]{64}$' -and $currentHash -eq $recordedOutputHash.ToLowerInvariant())) {
                        $backupSkipReason = 'The current font is a known or recorded replacement and will not be treated as a Windows-original backup source.'
                    } else {
                        if ($null -ne $identity -and [bool]$identity.Accepted) {
                            if ($currentHash -ne [string]$identity.Hash) { throw 'The current target changed during baseline inspection.' }
                        } else {
                            $backupSkipReason = 'The current Segoe UI Emoji font is modified or cannot be confirmed as a Windows-original baseline.'
                        }
                    }
                }
            }
            if ($installationMode -eq 'Built') { [void](Read-AesCoverageReport $ReportPath $sourceHash $currentHash) }
            Ensure-AesDirectories $paths
            [void](Clear-AesOrphanedStagePendingPairs $paths $environment)
            $operationId = [guid]::NewGuid().ToString('N')
            $journal = @{ schemaVersion = 1; operationId = $operationId; operation = 'Install'; status = 'PreparingInstall'; targetPath = $environment.TargetPath; targetHash = $currentHash; transactionSddl = $transactionSddl; outputSddl = $transactionSddl; stagePath = $null; originalHash = $knownState.OriginalHash; pendingOutputHash = $sourceHash; outputHash = $sourceHash; installationMode = $installationMode; backupStatus = if ($existing.Valid) { 'TrustedOriginalBackup' } else { 'NotCreated' }; backupReason = ''; renderVerificationPending = ($installationMode -eq 'Built'); targetSecurityChanged = $false; createdUtc = [DateTime]::UtcNow.ToString('o') }
            $context.journal = $journal
            Write-AesJson $paths.Journal $journal $paths.Root
            $context.ownsJournal = $true
            if (-not $existing.Exists -and $null -ne $identity -and [bool]$identity.Accepted) {
                # Mark ownership before copying so a failed metadata write cannot
                # leave a partial newly-created backup behind.
                $context.createdBackup = $true
                $context.targetSecurityChanged = $true
                try {
                    $metadata = New-AesBackup $paths $environment $journal $identity
                    $journal.backupStatus = 'TrustedOriginalBackup'; $journal.backupReason = ''
                    Write-AesJson $paths.Journal $journal $paths.Root
                    $context.targetSecurityChanged = $false
                }
                catch {
                    $backupSkipReason = "A trusted original backup could not be created: $($_.Exception.Message)"
                    try {
                        # Do not continue with a half-created backup or a
                        # temporary ACL grant.  These files were absent before
                        # this invocation, so only they are safe to remove.
                        Set-AesSecuritySddl $environment.TargetPath $transactionSddl
                        if ((Get-AesSecuritySddl $environment.TargetPath) -ne $transactionSddl) { throw 'Target SDDL did not restore after backup failure.' }
                        Remove-AesOwnedFile $paths.BackupFont $paths
                        Remove-AesOwnedFile $paths.BackupMetadata $paths
                        if ((Test-Path -LiteralPath $paths.BackupFont -PathType Leaf) -or (Test-Path -LiteralPath $paths.BackupMetadata -PathType Leaf)) { throw 'Partial backup files could not be removed.' }
                        $journal.targetSecurityChanged = $false; Write-AesJson $paths.Journal $journal $paths.Root
                        $context.createdBackup = $false; $context.targetSecurityChanged = $false
                    } catch { throw "Trusted backup creation failed and its rollback could not be completed: $($_.Exception.Message)" }
                }
            }
            if ($null -eq $metadata) {
                if (-not $AllowNoOriginalBackup) {
                    $consentRequired = $true
                    throw "No trusted Windows-original backup is available. Confirm replacement without backup by using AllowNoOriginalBackup. $backupSkipReason"
                }
                $journal.backupStatus = 'BackupSkipped'; $journal.backupReason = $backupSkipReason
                if ([string]::IsNullOrWhiteSpace([string]$journal.backupReason)) { $journal.backupReason = 'No trusted Windows-original backup is available.' }
                Write-AesJson $paths.Journal $journal $paths.Root
            }
            $context.stagePath = New-AesStageFont $source $paths $journal
            Prepare-AesBootReplacement $paths $environment $journal
            $journal.status = 'PendingInstall'; Write-AesJson $paths.Journal $journal $paths.Root
            Write-AesJson $paths.State @{ schemaVersion = 1; status = 'PendingInstall'; installedOutputHash = $sourceHash; pendingOutputHash = $sourceHash; pendingOperation = 'Install'; installationMode = $installationMode; pendingInstallationMode = $installationMode; backupStatus = [string]$journal.backupStatus; backupReason = [string]$journal.backupReason; transactionSddl = $transactionSddl; outputSddl = $transactionSddl; renderVerificationPending = ($installationMode -eq 'Built'); operationId = $operationId; updatedUtc = [DateTime]::UtcNow.ToString('o') } $paths.Root
            return (Set-AesQueuedState $knownState $paths $journal $sourceHash)
        } catch {
            $reason = $_.Exception.Message
            try { Invoke-AesInstallRollback $context $paths $environment $snapshot }
            catch { return (New-AesBaseState $environment 'Failed' "$reason Rollback is incomplete: $($_.Exception.Message)") }
            if ($consentRequired) {
                $result = New-AesBaseState $environment 'ConfirmationRequired' $reason
                $result.BackupValid = $false; $result.BackupReason = $backupSkipReason
                return $result
            }
            return (New-AesBaseState $environment 'Failed' $reason)
        }
    }
}

function Restore-AesFont {
    [CmdletBinding()]
    param()
    return Invoke-AesLocked {
        $environment = Get-AesEnvironment; $paths = Get-AesPaths $environment
        $failure = Get-AesMutationFailure $environment
        if ($failure) { return (New-AesBaseState $environment 'Denied' $failure) }
        $context = @{ createdBackup = $false; stagePath = $null; targetSecurityChanged = $false; journal = $null; ownsJournal = $false }
        $snapshot = $null
        try {
            Ensure-AesDirectories $paths -ExistingOnly
            $snapshot = Get-AesStateSnapshot $environment $paths
            $knownState = $snapshot.State
            $conflict = Get-AesTransactionConflict $knownState 'Restore'
            if ($null -ne $conflict) { return $conflict }
            if ($knownState.InstallationMode -eq 'Original') { $knownState.Status = 'Original'; return $knownState }

            $backup = $snapshot.Backup
            if (-not $backup.Valid) { throw 'A valid original backup is required before restore.' }
            if ($knownState.Status -ne 'Installed') { throw 'External font drift was detected; restore will not overwrite it.' }
            $currentHash = $knownState.CurrentHash
            $transactionSddl = Get-AesSecuritySddl $environment.TargetPath
            if ([string]::IsNullOrWhiteSpace($transactionSddl)) { throw 'The current Segoe UI Emoji security descriptor could not be captured.' }
            $installedOutputHash = $knownState.RecordedOutputHash
            $installedMode = $knownState.InstallationMode
            Ensure-AesDirectories $paths
            [void](Clear-AesOrphanedStagePendingPairs $paths $environment)
            $operationId = [guid]::NewGuid().ToString('N')
            $journal = @{ schemaVersion = 1; operationId = $operationId; operation = 'Restore'; status = 'PreparingRestore'; targetPath = $environment.TargetPath; targetHash = $currentHash; transactionSddl = $transactionSddl; outputSddl = [string]$backup.Metadata.originalSddl; stagePath = $null; originalHash = $backup.Metadata.originalHash; pendingOutputHash = $backup.Metadata.originalHash; outputHash = $backup.Metadata.originalHash; installationMode = $installedMode; pendingInstallationMode = 'Original'; backupStatus = 'TrustedOriginalBackup'; backupReason = ''; renderVerificationPending = $false; targetSecurityChanged = $false; createdUtc = [DateTime]::UtcNow.ToString('o') }
            $context.journal = $journal
            Write-AesJson $paths.Journal $journal $paths.Root
            $context.ownsJournal = $true
            $context.stagePath = New-AesStageFont $paths.BackupFont $paths $journal
            Prepare-AesBootReplacement $paths $environment $journal
            $journal.status = 'PendingRestore'; Write-AesJson $paths.Journal $journal $paths.Root
            Write-AesJson $paths.State @{ schemaVersion = 1; status = 'PendingRestore'; installedOutputHash = $installedOutputHash; pendingOutputHash = $backup.Metadata.originalHash; pendingOperation = 'Restore'; installationMode = $installedMode; pendingInstallationMode = 'Original'; backupStatus = 'TrustedOriginalBackup'; backupReason = ''; transactionSddl = $transactionSddl; outputSddl = [string]$backup.Metadata.originalSddl; renderVerificationPending = $false; operationId = $operationId; updatedUtc = [DateTime]::UtcNow.ToString('o') } $paths.Root
            return (Set-AesQueuedState $knownState $paths $journal $installedOutputHash)
        } catch {
            $reason = $_.Exception.Message
            try { Invoke-AesInstallRollback $context $paths $environment $snapshot }
            catch { return (New-AesBaseState $environment 'Failed' "$reason Rollback is incomplete: $($_.Exception.Message)") }
            return (New-AesBaseState $environment 'Failed' $reason)
        }
    }
}

function Complete-AesCancellation {
    param([hashtable]$Paths, [hashtable]$Environment, [hashtable]$Journal, [hashtable]$Snapshot)
    $state = $Snapshot.State
    $target = $environment.TargetPath; $stage = [string]$journal['stagePath']; $anchor = [string]$journal['anchorPath']
    if ($journal['status'] -ne 'Cancelling') {
        $journal.status = 'Cancelling'
        Write-AesJson $paths.Journal $journal $paths.Root
    }
    $remove = Remove-AesPendingPair (Get-AesPendingEntries) $stage $target
    if ($remove.Removed) { Set-AesPendingEntries ([string[]]$remove.Entries) }
    if (Test-AesPendingPair (Get-AesPendingEntries) $stage $target) { throw 'The exact queued operation could not be removed.' }
    $state.RestartRequired = $false

    $prior = $Snapshot.Persistent
    if (-not (Test-AesFinalizedRecord $journal $prior)) {
        if (-not $anchor -or -not (Test-Path -LiteralPath $anchor -PathType Leaf) -or (Test-AesReparsePoint $anchor)) {
            throw 'Cancellation cannot establish the identity of the original inode through its restore anchor.'
        }
        if (-not (Test-AesSameFile $anchor $target)) {
            $state.Status = 'Finalizing'; $state.Reason = 'The queued move replaced the target; the startup finalizer must finish restoring permissions.'
            return $state
        }
        $transactionSddl = [string]$journal['transactionSddl']
        if (-not $transactionSddl) { $transactionSddl = [string]$journal['originalSddl'] }
        if (-not $transactionSddl) { throw 'Cancellation has no captured owner, group, or DACL for the original inode.' }
        if ((Get-AesSecuritySddl $target) -ne $transactionSddl) {
            Set-AesSecuritySddl $target $transactionSddl
            if ((Get-AesSecuritySddl $target) -ne $transactionSddl) { throw 'Cancellation could not restore the captured owner, group, or DACL.' }
        }

        if ($null -eq $prior -or $prior['__AesCorrupt']) { $prior = @{} }
        $prior.schemaVersion = 1; $prior.status = 'Cancelled'; $prior.operationId = $journal.operationId
        $prior.pendingOutputHash = $null; $prior.pendingOperation = $null; $prior.pendingInstallationMode = $null
        $prior.updatedUtc = [DateTime]::UtcNow.ToString('o'); $prior.finalizedUtc = $prior.updatedUtc
        $prior.backupStatus = [string]$journal['backupStatus']; $prior.backupReason = [string]$journal['backupReason']
        $prior.transactionSddl = $transactionSddl; $prior.outputSddl = $transactionSddl
        if ($journal.operation -eq 'Install') {
            $prior.installedOutputHash = $null; $prior.Remove('outputHash')
            $prior.installationMode = 'Original'; $prior.renderVerificationPending = $false
        } else {
            if (-not $prior['installedOutputHash']) { $prior.installedOutputHash = $state.RecordedOutputHash }
            $prior.installationMode = Get-AesInstallationMode $journal $prior.installedOutputHash 'Installed'
            $prior.renderVerificationPending = ($prior.installationMode -eq 'Built')
        }
        Write-AesJson $paths.State $prior $paths.Root
    }

    # The same durable record covers a retry after either file was removed.
    if ($stage) { Remove-AesOwnedFile $stage $paths }
    if ($anchor) { Remove-AesOwnedFile $anchor $paths }
    Remove-AesFinalizer $journal
    $state.Status = 'Cancelled'; $state.Reason = ''; $state.PendingOutputHash = $null
    return $state
}

function Undo-AesPendingOperation {
    [CmdletBinding()]
    param()
    return Invoke-AesLocked {
        $environment = Get-AesEnvironment; $paths = Get-AesPaths $environment
        $failure = Get-AesMutationFailure $environment
        if ($failure) { return (New-AesBaseState $environment 'Denied' $failure) }
        $state = $null
        try {
            Ensure-AesDirectories $paths -ExistingOnly
            $snapshot = Get-AesStateSnapshot $environment $paths
            $state = $snapshot.State; $journal = $snapshot.Journal
            if ($null -eq $journal -and $state.Status -ne 'InterruptedTransaction') {
                $orphanedPairs = Clear-AesOrphanedStagePendingPairs $paths $environment
                $state.Status = if ($orphanedPairs -gt 0) { 'Cancelled' } else { 'NoPendingOperation' }
                $state.Reason = if ($orphanedPairs -gt 0) { 'Removed orphaned AppleEmojiSwitcher boot replacement entries.' } else { '' }
                return $state
            }
            if ($state.Status -in @('InterruptedTransaction', 'Finalizing', 'VerificationFailed')) { return $state }
            if ($state.Status -notin @('PendingInstall', 'PendingRestore', 'Cancelling')) {
                $state.Status = 'NoPendingOperation'; $state.Reason = ''
                return $state
            }

            return (Complete-AesCancellation $paths $environment $journal $snapshot)
        } catch {
            if ($null -eq $state) { return (New-AesBaseState $environment 'Failed' $_.Exception.Message) }
            $state.Status = 'Failed'; $state.Reason = $_.Exception.Message
            return $state
        }
    }
}

function Verify-AesInstallation {
    [CmdletBinding()]
    param()
    try {
        $environment = Get-AesEnvironment
        $snapshot = Get-AesStateSnapshot $environment (Get-AesPaths $environment)
    } catch { return (Get-AesStateError $_.Exception.Message) }

    $result = $snapshot.State
    try {
        if (-not $result.Supported) { throw $result.Reason }
        if ($result.Status -in @('PendingInstall', 'PendingRestore')) { throw 'A boot-time operation is still pending; restart before verifying the installed font.' }
        if ($result.Status -notin @('Original', 'OriginalWithBackup', 'Installed')) {
            if ($result.Reason) { throw $result.Reason }
            throw "The current transaction state '$($result.Status)' cannot be verified as complete."
        }
        if (-not $snapshot.ExpectedSddl) { throw 'Font state does not contain the captured owner, group, or DACL.' }
        if ($result.Status -eq 'Installed' -and $result.InstallationMode -eq 'Pinned' -and
            ((Get-AesFileSize $environment.TargetPath) -ne $script:AesExpectedAppleSourceSize -or $result.CurrentHash -ne $script:AesExpectedAppleSourceHash)) {
            throw 'Pinned Apple installation does not match its exact approved file identity.'
        }
        $result.VerificationPassed = $true
        $result.VerificationReason = if ($result.Status -eq 'Installed' -and -not $snapshot.Backup.Valid) { 'Installed font bytes and captured transaction owner/group/DACL are verified; no Windows-original backup is available.' } else { 'Font bytes and captured owner/group/DACL state are verified.' }
    } catch { $result.VerificationReason = $_.Exception.Message }
    return $result
}

function Confirm-AesState {
    [CmdletBinding()]
    param()
    return Get-AesSystemState
}

Export-ModuleMember -Function Get-AesSystemState, Install-AesFont, Restore-AesFont, Undo-AesPendingOperation, Confirm-AesState, Verify-AesInstallation
