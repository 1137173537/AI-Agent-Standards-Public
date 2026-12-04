#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [ValidateSet('Codex', 'Cline', 'DSH')] [string] $Tool,
    [string] $StateRoot,
    [string] $ToolRoot,
    [switch] $Remove
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
. "$PSScriptRoot/adapter.ps1"
$paths = Get-DeploymentPaths -StateRoot $StateRoot
$journal = Join-Path $paths.Root 'adapter-transition.json'
Assert-PlainPath $journal
if (Test-Path -LiteralPath $journal) { throw 'A deployment transition is pending. Retry the deployment operation before configuring adapters.' }

$target = Get-AdapterTarget -Tool $Tool -ToolRoot $ToolRoot
Assert-AdapterPath -Target $target -CheckOverride:(-not $Remove)
$owner = Get-AdapterOwner -Paths $paths -Tool $Tool
$entry = Read-AdapterEntry -Path $target.Path -Owner $owner
$registration = Get-AdapterRegistrationPath -Paths $paths -Tool $Tool -Target $target
$registered = Test-Path -LiteralPath $registration -PathType Leaf
$preview = $null
$bytes = $null
$changed = $false
if ($Remove) {
    if (-not $entry.Managed -and -not $registered) { return 'No managed adapter entry.' }
    $action = 'Remove the managed rules block and unregister the entry'
    $changed = $entry.Managed
    if ($entry.OriginallyExisted -or $entry.Prefix) { $bytes = $script:Utf8.GetBytes($entry.Prefix) }
} else {
    $preview = Get-AdapterPreview -Tool $Tool -Target $target -Paths $paths
    $action = "Register and write managed rules for snapshot $($preview.SnapshotId)"
    $text = New-AdapterEntry -Existing $entry -Preview $preview -Owner $owner
    $changed = $text -cne $entry.Text
    if (-not $changed -and $registered) { return 'The adapter already matches the active snapshot.' }
    $bytes = $script:Utf8.GetBytes($text)
}

if (-not $PSCmdlet.ShouldProcess($target.Path, $action)) { return }

$null = [IO.Directory]::CreateDirectory($paths.Root)
Assert-PlainPath $paths.Lock
$lock = [IO.File]::Open($paths.Lock, 'OpenOrCreate', 'ReadWrite', 'None')
$backup = $null
try {
    Assert-PlainPath $journal
    if (Test-Path -LiteralPath $journal) { throw 'A deployment transition started after preview. Retry after it completes.' }
    Assert-AdapterPath -Target $target -CheckOverride:(-not $Remove)
    $current = Read-AdapterEntry -Path $target.Path -Owner $owner
    Assert-PlainPath $registration
    if ($current.Exists -ne $entry.Exists -or $current.Text -cne $entry.Text -or
        (Test-Path -LiteralPath $registration -PathType Leaf) -ne $registered) {
        throw 'The tool entry or its registration changed after preview. Inspect it and retry.'
    }
    if ($preview) {
        $active = (Get-DeploymentObservation -Paths $paths).Active
        if ($active.Id -ne $preview.SnapshotId) { throw 'The active snapshot changed after preview. Inspect it and retry.' }
    }

    $before = if ($entry.Exists) { Get-AdapterTextHash $entry.Text }
    if ($changed) {
        if ($before) { $backup = Save-AdapterBackup -Paths $paths -Tool $Tool -Target $target -ExpectedHash $before }
        Set-AdapterFile -Target $target -BeforeHash $before -AfterBytes $bytes
    }
    try {
        if ($Remove) {
            if ($registered) { [IO.File]::Delete($registration) }
        } elseif (-not $registered) {
            Save-AdapterMetadata -Path $registration -Content @{ schemaVersion = 1; tool = $Tool; toolRoot = $target.Root }
        }
    } catch {
        $failure = $_
        if ($changed) {
            $prior = $null
            if ($entry.Exists) { $prior = $script:Utf8.GetBytes($entry.Text) }
            $after = if ($null -ne $bytes) {
                [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            }
            Set-AdapterFile -Target $target -BeforeHash $after -AfterBytes $prior
        }
        throw $failure
    }

    [pscustomobject]@{
        Tool = $Tool
        TargetPath = $target.Path
        Managed = -not $Remove
        SnapshotId = $preview.SnapshotId
        BackupPath = $backup
    }
} finally {
    $lock.Dispose()
}
