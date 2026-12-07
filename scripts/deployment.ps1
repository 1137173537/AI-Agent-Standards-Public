#Requires -Version 7.4

$script:SourceRoot = Split-Path -Parent $PSScriptRoot
$script:ReleaseFiles = @(
    'config/archive-meta.schema.json'
    'config/schema.json'
    'core/AGENTS.md'
    'rules/archiving.md'
    'rules/coding.md'
    'rules/frontend.md'
    'rules/git-safety.md'
    'rules/handoff.md'
    'rules/verification.md'
    'rules/writing.md'
)
$script:Utf8 = [System.Text.UTF8Encoding]::new($false, $true)

function Assert-PlainPath {
    param([string] $Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Managed path is a symbolic link or reparse point: $Path"
    }
}

function Read-JsonObject {
    param([string] $Path, [string[]] $Fields)

    Assert-PlainPath -Path $Path
    $value = $script:Utf8.GetString([IO.File]::ReadAllBytes($Path)) | ConvertFrom-Json -AsHashtable
    if ($value -isnot [System.Collections.IDictionary] -or
        @(Compare-Object -ReferenceObject $Fields -DifferenceObject @($value.Keys) -CaseSensitive).Count) {
        throw "Unexpected JSON fields: $Path"
    }
    $value
}

function Write-JsonObject {
    param([string] $Path, [System.Collections.IDictionary] $Value)

    $json = ($Value | ConvertTo-Json -Depth 8).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($Path, $json + "`n", $script:Utf8)
}

function Publish-File {
    param([string] $Pending, [string] $Destination, [string] $Backup)

    Assert-PlainPath $Destination
    if (Test-Path -LiteralPath $Destination) {
        $backupPath = if ($Backup) { $Backup } else { [NullString]::Value }
        [IO.File]::Replace($Pending, $Destination, $backupPath)
    } elseif ($Backup) {
        throw 'The damaged pointer disappeared before it could be preserved.'
    } else {
        [IO.File]::Move($Pending, $Destination)
    }
}

