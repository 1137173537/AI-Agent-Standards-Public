#Requires -Version 7.4

function Get-AdapterTarget {
    param([string] $Tool, [string] $ToolRoot)

    $profileDirectory = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if (-not $ToolRoot) {
        $ToolRoot = switch ($Tool) {
            'Codex' { if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $profileDirectory '.codex' } }
            'Cline' { Join-Path $profileDirectory '.cline' }
            'DSH' { if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $profileDirectory '.dsh' } }
        }
    }
    if (-not [IO.Path]::IsPathFullyQualified($ToolRoot)) { throw '-ToolRoot must be an absolute path.' }
    $ToolRoot = [IO.Path]::GetFullPath($ToolRoot)

    $entry = if ($Tool -eq 'Cline') { 'rules/AI-Agent-Standards.md' } else { 'AGENTS.md' }
    $override = if ($Tool -eq 'Codex') { Join-Path $ToolRoot 'AGENTS.override.md' }
    [pscustomobject]@{
        Root = $ToolRoot
        Path = Join-Path $ToolRoot $entry
        Override = $override
    }
}

function Get-AdapterPreview {
    param([string] $Tool, [pscustomobject] $Target, [hashtable] $Paths, [pscustomobject] $Active)

    if (-not $PSBoundParameters.ContainsKey('Active')) { $active = (Get-DeploymentObservation -Paths $Paths).Active }
    if (-not $active) { throw 'No active standards snapshot. Install into the intended state directory first.' }

    $override = if ($Target.Override -and (Test-Path -LiteralPath $Target.Override -PathType Leaf)) { $Target.Override }
    $settings = Join-Path $active.Root 'settings.json'
    $corePath = Join-Path $active.Root 'core/AGENTS.md'
    $core = $script:Utf8.GetString([IO.File]::ReadAllBytes($corePath))
    $heading = @(
        '<!-- AI-Agent-Standards managed entry -->'
        ('快照 `{0}`（版本 `{1}`）。' -f $active.Id, $active.Version)
        ('规范根目录为 `{0}`。从这里查找正文引用的专项文件。' -f $active.Root)
        ('归档目录从 `{0}` 的 `archiveRoot` 读取。' -f $settings)
        ('启用本入口前读取活动状态 `{0}`。若 `snapshotId` 已变化，直接读取同一状态目录中 `snapshots/<snapshotId>/core/AGENTS.md` 和 `settings.json`，以活动快照目录作为规范根目录，并报告入口待同步。若状态无法读取、快照 ID 无效或已停用，报告原因并停用本托管块。' -f $Paths.Current)
    ) -join "`n"
    $content = $heading + "`n`n" + $core

    [pscustomobject]@{
        Tool = $Tool
        TargetPath = $Target.Path
        ExistingTarget = (Test-Path -LiteralPath $Target.Path)
        PossibleCodexOverride = $override
        SnapshotId = $active.Id
        Version = $active.Version
        SnapshotRoot = $active.Root
        SettingsPath = $settings
        EntryBytes = $script:Utf8.GetByteCount($content)
        Content = $content
    }
}

function Get-AdapterTextHash {
    param([AllowEmptyString()] [string] $Text)

    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($script:Utf8.GetBytes($Text))).ToLowerInvariant()
}

function Assert-AdapterPath {
    param([pscustomobject] $Target, [switch] $CheckOverride)

    for ($path = $Target.Path; $path; $path = [IO.Path]::GetDirectoryName($path)) {
        Assert-PlainPath $path
    }
    if ($CheckOverride -and $Target.Override) {
        Assert-PlainPath $Target.Override
        if ((Test-Path -LiteralPath $Target.Override -PathType Leaf) -and
            -not [string]::IsNullOrWhiteSpace([IO.File]::ReadAllText($Target.Override, $script:Utf8))) {
            throw "A non-empty Codex override takes precedence: $($Target.Override)"
        }
    }
}

