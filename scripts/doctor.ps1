#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param([string] $StateRoot, [switch] $CheckArchiveWrite)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
. "$PSScriptRoot/adapter.ps1"
$paths = Get-DeploymentPaths -StateRoot $StateRoot
$source = $null
$sourceError = $null
try {
    $source = Get-Release -Root $script:SourceRoot
} catch {
    $sourceError = $_.Exception.Message
}

$current = $null
$pointerError = $null
try {
    $current = Get-CurrentPointer -Paths $paths
} catch {
    $pointerError = $_.Exception.Message
}

$active = $null
$activeError = $null
$archiveError = $null
$archiveReadStatus = 'NotChecked'
$archiveWriteStatus = 'NotChecked'
if ($current.snapshotId) {
    try {
        $active = Get-Snapshot -Paths $paths -Id $current.snapshotId -ExpectedStateHash $current.stateSha256
    } catch {
        $activeError = $_.Exception.Message
    }
}
if ($active) {
    try {
        $archivePath = Get-ArchiveDirectory -Path $active.ArchiveRoot
        $archiveReadStatus = 'Readable'
    } catch {
        $archiveReadStatus = 'Failed'
        $archiveError = $_.Exception.Message
    }
    if ($archiveReadStatus -eq 'Readable' -and $CheckArchiveWrite -and
        $PSCmdlet.ShouldProcess($archivePath, 'Create and remove an archive write probe')) {
        try {
            Test-ArchiveWriteAccess -Path $archivePath
            $archiveWriteStatus = 'Writable'
        } catch {
            $archiveWriteStatus = 'Failed'
            $archiveError = $_.Exception.Message
        }
    }
}

$snapshots = @()
$snapshotScanError = $null
try {
    Assert-PlainPath $paths.Snapshots
    if (Test-Path -LiteralPath $paths.Snapshots) {
        if (-not (Test-Path -LiteralPath $paths.Snapshots -PathType Container)) {
            throw "Snapshot location is not a directory: $($paths.Snapshots)"
        }
        $snapshots = @(Get-ChildItem -LiteralPath $paths.Snapshots -Directory -Force |
            Where-Object { $_.Name -cmatch '^[a-f0-9]{32}$' } | Sort-Object Name | ForEach-Object {
                $id = $_.Name
                try {
                    $snapshot = if ($id -eq $active.Id) { $active } else { Get-Snapshot -Paths $paths -Id $id }
                    [pscustomobject]@{ Id = $id; Status = 'Valid'; Version = $snapshot.Version; Error = $null }
                } catch {
                    [pscustomobject]@{ Id = $id; Status = 'Broken'; Version = $null; Error = $_.Exception.Message }
                }
            })
    }
} catch {
    $snapshotScanError = $_.Exception.Message
}

$adapterError = $null
$adapterChecks = @()
$pendingTransition = $false
try {
    $journal = Join-Path $paths.Root 'adapter-transition.json'
    Assert-PlainPath $journal
    $pendingTransition = Test-Path -LiteralPath $journal
    $adapterChecks = @(foreach ($item in Get-AdapterRegistrations -Paths $paths) {
        $target = $item.Target
        $status = 'Dormant'
        $errorMessage = $null
        try {
            Assert-AdapterPath -Target $target -CheckOverride:([bool] $active)
            $owner = Get-AdapterOwner -Paths $paths -Tool $item.Tool
            $entry = Read-AdapterEntry -Path $target.Path -Owner $owner
            if ($active) {
                $preview = Get-AdapterPreview -Tool $item.Tool -Target $target -Paths $paths -Active $active
                $expected = New-AdapterEntry -Existing $entry -Preview $preview -Owner $owner
                $status = if ($entry.Managed -and $entry.Text -ceq $expected) { 'Current' } else { 'NeedsSync' }
            } elseif ($entry.Managed) {
                $status = 'NeedsSync'
            }
        } catch {
            $status = 'Error'
            $errorMessage = $_.Exception.Message
        }
        [pscustomobject]@{ Tool = $item.Tool; Path = $target.Path; Status = $status; Error = $errorMessage }
    })
} catch {
    $adapterError = $_.Exception.Message
}

[pscustomobject]@{
    SourceStatus = if ($sourceError) { 'Invalid' } else { 'Valid' }
    SourceError = $sourceError
    SourceVersion = $source.Version
    SourceCoreBytes = $source.CoreBytes
    PointerStatus = if ($pointerError) { 'Invalid' } elseif (-not $current) { 'Missing' } elseif ($current.snapshotId) { 'Valid' } else { 'Inactive' }
    PointerError = $pointerError
    Installed = [bool] $active
    ActiveStatus = if ($activeError) { 'Broken' } elseif ($active) { 'Valid' } else { 'Unavailable' }
    ActiveError = $activeError
    SelectedSnapshot = $current.snapshotId
    InstalledVersion = $active.Version
    InstalledCoreBytes = $active.CoreBytes
    ActiveSnapshot = $active.Id
    ActiveRoot = $active.Root
    ArchiveRoot = $active.ArchiveRoot
    ArchiveReadStatus = $archiveReadStatus
    ArchiveWriteStatus = $archiveWriteStatus
    ArchiveError = $archiveError
    AvailableSnapshots = @($snapshots | Where-Object Status -eq 'Valid' | Select-Object -ExpandProperty Id)
    SnapshotChecks = $snapshots
    SnapshotScanError = $snapshotScanError
    PowerShellVersion = $PSVersionTable.PSVersion.ToString()
    ToolCommandsFound = @(Get-Command -Name codex, cline, dsh -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Name -Unique)
    AdapterChecks = $adapterChecks
    AdapterError = $adapterError
    PendingAdapterTransition = $pendingTransition
}

if ($sourceError -or $pointerError -or $activeError -or $archiveError -or $snapshotScanError -or
    $adapterError -or $pendingTransition -or @($adapterChecks | Where-Object { $_.Status -in @('NeedsSync','Error') }).Count) { exit 1 }
exit 0