function Get-Release {
    param(
        [string] $Root,
        [string] $ManifestPath = (Join-Path $Root 'manifest.json'),
        [switch] $HistoricalSnapshot
    )

    $manifest = Read-JsonObject $ManifestPath @('schemaVersion', 'version', 'files')
    if ($manifest.schemaVersion -cne 1 -or $manifest.version -isnot [string] -or
        $manifest.version -cnotmatch '^\d+\.\d+\.\d+$' -or
        $manifest.files -isnot [System.Collections.IDictionary] -or
        -not $manifest.files.Contains('core/AGENTS.md') -or -not $manifest.files.Contains('config/schema.json')) {
        throw "Invalid release manifest: $ManifestPath"
    }
    $files = @($manifest.files.Keys)
    if (-not $HistoricalSnapshot -and @(Compare-Object $script:ReleaseFiles $files -CaseSensitive).Count) {
        throw "Current release manifest does not match its declared file set: $ManifestPath"
    }

    foreach ($relativePath in $files) {
        if ($relativePath -cne 'core/AGENTS.md' -and
            $relativePath -cnotmatch '^config/[a-z0-9_-]+(?:\.[a-z0-9_-]+)*\.json$' -and
            $relativePath -cnotmatch '^(rules|workflows|references)/(?:[a-z0-9_-]+/)*[a-z0-9_-]+\.md$') {
            throw "Invalid payload path in manifest: $relativePath"
        }
        if ($relativePath -match '(?:^|/)(?:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:/|\.)') {
            throw "Reserved Windows path in manifest: $relativePath"
        }
        if (-not $HistoricalSnapshot) {
            for ($parent = Split-Path -Parent $relativePath; $parent; $parent = Split-Path -Parent $parent) {
                Assert-PlainPath (Join-Path $Root $parent)
            }
        }
        $file = Join-Path $Root $relativePath
        Assert-PlainPath $file
        $expected = $manifest.files[$relativePath]
        if ($expected -isnot [string] -or $expected -cnotmatch '^[a-fA-F0-9]{64}$' -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $expected) {
            throw "Release integrity check failed: $relativePath"
        }
        $null = $script:Utf8.GetString([IO.File]::ReadAllBytes($file))
    }

    $coreBytes = [IO.File]::ReadAllBytes((Join-Path $Root 'core/AGENTS.md'))
    if (-not $HistoricalSnapshot -and ($coreBytes.Length -lt 8KB -or $coreBytes.Length -gt 12KB)) {
        throw "Core must be 8-12 KiB in UTF-8, found $($coreBytes.Length) bytes."
    }
    $core = $script:Utf8.GetString($coreBytes)
    $references = @([regex]::Matches($core, '`(rules/[^`]+\.md)`') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $ruleFiles = @($files | Where-Object { $_.StartsWith('rules/') })
    if ($ruleFiles.Count -ne $references.Count -or
        ($ruleFiles.Count -and @(Compare-Object $ruleFiles $references -CaseSensitive).Count)) {
        throw 'Core references do not match the released specialized rules.'
    }

    [pscustomobject]@{
        Version = $manifest.version
        ManifestHash = (Get-FileHash -LiteralPath $ManifestPath -Algorithm SHA256).Hash
        CoreBytes = $coreBytes.Length
        Files = $files
    }
}

function Get-DeploymentPaths {
    param([string] $StateRoot)

    if (-not $StateRoot) {
        if (-not $env:LOCALAPPDATA) { throw 'LOCALAPPDATA is unset. Specify -StateRoot.' }
        $StateRoot = Join-Path $env:LOCALAPPDATA 'AI-Agent-Standards'
    }
    if (-not [IO.Path]::IsPathFullyQualified($StateRoot)) { throw '-StateRoot must be an absolute path.' }
    $root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($StateRoot))
    if ($root -eq [IO.Path]::GetPathRoot($root)) { throw 'Use a dedicated state directory, not a drive root.' }
    $ancestor = $root
    while ($ancestor) {
        Assert-PlainPath $ancestor
        $ancestor = [IO.Path]::GetDirectoryName($ancestor)
    }

    $paths = @{
        Root = $root
        Current = Join-Path $root 'current.json'
        Snapshots = Join-Path $root 'snapshots'
        Lock = Join-Path $root 'deployment.lock'
    }
    $paths
}

function Get-ArchiveDirectory {
    param([string] $Path)

    if (-not $Path -or -not [IO.Path]::IsPathFullyQualified($Path)) {
        throw 'The archive directory must be a fully qualified path.'
    }
    $archivePath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    if (-not [IO.Directory]::Exists($archivePath)) { throw "Archive directory does not exist: $archivePath" }
    $items = [IO.Directory]::EnumerateFileSystemEntries($archivePath).GetEnumerator()
    try { $null = $items.MoveNext() } finally { $items.Dispose() }
    $archivePath
}

function Test-ArchiveWriteAccess {
    param([string] $Path)

    $probeDirectory = Join-Path $Path ('.ai-agent-standards-probe-' + [guid]::NewGuid().ToString('N'))
    $probeFile = Join-Path $probeDirectory 'write.tmp'
    try {
        $null = [IO.Directory]::CreateDirectory($probeDirectory)
        try {
            $stream = [IO.File]::Open($probeFile, 'CreateNew', 'Write', 'None')
            try {
                $stream.WriteByte(1)
            } finally {
                $stream.Dispose()
                [IO.File]::Delete($probeFile)
            }
        } finally {
            [IO.Directory]::Delete($probeDirectory)
        }
    } catch {
        throw "Archive write check failed for '$Path'. Probe location if retained: '$probeDirectory'. $($_.Exception.Message)"
    }
}

