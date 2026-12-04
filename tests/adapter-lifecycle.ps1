#Requires -Version 7.4
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$root = Join-Path $temp ('agent-standards-adapter-tests-' + [guid]::NewGuid().ToString('N'))
$state = Join-Path $root 'state'
$archiveA = Join-Path $root '归档 A'
$archiveB = Join-Path $root '归档 B'
$codex = Join-Path $root 'codex'
$entry = Join-Path $codex 'AGENTS.md'
$override = Join-Path $codex 'AGENTS.override.md'
$configure = Join-Path $project 'scripts/configure-adapter.ps1'
$passed = $false

function Assert-Test([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Refused([scriptblock] $Action, [string] $Pattern) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected refusal: $Pattern"
}

try {
    foreach ($folder in $archiveA, $archiveB, $codex) {
        $null = [IO.Directory]::CreateDirectory($folder)
    }
    $first = & "$project/scripts/install.ps1" -StateRoot $state -ArchiveRoot $archiveA
    $firstPointerHash = (Get-FileHash -LiteralPath (Join-Path $state 'current.json')).Hash.ToLowerInvariant()
    $original = "Existing user rules`r`n"
    $encodingWithBom = [Text.UTF8Encoding]::new($true)
    [IO.File]::WriteAllText($entry, $original, $encodingWithBom)
    $originalBytes = [IO.File]::ReadAllBytes($entry)

    $null = & $configure -Tool Codex -ToolRoot $codex -StateRoot $state -WhatIf
    Assert-Test (([IO.File]::ReadAllBytes($entry) -join ',') -ceq ($originalBytes -join ',') -and
        -not (Test-Path -LiteralPath (Join-Path $state 'adapter-backups'))) 'Preview wrote an entry or a backup.'
    [IO.File]::WriteAllText($override, 'User override')
    Assert-Refused { & $configure -Tool Codex -ToolRoot $codex -StateRoot $state } 'override takes precedence'
    Assert-Test ([IO.File]::ReadAllText($override) -ceq 'User override') 'The override was changed.'
    [IO.File]::Delete($override)

    $applied = & $configure -Tool Codex -ToolRoot $codex -StateRoot $state
    Assert-Test (([IO.File]::ReadAllBytes($applied.BackupPath) -join ',') -ceq ($originalBytes -join ',')) 'Original backup did not preserve the bytes.'
    $bytes = [IO.File]::ReadAllBytes($entry)
    Assert-Test (($bytes[0..($originalBytes.Length - 1)] -join ',') -ceq ($originalBytes -join ',')) 'User text, BOM, or CRLF changed.'
    $text = [IO.File]::ReadAllText($entry)
    Assert-Test ($text.Contains($first.ActiveSnapshot) -and $text.Contains('current.json')) 'Snapshot identification or stale-entry guard is missing.'

    $otherTargets = @{}
    foreach ($tool in 'Cline', 'DSH') {
        $temporaryTool = Join-Path $root $tool
        $configured = & $configure -Tool $tool -ToolRoot $temporaryTool -StateRoot $state
        $otherTargets[$tool] = $configured.TargetPath
        Assert-Test ((Test-Path -LiteralPath $configured.TargetPath -PathType Leaf) -and -not $configured.BackupPath) "$tool did not create an independent entry."
    }

    $second = & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveB
    $syncedBytes = [IO.File]::ReadAllBytes($entry)
    $syncedText = [IO.File]::ReadAllText($entry)
    Assert-Test ($second.SynchronizedAdapters -eq 3 -and $syncedText.Contains($second.ActiveSnapshot) -and
        [regex]::Matches($syncedText, '<!-- BEGIN AI-Agent-Standards').Count -eq 1) 'Update did not synchronize all adapters exactly once.'
    foreach ($tool in 'Cline', 'DSH') {
        Assert-Test ([IO.File]::ReadAllText($otherTargets[$tool]).Contains($second.ActiveSnapshot)) "$tool did not follow the active snapshot."
    }
    $doctor = & "$project/scripts/doctor.ps1" -StateRoot $state
    Assert-Test ($LASTEXITCODE -eq 0 -and $doctor.AdapterChecks.Count -eq 3 -and
        @($doctor.AdapterChecks | Where-Object Status -ne 'Current').Count -eq 0) 'Doctor did not confirm synchronized entries.'
    $backupDirectory = Join-Path $state 'adapter-backups'
    $backupCount = @(Get-ChildItem -LiteralPath $backupDirectory).Count
    $null = & $configure -Tool Codex -ToolRoot $codex -StateRoot $state
    Assert-Test (@(Get-ChildItem -LiteralPath $backupDirectory).Count -eq $backupCount) 'Repeated configuration created a backup.'

    $beforeFailure = @{}
    foreach ($path in $entry, $otherTargets.Cline, $otherTargets.DSH) {
        $beforeFailure[$path] = (Get-FileHash -LiteralPath $path).Hash
    }
    $blocked = [IO.File]::Open($otherTargets.DSH, 'Open', 'Read', 'Read')
    try {
        Assert-Refused { & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveA } 'Replace'
    } finally {
        $blocked.Dispose()
    }
    $stillActive = & "$project/scripts/doctor.ps1" -StateRoot $state
    Assert-Test ($LASTEXITCODE -eq 0 -and $stillActive.ActiveSnapshot -eq $second.ActiveSnapshot -and
        -not $stillActive.PendingAdapterTransition) 'A failed adapter write changed the active pointer or left unresolved work.'
    foreach ($path in $beforeFailure.Keys) {
        Assert-Test ((Get-FileHash -LiteralPath $path).Hash -eq $beforeFailure[$path]) "A failed transition changed $path."
    }

    . "$project/scripts/deployment.ps1"
    . "$project/scripts/adapter.ps1"
    $paths = Get-DeploymentPaths -StateRoot $state
    $target = Get-AdapterTarget -Tool Codex -ToolRoot $codex
    $journal = Join-Path $state 'adapter-transition.json'
    $entryHash = Get-AdapterFileHash $entry
    $savedName = Split-Path -Leaf (Save-AdapterBackup -Paths $paths -Tool Codex -Target $target -ExpectedHash $entryHash)
    $partial = $syncedText + 'Interrupted transition fixture'
    $partialHash = Get-AdapterTextHash $partial
    Save-AdapterMetadata -Path $journal -Content @{
        schemaVersion = 1; beforePointer = Get-AdapterFileHash $paths.Current
        afterId = '00000000000000000000000000000000'; afterStateHash = ('0' * 64)
        items = @(@{ tool = 'Codex'; toolRoot = $codex; before = $entryHash; after = $partialHash; backupName = $savedName })
    }
    [IO.File]::WriteAllText($entry, $partial, [Text.UTF8Encoding]::new($false))
    $doctor = & "$project/scripts/doctor.ps1" -StateRoot $state
    Assert-Test ($LASTEXITCODE -eq 1 -and $doctor.PendingAdapterTransition) 'Doctor missed an interrupted transition.'
    $null = & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveB -WhatIf
    Assert-Test ((Get-AdapterFileHash $entry) -eq $partialHash -and (Test-Path -LiteralPath $journal)) 'Recovery preview edited the interrupted transition.'
    $null = & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveB
    Assert-Test ((Get-AdapterFileHash $entry) -eq $entryHash -and -not (Test-Path -LiteralPath $journal)) 'Retry did not restore the interrupted tool entry.'
    $committed = Get-CurrentPointer -Paths $paths
    Save-AdapterMetadata -Path $journal -Content @{
        schemaVersion = 1; beforePointer = $firstPointerHash
        afterId = $committed.snapshotId; afterStateHash = $committed.stateSha256
        items = @(@{
            tool = 'Codex'; toolRoot = $codex
            before = Get-AdapterFileHash $applied.BackupPath
            after = $entryHash
            backupName = Split-Path -Leaf $applied.BackupPath
        })
    }
    $null = & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveB
    Assert-Test ((Get-AdapterFileHash $entry) -eq $entryHash -and -not (Test-Path -LiteralPath $journal)) 'Retry did not finalize an already committed transition.';

    $unrelated = Join-Path $root 'unrelated-state'
    Assert-Refused { & $configure -Tool Codex -ToolRoot $codex -StateRoot $unrelated -Remove } 'different state directory'
    Assert-Test (-not (Test-Path -LiteralPath $unrelated)) 'A foreign entry changed unrelated state.'
    $tampered = $syncedText.Replace('归档目录从', '手工更改')
    [IO.File]::WriteAllText($entry, $tampered, $encodingWithBom)
    Assert-Refused { & $configure -Tool Codex -ToolRoot $codex -StateRoot $state -Remove } 'was changed'
    Assert-Test ([IO.File]::ReadAllText($entry) -ceq $tampered) 'A user edit inside the managed block was overwritten.'
    [IO.File]::WriteAllBytes($entry, $syncedBytes)

    $editedPrefix = $original.Replace('Existing user rules', 'Updated user rules')
    [IO.File]::WriteAllText($entry, $syncedText.Replace($original, $editedPrefix), $encodingWithBom)
    $rollback = & "$project/scripts/update.ps1" -StateRoot $state -Rollback $first.ActiveSnapshot
    Assert-Test ($rollback.SynchronizedAdapters -eq 3 -and [IO.File]::ReadAllText($entry).Contains($first.ActiveSnapshot)) 'Rollback did not synchronize the old snapshot.'
    $removed = & "$project/scripts/uninstall.ps1" -StateRoot $state
    Assert-Test ($removed.SynchronizedAdapters -eq 3 -and [IO.File]::ReadAllText($entry) -ceq $editedPrefix) 'Uninstall did not preserve the edited user prefix.'
    Assert-Test (([IO.File]::ReadAllBytes($entry)[0..2] -join ',') -eq '239,187,191') 'Uninstall changed the original BOM.'
    foreach ($tool in 'Cline', 'DSH') {
        Assert-Test (-not (Test-Path -LiteralPath $otherTargets[$tool])) "$tool uninstall left a project-created entry."
    }
    $doctor = & "$project/scripts/doctor.ps1" -StateRoot $state
    Assert-Test ($LASTEXITCODE -eq 0 -and -not $doctor.Installed -and $doctor.AdapterChecks.Count -eq 3 -and
        @($doctor.AdapterChecks | Where-Object Status -ne 'Dormant').Count -eq 0) 'Inactive registrations were not retained for recovery.'
    $restored = & "$project/scripts/update.ps1" -StateRoot $state -Rollback $second.ActiveSnapshot
    Assert-Test ($restored.SynchronizedAdapters -eq 3 -and [IO.File]::ReadAllText($entry).Contains($second.ActiveSnapshot)) 'Snapshot recovery did not restore registered adapters.'

    $removed = & $configure -Tool Codex -ToolRoot $codex -StateRoot $state -Remove
    Assert-Test (-not $removed.Managed -and [IO.File]::ReadAllText($entry) -ceq $editedPrefix -and
        (Test-Path -LiteralPath $removed.BackupPath -PathType Leaf)) 'Explicit removal did not restore the user file.'
    foreach ($tool in 'Cline', 'DSH') {
        $removed = & $configure -Tool $tool -ToolRoot (Join-Path $root $tool) -StateRoot $state -Remove
        Assert-Test (-not (Test-Path -LiteralPath $otherTargets[$tool]) -and (Test-Path -LiteralPath $removed.BackupPath)) "$tool removal did not back up and remove the project-created entry."
    }
    $null = & "$project/scripts/update.ps1" -StateRoot $state -ArchiveRoot $archiveA
    Assert-Test ([IO.File]::ReadAllText($entry) -ceq $editedPrefix -and -not (Test-Path -LiteralPath $otherTargets.Cline) -and
        -not (Test-Path -LiteralPath $otherTargets.DSH)) 'A later update recreated an explicitly unregistered entry.'

    [IO.File]::WriteAllBytes($otherTargets.Cline, [byte[]] @())
    $null = & $configure -Tool Cline -ToolRoot (Join-Path $root 'Cline') -StateRoot $state
    $null = & $configure -Tool Cline -ToolRoot (Join-Path $root 'Cline') -StateRoot $state -Remove
    Assert-Test ((Test-Path -LiteralPath $otherTargets.Cline -PathType Leaf) -and
        (Get-Item -LiteralPath $otherTargets.Cline).Length -eq 0) 'An originally empty user file was removed.'

    $passed = $true
    'PASS: adapter backup, auto-sync, failed-write rollback, interrupted recovery, uninstall, restore, and explicit removal.'
} finally {
    if ($passed -and (Split-Path -Parent $root) -ceq $temp -and
        (Split-Path -Leaf $root) -cmatch '^agent-standards-adapter-tests-[a-f0-9]{32}$' -and
        -not ((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    } else {
        Write-Warning "Adapter test files retained for inspection: $root"
    }
}
