#Requires -Version 7.4
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$tempRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$testRoot = Join-Path $tempRoot ('agent-standards-tests-' + [guid]::NewGuid().ToString('N'))
$state = Join-Path $testRoot 'device state'
$archive = Join-Path $testRoot '归档 一'
$otherArchive = Join-Path $testRoot '归档 二'
$readOnlyArchive = Join-Path $testRoot 'read-only archive'
$package = Join-Path $testRoot 'next release'
$passed = $false

function Assert-Result {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Failure {
    param([scriptblock] $Action, [string] $MessagePattern)
    try {
        $null = & $Action
    } catch {
        if ($_.Exception.Message -notmatch $MessagePattern) { throw }
        return
    }
    throw "Expected failure: $MessagePattern"
}

try {
    foreach ($folder in $archive, $otherArchive, $readOnlyArchive, $package) {
        $null = [IO.Directory]::CreateDirectory($folder)
    }
    foreach ($entry in 'config', 'core', 'rules', 'scripts', 'manifest.json') {
        Copy-Item -LiteralPath (Join-Path $project $entry) -Destination $package -Recurse
    }
    $archiveNote = Join-Path $archive 'keep.txt'
    [IO.File]::WriteAllText($archiveNote, 'user data')
    Push-Location -LiteralPath $testRoot
    try {
        $null = & "$project/scripts/install.ps1" -ArchiveRoot $archive -StateRoot $state -WhatIf
        Assert-Result (-not (Test-Path -LiteralPath $state)) 'Preview wrote to the state directory.'
        $empty = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result (-not $empty.Installed -and $empty.SourceCoreBytes -ge 8KB) 'Unexpected source report.'
        Assert-Failure { & "$project/scripts/install.ps1" -ArchiveRoot 'relative' -StateRoot $state } 'fully qualified'
        Assert-Failure { & "$project/scripts/install.ps1" -ArchiveRoot (Join-Path $testRoot 'missing') -StateRoot $state } 'does not exist'

        $everyone = '*S-1-1-0'
        $null = & icacls.exe $readOnlyArchive /deny "${everyone}:(WD,AD)"
        Assert-Result ($LASTEXITCODE -eq 0) 'Could not create the isolated read-only archive fixture.'
        try {
            $null = @(Get-ChildItem -LiteralPath $readOnlyArchive)
            $null = & "$project/scripts/install.ps1" -ArchiveRoot $readOnlyArchive -StateRoot $state -WhatIf
            Assert-Failure { & "$project/scripts/install.ps1" -ArchiveRoot $readOnlyArchive -StateRoot $state } 'Archive write check failed'
            Assert-Result (-not (Test-Path -LiteralPath $state)) 'A rejected archive path created deployment state.'
        } finally {
            $null = & icacls.exe $readOnlyArchive /remove:d $everyone
            Assert-Result ($LASTEXITCODE -eq 0) 'Could not restore the isolated archive ACL.'
        }

        $install = & "$project/scripts/install.ps1" -ArchiveRoot $archive -StateRoot $state
        $before = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($before.Installed -and $before.ActiveSnapshot -eq $install.ActiveSnapshot) 'Install was not active.'
        Assert-Result ($before.ArchiveRoot -eq $archive) 'Installed archive setting differs.'
        Assert-Result ($before.ArchiveWriteStatus -eq 'NotChecked') 'Doctor wrote to the archive by default.'
        $writePreview = & "$project/scripts/doctor.ps1" -StateRoot $state -CheckArchiveWrite -WhatIf
        Assert-Result ($writePreview.ArchiveWriteStatus -eq 'NotChecked') 'Archive write preview ran the probe.'
        $writeCheck = & "$project/scripts/doctor.ps1" -StateRoot $state -CheckArchiveWrite
        Assert-Result ($writeCheck.ArchiveWriteStatus -eq 'Writable' -and
            @(Get-ChildItem -LiteralPath $archive -Force).Count -eq 1) 'Write check failed or left a probe behind.'
        $settings = Get-Content -LiteralPath (Join-Path $before.ActiveRoot 'settings.json') -Raw
        Assert-Result (Test-Json -Json $settings -SchemaFile "$project/config/schema.json") 'Settings failed the published schema.'
        $null = & "$project/scripts/install.ps1" -ArchiveRoot $archive -StateRoot $state
        $repeated = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($repeated.AvailableSnapshots.Count -eq 1) 'Repeat install created a duplicate snapshot.'

        $packageRule = Join-Path $package 'rules/coding.md'
        [IO.File]::AppendAllText($packageRule, "`nTest release fixture.`n")
        Assert-Failure { & "$package/scripts/update.ps1" -StateRoot $state -ArchiveRoot $otherArchive } 'integrity check failed'
        $failedUpdate = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($failedUpdate.ActiveSnapshot -eq $install.ActiveSnapshot) 'Rejected release changed current state.'
        $oldVersion = [version] $before.InstalledVersion
        $nextVersion = '{0}.{1}.{2}' -f $oldVersion.Major, $oldVersion.Minor, ($oldVersion.Build + 1)

        $packageCore = Join-Path $package 'core/AGENTS.md'
        $packageManifest = Join-Path $package 'manifest.json'
        $originalCore = [IO.File]::ReadAllBytes($packageCore)
        $originalManifest = (Get-FileHash -LiteralPath $packageManifest).Hash
        [IO.File]::AppendAllText($packageCore, ('x' * 12KB))
        Assert-Failure { & "$package/scripts/build-manifest.ps1" -Version $nextVersion } '8-12 KiB'
        [IO.File]::WriteAllBytes($packageCore, $originalCore)
        [IO.File]::AppendAllText($packageCore, '`rules/missing.md`')
        Assert-Failure { & "$package/scripts/build-manifest.ps1" -Version $nextVersion } 'references do not match'
        [IO.File]::WriteAllBytes($packageCore, $originalCore)
        Assert-Result ((Get-FileHash -LiteralPath $packageManifest).Hash -eq $originalManifest) 'An invalid bundle replaced the manifest.'
        $packageDeployment = Join-Path $package 'scripts/deployment.ps1'
        $deploymentText = [IO.File]::ReadAllText($packageDeployment)
        $newRule = 'rules/release-fixture.md'
        $newSchema = 'config/meta.schema.json'
        $deploymentText = $deploymentText.Replace("    'rules/verification.md'", "    'rules/verification.md'`n    '$newRule'`n    '$newSchema'")
        [IO.File]::WriteAllText($packageDeployment, $deploymentText)
        [IO.File]::WriteAllText((Join-Path $package $newRule), "# New release rule`n")
        [IO.File]::WriteAllText((Join-Path $package $newSchema), '{"type":"object"}')
        [IO.File]::AppendAllText($packageCore, ('`' + $newRule + '`'))
        $null = & "$package/scripts/build-manifest.ps1" -Version $nextVersion
        $lock = [IO.File]::Open((Join-Path $state 'deployment.lock'), 'Open', 'ReadWrite', 'None')
        try {
            Assert-Failure { & "$package/scripts/update.ps1" -StateRoot $state -ArchiveRoot $otherArchive } 'deployment\.lock'
        } finally {
            $lock.Dispose()
        }
        $null = & "$package/scripts/update.ps1" -StateRoot $state -ArchiveRoot $otherArchive -WhatIf
        $previewed = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($previewed.ActiveSnapshot -eq $install.ActiveSnapshot -and $previewed.AvailableSnapshots.Count -eq 1) 'Update preview changed state.'
        $update = & "$package/scripts/update.ps1" -StateRoot $state -ArchiveRoot $otherArchive
        $after = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($after.InstalledVersion -eq $nextVersion -and $after.ArchiveRoot -eq $otherArchive) 'Updated version or settings differ.'
        Assert-Result ((Test-Path -LiteralPath (Join-Path $after.ActiveRoot $newRule)) -and
            (Test-Path -LiteralPath (Join-Path $after.ActiveRoot $newSchema))) 'The new release files were not installed.'
        Assert-Result ($after.AvailableSnapshots.Count -eq 2 -and $update.PreviousSnapshot -eq $install.ActiveSnapshot) 'Update did not preserve its backup.'
        [IO.File]::AppendAllText($packageRule, 'Changed package after installation.')
        Assert-Result ((& "$project/scripts/doctor.ps1" -StateRoot $state).InstalledVersion -eq $nextVersion) 'Installation depends on the update source remaining unchanged.'

        $installedRule = Join-Path $after.ActiveRoot 'rules/coding.md'
        $original = [IO.File]::ReadAllBytes($installedRule)
        try {
            [IO.File]::AppendAllText($installedRule, 'User edit.')
            $broken = & "$project/scripts/doctor.ps1" -StateRoot $state
            Assert-Result ($LASTEXITCODE -eq 1 -and $broken.ActiveStatus -eq 'Broken' -and
                $broken.ActiveError -match 'integrity check failed' -and $broken.AvailableSnapshots.Count -eq 1 -and
                $broken.AvailableSnapshots -contains $install.ActiveSnapshot) 'Doctor did not report the broken active snapshot and valid backup.'
            Assert-Failure { & "$project/scripts/uninstall.ps1" -StateRoot $state } 'integrity check failed'
            Assert-Failure { & "$project/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot } 'integrity check failed'
            $recovered = & "$package/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot -Recover
            Assert-Result ($recovered.ActiveSnapshot -eq $install.ActiveSnapshot -and
                (Test-Path -LiteralPath $recovered.PreservedPointer)) 'Recovery did not preserve the old pointer and activate the valid backup.'
            Assert-Result ([IO.File]::ReadAllText($installedRule).EndsWith('User edit.')) 'Drift detection removed a user edit.'
        } finally {
            [IO.File]::WriteAllBytes($installedRule, $original)
        }

        $null = & "$package/scripts/update.ps1" -StateRoot $state -Rollback $update.ActiveSnapshot
        $rollback = & "$package/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot
        Assert-Result ($rollback.ArchiveRoot -eq $archive -and $rollback.ActiveSnapshot -eq $install.ActiveSnapshot) 'Rollback did not restore the old settings and version.'
        $rolledBack = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result (-not (Test-Path -LiteralPath (Join-Path $rolledBack.ActiveRoot $newRule))) 'Rollback retained the new release file in the active snapshot.'
        $null = & "$project/scripts/uninstall.ps1" -StateRoot $state
        $removed = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result (-not $removed.Installed -and $removed.AvailableSnapshots.Count -eq 2) 'Uninstall did not deactivate the installation and retain backups.'
        Assert-Result ([IO.File]::ReadAllText($archiveNote) -eq 'user data') 'Uninstall touched the archive.'
        $restored = & "$project/scripts/update.ps1" -StateRoot $state -Rollback $update.ActiveSnapshot
        Assert-Result ($restored.Version -eq $nextVersion -and $restored.ArchiveRoot -eq $otherArchive) 'Restore after uninstall failed.'

        $pointer = [IO.File]::Open((Join-Path $state 'current.json'), 'Open', 'Read', 'Read')
        try {
            Assert-Failure { & "$project/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot } 'Replace'
        } finally {
            $pointer.Dispose()
        }
        $afterFailedSwitch = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($afterFailedSwitch.ActiveSnapshot -eq $restored.ActiveSnapshot) 'A failed pointer switch changed the active snapshot.'

        $currentPath = Join-Path $state 'current.json'
        $damagedContents = '{"schemaVersion":1,'
        [IO.File]::WriteAllText($currentPath, $damagedContents)
        $damaged = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($LASTEXITCODE -eq 1 -and $damaged.PointerStatus -eq 'Invalid' -and
            $damaged.AvailableSnapshots.Count -eq 2) 'Doctor did not report the damaged pointer and independently verified backups.'
        $null = & "$project/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot -Recover -WhatIf
        Assert-Result ([IO.File]::ReadAllText($currentPath) -ceq $damagedContents) 'Recovery preview changed the damaged pointer.'
        $repaired = & "$project/scripts/update.ps1" -StateRoot $state -Rollback $install.ActiveSnapshot -Recover
        Assert-Result ([IO.File]::ReadAllText($repaired.PreservedPointer) -ceq $damagedContents) 'Recovery did not preserve the original damaged pointer.'
        $healthy = & "$project/scripts/doctor.ps1" -StateRoot $state
        Assert-Result ($LASTEXITCODE -eq 0 -and $healthy.ActiveSnapshot -eq $install.ActiveSnapshot) 'Recovery left the installation unhealthy.'
    } finally {
        Pop-Location
    }
    $passed = $true
    'PASS: read-only archive, preview, installation, schema, update, locking, integrity, cross-version rollback, recovery, and uninstall.'
} finally {
    if ($passed -and (Split-Path -Parent $testRoot) -eq $tempRoot -and
        (Split-Path -Leaf $testRoot) -cmatch '^agent-standards-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    } else {
        Write-Warning "Test files retained for inspection: $testRoot"
    }
}