function Get-ManagedFileNames {
    param([string] $Path, [string] $Root = $Path)

    foreach ($entry in Get-ChildItem -LiteralPath $Path -Force) {
        Assert-PlainPath $entry.FullName
        if ($entry.PSIsContainer) {
            Get-ManagedFileNames -Path $entry.FullName -Root $Root
        } else {
            [IO.Path]::GetRelativePath($Root, $entry.FullName).Replace('\', '/')
        }
    }
}

function Get-Snapshot {
    param(
        [hashtable] $Paths,
        [string] $Id,
        [string] $ExpectedStateHash,
        [string] $Root = (Join-Path $Paths.Snapshots $Id)
    )

    if ($Id -cnotmatch '^[a-f0-9]{32}$') { throw "Invalid snapshot ID: $Id" }
    Assert-PlainPath $Paths.Snapshots
    Assert-PlainPath $root
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw "Snapshot directory is missing: $Id" }
    $actualFiles = @(Get-ManagedFileNames $root)

    $statePath = Join-Path $root 'install-state.json'
    $stateHash = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
    if ($ExpectedStateHash -and $stateHash -ne $ExpectedStateHash) {
        throw "Installed state was modified: $Id"
    }
    $state = Read-JsonObject $statePath @('schemaVersion', 'id', 'version', 'manifestSha256', 'settingsSha256')
    $release = Get-Release -Root $root -HistoricalSnapshot
    $expectedFiles = $release.Files + @('manifest.json', 'settings.json', 'install-state.json')
    if (@(Compare-Object $expectedFiles $actualFiles -CaseSensitive).Count) {
        throw "Snapshot contains missing or unexpected files: $Id"
    }
    $settingsPath = Join-Path $root 'settings.json'
    $settings = Read-JsonObject $settingsPath @('schemaVersion', 'archiveRoot')
    if ($state.schemaVersion -cne 1 -or $state.id -cne $Id -or $state.version -cne $release.Version -or
        $state.manifestSha256 -ne $release.ManifestHash -or
        $state.settingsSha256 -ne (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256).Hash -or
        $settings.schemaVersion -cne 1 -or $settings.archiveRoot -isnot [string] -or
        -not [IO.Path]::IsPathFullyQualified($settings.archiveRoot)) {
        throw "Installed snapshot was modified or is incompatible: $Id"
    }

    [pscustomobject]@{
        Id = $Id
        Root = $root
        Version = $release.Version
        CoreBytes = $release.CoreBytes
        ManifestHash = $release.ManifestHash
        ArchiveRoot = $settings.archiveRoot
        StateHash = $stateHash
    }
}

function Get-CurrentPointer {
    param([hashtable] $Paths)

    Assert-PlainPath $Paths.Current
    if (-not (Test-Path -LiteralPath $Paths.Current)) { return }
    $current = Read-JsonObject $Paths.Current @('schemaVersion', 'snapshotId', 'stateSha256')
    if ($current.schemaVersion -cne 1) { throw 'Unsupported current.json schema.' }
    if ($null -eq $current.snapshotId -and $null -eq $current.stateSha256) { return $current }
    if ($current.snapshotId -isnot [string] -or $current.stateSha256 -isnot [string] -or
        $current.snapshotId -cnotmatch '^[a-f0-9]{32}$' -or
        $current.stateSha256 -cnotmatch '^[a-fA-F0-9]{64}$') { throw 'Invalid current.json pointer.' }
    $current
}

function Get-DeploymentObservation {
    param([hashtable] $Paths, [switch] $Recover)

    $active = $null
    $damagedPointerHash = $null
    try {
        $current = Get-CurrentPointer -Paths $Paths
        if ($current.snapshotId) {
            $active = Get-Snapshot -Paths $Paths -Id $current.snapshotId -ExpectedStateHash $current.stateSha256
        }
    } catch {
        if (-not $Recover) { throw }
        Assert-PlainPath $Paths.Current
        $damagedPointerHash = (Get-FileHash -LiteralPath $Paths.Current -Algorithm SHA256).Hash
    }
    if ($Recover -and -not $damagedPointerHash) {
        throw '-Recover requires a damaged active installation. Use normal rollback for a healthy or inactive installation.'
    }
    @{ Active = $active; DamagedPointerHash = $damagedPointerHash }
}

