[CmdletBinding()]
param()

# Isolated transaction tests.  The module's private backend seam redirects the
# target, registry value, PendingFileRenameOperations and security operations to
# a disposable temp directory.  No UAC prompt, HKLM write, or Fonts write occurs.

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot '..\lib\SystemTransaction.psm1'
$transactionModule = Import-Module $modulePath -Force -PassThru
$native = & $transactionModule { Get-AesNative }
$finalizerPath = Join-Path $PSScriptRoot '..\lib\Finalize-Transaction.ps1'
$parseErrors = $null; $tokens = $null
$finalizerAst = [System.Management.Automation.Language.Parser]::ParseFile($finalizerPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$finalizerFunctions = $finalizerAst.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] }

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ([string]$Actual -ne [string]$Expected) { throw "Assertion failed: $Message (actual '$Actual', expected '$Expected')" }
}

function Get-TestHash {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Recreate the scheduler's missing-task HRESULT without contacting the service.
$absentFinalizer, $absentDeletion = & $transactionModule {
    $ErrorActionPreference = 'Stop'
    function New-Object {
        param([string]$ComObject)
        if ($ComObject -ne 'Schedule.Service') { throw "Unexpected COM object '$ComObject'." }
        $folder = [pscustomobject]@{}
        foreach ($method in @('GetTask', 'DeleteTask')) {
            $folder | Add-Member ScriptMethod $method { throw [Runtime.InteropServices.COMException]::new('Task file not found.', -2147024894) }
        }
        $service = [pscustomobject]@{ Folder = $folder }
        $service | Add-Member ScriptMethod Connect { }
        $service | Add-Member ScriptMethod GetFolder { return $this.Folder }
        return $service
    }
    $name = '\AppleEmojiSwitcher-Finalize-' + [guid]::NewGuid().ToString('N')
    Test-AesFinalizerRegistered $name
    Invoke-AesFinalizerTask $name -Remove
}
Assert-Equal $absentFinalizer $false 'An already removed finalizer must not make strict CLI verification fail'
Assert-Equal $absentDeletion $false 'Deleting an already removed finalizer is idempotent'
$wrappedRegistryPath = Join-Path $env:WINDIR 'Fonts\seguiemj.ttf'
$convertedRegistryPath = & $transactionModule { param($value) ConvertTo-AesHashtable $value } $wrappedRegistryPath
Assert-True ($convertedRegistryPath -is [string]) 'PSObject-wrapped registry path remains a string during transaction JSON conversion'
Assert-Equal $convertedRegistryPath $wrappedRegistryPath 'transaction JSON conversion preserves a registry path string exactly'

function New-IsolatedCase {
    param([switch]$FailStage, [switch]$FailBackup, [switch]$FailQueue, [switch]$NativeMovePrefix, [switch]$TamperStage)
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("AppleEmojiSwitcher-Test-" + [guid]::NewGuid().ToString('N'))
    $targetDirectory = Join-Path $root 'fake-windows\Fonts'
    [void][System.IO.Directory]::CreateDirectory($targetDirectory)
    $target = Join-Path $targetDirectory 'seguiemj.ttf'
    $source = Join-Path $root 'candidate.ttf'
    [System.IO.File]::WriteAllBytes($target, [System.Text.Encoding]::UTF8.GetBytes('verified test Windows emoji original'))
    [System.IO.File]::WriteAllBytes($source, [System.Text.Encoding]::UTF8.GetBytes('coverage-approved replacement emoji font'))
    $originalHash = Get-TestHash $target
    $state = @{
        Pending = @('C:\\unrelated-old.tmp', 'C:\\unrelated-new.tmp', 'C:\\delete-me.tmp', ''); QueueCount = 0
        Security = @{}; TempGrantCount = 0; FailAclWrites = 0; FailTaskDeletes = 0; FinalizerTask = $null; Anchor = $null; Stage = $null
        SecurityWrites = New-Object 'System.Collections.Generic.List[string]'
    }
    $state.Security[$target] = 'O:BADG:BAD:(A;;FA;;;BA)'
    $coverage = Join-Path $root 'coverage.json'
    @{ schemaVersion = 1; status = 'passed'; sourceAppleSha256 = '18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b'; sourceWindowsSha256 = $originalHash; outputSha256 = (Get-TestHash $source); checks = @{ nativeSequenceRegression = 'passed'; sequenceRegression = 'passed'; fontStructure = 'passed'; textPresentation = 'passed'; indexedMetrics = 'passed'; nativeRenderSmoke = 'passed' } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $coverage -Encoding utf8
    $backend = @{
        Root = (Join-Path $root 'transaction-root'); TargetPath = $target; WindowsVersion = '10.0'; Build = 22631; Architecture = 'x64'; IsElevated = $true; ExpectedWindowsHash = $originalHash
        MutexName = 'Local\' + (Split-Path -Leaf $root)
        ProtectDirectory = { param($path) }
        ProtectFile = { param($path) if ($path -match '[\\/]stage[\\/]') { $state.Security[$path] = 'O:BAG:SYD:PAI(A;;FA;;;SY)(A;;FA;;;BA)(A;;0x120089;;;BU)' } }
        AssertTrustedPath = { param($path) }
        GetSecurity = { param($path) if ($state.Security.ContainsKey($path)) { return $state.Security[$path] }; return 'O:BADG:BAD:(A;;FA;;;BA)' }
        SetSecurity = {
            param($path, $sddl)
            if ($state.FailAclWrites -gt 0) { $state.FailAclWrites--; throw 'injected ACL restoration failure' }
            $state.SecurityWrites.Add($path)
            $state.Security[$path] = $sddl
            if ($state.Anchor -and [IO.File]::Exists($state.Anchor) -and [IO.File]::Exists($target) -and $native::IsSameFile($state.Anchor, $target)) {
                if ($path -eq $target) { $state.Security[$state.Anchor] = $sddl }
                elseif ($path -eq $state.Anchor) { $state.Security[$target] = $sddl }
            }
        }
        GrantTemporaryAccess = { param($path) $state.TempGrantCount++; return $state.Security[$path] }
        GrantSystemDeleteUntilReboot = { param($path) $original = $state.Security[$path]; $state.Security[$path] = 'O:BADG:BAD:(A;;SD;;;SY)'; $state.Security[$state.Anchor] = $state.Security[$path]; return $original }
        GetFontRegistry = { return @{ Path = 'HKLM:\\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = 'seguiemj.ttf'; Kind = 'String' } }
        GetMicrosoftFontSignature = { param($environment) return @{ Accepted = $true; Status = 'Valid'; SignatureType = 'Catalog'; Subject = 'CN=Microsoft Windows, O=Microsoft Corporation' } }
        GetMicrosoftSourceIdentity = { param($environment) return @{ Accepted = $true; Hash = $originalHash; Sddl = 'O:BADG:BAD:(A;;FA;;;BA)'; Registry = @{ Path = 'HKLM:\\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = 'seguiemj.ttf'; Kind = 'String' }; Build = $environment.Build; WindowsVersion = $environment.WindowsVersion } }
        GetPendingEntries = { return @($state.Pending) }
        SetPendingEntries = { param($entries) $state.Pending = @($entries) }
        QueueMove = {
            param($sourcePath, $destinationPath)
            $state.QueueCount++
            $state.Stage = $sourcePath
            if ($FailQueue) { throw 'injected queue verification failure' }
            if ($NativeMovePrefix) {
                # Actual delayed replacement entries on this Windows build
                # carry the observed *1 prefix.
                $state.Pending = @($state.Pending) + @(('*1\??\' + $sourcePath), ('*1!\??\' + $destinationPath))
            } else {
                $state.Pending = @($state.Pending) + @($sourcePath, $destinationPath)
            }
        }
        CreateRestoreAnchor = { param($anchorPath, $targetPath) $native::CreateRestoreAnchor($anchorPath, $targetPath); $state.Anchor = $anchorPath; $state.Security[$anchorPath] = $state.Security[$targetPath] }
        RegisterFinalizer = { param($paths, $journal) $state.FinalizerTask = "\AppleEmojiSwitcher-Finalize-$($journal.operationId)"; return @{ TaskName = $state.FinalizerTask; ScriptPath = (Join-Path $paths.FinalizerDirectory 'test-finalizer.ps1'); ScriptHash = ('b' * 64); NativePath = (Join-Path $paths.FinalizerDirectory 'test-native.cs'); NativeHash = ('c' * 64) } }
        RemoveFinalizer = {
            param($taskName)
            if ($state.FinalizerTask -ne $taskName) { return }
            if ([IO.File]::Exists($state.Anchor) -or [IO.File]::Exists($state.Stage)) { throw 'injected task observed unfinished file cleanup' }
            if ($state.FailTaskDeletes -gt 0) { $state.FailTaskDeletes--; throw 'injected task deletion failure' }
            $state.FinalizerTask = $null
        }
        IsFinalizerRegistered = { param($taskName) return ($state.FinalizerTask -eq $taskName) }
        CopyFile = {
            param($sourcePath, $destinationPath)
            if ($FailBackup -and $destinationPath -match '[\\/]backup[\\/]') { throw 'injected original-backup copy failure' }
            if ($FailStage -and $destinationPath -match '[\\/]stage[\\/]') { throw 'injected stage copy failure' }
            Copy-Item -LiteralPath $sourcePath -Destination $destinationPath -ErrorAction Stop
            if ($TamperStage -and $destinationPath -match '[\\/]stage[\\/]') {
                # Emulate a hostile/racy producer that changes both inputs
                # after the report has approved the original candidate bytes.
                $tampered = [System.Text.Encoding]::UTF8.GetBytes('tampered source and stage bytes')
                [System.IO.File]::WriteAllBytes($sourcePath, $tampered)
                [System.IO.File]::WriteAllBytes($destinationPath, $tampered)
            }
        }
    }
    foreach ($key in @($backend.Keys)) {
        if ($backend[$key] -is [scriptblock]) { $backend[$key] = $backend[$key].GetNewClosure() }
    }
    return @{ Root = $root; Target = $target; Source = $source; Coverage = $coverage; OriginalHash = $originalHash; State = $state; Backend = $backend }
}

function Use-IsolatedCase {
    param([hashtable]$Case)
    & $transactionModule { param($backend) Set-AesTestBackend -Backend $backend } $Case.Backend
}

function Clear-IsolatedCase {
    & $transactionModule { Clear-AesTestBackend }
}

function Set-TestPinnedIdentity {
    param([hashtable]$Case)
    $hash = Get-TestHash $Case.Source
    $size = [int64]([System.IO.FileInfo]$Case.Source).Length
    & $transactionModule { param($expectedHash, $expectedSize) $script:AesExpectedAppleSourceHash = $expectedHash; $script:AesExpectedAppleSourceSize = $expectedSize } $hash $size
}

function Reset-TestPinnedIdentity {
    & $transactionModule { $script:AesExpectedAppleSourceHash = '18e48f1785564fbf511241e0963b265057bfe742036d8543406c6ce07e48ec0b'; $script:AesExpectedAppleSourceSize = [int64]256391076 }
}

function Invoke-IsolatedBootMove {
    param([hashtable]$Case, $Journal)
    $Case.State.Pending = @($Case.State.Pending[0..3])
    [IO.File]::Delete($Case.Target)
    [IO.File]::Move($Journal.stagePath, $Case.Target)
    $Case.State.Security[$Case.Target] = $Case.State.Security[$Journal.stagePath]
}

function Invoke-IsolatedFinalizer {
    param([hashtable]$Case, $Journal)
    foreach ($definition in $finalizerFunctions) { . ([scriptblock]::Create($definition.Extent.Text)) }
    function Get-FinalizerPendingEntries { return $Case.State.Pending }
    function Restore-FinalizerSecurity([string]$Path, [string]$Sddl) { & $Case.Backend.SetSecurity $Path $Sddl }
    function Write-FinalizerJson([string]$Path, $Value) {
        & $transactionModule { param($path, $value, $root) Write-AesJson $path $value $root } $Path $Value $Case.Backend.Root
    }
    function Remove-FinalizerTask([string]$Name) { & $Case.Backend.RemoveFinalizer $Name }

    $prior = Get-Content -Raw -LiteralPath (Join-Path $Case.Backend.Root 'state.json') | ConvertFrom-Json
    Complete-FinalizerTransaction $Case.Backend.Root $Journal $prior
}

function Remove-IsolatedCase {
    param([hashtable]$Case)
    $temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    $root = [System.IO.Path]::GetFullPath($Case.Root)
    if ($root.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $root) -like 'AppleEmojiSwitcher-Test-*') {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$cases = New-Object 'System.Collections.Generic.List[hashtable]'
try {
    # Existing unrelated PendingFileRenameOperations entries must survive, while
    # the unique stage/target pair is added exactly once.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $install = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $install.Status 'PendingInstall' ("install queues a pending replacement: " + $install.Reason)
    Assert-Equal $case.State.QueueCount 1 'one MoveFileEx-equivalent queue call'
    Assert-Equal $case.State.Pending[0] 'C:\\unrelated-old.tmp' 'first unrelated source is retained'
    Assert-Equal $case.State.Pending[1] 'C:\\unrelated-new.tmp' 'first unrelated destination is retained'
    Assert-Equal $case.State.Pending[2] 'C:\\delete-me.tmp' 'unrelated deletion source is retained'
    Assert-Equal $case.State.Pending[3] '' 'unrelated deletion destination is retained'
    $trustedBackupJournal = Get-Content -Raw -LiteralPath (Join-Path $case.Backend.Root 'journal.json') | ConvertFrom-Json
    Assert-Equal $trustedBackupJournal.backupStatus 'TrustedOriginalBackup' 'journal records a successfully created trusted original backup'

    # Windows records delayed replacement pairs as *1\\??\\source and
    # *1!\\??\\destination.  Queue verification and cancellation must
    # recognize that representation, while an orphaned missing AES stage pair
    # is removed without touching unrelated registry entries.
    $prefixedCase = New-IsolatedCase -NativeMovePrefix; $cases.Add($prefixedCase); Use-IsolatedCase $prefixedCase
    $orphanStage = Join-Path $prefixedCase.Backend.Root ('stage\seguiemj.' + ('a' * 32) + '.ttf')
    $prefixedCase.State.Pending = @($prefixedCase.State.Pending) + @(('*1\??\' + $orphanStage), ('*1!\??\' + $prefixedCase.Target))
    $prefixedInstall = Install-AesFont -FontPath $prefixedCase.Source -ReportPath $prefixedCase.Coverage
    Assert-Equal $prefixedInstall.Status 'PendingInstall' ('prefixed native queue pair is verified: ' + $prefixedInstall.Reason)
    Assert-Equal $prefixedCase.State.QueueCount 1 'prefixed native queue calls MoveFileEx once'
    Assert-Equal $prefixedCase.State.Pending.Count 6 'only the missing AES orphan pair was removed before queueing'
    Assert-Equal $prefixedCase.State.Pending[0] 'C:\\unrelated-old.tmp' 'orphan cleanup retains unrelated source'
    Assert-Equal $prefixedCase.State.Pending[1] 'C:\\unrelated-new.tmp' 'orphan cleanup retains unrelated destination'
    $prefixedCancel = Undo-AesPendingOperation
    Assert-Equal $prefixedCancel.Status 'Cancelled' 'prefixed native queue pair is cancelled'
    Assert-Equal $prefixedCase.State.Pending.Count 4 'prefixed cancellation removes only its pair'

    # An interrupted pre-verification attempt has no journal, but an explicit
    # Undo still removes only its exact, already-missing stage pair.
    $orphanOnlyCase = New-IsolatedCase; $cases.Add($orphanOnlyCase); Use-IsolatedCase $orphanOnlyCase
    $orphanOnlyStage = Join-Path $orphanOnlyCase.Backend.Root ('stage\seguiemj.' + ('b' * 32) + '.ttf')
    $orphanOnlyCase.State.Pending = @($orphanOnlyCase.State.Pending) + @(('*1\??\' + $orphanOnlyStage), ('*1!\??\' + $orphanOnlyCase.Target))
    $orphanUndo = Undo-AesPendingOperation
    Assert-Equal $orphanUndo.Status 'Cancelled' 'journal-less orphaned native pair is cancelled'
    Assert-Equal $orphanOnlyCase.State.Pending.Count 4 'journal-less cancellation preserves unrelated entries'

    # A second request recognizes the exact queued pair and does not queue a
    # duplicate operation or overwrite the backup.
    $again = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $again.Status 'PendingInstall' 'duplicate install remains pending'
    Assert-Equal $case.State.QueueCount 1 'duplicate install does not requeue'
    $oppositeRestore = Restore-AesFont
    Assert-Equal $oppositeRestore.Status 'Failed' 'restore rejects a queued install'
    Assert-Equal $oppositeRestore.DiagnosticCode 'OppositePendingOperation' 'restore identifies the conflicting transaction'
    Assert-Equal $oppositeRestore.Operation 'Install' 'restore reports the operation that is actually queued'
    Assert-Equal $case.State.QueueCount 1 'opposite restore does not requeue'

    # Completion requires both actual inode restoration and startup task cleanup.
    $confirmCase = New-IsolatedCase -NativeMovePrefix; $cases.Add($confirmCase); Use-IsolatedCase $confirmCase
    $confirmInstall = Install-AesFont -FontPath $confirmCase.Source -ReportPath $confirmCase.Coverage
    Assert-Equal $confirmInstall.Status 'PendingInstall' 'confirmation case queues install'
    $confirmJournal = Get-Content -Raw -LiteralPath (Join-Path $confirmCase.Backend.Root 'journal.json') | ConvertFrom-Json
    Assert-True ($native::IsSameFile($confirmCase.Target, $confirmJournal.anchorPath)) 'restore anchor shares the original NTFS inode'
    Assert-True ($confirmCase.State.Security[$confirmJournal.stagePath] -match 'FA;;;SY') 'stage retains its protected system-readable descriptor'
    Invoke-IsolatedFinalizer $confirmCase $confirmJournal
    Assert-Equal $confirmCase.State.SecurityWrites.Count 0 'startup finalizer waits while its boot pair is queued'
    Invoke-IsolatedBootMove $confirmCase $confirmJournal
    Assert-True (-not $native::IsSameFile($confirmCase.Target, $confirmJournal.anchorPath)) 'boot move replaces the target inode'
    Assert-Equal (Get-AesSystemState).Status 'Finalizing' 'boot replacement bytes wait for ACL rollback'
    Assert-Equal (Confirm-AesState).Status 'Finalizing' 'confirmation waits for ACL rollback'
    Assert-Equal (Undo-AesPendingOperation).Status 'Finalizing' 'cancel is unavailable after the move'
    Assert-Equal (Restore-AesFont).Status 'Finalizing' 'restore waits for finalization'
    Assert-Equal (Install-AesFont -FontPath $confirmCase.Source -ReportPath $confirmCase.Coverage).Status 'Finalizing' 'install waits for finalization'

    $confirmCase.State.FailAclWrites = 1
    $finalizerFailure = ''
    try { Invoke-IsolatedFinalizer $confirmCase $confirmJournal } catch { $finalizerFailure = $_.Exception.Message }
    Assert-True ($finalizerFailure -match 'injected ACL restoration failure') 'finalizer surfaces old inode ACL failure'
    Assert-True (Test-Path -LiteralPath $confirmJournal.anchorPath) 'finalizer retains the anchor after ACL failure'
    Assert-Equal (Get-AesSystemState).Status 'Finalizing' 'failed ACL restoration leaves finalization pending'

    $confirmCase.State.FailTaskDeletes = 1
    $finalizerFailure = ''
    try { Invoke-IsolatedFinalizer $confirmCase $confirmJournal } catch { $finalizerFailure = $_.Exception.Message }
    Assert-True ($finalizerFailure -match 'injected task deletion failure') 'finalizer reaches task deletion after restoring both ACLs'
    Assert-True (-not (Test-Path -LiteralPath $confirmJournal.anchorPath)) 'anchor cleanup precedes task deletion'
    Assert-Equal $confirmCase.State.Security[$confirmJournal.anchorPath] $confirmJournal.transactionSddl 'old inode receives its captured ACL'
    Assert-Equal $confirmCase.State.Security[$confirmCase.Target] $confirmJournal.outputSddl 'replacement receives its output ACL'
    Assert-Equal (Confirm-AesState).Status 'Finalizing' 'durable finalized state still waits for registered task cleanup'
    Assert-True (-not (Verify-AesInstallation).VerificationPassed) 'verification waits for cleanup'
    $finalizerAclWrites = $confirmCase.State.SecurityWrites.Count
    Invoke-IsolatedFinalizer $confirmCase $confirmJournal
    Invoke-IsolatedFinalizer $confirmCase $confirmJournal
    Assert-Equal $confirmCase.State.SecurityWrites.Count $finalizerAclWrites 'task cleanup retries without reopening the removed anchor'
    $confirmed = Confirm-AesState
    Assert-Equal $confirmed.Status 'Installed' 'confirmation accepts installed output after cleanup'
    Assert-True $confirmed.RenderVerificationPending 'installed output still requests render verification'
    $confirmCase.State.Security[$confirmCase.Target] = 'O:BAG:SYD:(A;;FA;;;WD)'
    Assert-Equal (Get-AesSystemState).Status 'VerificationFailed' 'completed install with ACL drift has an explicit failure state'
    Assert-Equal (Confirm-AesState).DiagnosticCode 'FontSecurityMismatch' 'confirmation diagnoses the recorded ACL mismatch'
    Assert-True (-not (Verify-AesInstallation).VerificationPassed) 'completed bytes fail verification when owner, group or DACL drift'

    # Restore keeps the installed output hash separate from its pending original
    # hash.  Cancelling that restore therefore returns to Installed, not drift.
    $restoreCase = New-IsolatedCase; $cases.Add($restoreCase); Use-IsolatedCase $restoreCase
    $restoreInstall = Install-AesFont -FontPath $restoreCase.Source -ReportPath $restoreCase.Coverage
    Assert-Equal $restoreInstall.Status 'PendingInstall' 'restore case queues install'
    $installJournal = Get-Content -Raw -LiteralPath (Join-Path $restoreCase.Backend.Root 'journal.json') | ConvertFrom-Json
    Invoke-IsolatedBootMove $restoreCase $installJournal
    Invoke-IsolatedFinalizer $restoreCase $installJournal
    $restorePending = Restore-AesFont
    Assert-Equal $restorePending.Status 'PendingRestore' ("restore queues verified backup: " + $restorePending.Reason)
    $restoreState = Get-Content -Raw -LiteralPath (Join-Path $restoreCase.Backend.Root 'state.json') | ConvertFrom-Json
    Assert-Equal $restoreState.installedOutputHash (Get-TestHash $restoreCase.Source) 'restore preserves installed output hash'
    Assert-Equal $restoreState.pendingOutputHash $restoreCase.OriginalHash 'restore records only original as pending output'
    Assert-Equal (Restore-AesFont).Status 'PendingRestore' 'duplicate restore reports its exact queued operation'
    $oppositeInstall = Install-AesFont -FontPath $restoreCase.Source -ReportPath $restoreCase.Coverage
    Assert-Equal $oppositeInstall.Status 'Failed' 'install rejects a queued restore'
    Assert-Equal $oppositeInstall.Operation 'Restore' 'install reports the operation that is actually queued'
    $restoreCase.State.FailAclWrites = 1
    $failedUndoRestore = Undo-AesPendingOperation
    Assert-Equal $failedUndoRestore.Status 'Failed' 'ACL failure during cancellation is reported'
    Assert-True ($failedUndoRestore.Reason -match 'injected ACL restoration failure') 'cancellation reports its ACL failure'
    Assert-Equal $restoreCase.State.Pending.Count 4 'failed cancellation retains every unrelated reboot entry'
    Assert-Equal (Get-AesSystemState).Status 'Cancelling' 'cancel intent survives removal of the exact pair'
    Assert-Equal (Install-AesFont -FontPath $restoreCase.Source -ReportPath $restoreCase.Coverage).Status 'Cancelling' 'install waits for cancellation cleanup'
    Assert-Equal (Restore-AesFont).Status 'Cancelling' 'restore waits for cancellation cleanup'
    $restoreCase.State.FailTaskDeletes = 1
    $failedUndoRestore = Undo-AesPendingOperation
    Assert-True ($failedUndoRestore.Reason -match 'injected task deletion failure') 'cancellation reaches task cleanup after restoring the ACL'
    Assert-True (-not (Test-Path -LiteralPath $restoreCase.State.Anchor)) 'cancelled restore removes its anchor before the task'
    Assert-Equal (Get-AesSystemState).Status 'Cancelling' 'cancel retry still available once only the task remains'
    $cancelAclWrites = $restoreCase.State.SecurityWrites.Count
    $undoRestore = Undo-AesPendingOperation
    Assert-Equal $undoRestore.Status 'Cancelled' ("cancel retry succeeds after task deletion failure: " + $undoRestore.Reason)
    Assert-Equal $restoreCase.State.SecurityWrites.Count $cancelAclWrites 'cancel retry accepts the durable ACL checkpoint'
    $afterUndoRestore = Get-AesSystemState
    Assert-Equal $afterUndoRestore.Status 'Installed' 'cancelled restore retains installed state'
    Assert-Equal $afterUndoRestore.RecordedOutputHash (Get-TestHash $restoreCase.Source) 'cancelled restore retains installed output hash'
    Assert-Equal (Undo-AesPendingOperation).Status 'NoPendingOperation' 'completed cancellation is a no-op on repeat'

    Use-IsolatedCase $case

    # Cancellation removes only our stage/target pair, keeps all unrelated
    # entries, deletes stage bytes, and restores a journaled target descriptor.
    $journalPath = Join-Path $case.Backend.Root 'journal.json'
    $journal = Get-Content -Raw -LiteralPath $journalPath | ConvertFrom-Json
    $journal.targetSecurityChanged = $true; $journal.originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'
    $journal | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $journalPath -Encoding utf8
    $case.State.Security[$case.Target] = 'O:BADG:BAD:(A;;FA;;;WD)'
    # MoveFileEx replacement destinations are represented as !\??\DOS-path.
    $case.State.Pending[$case.State.Pending.Count - 1] = '!\??\' + $case.Target
    $stage = $journal.stagePath
    $cancel = Undo-AesPendingOperation
    Assert-Equal $cancel.Status 'Cancelled' 'cancellation succeeds'
    Assert-Equal $case.State.Pending.Count 4 'only the exact queued pair was removed'
    Assert-Equal $case.State.Security[$case.Target] 'O:BADG:BAD:(A;;FA;;;BA)' 'journaled security descriptor was restored'
    Assert-True (-not (Test-Path -LiteralPath $stage)) 'stage file was removed after cancellation'
    $afterInstallCancel = Get-AesSystemState
    Assert-Equal $afterInstallCancel.Status 'OriginalWithBackup' 'cancelled install returns to the verified original instead of drift'

    # A native source whose backup copy fails remains untouched unless the
    # caller explicitly chooses the no-backup path.  The failed first attempt
    # removes any journal/partial backup and restores the captured target ACL.
    $backupFailCase = New-IsolatedCase -FailBackup; $cases.Add($backupFailCase); Use-IsolatedCase $backupFailCase
    $backupConsent = Install-AesFont -FontPath $backupFailCase.Source -ReportPath $backupFailCase.Coverage
    Assert-Equal $backupConsent.Status 'ConfirmationRequired' 'native backup failure requires explicit consent'
    Assert-Equal $backupFailCase.State.QueueCount 0 'backup-consent refusal never queues a replacement'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $backupFailCase.Backend.Root 'backup\seguiemj.ttf'))) 'failed native backup leaves no backup bytes'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $backupFailCase.Backend.Root 'backup\original.json'))) 'failed native backup leaves no backup metadata'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $backupFailCase.Backend.Root 'journal.json'))) 'backup-consent refusal cleans its journal'
    Assert-Equal $backupFailCase.State.Security[$backupFailCase.Target] 'O:BADG:BAD:(A;;FA;;;BA)' 'backup failure restores the captured target ACL'
    $backupSkipPending = Install-AesFont -FontPath $backupFailCase.Source -ReportPath $backupFailCase.Coverage -AllowNoOriginalBackup
    Assert-Equal $backupSkipPending.Status 'PendingInstall' 'explicit consent continues after native backup failure'
    Assert-True (-not $backupSkipPending.BackupValid) 'no-backup pending install has no valid original backup'
    Assert-Equal $backupSkipPending.BackupStatus 'BackupSkipped' 'no-backup pending install records BackupSkipped'
    $backupSkipJournal = Get-Content -Raw -LiteralPath (Join-Path $backupFailCase.Backend.Root 'journal.json') | ConvertFrom-Json
    Assert-Equal $backupSkipJournal.backupStatus 'BackupSkipped' 'journal persists the skipped-backup state'
    Assert-True ([string]$backupSkipJournal.transactionSddl -ne '') 'journal persists the live transaction ACL'
    $backupSkipCancel = Undo-AesPendingOperation
    Assert-Equal $backupSkipCancel.Status 'Cancelled' 'no-backup pending install can be cancelled safely'
    $afterBackupSkipCancel = Get-AesSystemState
    Assert-Equal $afterBackupSkipCancel.Status 'Original' 'cancelled no-backup install returns to the still-verifiable native source'
    Assert-Equal $afterBackupSkipCancel.BackupStatus 'BackupSkipped' 'cancelled no-backup install retains backup-skipped evidence'

    # A completed no-backup installation verifies the exact installed bytes and
    # the captured transaction ACL without claiming a restorable original.
    $skipVerifyCase = New-IsolatedCase -FailBackup; $cases.Add($skipVerifyCase); Use-IsolatedCase $skipVerifyCase
    $skipVerifyPending = Install-AesFont -FontPath $skipVerifyCase.Source -ReportPath $skipVerifyCase.Coverage -AllowNoOriginalBackup
    Assert-Equal $skipVerifyPending.Status 'PendingInstall' 'verification fixture queues a no-backup install'
    $skipVerifyJournal = Get-Content -Raw -LiteralPath (Join-Path $skipVerifyCase.Backend.Root 'journal.json') | ConvertFrom-Json
    $skipVerifyCase.State.Pending = @($skipVerifyCase.State.Pending[0..3])
    Copy-Item -LiteralPath $skipVerifyCase.Source -Destination $skipVerifyCase.Target -Force
    $skipVerifyCase.State.Security[$skipVerifyCase.Target] = [string]$skipVerifyJournal.transactionSddl
    Remove-Item -LiteralPath $skipVerifyJournal.stagePath -Force
    Remove-Item -LiteralPath $skipVerifyJournal.anchorPath -Force
    $skipVerifyCase.State.FinalizerTask = $null
    Remove-Item -LiteralPath (Join-Path $skipVerifyCase.Backend.Root 'journal.json') -Force
    @{ schemaVersion = 1; status = 'Installed'; installedOutputHash = (Get-TestHash $skipVerifyCase.Source); installationMode = 'Built'; backupStatus = 'BackupSkipped'; backupReason = 'injected backup failure'; transactionSddl = $skipVerifyJournal.transactionSddl } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $skipVerifyCase.Backend.Root 'state.json') -Encoding utf8
    $skipVerify = Verify-AesInstallation
    Assert-True $skipVerify.VerificationPassed 'no-backup install verifies output bytes and captured transaction ACL'
    Assert-True ($skipVerify.VerificationReason -match 'no Windows-original backup') 'no-backup verification describes its restoration limit'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\lib\Finalize-Transaction.ps1')) -match 'backupStatus') 'startup finalizer persists skipped-backup state'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\lib\Finalize-Transaction.ps1')) -match 'Assert-FinalizerAnchorPath') 'startup finalizer permits the protected owned anchor without trusting its inherited ACL'

    # On a first run, Windows may register the system font with an exact
    # absolute String path or an ExpandString path.  Both are equivalent to the
    # normal bare filename, while foreign targets and unsupported registry kinds
    # must remain fail-closed.
    $bareCase = New-IsolatedCase; $cases.Add($bareCase)
    $bareCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $bareCase.State.Security[$bareCase.Target] = 'O:TIG:SYD:PAI(A;;FA;;;SY)'
    Use-IsolatedCase $bareCase
    Assert-Equal (Get-AesSystemState).Status 'Original' 'default bare filename uses the real source-identity rules'
    Assert-Equal $bareCase.State.QueueCount 0 'read-only native detection does not queue a transaction'

    $absoluteCase = New-IsolatedCase; $cases.Add($absoluteCase)
    $absoluteCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $absoluteCase.State.Security[$absoluteCase.Target] = 'O:TIG:SYD:PAI(A;;FA;;;SY)'
    $absoluteValue = $absoluteCase.Target
    $absoluteCase.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = $absoluteValue; Kind = 'String' } }.GetNewClosure()
    Use-IsolatedCase $absoluteCase
    $absoluteState = Get-AesSystemState
    Assert-Equal $absoluteState.Status 'Original' 'exact absolute String registry target is an accepted native baseline'
    $absoluteInstall = Install-AesFont -FontPath $absoluteCase.Source -ReportPath $absoluteCase.Coverage
    Assert-Equal $absoluteInstall.Status 'PendingInstall' 'first install accepts an exact absolute String registry target'
    $absoluteBackupMetadata = Get-Content -Raw -LiteralPath (Join-Path $absoluteCase.Backend.Root 'backup\original.json') | ConvertFrom-Json
    Assert-Equal $absoluteBackupMetadata.fontRegistry.Value $absoluteValue 'first install preserves the exact absolute registry value in backup metadata'
    $absoluteCancel = Undo-AesPendingOperation
    Assert-Equal $absoluteCancel.Status 'Cancelled' 'cancel works after first install with an absolute String registry target'
    Assert-Equal (Get-AesSystemState).Status 'OriginalWithBackup' 'absolute String transaction cancellation keeps the verified original'

    $expandCase = New-IsolatedCase; $cases.Add($expandCase)
    $expandCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $expandCase.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
    $expandValue = '%TEMP%\' + (Split-Path -Leaf $expandCase.Root) + '\fake-windows\Fonts\seguiemj.ttf'
    $expandCase.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = $expandValue; Kind = 'ExpandString' } }.GetNewClosure()
    Use-IsolatedCase $expandCase
    Assert-Equal (Get-AesSystemState).Status 'Original' 'exact ExpandString registry target is an accepted native baseline'

    $foreignRegistryCase = New-IsolatedCase; $cases.Add($foreignRegistryCase)
    $foreignRegistryCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $foreignRegistryCase.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
    $foreignRegistryCase.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = 'C:\foreign\seguiemj.ttf'; Kind = 'String' } }
    Use-IsolatedCase $foreignRegistryCase
    $foreignRegistryState = Get-AesSystemState
    Assert-Equal $foreignRegistryState.Status 'NoTrustedOriginalBackup' 'foreign registry path reports a no-trusted-backup warning state'
    Assert-Equal $foreignRegistryState.DiagnosticCode 'NativeRegistrationMismatch' 'foreign registry path receives a specific read-only diagnostic'
    $foreignRegistryInstall = Install-AesFont -FontPath $foreignRegistryCase.Source -ReportPath $foreignRegistryCase.Coverage
    Assert-Equal $foreignRegistryInstall.Status 'ConfirmationRequired' 'foreign registry path requires explicit no-backup consent'
    Assert-Equal $foreignRegistryCase.State.QueueCount 0 'foreign registry path never queues a replacement'

    foreach ($driveRelativeValue in @('C:seguiemj.ttf', '\Windows\Fonts\seguiemj.ttf')) {
        $driveRelativeCase = New-IsolatedCase; $cases.Add($driveRelativeCase)
        $driveRelativeCase.Backend.Remove('GetMicrosoftSourceIdentity')
        $driveRelativeCase.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
        $registryValue = $driveRelativeValue
        $driveRelativeCase.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = $registryValue; Kind = 'String' } }.GetNewClosure()
        Use-IsolatedCase $driveRelativeCase
        $driveRelativeState = Get-AesSystemState
        Assert-Equal $driveRelativeState.Status 'NoTrustedOriginalBackup' "non-fully-qualified registry path '$driveRelativeValue' requires no-backup consent"
        Assert-Equal $driveRelativeState.DiagnosticCode 'NativeRegistrationMismatch' "non-fully-qualified registry path '$driveRelativeValue' receives a registration diagnostic"
    }

    $badKindCase = New-IsolatedCase; $cases.Add($badKindCase)
    $badKindCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $badKindCase.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
    $badKindCase.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = 'seguiemj.ttf'; Kind = 'MultiString' } }
    Use-IsolatedCase $badKindCase
    $badKindState = Get-AesSystemState
    Assert-Equal $badKindState.Status 'NoTrustedOriginalBackup' 'unsupported registry kind requires no-backup consent'
    Assert-Equal $badKindState.DiagnosticCode 'NativeRegistrationMismatch' 'unsupported registry kind receives a specific diagnostic'

    $ownerCase = New-IsolatedCase; $cases.Add($ownerCase)
    $ownerCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $ownerCase.Backend.GetSecurity = { param($path) return 'O:BAG:SYD:PAI(A;;FA;;;SY)' }
    Use-IsolatedCase $ownerCase
    $ownerState = Get-AesSystemState
    Assert-Equal $ownerState.Status 'NoTrustedOriginalBackup' 'non-TrustedInstaller source requires no-backup consent'
    Assert-Equal $ownerState.DiagnosticCode 'NativeOwnerUnrecognized' 'non-TrustedInstaller source receives a specific diagnostic'

    $ownerPrefixCase = New-IsolatedCase; $cases.Add($ownerPrefixCase)
    $ownerPrefixCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $ownerPrefixCase.Backend.GetSecurity = { param($path) return 'O:S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464-999G:SYD:PAI(A;;FA;;;SY)' }
    Use-IsolatedCase $ownerPrefixCase
    $ownerPrefixState = Get-AesSystemState
    Assert-Equal $ownerPrefixState.Status 'NoTrustedOriginalBackup' 'TrustedInstaller SID prefix with an extra subauthority requires no-backup consent'
    Assert-Equal $ownerPrefixState.DiagnosticCode 'NativeOwnerUnrecognized' 'TrustedInstaller SID prefix with an extra subauthority is not accepted'

    # Owner plus registry mapping alone is not enough to bless altered bytes as
    # a Windows-original backup source.  A missing Microsoft catalog signature
    # takes the explicit no-backup confirmation path instead.
    $unsignedCase = New-IsolatedCase; $cases.Add($unsignedCase)
    $unsignedCase.Backend.Remove('GetMicrosoftSourceIdentity')
    $unsignedCase.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
    $unsignedCase.Backend.GetMicrosoftFontSignature = { param($environment) return @{ Accepted = $false; Status = 'NotSigned'; SignatureType = ''; Subject = '' } }
    Use-IsolatedCase $unsignedCase
    $unsignedState = Get-AesSystemState
    Assert-Equal $unsignedState.Status 'NoTrustedOriginalBackup' 'TI ownership and mapping without Microsoft signature are not trusted as a new baseline'
    $unsignedInstall = Install-AesFont -FontPath $unsignedCase.Source -ReportPath $unsignedCase.Coverage
    Assert-Equal $unsignedInstall.Status 'ConfirmationRequired' 'unsigned native-looking source requires explicit no-backup consent'

    # A corrupt or interrupted journal must never be overwritten by a new
    # install request, even when the caller consents to skip the backup.
    $journalCorruptCase = New-IsolatedCase; $cases.Add($journalCorruptCase); Use-IsolatedCase $journalCorruptCase
    [void][System.IO.Directory]::CreateDirectory($journalCorruptCase.Backend.Root)
    [System.IO.File]::WriteAllText((Join-Path $journalCorruptCase.Backend.Root 'journal.json'), '{not json')
    $journalCorrupt = Install-AesFont -FontPath $journalCorruptCase.Source -ReportPath $journalCorruptCase.Coverage -AllowNoOriginalBackup
    Assert-Equal $journalCorrupt.Status 'Failed' 'corrupt journal blocks a new replacement'
    Assert-Equal (Restore-AesFont).Status 'Failed' 'restore checks a corrupt journal before treating native bytes as a no-op'
    Assert-Equal $journalCorruptCase.State.QueueCount 0 'corrupt journal does not queue replacement'
    Assert-Equal (Get-Content -Raw -LiteralPath (Join-Path $journalCorruptCase.Backend.Root 'journal.json')) '{not json' 'corrupt journal is preserved for recovery'

    $nativeCase = New-IsolatedCase; $cases.Add($nativeCase); Use-IsolatedCase $nativeCase
    Assert-Equal (Restore-AesFont).Status 'Original' 'restore is a no-op for verified native bytes without a backup'
    Assert-True (-not (Test-Path -LiteralPath $nativeCase.Backend.Root)) 'native restore no-op creates no transaction files'
    Assert-Equal $nativeCase.State.QueueCount 0 'native restore no-op does not queue a move'

    $interruptedCase = New-IsolatedCase; $cases.Add($interruptedCase); Use-IsolatedCase $interruptedCase
    [void](Install-AesFont -FontPath $interruptedCase.Source -ReportPath $interruptedCase.Coverage)
    $interruptedPath = Join-Path $interruptedCase.Backend.Root 'journal.json'
    $interruptedJournal = Get-Content -Raw -LiteralPath $interruptedPath | ConvertFrom-Json
    Invoke-IsolatedBootMove $interruptedCase $interruptedJournal
    [IO.File]::Delete($interruptedJournal.anchorPath)
    $interruptedCase.State.FinalizerTask = $null
    Assert-Equal (Confirm-AesState).Status 'InterruptedTransaction' 'bytes alone cannot certify a missing cleanup checkpoint'
    Assert-Equal (Install-AesFont -FontPath $interruptedCase.Source -ReportPath $interruptedCase.Coverage).Status 'Failed' 'incomplete journal blocks fresh install'
    Assert-Equal (Restore-AesFont).Status 'Failed' 'incomplete journal blocks fresh restore'
    Assert-Equal $interruptedCase.State.QueueCount 1 'incomplete transaction is preserved for recovery'

    # Finalizers intentionally retain journal.json as audit evidence.  A
    # matching finalized state with no pair/anchor/task is completed evidence,
    # not an interrupted transaction that blocks restore/reinstall or masks a
    # later external change.
    $completedJournalCase = New-IsolatedCase; $cases.Add($completedJournalCase); Use-IsolatedCase $completedJournalCase
    $completedBackup = Join-Path $completedJournalCase.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($completedBackup)
    Copy-Item -LiteralPath $completedJournalCase.Target -Destination (Join-Path $completedBackup 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $completedJournalCase.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $completedJournalCase.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $completedBackup 'original.json') -Encoding utf8
    $completedOperation = 'c' * 32
    @{ schemaVersion = 1; status = 'Original'; operationId = $completedOperation; finalizedUtc = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $completedJournalCase.Backend.Root 'state.json') -Encoding utf8
    @{ schemaVersion = 1; operationId = $completedOperation; operation = 'Restore'; targetPath = $completedJournalCase.Target; stagePath = (Join-Path $completedJournalCase.Backend.Root ('stage\seguiemj.' + $completedOperation + '.ttf')); pendingOutputHash = $completedJournalCase.OriginalHash; finalizerTaskName = "\AppleEmojiSwitcher-Finalize-$completedOperation"; anchorPath = (Join-Path $completedJournalCase.Backend.Root ('anchor\old-inode-' + $completedOperation + '.ttf')) } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $completedJournalCase.Backend.Root 'journal.json') -Encoding utf8
    Assert-Equal (Get-AesSystemState).Status 'OriginalWithBackup' 'completed restore journal does not block native state recognition'
    Assert-True (Verify-AesInstallation).VerificationPassed 'v1 finalized state recovers its original ACL from the verified backup'
    $completedReinstall = Install-AesFont -FontPath $completedJournalCase.Source -ReportPath $completedJournalCase.Coverage
    Assert-Equal $completedReinstall.Status 'PendingInstall' 'completed restore journal permits a new install'

    $completedDriftCase = New-IsolatedCase; $cases.Add($completedDriftCase); Use-IsolatedCase $completedDriftCase
    $completedDriftBackup = Join-Path $completedDriftCase.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($completedDriftBackup)
    Copy-Item -LiteralPath $completedDriftCase.Target -Destination (Join-Path $completedDriftBackup 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $completedDriftCase.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $completedDriftCase.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $completedDriftBackup 'original.json') -Encoding utf8
    $completedDriftOperation = 'd' * 32
    @{ schemaVersion = 1; status = 'Installed'; installationMode = 'Pinned'; installedOutputHash = (Get-TestHash $completedDriftCase.Source); operationId = $completedDriftOperation; finalizedUtc = [DateTime]::UtcNow.ToString('o'); backupStatus = 'TrustedOriginalBackup'; transactionSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; outputSddl = 'O:BADG:BAD:(A;;FA;;;BA)' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $completedDriftCase.Backend.Root 'state.json') -Encoding utf8
    @{ schemaVersion = 1; operationId = $completedDriftOperation; operation = 'Install'; targetPath = $completedDriftCase.Target; stagePath = (Join-Path $completedDriftCase.Backend.Root ('stage\seguiemj.' + $completedDriftOperation + '.ttf')); pendingOutputHash = (Get-TestHash $completedDriftCase.Source); finalizerTaskName = $null; anchorPath = (Join-Path $completedDriftCase.Backend.Root ('anchor\old-inode-' + $completedDriftOperation + '.ttf')) } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $completedDriftCase.Backend.Root 'journal.json') -Encoding utf8
    [System.IO.File]::WriteAllBytes($completedDriftCase.Target, [System.Text.Encoding]::UTF8.GetBytes('external post-finalizer drift'))
    $completedDrift = Get-AesSystemState
    Assert-Equal $completedDrift.Status 'ExternalDrift' 'completed install journal does not hide later external drift'
    try {
        Set-TestPinnedIdentity $completedDriftCase
        $completedDriftInstall = Install-AesFont -FontPath $completedDriftCase.Source -PinnedApple
        Assert-Equal $completedDriftInstall.Status 'PendingInstall' 'external drift after a completed journal remains replaceable with its valid backup'
    } finally { Reset-TestPinnedIdentity }

    # A fixed Apple file or a recorded prior output without a backup is never
    # permitted to become a native baseline.  It remains Installed when its
    # own transaction record matches, so a second request cannot requeue it.
    $recordWithoutBackupCase = New-IsolatedCase; $cases.Add($recordWithoutBackupCase)
    Copy-Item -LiteralPath $recordWithoutBackupCase.Source -Destination $recordWithoutBackupCase.Target -Force
    [void][System.IO.Directory]::CreateDirectory($recordWithoutBackupCase.Backend.Root)
    @{ schemaVersion = 1; status = 'Installed'; installedOutputHash = (Get-TestHash $recordWithoutBackupCase.Source) } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $recordWithoutBackupCase.Backend.Root 'state.json') -Encoding utf8
    Use-IsolatedCase $recordWithoutBackupCase
    $recordWithoutBackupState = Get-AesSystemState
    Assert-Equal $recordWithoutBackupState.Status 'Installed' 'recorded output without an original backup is not accepted as native but remains installed'
    Assert-True (-not $recordWithoutBackupState.BackupValid) 'recorded output without a backup exposes no valid backup'
    $recordWithoutBackupInstall = Install-AesFont -FontPath $recordWithoutBackupCase.Source -ReportPath $recordWithoutBackupCase.Coverage
    Assert-Equal $recordWithoutBackupInstall.Status 'Installed' 'recorded output without a backup is not queued again'
    Assert-Equal $recordWithoutBackupCase.State.QueueCount 0 'recorded output without a backup never queues a replacement'

    $pinnedWithoutBackupCase = New-IsolatedCase; $cases.Add($pinnedWithoutBackupCase)
    try {
        Set-TestPinnedIdentity $pinnedWithoutBackupCase
        Copy-Item -LiteralPath $pinnedWithoutBackupCase.Source -Destination $pinnedWithoutBackupCase.Target -Force
        Use-IsolatedCase $pinnedWithoutBackupCase
        $pinnedWithoutBackupState = Get-AesSystemState
        Assert-Equal $pinnedWithoutBackupState.Status 'NoTrustedOriginalBackup' 'known pinned Apple bytes without an original backup are not accepted as native'
        Assert-Equal $pinnedWithoutBackupState.DiagnosticCode 'MissingOriginalBackup' 'known pinned Apple bytes identify the missing original backup'
        $pinnedWithoutBackupInstall = Install-AesFont -FontPath $pinnedWithoutBackupCase.Source -PinnedApple
        Assert-Equal $pinnedWithoutBackupInstall.Status 'ConfirmationRequired' 'known pinned Apple bytes without a backup requires explicit consent'
        $pinnedWithoutBackupOptIn = Install-AesFont -FontPath $pinnedWithoutBackupCase.Source -PinnedApple -AllowNoOriginalBackup
        Assert-Equal $pinnedWithoutBackupOptIn.Status 'PendingInstall' 'known pinned Apple bytes can be replaced after explicit consent'
        Assert-Equal $pinnedWithoutBackupCase.State.QueueCount 1 'known pinned Apple bytes queue exactly once after consent'
        $unchangedInodeJournal = Get-Content -Raw -LiteralPath (Join-Path $pinnedWithoutBackupCase.Backend.Root 'journal.json') | ConvertFrom-Json
        $pinnedWithoutBackupCase.State.Pending = @($pinnedWithoutBackupCase.State.Pending[0..3])
        Invoke-IsolatedFinalizer $pinnedWithoutBackupCase $unchangedInodeJournal
        $unappliedState = Get-Content -Raw -LiteralPath (Join-Path $pinnedWithoutBackupCase.Backend.Root 'state.json') | ConvertFrom-Json
        Assert-Equal $unappliedState.status 'NotApplied' 'matching bytes on the old inode do not count as an applied boot move'
    } finally { Reset-TestPinnedIdentity }

    # A corrupt backup is preserved, never overwritten, and only permits a
    # replacement after explicit consent to continue without an original.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    [void][System.IO.Directory]::CreateDirectory((Join-Path $case.Backend.Root 'backup'))
    [System.IO.File]::WriteAllText((Join-Path $case.Backend.Root 'backup\\original.json'), '{not json')
    [System.IO.File]::WriteAllText((Join-Path $case.Backend.Root 'backup\\seguiemj.ttf'), 'wrong backup bytes')
    $corrupt = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $corrupt.Status 'ConfirmationRequired' 'corrupt backup requires explicit no-backup consent'
    Assert-Equal $case.State.QueueCount 0 'corrupt backup never queues replacement'
    $corruptOptIn = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage -AllowNoOriginalBackup
    Assert-Equal $corruptOptIn.Status 'PendingInstall' 'corrupt backup can be skipped after consent'
    Assert-Equal $corruptOptIn.BackupStatus 'BackupSkipped' 'corrupt backup skip state is reported'
    Assert-Equal (Get-Content -Raw -LiteralPath (Join-Path $case.Backend.Root 'backup\original.json')) '{not json' 'corrupt backup metadata is preserved'

    # A pre-created untrusted ProgramData transaction root is never tightened
    # and reused.  The privileged operation fails before any queue/ACL action.
    $case = New-IsolatedCase; $cases.Add($case)
    [void][System.IO.Directory]::CreateDirectory($case.Backend.Root)
    $case.Backend.AssertTrustedPath = { param($path) throw 'injected untrusted transaction root' }
    Use-IsolatedCase $case
    $untrustedRoot = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $untrustedRoot.Status 'Failed' 'untrusted existing core root prevents install'
    Assert-Equal $case.State.QueueCount 0 'untrusted root never queues replacement'

    # A legacy `status: passed` report cannot bypass the native sequence gate.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $legacyReport = Get-Content -Raw -LiteralPath $case.Coverage | ConvertFrom-Json
    $legacyReport.checks.PSObject.Properties.Remove('nativeSequenceRegression')
    $legacyReport | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $case.Coverage -Encoding utf8
    $legacy = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $legacy.Status 'Failed' 'legacy coverage missing native sequence regression is rejected'
    Assert-Equal $case.State.QueueCount 0 'legacy coverage never queues replacement'

    # Explicit local-display warnings are accepted only under the versioned
    # policy.  The hard structure/sequence checks remain passed.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $warningReport = Get-Content -Raw -LiteralPath $case.Coverage | ConvertFrom-Json
    $warningReport.status = 'passed_with_warnings'
    $warningReport | Add-Member -NotePropertyName compatibilityPolicy -NotePropertyValue 'warn-on-local-display-differences-v1'
    $warningReport | Add-Member -NotePropertyName warnings -NotePropertyValue @(@{ check = 'nativeSequenceRegression'; detail = 'local flag rendering differs' })
    $warningReport.checks.nativeSequenceRegression = 'warning'
    $warningReport.checks.nativeRenderSmoke = 'warning'
    $warningReport | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $case.Coverage -Encoding utf8
    $warningInstall = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $warningInstall.Status 'PendingInstall' ("explicit compatibility warnings queue replacement: " + $warningInstall.Reason)
    Assert-Equal $case.State.QueueCount 1 'approved local-display warnings queue once'

    # A warning policy never relaxes a structural correctness failure.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $failedSafetyReport = Get-Content -Raw -LiteralPath $case.Coverage | ConvertFrom-Json
    $failedSafetyReport.status = 'passed_with_warnings'
    $failedSafetyReport | Add-Member -NotePropertyName compatibilityPolicy -NotePropertyValue 'warn-on-local-display-differences-v1'
    $failedSafetyReport | Add-Member -NotePropertyName warnings -NotePropertyValue @(@{ check = 'nativeRenderSmoke'; detail = 'local display warning' })
    $failedSafetyReport.checks.nativeRenderSmoke = 'warning'
    $failedSafetyReport.checks.fontStructure = 'failed'
    $failedSafetyReport | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $case.Coverage -Encoding utf8
    $failedSafety = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $failedSafety.Status 'Failed' 'failed structural coverage check is rejected under warning policy'
    Assert-Equal $case.State.QueueCount 0 'failed structural coverage never queues replacement'

    # A failed staging copy rolls back its new backup and leaves the original
    # target and its descriptor untouched.
    $case = New-IsolatedCase -FailStage; $cases.Add($case); Use-IsolatedCase $case
    $failedStage = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $failedStage.Status 'Failed' 'stage failure is reported'
    Assert-Equal $case.State.QueueCount 0 'stage failure never queues replacement'
    Assert-Equal (Get-TestHash $case.Target) $case.OriginalHash 'stage failure preserves target bytes'
    Assert-Equal $case.State.Security[$case.Target] 'O:BADG:BAD:(A;;FA;;;BA)' 'stage failure preserves target security'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $case.Backend.Root 'backup\\seguiemj.ttf'))) 'rollback removes only its newly created backup'

    # The staging helper must bind the copied bytes to the already approved
    # journal hash, not merely compare the stage to a source that could change
    # in the copy window.  A pre-existing verified backup must survive intact.
    $case = New-IsolatedCase -TamperStage; $cases.Add($case)
    $backupDirectory = Join-Path $case.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($backupDirectory)
    $backupFont = Join-Path $backupDirectory 'seguiemj.ttf'; $backupMetadata = Join-Path $backupDirectory 'original.json'
    Copy-Item -LiteralPath $case.Target -Destination $backupFont
    @{ schemaVersion = 1; originalHash = $case.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $case.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $backupMetadata -Encoding utf8
    Use-IsolatedCase $case
    $tamperedStage = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $tamperedStage.Status 'Failed' 'source/stage tampering after approval is rejected'
    Assert-Equal $case.State.QueueCount 0 'source/stage tampering never queues replacement'
    Assert-Equal (Get-TestHash $case.Target) $case.OriginalHash 'source/stage tampering preserves target bytes'
    Assert-Equal (Get-TestHash $backupFont) $case.OriginalHash 'source/stage tampering preserves the existing original backup'
    Assert-True (Test-Path -LiteralPath $backupMetadata -PathType Leaf) 'source/stage tampering preserves existing backup metadata'
    Assert-True (-not (Get-ChildItem -LiteralPath (Join-Path $case.Backend.Root 'stage') -File -ErrorAction SilentlyContinue)) 'tampered stage bytes are removed during rollback'

    # If queueing fails after the target has its temporary SYSTEM Delete ACE,
    # rollback restores the original descriptor and removes anchor/finalizer.
    $case = New-IsolatedCase -FailQueue; $cases.Add($case); Use-IsolatedCase $case
    $failedQueue = Install-AesFont -FontPath $case.Source -ReportPath $case.Coverage
    Assert-Equal $failedQueue.Status 'Failed' 'queue failure is reported'
    Assert-Equal $case.State.Security[$case.Target] 'O:BADG:BAD:(A;;FA;;;BA)' 'queue failure restores target security'
    Assert-Equal $case.State.Pending.Count 4 'queue failure preserves all unrelated pending entries'
    Assert-True ($null -eq $case.State.FinalizerTask) 'queue failure removes the registered finalizer'
    Assert-True (-not (Get-ChildItem -LiteralPath (Join-Path $case.Backend.Root 'anchor') -File -ErrorAction SilentlyContinue)) 'queue failure removes its restore anchor'

    $rollbackCase = New-IsolatedCase -FailQueue; $cases.Add($rollbackCase); Use-IsolatedCase $rollbackCase
    $rollbackCase.State.FailTaskDeletes = 1
    $failedRollback = Install-AesFont -FontPath $rollbackCase.Source -ReportPath $rollbackCase.Coverage
    Assert-True ($failedRollback.Reason -match 'injected queue verification failure.*injected task deletion failure') 'rollback surfaces both the original failure and the interrupted cleanup'
    Assert-Equal (Get-AesSystemState).Status 'Cancelling' 'failed queue rollback retains its cancellation checkpoint'
    Assert-Equal (Undo-AesPendingOperation).Status 'Cancelled' 'rollback resumes with the same cancellation path'
    Assert-True (Get-AesSystemState).BackupValid 'resume retains the verified original backup'

    # A Windows update after an older verified backup remains external drift.
    # A current TrustedInstaller owner and valid native registry mapping do not
    # authorize replacing the newer Windows bytes or silently rebasing backup.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $backupDirectory = Join-Path $case.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($backupDirectory)
    Copy-Item -LiteralPath $case.Target -Destination (Join-Path $backupDirectory 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $case.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $case.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $backupDirectory 'original.json') -Encoding utf8
    @{ schemaVersion = 1; status = 'Installed'; outputHash = (Get-TestHash $case.Source) } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $case.Backend.Root 'state.json') -Encoding utf8
    [System.IO.File]::WriteAllBytes($case.Target, [System.Text.Encoding]::UTF8.GetBytes('external Windows update font'))
    $case.Backend.Remove('GetMicrosoftSourceIdentity')
    $case.Backend.GetSecurity = { param($path) return 'O:TIG:SYD:PAI(A;;FA;;;SY)' }
    $case.Backend.GetFontRegistry = { return @{ Path = 'HKLM:\test-fonts'; Name = 'Segoe UI Emoji (TrueType)'; Exists = $true; Value = 'seguiemj.ttf'; Kind = 'String' } }
    $case.State.Security[$case.Target] = 'O:TIG:SYD:PAI(A;;FA;;;SY)'
    Use-IsolatedCase $case
    $drift = Get-AesSystemState
    Assert-Equal $drift.Status 'ExternalDrift' 'external font is recognized as drift'
    Assert-Equal $drift.DiagnosticCode 'FontBytesChanged' 'newer native bytes after an old backup are diagnosed without automatic acceptance'
    Assert-Equal $drift.OriginalHash $case.OriginalHash 'drift reports the verified original backup hash'
    Assert-Equal $drift.RecordedOutputHash (Get-TestHash $case.Source) 'drift reports the recorded transaction output hash'
    $restore = Restore-AesFont
    Assert-Equal $restore.Status 'Failed' 'restore refuses external drift'
    Assert-Equal $case.State.QueueCount 0 'external drift never queues restore'
    try {
        Set-TestPinnedIdentity $case
        $driftInstall = Install-AesFont -FontPath $case.Source -PinnedApple
        Assert-Equal $driftInstall.Status 'PendingInstall' 'external drift with a valid backup remains replaceable'
        Assert-Equal $driftInstall.BackupStatus 'TrustedOriginalBackup' 'external drift retains the trusted original backup'
        $driftJournal = Get-Content -Raw -LiteralPath (Join-Path $case.Backend.Root 'journal.json') | ConvertFrom-Json
        Assert-Equal $driftJournal.transactionSddl 'O:TIG:SYD:PAI(A;;FA;;;SY)' 'external drift captures the current target ACL separately from the backup ACL'
        Assert-Equal $driftJournal.outputSddl 'O:TIG:SYD:PAI(A;;FA;;;SY)' 'external drift install keeps the current ACL on its replacement output'
        Assert-Equal (Get-TestHash (Join-Path $case.Backend.Root 'backup\seguiemj.ttf')) $case.OriginalHash 'external drift never overwrites the trusted original backup'

        $driftSecurity = $case.State
        $case.Backend.GetSecurity = { param($path) return $driftSecurity.Security[$path] }.GetNewClosure()
        Invoke-IsolatedBootMove $case $driftJournal
        Invoke-IsolatedFinalizer $case $driftJournal
        $restoreAfterDrift = Restore-AesFont
        Assert-Equal $restoreAfterDrift.Status 'PendingRestore' 'valid backup restores after an external-drift install'
        $restoreDriftJournal = Get-Content -Raw -LiteralPath (Join-Path $case.Backend.Root 'journal.json') | ConvertFrom-Json
        Assert-Equal $restoreDriftJournal.transactionSddl 'O:TIG:SYD:PAI(A;;FA;;;SY)' 'restore preserves the current Apple target ACL for cancellation'
        Assert-Equal $restoreDriftJournal.outputSddl 'O:BADG:BAD:(A;;FA;;;BA)' 'restore stages the original backup ACL for final native output'
        Assert-Equal $case.State.Security[$restoreDriftJournal.stagePath] 'O:BAG:SYD:PAI(A;;FA;;;SY)(A;;FA;;;BA)(A;;0x120089;;;BU)' 'restore stage remains protected and readable by SYSTEM until finalization'
        $restoreDriftCancel = Undo-AesPendingOperation
        Assert-Equal $restoreDriftCancel.Status 'Cancelled' 'external-drift restore cancellation succeeds'
        Assert-Equal $case.State.Security[$case.Target] 'O:TIG:SYD:PAI(A;;FA;;;SY)' 'cancelled restore returns the current Apple target ACL'
        $cancelledRestoreVerification = Verify-AesInstallation
        Assert-True $cancelledRestoreVerification.VerificationPassed 'cancelled restore verifies the still-installed Apple bytes against the restored live ACL'

        $restoreApplied = Restore-AesFont
        Assert-Equal $restoreApplied.Status 'PendingRestore' 'restore can be requeued after cancellation'
        $restoreAppliedJournal = Get-Content -Raw -LiteralPath (Join-Path $case.Backend.Root 'journal.json') | ConvertFrom-Json
        Invoke-IsolatedBootMove $case $restoreAppliedJournal
        Assert-Equal (Confirm-AesState).Status 'Finalizing' 'restore waits for the moved native font ACL'
        Invoke-IsolatedFinalizer $case $restoreAppliedJournal
        Assert-Equal $case.State.Security[$restoreAppliedJournal.anchorPath] $restoreAppliedJournal.transactionSddl 'finalized restore rolls back the old Apple inode ACL'
        Assert-Equal $case.State.Security[$case.Target] $restoreAppliedJournal.outputSddl 'finalized restore applies the backup ACL to restored native bytes'
        $restoredDriftVerification = Verify-AesInstallation
        Assert-True $restoredDriftVerification.VerificationPassed ('completed restore returns native bytes and the original backup ACL: ' + $restoredDriftVerification.VerificationReason)
    } finally { Reset-TestPinnedIdentity }

    $missingRecordCase = New-IsolatedCase; $cases.Add($missingRecordCase); Use-IsolatedCase $missingRecordCase
    $backupDirectory = Join-Path $missingRecordCase.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($backupDirectory)
    Copy-Item -LiteralPath $missingRecordCase.Target -Destination (Join-Path $backupDirectory 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $missingRecordCase.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $missingRecordCase.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $backupDirectory 'original.json') -Encoding utf8
    Copy-Item -LiteralPath $missingRecordCase.Source -Destination $missingRecordCase.Target -Force
    $missingRecord = Get-AesSystemState
    Assert-Equal $missingRecord.Status 'ExternalDrift' 'replacement bytes without a state record remain external drift'
    Assert-Equal $missingRecord.DiagnosticCode 'MissingInstallRecord' 'replacement bytes without a state record identify missing transaction evidence'

    $missingFontCase = New-IsolatedCase; $cases.Add($missingFontCase); Use-IsolatedCase $missingFontCase
    Remove-Item -LiteralPath $missingFontCase.Target -Force
    $missingFont = Get-AesSystemState
    Assert-Equal $missingFont.Status 'NoTrustedOriginalBackup' 'missing target reports no-trusted-backup warning state'
    Assert-Equal $missingFont.DiagnosticCode 'FontMissing' 'missing target receives a specific diagnostic'

    # Verify-AesInstallation is read-only and checks the active bytes, the
    # immutable backup, and the original owner/group/DACL before declaring an
    # installed replacement complete.
    $case = New-IsolatedCase; $cases.Add($case); Use-IsolatedCase $case
    $backupDirectory = Join-Path $case.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($backupDirectory)
    Copy-Item -LiteralPath $case.Target -Destination (Join-Path $backupDirectory 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $case.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $case.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $backupDirectory 'original.json') -Encoding utf8
    Copy-Item -LiteralPath $case.Source -Destination $case.Target -Force
    @{ schemaVersion = 1; status = 'Installed'; installedOutputHash = (Get-TestHash $case.Source); installationMode = 'Built' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $case.Backend.Root 'state.json') -Encoding utf8
    $verified = Verify-AesInstallation
    Assert-True $verified.VerificationPassed 'installed built font verifies without drawing claims'
    $case.State.Security[$case.Target] = 'O:BADG:BAD:(A;;FA;;;WD)'
    $badPermissions = Verify-AesInstallation
    Assert-True (-not $badPermissions.VerificationPassed) 'verification rejects owner/group/DACL drift'
    Assert-True ($badPermissions.VerificationReason -match 'owner, group, or DACL') 'verification reports permission drift'
    $case.State.Security[$case.Target] = 'O:BADG:BAD:(A;;FA;;;BA)'
    $finalizerId = 'f' * 32; $case.State.FinalizerTask = "\AppleEmojiSwitcher-Finalize-$finalizerId"
    @{ schemaVersion = 1; operationId = $finalizerId; operation = 'Install'; targetPath = $case.Target; stagePath = (Join-Path $case.Backend.Root 'stage\seguiemj.ffffffffffffffffffffffffffffffff.ttf'); pendingOutputHash = (Get-TestHash $case.Source); installationMode = 'Built'; anchorPath = (Join-Path $case.Backend.Root 'anchor\old-inode-ffffffffffffffffffffffffffffffff.ttf'); finalizerTaskName = $case.State.FinalizerTask } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $case.Backend.Root 'journal.json') -Encoding utf8
    $unfinishedFinalizer = Verify-AesInstallation
    Assert-True (-not $unfinishedFinalizer.VerificationPassed) 'installed bytes are not complete while finalizer remains registered'
    Assert-True ($unfinishedFinalizer.VerificationReason -match 'finalizer') 'verification identifies finalizer rollback state'
    $case.State.FinalizerTask = $null

    # Pinned mode verifies only the fixed release identity.  The temporary
    # private expected identity lets this isolated test use tiny fixture bytes;
    # production callers cannot set it through any exported parameter.
    $pinCase = New-IsolatedCase; $cases.Add($pinCase); Use-IsolatedCase $pinCase
    Set-TestPinnedIdentity $pinCase
    try {
        $badHashPath = Join-Path $pinCase.Root 'bad-hash.ttf'
        $badHashBytes = [System.IO.File]::ReadAllBytes($pinCase.Source); $badHashBytes[0] = $badHashBytes[0] -bxor 1
        [System.IO.File]::WriteAllBytes($badHashPath, $badHashBytes)
        $badHash = Install-AesFont -FontPath $badHashPath -PinnedApple
        Assert-Equal $badHash.Status 'Failed' 'pinned mode rejects an incorrect SHA-256'
        Assert-Equal $pinCase.State.QueueCount 0 'incorrect pinned hash never queues a replacement'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $pinCase.Backend.Root 'backup\seguiemj.ttf'))) 'incorrect pinned hash creates no original backup'

        $badSizePath = Join-Path $pinCase.Root 'bad-size.ttf'
        $originalBytes = [System.IO.File]::ReadAllBytes($pinCase.Source); $largerBytes = New-Object byte[] ($originalBytes.Length + 1); [Array]::Copy($originalBytes, $largerBytes, $originalBytes.Length)
        [System.IO.File]::WriteAllBytes($badSizePath, $largerBytes)
        $badSize = Install-AesFont -FontPath $badSizePath -PinnedApple
        Assert-Equal $badSize.Status 'Failed' 'pinned mode rejects an incorrect byte size'
        Assert-Equal $pinCase.State.QueueCount 0 'incorrect pinned size never queues a replacement'

        $pinned = Install-AesFont -FontPath $pinCase.Source -PinnedApple
        Assert-Equal $pinned.Status 'PendingInstall' ('pinned release queues a verified replacement: ' + $pinned.Reason)
        Assert-Equal $pinned.InstallationMode 'Pinned' 'pinned pending state records its mode'
        Assert-True (-not $pinned.RenderVerificationPending) 'pinned mode never claims a render-verification requirement'
        $pinnedJournal = Get-Content -Raw -LiteralPath (Join-Path $pinCase.Backend.Root 'journal.json') | ConvertFrom-Json
        Assert-Equal $pinnedJournal.installationMode 'Pinned' 'pinned mode reaches the finalizer journal'
        $pendingVerification = Verify-AesInstallation
        Assert-True (-not $pendingVerification.VerificationPassed) 'pending pinned replacement is not reported complete'
        $pinnedAgain = Install-AesFont -FontPath $pinCase.Source -PinnedApple
        Assert-Equal $pinnedAgain.Status 'PendingInstall' 'duplicate pinned request reports the existing transaction'
        Assert-Equal $pinCase.State.QueueCount 1 'duplicate pinned request does not queue again'

        # Simulate the consumed boot pair and a completed permission rollback,
        # then ensure a GUI/Built request cannot overwrite the installed pinned
        # font until the shared restore/reboot boundary has happened.
        Invoke-IsolatedBootMove $pinCase $pinnedJournal
        Invoke-IsolatedFinalizer $pinCase $pinnedJournal
        $pinStatePath = Join-Path $pinCase.Backend.Root 'state.json'
        $pinState = Get-Content -Raw -LiteralPath $pinStatePath | ConvertFrom-Json
        $pinState.PSObject.Properties.Remove('installationMode')
        $pinState | ConvertTo-Json | Set-Content -LiteralPath $pinStatePath -Encoding utf8
        $installedPinned = Get-AesSystemState
        Assert-Equal $installedPinned.InstallationMode 'Pinned' 'legacy state inference recognizes the fixed pinned hash'
        $crossMode = Install-AesFont -FontPath $pinCase.Source -ReportPath $pinCase.Coverage
        Assert-Equal $crossMode.Status 'Installed' 'cross-mode request reports the installed pinned font'
        Assert-Equal $pinCase.State.QueueCount 1 'cross-mode request does not overwrite or queue'
        $restorePinned = Restore-AesFont
        Assert-Equal $restorePinned.Status 'PendingRestore' ('CLI can restore a pinned installation created by the shared transaction core: ' + $restorePinned.Reason)
        Assert-Equal $restorePinned.InstallationMode 'Pinned' 'pending restore retains the installed mode for status reporting'
        $cancelPinnedRestore = Undo-AesPendingOperation
        Assert-Equal $cancelPinnedRestore.Status 'Cancelled' 'CLI can cancel the pending shared restore'
        $afterPinnedCancel = Get-AesSystemState
        Assert-Equal $afterPinnedCancel.InstallationMode 'Pinned' 'cancelled restore returns to the pinned installation mode'
    } finally { Reset-TestPinnedIdentity }

    # Old persistent state records have no mode field.  A non-pinned output is
    # conservatively inferred as Built so current GUI installations remain
    # compatible with the new CLI.
    $legacyCase = New-IsolatedCase; $cases.Add($legacyCase); Use-IsolatedCase $legacyCase
    $backupDirectory = Join-Path $legacyCase.Backend.Root 'backup'; [void][System.IO.Directory]::CreateDirectory($backupDirectory)
    Copy-Item -LiteralPath $legacyCase.Target -Destination (Join-Path $backupDirectory 'seguiemj.ttf')
    @{ schemaVersion = 1; originalHash = $legacyCase.OriginalHash; originalSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; originalOwnerAndAclSddl = 'O:BADG:BAD:(A;;FA;;;BA)'; fontRegistry = @{ Exists = $true }; targetPath = $legacyCase.Target; build = 22631 } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $backupDirectory 'original.json') -Encoding utf8
    Copy-Item -LiteralPath $legacyCase.Source -Destination $legacyCase.Target -Force
    @{ schemaVersion = 1; status = 'Installed'; outputHash = (Get-TestHash $legacyCase.Source) } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $legacyCase.Backend.Root 'state.json') -Encoding utf8
    $legacyMode = Get-AesSystemState
    Assert-Equal $legacyMode.InstallationMode 'Built' 'legacy state without a mode is inferred as Built'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\lib\Finalize-Transaction.ps1')) -match 'installationMode') 'startup finalizer persists installation mode into finalized state'

    'PASS Test-SystemTransaction.ps1: isolated boot finalization and cancellation retries, queue conflicts, ACL verification, and v1 compatibility.'
} finally {
    Clear-IsolatedCase
    Reset-TestPinnedIdentity
    foreach ($case in $cases) { Remove-IsolatedCase $case }
    Remove-Module SystemTransaction -Force -ErrorAction SilentlyContinue
}