function Read-AdapterEntry {
    param([string] $Path, [string] $Owner)

    $exists = Test-Path -LiteralPath $Path
    $text = if ($exists) { $script:Utf8.GetString([IO.File]::ReadAllBytes($Path)) } else { '' }
    $markerCount = [regex]::Matches($text, '<!-- (?:BEGIN|END) AI-Agent-Standards\b').Count
    if (-not $markerCount) {
        return [pscustomobject]@{ Exists = $exists; Text = $text; Prefix = $text; Managed = $false; OriginallyExisted = $exists }
    }

    $managed = [regex]::Match($text, '(?s)\n\n<!-- BEGIN AI-Agent-Standards owner=(?<owner>[a-f0-9]{64}) origin=(?<origin>existing|created) sha256=(?<sha>[a-f0-9]{64}) -->\n(?<body>.*?)\n<!-- END AI-Agent-Standards -->\n\z')
    if ($markerCount -ne 2 -or -not $managed.Success -or $managed.Groups['owner'].Value -cne $Owner -or
        $managed.Groups['sha'].Value -cne (Get-AdapterTextHash $managed.Groups['body'].Value)) {
        throw "Managed adapter entry was changed or belongs to a different state directory or tool: $Path"
    }

    [pscustomobject]@{
        Exists = $exists
        Text = $text
        Prefix = $text.Substring(0, $managed.Index)
        Managed = $true
        OriginallyExisted = $managed.Groups['origin'].Value -ceq 'existing'
    }
}

function New-AdapterEntry {
    param([pscustomobject] $Existing, [pscustomobject] $Preview, [string] $Owner)

    $origin = if ($Existing.OriginallyExisted) { 'existing' } else { 'created' }
    $body = $Preview.Content
    $digest = Get-AdapterTextHash $body
    $Existing.Prefix + "`n`n<!-- BEGIN AI-Agent-Standards owner=$Owner origin=$origin sha256=$digest -->`n" +
        $body + "`n<!-- END AI-Agent-Standards -->`n"
}

function Get-AdapterOwner {
    param([hashtable] $Paths, [string] $Tool)

    Get-AdapterTextHash ($Paths.Root.ToUpperInvariant() + '|' + $Tool.ToUpperInvariant())
}

function Get-AdapterFileHash {
    param([string] $Path)

    Assert-PlainPath $Path
    if (Test-Path -LiteralPath $Path) {
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}

function Get-AdapterRegistrationPath {
    param([hashtable] $Paths, [string] $Tool, [pscustomobject] $Target)

    $registrations = Join-Path $Paths.Root 'adapter-registrations'
    Assert-PlainPath $registrations
    $id = Get-AdapterTextHash ($Tool.ToUpperInvariant() + '|' + $Target.Path.ToUpperInvariant())
    $path = Join-Path $registrations "$id.json"
    Assert-PlainPath $path
    $path
}

function Get-AdapterRegistrations {
    param([hashtable] $Paths)

    $directory = Join-Path $Paths.Root 'adapter-registrations'
    Assert-PlainPath $directory
    if (-not (Test-Path -LiteralPath $directory)) { return }

    foreach ($file in Get-ChildItem -LiteralPath $directory -File -Filter '*.json' | Sort-Object Name) {
        $record = Read-JsonObject $file.FullName @('schemaVersion', 'tool', 'toolRoot')
        if ($record.schemaVersion -ne 1 -or $record.tool -notin @('Codex', 'Cline', 'DSH') -or
            $record.toolRoot -isnot [string] -or -not [IO.Path]::IsPathFullyQualified($record.toolRoot)) {
            throw "Invalid adapter registration: $($file.FullName)"
        }
        $target = Get-AdapterTarget -Tool $record.tool -ToolRoot $record.toolRoot
        if ($file.FullName -ine (Get-AdapterRegistrationPath -Paths $Paths -Tool $record.tool -Target $target)) {
            throw "Adapter registration name does not match its target: $($file.FullName)"
        }
        [pscustomobject]@{ Tool = $record.tool; Target = $target }
    }
}

function Save-AdapterBackup {
    param([hashtable] $Paths, [string] $Tool, [pscustomobject] $Target, [string] $ExpectedHash)

    $directory = Join-Path $Paths.Root 'adapter-backups'
    Assert-PlainPath $directory
    $null = [IO.Directory]::CreateDirectory($directory)
    $backup = Join-Path $directory ("$Tool-" + [guid]::NewGuid().ToString('N') + '.bak')
    [IO.File]::Copy($Target.Path, $backup)
    if ((Get-AdapterFileHash $backup) -cne $ExpectedHash) {
        throw "The tool entry changed during backup. Preserved copy: $backup"
    }
    $backup
}

function Set-AdapterFile {
    param([pscustomobject] $Target, [AllowNull()] [string] $BeforeHash, [AllowNull()] [byte[]] $AfterBytes)

    $expectedBefore = if ($BeforeHash) { $BeforeHash }
    $expectedAfter = if ($null -ne $AfterBytes) {
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($AfterBytes)).ToLowerInvariant()
    }
    Assert-AdapterPath -Target $Target
    $pending = $null
    try {
        if ($null -ne $AfterBytes) {
            $directory = Split-Path -Parent $Target.Path
            $null = [IO.Directory]::CreateDirectory($directory)
            $pending = Join-Path $directory ('.ai-agent-standards-' + [guid]::NewGuid().ToString('N') + '.tmp')
            [IO.File]::WriteAllBytes($pending, $AfterBytes)
        }
        if ((Get-AdapterFileHash $Target.Path) -cne $expectedBefore) {
            throw "The tool entry changed before publishing: $($Target.Path)"
        }
        if ($null -eq $AfterBytes) {
            [IO.File]::Delete($Target.Path)
        } elseif ($expectedBefore) {
            [IO.File]::Replace($pending, $Target.Path, [NullString]::Value)
        } else {
            [IO.File]::Move($pending, $Target.Path)
        }
        if ((Get-AdapterFileHash $Target.Path) -cne $expectedAfter) {
            throw "Could not verify the tool entry after publishing: $($Target.Path)"
        }
    } finally {
        if ($pending -and (Test-Path -LiteralPath $pending -PathType Leaf)) { [IO.File]::Delete($pending) }
    }
}