function New-Snapshot {
    param([hashtable] $Paths, [pscustomobject] $Release, [string] $ArchiveRoot)

    $id = [guid]::NewGuid().ToString('N')
    $staging = Join-Path $Paths.Root ".staging-$id"
    $snapshotRoot = Join-Path $Paths.Snapshots $id
    foreach ($relativePath in $Release.Files + 'manifest.json') {
        $destination = Join-Path $staging $relativePath
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
        [IO.File]::Copy((Join-Path $script:SourceRoot $relativePath), $destination)
    }
    $settingsPath = Join-Path $staging 'settings.json'
    Write-JsonObject $settingsPath @{ schemaVersion = 1; archiveRoot = $ArchiveRoot }
    Write-JsonObject (Join-Path $staging 'install-state.json') @{
        schemaVersion = 1
        id = $id
        version = $Release.Version
        manifestSha256 = $Release.ManifestHash
        settingsSha256 = (Get-FileHash -LiteralPath $settingsPath -Algorithm SHA256).Hash
    }
    $snapshot = Get-Snapshot -Paths $Paths -Id $id -Root $staging
    [IO.Directory]::Move($staging, $snapshotRoot)
    $snapshot.Root = $snapshotRoot
    $snapshot
}

function Set-ActiveSnapshot {
    param([hashtable] $Paths, [pscustomobject] $Snapshot, [string] $Backup)

    $next = Join-Path $Paths.Root ('.current-' + [guid]::NewGuid().ToString('N') + '.tmp')
    Write-JsonObject $next @{ schemaVersion = 1; snapshotId = $Snapshot.Id; stateSha256 = $Snapshot.StateHash }
    $pointer = Read-JsonObject $next @('schemaVersion', 'snapshotId', 'stateSha256')
    if ($pointer.snapshotId -cne $Snapshot.Id -or $pointer.stateSha256 -cne $Snapshot.StateHash) {
        throw 'Could not verify the pending installation pointer.'
    }
    Publish-File -Pending $next -Destination $Paths.Current -Backup $Backup
}

