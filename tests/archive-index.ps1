#Requires -Version 7.4
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$generate = Join-Path $project 'scripts/update-archive-index.ps1'
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$testRoot = Join-Path $temp ('agent-standards-archive-index-' + [guid]::NewGuid().ToString('N'))
$archive = Join-Path $testRoot 'archive'
$state = Join-Path $testRoot 'state'
$index = Join-Path $archive 'README.md'
$lockPath = Join-Path $archive '.ai-agent-standards-index.lock'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$line = [Environment]::NewLine
$passed = $false

function Assert-Test([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

function Assert-Refused([scriptblock] $Action, [string] $Pattern) {
    try {
        $null = & $Action
    } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected rejection matching '$Pattern'."
}

function Write-TestTask([string] $DirectoryName, [hashtable] $Task) {
    $directory = Join-Path $archive $DirectoryName
    $null = [IO.Directory]::CreateDirectory($directory)
    [IO.File]::WriteAllText((Join-Path $directory 'meta.json'), ($Task | ConvertTo-Json -Depth 5), $utf8)
}

try {
    $null = [IO.Directory]::CreateDirectory($archive)
    $preview = & $generate -ArchiveRoot $archive -WhatIf
    Assert-Test ($preview.Status -eq 'Preview' -and $preview.TaskCount -eq 0 -and
        -not (Test-Path -LiteralPath $index) -and -not (Test-Path -LiteralPath $lockPath)) 'Preview wrote to the empty archive.'

    $older = '旧任务-20261130'
    $newer = '规则 验证-20261203-01'
    Write-TestTask $older @{
        taskName = '旧任务'
        startDate = '2026-11-30'
        completedDate = '2026-12-01'
        agents = @('Codex')
        status = 'completed'
        archivePath = (Join-Path $archive $older)
        dateSource = '会话时间戳'
    }
    $second = @{
        taskName = '规则 | 验证 <样例>'
        startDate = '2026-12-03'
        completionDate = $null
        agents = @('Codex')
        status = 'in-progress'
        archivePath = $newer
    }
    Write-TestTask $newer $second
    $null = [IO.Directory]::CreateDirectory((Join-Path $archive 'manual notes'))

    $manual = [string][char]0xfeff + '# 档案说明' + $line + '[保留本段](notes.md)' + $line
    [IO.File]::WriteAllText($index, $manual, $utf8)
    $before = (Get-FileHash -LiteralPath $index).Hash
    $preview = & $generate -ArchiveRoot $archive -WhatIf
    Assert-Test ($preview.TaskCount -eq 2 -and (Get-FileHash -LiteralPath $index).Hash -eq $before -and
        -not (Test-Path -LiteralPath $lockPath)) 'Preview did not preserve the manual index.'

    $generated = & $generate -ArchiveRoot $archive
    $text = $utf8.GetString([IO.File]::ReadAllBytes($index))
    Assert-Test ($generated.Status -eq 'Updated' -and $generated.TaskCount -eq 2) 'First generation did not report two tasks.'
    Assert-Test ($text.StartsWith($manual, [StringComparison]::Ordinal)) 'Manual Markdown, BOM, or line endings changed.'
    Assert-Test ($text.Contains('规则 &#124; 验证 &#60;样例&#62;') -and
        $text.Contains('./' + [uri]::EscapeDataString($newer) + '/') -and
        $text.IndexOf('规则 &#124;') -lt $text.LastIndexOf('| 旧任务 |')) 'Escaping, relative links, or sort order failed.'

    $footer = $line + '索引后的说明' + $line
    [IO.File]::AppendAllText($index, $footer, $utf8)
    $identical = (Get-FileHash -LiteralPath $index).Hash
    $current = & $generate -ArchiveRoot $archive
    Assert-Test ($current.Status -eq 'Current' -and (Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Repeated generation rewrote the index.'

    $targetRoot = Join-Path $testRoot 'receiving device'
    $null = [IO.Directory]::CreateDirectory($targetRoot)
    $sourceTask = Join-Path $archive $newer
    $sourceMeta = Join-Path $sourceTask 'meta.json'
    $sourceLog = Join-Path $sourceTask 'worklog.md'
    $sourceLogText = 'Codex 已登记，等待另一台设备接手。' + $line
    [IO.File]::WriteAllText($sourceLog, $sourceLogText, $utf8)
    $sourceMetaHash = (Get-FileHash -LiteralPath $sourceMeta).Hash
    $sourceIndexHash = (Get-FileHash -LiteralPath $index).Hash

    Copy-Item -LiteralPath $sourceTask -Destination $targetRoot -Recurse
    $targetTask = Join-Path $targetRoot $newer
    $targetMeta = Join-Path $targetTask 'meta.json'
    $targetLog = Join-Path $targetTask 'worklog.md'
    $received = & $generate -ArchiveRoot $targetRoot -WhatIf
    Assert-Test ($received.Status -eq 'Preview' -and $received.TaskCount -eq 1) 'The receiving device did not recognize the transferred task.'
    $incoming = Get-Content -LiteralPath $targetMeta -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
    $incoming.agents = @($incoming.agents) + 'DSH'
    $incoming.completionDate = '2026-12-04'
    $incoming.status = 'completed'
    [IO.File]::WriteAllText($targetMeta, ($incoming | ConvertTo-Json -Depth 5), $utf8)
    [IO.File]::AppendAllText($targetLog, ('DSH 已接手并完成核对。' + $line), $utf8)
    $targetIndex = & $generate -ArchiveRoot $targetRoot
    $linkedTask = '| 规则 &#124; 验证 &#60;样例&#62; | 2026-12-03 | 2026-12-04 | Codex, DSH | completed |'
    $rows = @(Select-String -LiteralPath $targetIndex.Path -SimpleMatch $linkedTask)
    Assert-Test ($targetIndex.Status -eq 'Updated' -and $targetIndex.TaskCount -eq 1 -and $rows.Count -eq 1 -and
        $rows[0].Line.Contains('./' + [uri]::EscapeDataString($newer) + '/') -and
        [IO.File]::ReadAllText($targetLog).StartsWith($sourceLogText, [StringComparison]::Ordinal)) 'The receiving device lost the task history or produced an incorrect index.'
    Assert-Test ((Get-FileHash -LiteralPath $sourceMeta).Hash -eq $sourceMetaHash -and
        (Get-FileHash -LiteralPath $index).Hash -eq $sourceIndexHash -and
        [IO.File]::ReadAllText($sourceLog) -ceq $sourceLogText) 'The receiving device changed the original task or index.'

    $second.completionDate = '2026-12-02'
    Write-TestTask $newer $second
    Assert-Refused { & $generate -ArchiveRoot $archive } 'precedes the start date'
    Assert-Test ((Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Invalid chronology changed the index.'

    $second.completionDate = '2026-12-04'
    $second.archivePath = '..\outside'
    Write-TestTask $newer $second
    Assert-Refused { & $generate -ArchiveRoot $archive } 'must identify this task directory'
    Assert-Test ((Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Invalid path changed the index.'
    $second.archivePath = $newer
    $second.agents = @()
    Write-TestTask $newer $second
    Assert-Refused { & $generate -ArchiveRoot $archive } 'Invalid archive metadata'
    Assert-Test ((Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Invalid schema changed the index.'
    $second.agents = @('Codex', 'DSH')
    $second.status = 'completed'
    $second.completedDate = '2026-12-05'
    Write-TestTask $newer $second
    Assert-Refused { & $generate -ArchiveRoot $archive } 'completionDate and completedDate disagree'
    Assert-Test ((Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Conflicting dates changed the index.'
    $second.Remove('completedDate')
    Write-TestTask $newer $second

    $heldLock = [IO.File]::Open($lockPath, 'Open', 'ReadWrite', 'None')
    try {
        Assert-Refused { & $generate -ArchiveRoot $archive } 'archive index lock'
        Assert-Test ((Get-FileHash -LiteralPath $index).Hash -eq $identical) 'Locked index changed.'
    } finally {
        $heldLock.Dispose()
    }

    $null = & "$project/scripts/install.ps1" -ArchiveRoot $archive -StateRoot $state
    $updated = & $generate -StateRoot $state
    $text = $utf8.GetString([IO.File]::ReadAllBytes($index))
    Assert-Test ($updated.Status -eq 'Updated' -and $updated.Path -eq $index) 'Active device settings did not resolve the archive.'
    Assert-Test ($text.StartsWith($manual, [StringComparison]::Ordinal) -and
        $text.EndsWith($footer, [StringComparison]::Ordinal) -and $text.Contains('2026-12-04 | Codex, DSH | completed')) 'Updating the managed section changed surrounding notes or skipped a metadata change.'

    $bad = $text.Replace('<!-- AI-Agent-Standards archive index: end -->', '')
    [IO.File]::WriteAllText($index, $bad, $utf8)
    Assert-Refused { & $generate -ArchiveRoot $archive } 'index markers'
    Assert-Test ($utf8.GetString([IO.File]::ReadAllBytes($index)) -ceq $bad) 'Malformed index markers triggered an overwrite.'

    $passed = $true
    'PASS: archive preview, metadata validation, index generation, preserved notes, no-op, locking, device configuration discovery, and portable task handoff.'
} finally {
    $resolved = [IO.Path]::GetFullPath($testRoot)
    if ($passed -and (Split-Path -Parent $resolved) -eq $temp -and
        (Split-Path -Leaf $resolved) -cmatch '^agent-standards-archive-index-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    } else {
        Write-Warning "Archive index test files retained for inspection: $testRoot"
    }
}