function Save-AdapterMetadata {
    param([string] $Path, [System.Collections.IDictionary] $Content)

    $directory = Split-Path -Parent $Path
    Assert-PlainPath $directory
    $null = [IO.Directory]::CreateDirectory($directory)
    $pending = Join-Path $directory ('.adapter-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Write-JsonObject $pending $Content
        Publish-File -Pending $pending -Destination $Path
    } finally {
        if (Test-Path -LiteralPath $pending -PathType Leaf) { [IO.File]::Delete($pending) }
    }
}

function Repair-AdapterTransition {
    param([hashtable] $Paths, [string] $JournalPath)

    $journal = Read-JsonObject $JournalPath @('schemaVersion','beforePointer','afterId','afterStateHash','items')
    if ($journal.schemaVersion -ne 1 -or $journal.items -isnot [System.Collections.IList] -or -not $journal.items.Count) {
        throw "Invalid adapter transition journal: $JournalPath"
    }
    $returnToBefore = (Get-AdapterFileHash $Paths.Current) -ceq $journal.beforePointer
    if (-not $returnToBefore) {
        $current = Get-CurrentPointer -Paths $Paths
        if (-not $current -or $current.snapshotId -cne $journal.afterId -or $current.stateSha256 -cne $journal.afterStateHash) {
            throw "Active snapshot changed outside the pending adapter transition: $JournalPath"
        }
    }

    $undo = @(foreach ($item in $journal.items) {
        if ($item.tool -notin @('Codex', 'Cline', 'DSH') -or $item.toolRoot -isnot [string] -or
            -not [IO.Path]::IsPathFullyQualified($item.toolRoot) -or
            ($null -ne $item.before -and $item.before -cnotmatch '^[a-f0-9]{64}$') -or
            ($null -ne $item.after -and $item.after -cnotmatch '^[a-f0-9]{64}$')) {
            throw "Invalid adapter transition target: $JournalPath"
        }
        $target = Get-AdapterTarget -Tool $item.tool -ToolRoot $item.toolRoot
        $registration = Get-AdapterRegistrationPath -Paths $Paths -Tool $item.tool -Target $target
        if (-not (Test-Path -LiteralPath $registration -PathType Leaf)) { throw "Missing registration for $($target.Path)" }
        Assert-AdapterPath -Target $target
        $actual = Get-AdapterFileHash $target.Path
        if ($returnToBefore -and $actual -ceq $item.before) { continue }
        if ($actual -cne $item.after) { throw "Adapter changed during the pending transition: $($target.Path)" }
        if (-not $returnToBefore) { continue }

        $bytes = $null
        if ($item.before) {
            if ($item.backupName -cnotmatch '^(?i:Codex|Cline|DSH)-[a-f0-9]{32}\.bak$') {
                throw "Invalid adapter backup name: $JournalPath"
            }
            $directory = Join-Path $Paths.Root 'adapter-backups'
            Assert-PlainPath $directory
            $backup = Join-Path $directory $item.backupName
            if ((Get-AdapterFileHash $backup) -cne $item.before) { throw "Adapter backup is missing or changed: $backup" }
            $bytes = [IO.File]::ReadAllBytes($backup)
        }
        [pscustomobject]@{ Target = $target; Before = $actual; Bytes = $bytes }
    })
    foreach ($item in $undo) { Set-AdapterFile -Target $item.Target -BeforeHash $item.Before -AfterBytes $item.Bytes }
    [IO.File]::Delete($JournalPath)
}