function Invoke-StandardsDeployment {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [ValidateSet('Install', 'Update', 'Uninstall')] [string] $Operation,
        [string] $ArchiveRoot,
        [string] $Rollback,
        [switch] $Recover,
        [string] $StateRoot
    )

    . (Join-Path $script:SourceRoot 'scripts/adapter.ps1')
    $paths = Get-DeploymentPaths -StateRoot $StateRoot
    $journal = Join-Path $paths.Root 'adapter-transition.json'
    Assert-PlainPath $journal
    if (Test-Path -LiteralPath $journal) {
        if (-not $PSCmdlet.ShouldProcess($paths.Root, 'Reconcile the interrupted tool-entry transition')) { return }
        Assert-PlainPath $paths.Lock
        $recoveryLock = [IO.File]::Open($paths.Lock, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            if (Test-Path -LiteralPath $journal) { Repair-AdapterTransition -Paths $paths -JournalPath $journal }
        } finally {
            $recoveryLock.Dispose()
        }
    }
    $registrations = @(Get-AdapterRegistrations -Paths $paths)
    $observed = Get-DeploymentObservation -Paths $paths -Recover:$Recover
    $active = $observed.Active
    $replacement = $null
    $unchanged = $false
    if ($Rollback) {
        $replacement = Get-Snapshot -Paths $paths -Id $Rollback
        $ArchiveRoot = Get-ArchiveDirectory -Path $replacement.ArchiveRoot
        $action = "Activate backup $Rollback (version $($replacement.Version))"
        if ($Recover) { $action = "Preserve the damaged pointer and activate backup $Rollback" }
    } elseif ($Operation -eq 'Uninstall') {
        if (-not $active) { return 'No active installation.' }
        $action = "Deactivate $($active.Id) and retain its backup"
    } else {
        if ($Operation -eq 'Update' -and -not $active) { throw 'No active installation. Run install.ps1 first.' }
        if (-not $PSBoundParameters.ContainsKey('ArchiveRoot')) { $ArchiveRoot = $active.ArchiveRoot }
        $ArchiveRoot = Get-ArchiveDirectory -Path $ArchiveRoot
        $release = Get-Release -Root $script:SourceRoot
        $unchanged = $active -and $active.ManifestHash -eq $release.ManifestHash -and
            [IO.Path]::TrimEndingDirectorySeparator($active.ArchiveRoot) -eq $ArchiveRoot
        if ($Operation -eq 'Install' -and $active -and -not $unchanged) { throw 'An installation is already active. Use update.ps1.' }
        if ($active -and [version] $release.Version -lt [version] $active.Version) {
            throw 'The source version is older than the active version. Use an explicit rollback.'
        }
        $action = "$Operation version $($release.Version), archive directory $ArchiveRoot"
    }

    if ($registrations.Count) {
        $action += '; synchronize registered tool entries: ' + (($registrations | ForEach-Object { $_.Target.Path }) -join ', ')
    }
    if (-not $PSCmdlet.ShouldProcess($paths.Root, $action)) { return }
    if ($ArchiveRoot) { Test-ArchiveWriteAccess -Path $ArchiveRoot }
    if ($unchanged -and -not $registrations.Count) { return "Version $($release.Version) is already active with this configuration." }
    $null = [IO.Directory]::CreateDirectory($paths.Root)
    Assert-PlainPath $paths.Lock
    $lock = [IO.File]::Open($paths.Lock, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        Assert-PlainPath $journal
        if (Test-Path -LiteralPath $journal) { throw 'A deployment transition started after preview. Retry after it completes.' }
        $previewTargets = @($registrations | ForEach-Object { $_.Target.Path })
        $currentTargets = @(Get-AdapterRegistrations -Paths $paths | ForEach-Object { $_.Target.Path })
        if (($previewTargets -join [char]0) -cne ($currentTargets -join [char]0)) {
            throw 'Registered tool entries changed after preview. Inspect them and retry.'
        }
        $locked = Get-DeploymentObservation -Paths $paths -Recover:$Recover
        if ($locked.Active.Id -ne $active.Id -or $locked.Active.StateHash -ne $active.StateHash -or
            $locked.DamagedPointerHash -ne $observed.DamagedPointerHash) {
            throw 'The active installation changed. Inspect it and retry.'
        }
        if ($unchanged) {
            $replacement = $locked.Active
        } elseif ($Rollback) {
            $replacement = Get-Snapshot -Paths $paths -Id $Rollback -ExpectedStateHash $replacement.StateHash
        } elseif ($Operation -ne 'Uninstall') {
            Assert-PlainPath $paths.Snapshots
            $null = [IO.Directory]::CreateDirectory($paths.Snapshots)
            $replacement = New-Snapshot -Paths $paths -Release $release -ArchiveRoot $ArchiveRoot
        }
        $backup = if ($Recover) { Join-Path $paths.Root ('.recovery-' + [guid]::NewGuid().ToString('N') + '-current.json') }
        $adapterCount = Invoke-AdapterTransition -Paths $paths -Active $locked.Active -Replacement $replacement -PointerBackup $backup -KeepPointer:$unchanged
        [pscustomobject]@{
            Operation = if ($Rollback) { 'Rollback' } else { $Operation }
            StateRoot = $paths.Root
            ActiveSnapshot = $replacement.Id
            PreviousSnapshot = $active.Id
            Version = $replacement.Version
            ArchiveRoot = $replacement.ArchiveRoot
            PreservedPointer = $backup
            SynchronizedAdapters = $adapterCount
        }
    } finally {
        $lock.Dispose()
    }
}
