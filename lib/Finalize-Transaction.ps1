[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Root,
    [Parameter(Mandatory = $true)][string]$OperationId,
    [Parameter(Mandatory = $true)][string]$TaskName
)

# One-shot SYSTEM startup finalizer.  It exists only because seguiemj.ttf is
# normally hard-linked into WinSxS: its pre-boot temporary SYSTEM Delete ACE is
# an inode ACL and must be restored through the anchor after target replacement.
$ErrorActionPreference = 'Stop'

function Test-ChildPath([string]$Path, [string]$Parent) {
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullParent = [System.IO.Path]::GetFullPath($Parent).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    return $fullPath.StartsWith($fullParent + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
}

function Get-FinalizerSid($Identity) {
    if ($Identity -is [Security.Principal.SecurityIdentifier]) { return $Identity.Value }
    try { return $Identity.Translate([Security.Principal.SecurityIdentifier]).Value } catch { }
    try { return (New-Object Security.Principal.NTAccount([string]$Identity)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { throw 'ACL identity cannot be resolved.' }
}

function Assert-FinalizerTrustedPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Finalizer refused a reparse point: $Path" }
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    if ($trusted -notcontains (Get-FinalizerSid $acl.Owner)) { throw "Finalizer refused an untrusted owner: $Path" }
    $writeMask = 2 -bor 4 -bor 16 -bor 64 -bor 256 -bor 65536 -bor 262144 -bor 524288
    foreach ($rule in $acl.Access) {
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
        try { $sid = Get-FinalizerSid $rule.IdentityReference }
        catch {
            if ((([int]$rule.FileSystemRights) -band $writeMask) -ne 0) { throw "Finalizer refused an unresolved write-capable identity: $Path" }
            continue
        }
        if (($trusted -notcontains $sid) -and ((([int]$rule.FileSystemRights) -band $writeMask) -ne 0)) { throw "Finalizer refused low-privilege write access: $Path" }
    }
}

function Assert-FinalizerAnchorPath([string]$Path, [string]$Parent) {
    # The anchor is a hard link to the pre-replacement inode and intentionally
    # retains that inode's ACL.  In no-backup recovery that ACL can be unusual,
    # so trust its protected parent and exact owned name rather than blessing
    # the anchor's inherited owner/DACL.  The root and anchor directory have
    # already passed Assert-FinalizerTrustedPath above.
    if (-not (Test-ChildPath $Path $Parent) -or (Split-Path -Leaf $Path) -notmatch '^old-inode-[a-f0-9]{32}\.ttf$') { throw 'Finalizer anchor path is unsafe.' }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Finalizer refused a reparse-point anchor: $Path" }
}

function Write-FinalizerJson([string]$Path, $Value) {
    if (-not (Test-ChildPath $Path $Root)) { throw 'Finalizer refused an output outside its root.' }
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $previous = "$Path.$([guid]::NewGuid().ToString('N')).bak"
    try {
        [System.IO.File]::WriteAllText($tmp, ($Value | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
        [AppleEmojiSwitcher.NativeTransaction]::ProtectTransactionFile($tmp)
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, $previous) }
        else { [System.IO.File]::Move($tmp, $Path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Force -ErrorAction SilentlyContinue }
    }
}

function Get-FinalizerInstallationMode($Record, [string]$FallbackHash = '', [string]$Default = 'Unknown') {
    $declared = [string]$Record.installationMode
    if ($declared -in @('Original', 'Built', 'Pinned', 'Unknown')) { return $declared }
    $hash = $FallbackHash
    if ($hash -notmatch '^[a-fA-F0-9]{64}$') {
        foreach ($name in @('installedOutputHash', 'pendingOutputHash', 'outputHash')) {
            $candidate = [string]$Record.$name
            if ($candidate -match '^[a-fA-F0-9]{64}$') { $hash = $candidate; break }
        }
    }
    if ($hash -match '^[a-fA-F0-9]{64}$') {
        if ($hash.ToLowerInvariant() -eq '18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b') { return 'Pinned' }
        return 'Built'
    }
    return $Default
}

function Get-FinalizerPendingEntries {
    $key = Get-Item -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
    return [string[]]$key.GetValue('PendingFileRenameOperations', $null)
}

function Test-FinalizerBootPair([string]$Stage, [string]$Target) {
    $entries = @(Get-FinalizerPendingEntries)
    for ($index = 0; $index + 1 -lt $entries.Length; $index += 2) {
        $source = $entries[$index] -replace '^(?:\*1)?!?(?:\\\?\?\\)?', ''
        $destination = $entries[$index + 1] -replace '^(?:\*1)?!?(?:\\\?\?\\)?', ''
        if ($source -eq $Stage -and $destination -eq $Target) { return $true }
    }
    return $false
}

function Test-FinalizerSameFile([string]$First, [string]$Second) {
    return [AppleEmojiSwitcher.NativeTransaction]::IsSameFile($First, $Second)
}

function Restore-FinalizerSecurity([string]$Path, [string]$Sddl) {
    [AppleEmojiSwitcher.NativeTransaction]::SetFileSecuritySddl($Path, $Sddl)
    if ([AppleEmojiSwitcher.NativeTransaction]::GetFileSecuritySddl($Path) -ne $Sddl) { throw "Finalizer owner, group, or DACL verification failed for '$Path'." }
}

function Remove-FinalizerTask([string]$Name) {
    $service = $null; $folder = $null
    try {
        $service = New-Object -ComObject 'Schedule.Service'
        $service.Connect()
        $folder = $service.GetFolder('\')
        try { $folder.DeleteTask($Name.TrimStart('\'), 0) }
        catch {
            $failure = $_.Exception
            while ($null -ne $failure) {
                if ($failure.HResult -eq -2147024894) { return }
                $failure = $failure.InnerException
            }
            throw
        }
    } finally {
        foreach ($item in @($folder, $service)) {
            if ($null -ne $item) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($item) }
        }
    }
}

function Complete-FinalizerTransaction([string]$Root, $Journal, $Prior) {
    $stage = [string]$Journal.stagePath
    $target = [string]$Journal.targetPath
    $anchor = [string]$Journal.anchorPath
    if (Test-FinalizerBootPair $stage $target) { return }

    $pendingOutputHash = [string]$Journal.pendingOutputHash
    if (-not $pendingOutputHash) { $pendingOutputHash = [string]$Journal.outputHash }
    if ($pendingOutputHash -notmatch '^[a-f0-9]{64}$') { throw 'Finalizer journal does not contain a valid pending output hash.' }
    $operation = [string]$Journal.operation
    $completed = ($Prior.schemaVersion -eq 1 -and $Prior.operationId -eq $Journal.operationId -and $Prior.finalizedUtc -and
        ($Prior.status -in @('NotApplied', 'Cancelled') -or
            ($operation -eq 'Install' -and $Prior.status -eq 'Installed' -and $Prior.installedOutputHash -eq $pendingOutputHash) -or
            ($operation -eq 'Restore' -and $Prior.status -eq 'Original')))
    if (-not $completed) {
        if (-not (Test-Path -LiteralPath $anchor -PathType Leaf)) { throw 'Finalizer restore anchor is missing before permission restoration.' }
        $transactionSddl = [string]$Journal.transactionSddl
        if (-not $transactionSddl) { $transactionSddl = [string]$Journal.originalSddl }
        if (-not $transactionSddl) { throw 'Finalizer journal does not contain the old inode security descriptor.' }
        $outputSddl = [string]$Journal.outputSddl
        if (-not $outputSddl) { $outputSddl = $transactionSddl }

        $targetExists = Test-Path -LiteralPath $target -PathType Leaf
        $oldInodeStayed = $targetExists -and (Test-FinalizerSameFile $anchor $target)
        # The Fonts path reaches the same inode when the move did not apply.
        # After replacement only the anchor can restore the WinSxS aliases.
        $oldInodePath = if ($oldInodeStayed) { $target } else { $anchor }
        Restore-FinalizerSecurity $oldInodePath $transactionSddl
        $applied = $false
        if ($targetExists -and -not $oldInodeStayed -and -not (Test-Path -LiteralPath $stage)) {
            if (((Get-Item -LiteralPath $target -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Finalizer refused a reparse-point target.' }
            $applied = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $pendingOutputHash
            if ($applied) { Restore-FinalizerSecurity $target $outputSddl }
        }

        $status = if ($applied -and $operation -eq 'Install') { 'Installed' } elseif ($applied) { 'Original' } elseif ($oldInodeStayed -and $Journal.status -eq 'Cancelling') { 'Cancelled' } else { 'NotApplied' }
        $installedHash = if ($status -eq 'Installed') { $pendingOutputHash } elseif (-not $applied -and $operation -eq 'Restore') {
            if ($Prior.installedOutputHash) { [string]$Prior.installedOutputHash } else { [string]$Prior.outputHash }
        } else { $null }
        $mode = if ($installedHash) { Get-FinalizerInstallationMode $Journal $installedHash } else { 'Original' }
        $state = @{
            schemaVersion = 1; operationId = $Journal.operationId; status = $status
            installedOutputHash = $installedHash; pendingOutputHash = $null; pendingOperation = $null
            installationMode = $mode; pendingInstallationMode = $null
            backupStatus = [string]$Journal.backupStatus; backupReason = [string]$Journal.backupReason
            transactionSddl = $transactionSddl; outputSddl = if ($applied) { $outputSddl } else { $transactionSddl }
            finalizedUtc = [DateTime]::UtcNow.ToString('o')
            renderVerificationPending = ($mode -eq 'Built' -and [bool]$installedHash)
            reason = if ($status -eq 'NotApplied') { 'The queued boot-time move was not applied; original inode security was restored.' } else { '' }
        }
        Write-FinalizerJson (Join-Path $Root 'state.json') $state
    }

    # The checkpoint above lets the same task resume after either removal.
    [IO.File]::Delete($stage)
    [IO.File]::Delete($anchor)
    Remove-FinalizerTask $Journal.finalizerTaskName
}

$mutex = $null; $ownsLock = $false; $errorPath = $null
try {
    $expectedRoot = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) 'AppleEmojiSwitcher'
    $Root = [System.IO.Path]::GetFullPath($Root)
    if (-not $Root.Equals([System.IO.Path]::GetFullPath($expectedRoot), [StringComparison]::OrdinalIgnoreCase)) { throw 'Finalizer root is not the fixed AppleEmojiSwitcher ProgramData root.' }
    if ($OperationId -notmatch '^[a-f0-9]{32}$' -or $TaskName -ne "\AppleEmojiSwitcher-Finalize-$OperationId") { throw 'Finalizer invocation is invalid.' }

    $mutex = New-Object System.Threading.Mutex($false, 'Global\AppleEmojiSwitcher.SystemTransaction.v1')
    try { $ownsLock = $mutex.WaitOne([TimeSpan]::FromSeconds(15)) } catch [System.Threading.AbandonedMutexException] { $ownsLock = $true }
    if (-not $ownsLock) { throw 'Another AppleEmojiSwitcher transaction is in progress.' }

    $journalPath = Join-Path $Root 'journal.json'
    foreach ($path in @($Root, (Join-Path $Root 'anchor'), (Join-Path $Root 'stage'), (Join-Path $Root 'finalizer'), $journalPath, $PSCommandPath)) { Assert-FinalizerTrustedPath $path }
    $journal = Get-Content -Raw -LiteralPath $journalPath | ConvertFrom-Json -ErrorAction Stop
    if ($journal.operationId -ne $OperationId -or $journal.finalizerTaskName -ne $TaskName -or $journal.operation -notin @('Install', 'Restore')) { throw 'Finalizer invocation does not match the journal.' }

    $anchor = [string]$journal.anchorPath
    $source = [string]$journal.finalizerNativeSource
    if ($anchor -ne (Join-Path $Root "anchor\old-inode-$OperationId.ttf") -or
        $source -ne (Join-Path $Root "finalizer\NativeTransaction-$OperationId.cs") -or
        $journal.stagePath -ne (Join-Path $Root "stage\seguiemj.$OperationId.ttf")) { throw 'Finalizer journal paths do not match the transaction.' }
    if (Test-Path -LiteralPath $anchor) { Assert-FinalizerAnchorPath $anchor (Join-Path $Root 'anchor') }
    if (Test-Path -LiteralPath $journal.stagePath) { Assert-FinalizerTrustedPath $journal.stagePath }
    Assert-FinalizerTrustedPath $source
    $expectedTarget = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)) 'Fonts\seguiemj.ttf'
    if ($journal.targetPath -ne $expectedTarget) { throw 'Finalizer target is not seguiemj.ttf.' }
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne [string]$journal.finalizerNativeHash) { throw 'Finalizer native helper hash mismatch.' }
    Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($source)) -Language CSharp -ErrorAction Stop
    $errorPath = Join-Path $Root 'finalizer-error.json'

    $statePath = Join-Path $Root 'state.json'
    $prior = [pscustomobject]@{}
    if (Test-Path -LiteralPath $statePath) {
        Assert-FinalizerTrustedPath $statePath
        $prior = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json -ErrorAction Stop
        if ($prior -isnot [pscustomobject]) { throw 'Finalizer state is not a JSON object.' }
    }
    Complete-FinalizerTransaction $Root $journal $prior
} catch {
    $failure = $_
    if ($errorPath) {
        try { Write-FinalizerJson $errorPath @{ operationId = $OperationId; failedUtc = [DateTime]::UtcNow.ToString('o'); error = $failure.Exception.Message } } catch [System.IO.IOException] { }
    }
    Write-Error -ErrorRecord $failure -ErrorAction Continue
    exit 1
} finally {
    if ($ownsLock) { $mutex.ReleaseMutex() }
    if ($null -ne $mutex) { $mutex.Dispose() }
}