function Invoke-AdapterTransition {
    param(
        [hashtable] $Paths,
        [pscustomobject] $Active,
        [pscustomobject] $Replacement,
        [string] $PointerBackup,
        [switch] $KeepPointer
    )

    $plan = @(foreach ($registration in @(Get-AdapterRegistrations -Paths $Paths) | Sort-Object Tool, { $_.Target.Path }) {
        $target = $registration.Target
        Assert-AdapterPath -Target $target -CheckOverride:([bool] $Replacement)
        $owner = Get-AdapterOwner -Paths $Paths -Tool $registration.Tool
        $entry = Read-AdapterEntry -Path $target.Path -Owner $owner
        if ($Active -and -not $entry.Managed) {
            throw "Registered tool entry has no managed block. Reconfigure or remove the registration: $($target.Path)"
        }

        if ($Replacement) {
            $preview = Get-AdapterPreview -Tool $registration.Tool -Target $target -Paths $Paths -Active $Replacement
            $text = New-AdapterEntry -Existing $entry -Preview $preview -Owner $owner
            if ($entry.Exists -and $text -ceq $entry.Text) { continue }
            $bytes = $script:Utf8.GetBytes($text)
        } else {
            if (-not $entry.Managed) { continue }
            $bytes = $null
            if ($entry.OriginallyExisted -or $entry.Prefix) { $bytes = $script:Utf8.GetBytes($entry.Prefix) }
        }

        $before = if ($entry.Exists) { Get-AdapterTextHash $entry.Text }
        $after = if ($null -ne $bytes) {
            [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        }
        [pscustomobject]@{
            Tool = $registration.Tool; Target = $target; Before = $before; After = $after; Bytes = $bytes
        }
    })
    if (-not $plan.Count) {
        if (-not $KeepPointer) { Set-ActiveSnapshot -Paths $Paths -Snapshot $Replacement -Backup $PointerBackup }
        return 0
    }

    $items = @(foreach ($entry in $plan) {
        $name = if ($entry.Before) {
            Split-Path -Leaf (Save-AdapterBackup -Paths $Paths -Tool $entry.Tool -Target $entry.Target -ExpectedHash $entry.Before)
        }
        @{
            tool = $entry.Tool; toolRoot = $entry.Target.Root; before = $entry.Before; after = $entry.After; backupName = $name
        }
    })
    $journalPath = Join-Path $Paths.Root 'adapter-transition.json'
    Save-AdapterMetadata -Path $journalPath -Content @{
        schemaVersion = 1
        beforePointer = Get-AdapterFileHash $Paths.Current
        afterId = $Replacement.Id
        afterStateHash = $Replacement.StateHash
        items = $items
    }

    try {
        foreach ($entry in $plan) { Set-AdapterFile -Target $entry.Target -BeforeHash $entry.Before -AfterBytes $entry.Bytes }
        if (-not $KeepPointer) { Set-ActiveSnapshot -Paths $Paths -Snapshot $Replacement -Backup $PointerBackup }
        [IO.File]::Delete($journalPath)
    } catch {
        $failure = $_
        try { Repair-AdapterTransition -Paths $Paths -JournalPath $journalPath } catch {
            throw "Adapter transition failed: $($failure.Exception.Message) Recovery is pending in '$journalPath': $($_.Exception.Message)"
        }
        throw $failure
    }
    $plan.Count
}
