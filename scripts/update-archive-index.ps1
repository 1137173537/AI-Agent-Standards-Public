#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'ConfiguredArchive')]
param(
    [Parameter(ParameterSetName = 'ConfiguredArchive')] [string] $StateRoot,
    [Parameter(Mandatory, ParameterSetName = 'ExplicitArchive')] [string] $ArchiveRoot
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"

function Read-ArchiveTask {
    param([IO.DirectoryInfo] $Directory, [string] $Schema)

    $metadata = Join-Path $Directory.FullName 'meta.json'
    Assert-PlainPath $metadata
    if (-not (Test-Path -LiteralPath $metadata)) { return }
    try {
        $json = $script:Utf8.GetString([IO.File]::ReadAllBytes($metadata)).TrimStart([char]0xfeff)
        if (-not (Test-Json -Json $json -Schema $Schema)) { throw 'Invalid task metadata.' }
        $task = ConvertFrom-Json -InputObject $json -AsHashtable
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $start = [DateOnly]::ParseExact($task.startDate, 'yyyy-MM-dd', $culture)
        $completionDate = if ($task.Contains('completionDate')) { $task.completionDate } else { $task.completedDate }
        if ($task.Contains('completionDate') -and $task.Contains('completedDate') -and
            [string]$task.completionDate -cne [string]$task.completedDate) {
            throw 'completionDate and completedDate disagree.'
        }
        if ($completionDate -and [DateOnly]::ParseExact($completionDate, 'yyyy-MM-dd', $culture) -lt $start) {
            throw 'Completion date precedes the start date.'
        }

        $archivePath = $task.archivePath
        if ([IO.Path]::IsPathFullyQualified($archivePath)) {
            $archivePath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($archivePath))
            $expectedPath = $Directory.FullName
        } else {
            $expectedPath = $Directory.Name
        }
        if (-not [string]::Equals($archivePath, $expectedPath, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'archivePath must identify this task directory.'
        }

        [pscustomobject]@{
            Task = $task
            CompletionDate = $completionDate
            DirectoryName = $Directory.Name
        }
    } catch {
        throw "Invalid archive metadata at '$metadata': $($_.Exception.Message)"
    }
}

function Format-ArchiveCell {
    param([string] $Text)
    [regex]::Replace($Text, '[\\|*_~\[\]!&<>^{}#\x60]', {
        param($match)
        '&#' + [int][char]$match.Value + ';'
    })
}

if ($PSCmdlet.ParameterSetName -eq 'ConfiguredArchive') {
    $paths = Get-DeploymentPaths -StateRoot $StateRoot
    $pointer = Get-CurrentPointer -Paths $paths
    if (-not $pointer.snapshotId) { throw 'No active installation. Specify -ArchiveRoot or install the standards first.' }
    $snapshot = Get-Snapshot -Paths $paths -Id $pointer.snapshotId -ExpectedStateHash $pointer.stateSha256
    $ArchiveRoot = $snapshot.ArchiveRoot
}
$root = Get-ArchiveDirectory -Path $ArchiveRoot
for ($ancestor = $root; $ancestor; $ancestor = [IO.Path]::GetDirectoryName($ancestor)) {
    Assert-PlainPath $ancestor
}
$schema = [IO.File]::ReadAllText((Join-Path $script:SourceRoot 'config/archive-meta.schema.json'), $script:Utf8)
$index = Join-Path $root 'README.md'
$lockPath = Join-Path $root '.ai-agent-standards-index.lock'
$write = $PSCmdlet.ShouldProcess($index, 'Generate the archive index')
$lock = $null
$pending = $null

try {
    if ($write) {
        Assert-PlainPath $lockPath
        try {
            $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
        } catch [IO.IOException] {
            throw "Could not acquire the archive index lock '$lockPath'. Retry after the other update completes. $($_.Exception.Message)"
        }
    }

    Assert-PlainPath $index
    $indexExists = Test-Path -LiteralPath $index
    $original = if ($indexExists) { $script:Utf8.GetString([IO.File]::ReadAllBytes($index)) } else { '' }
    $bom = if ($original.StartsWith([string][char]0xfeff, [StringComparison]::Ordinal)) { [string][char]0xfeff } else { '' }
    $body = $original.Substring($bom.Length)
    $lineFeed = [string][char]10
    $newLine = if ($body.Contains([string][char]13 + $lineFeed)) { [string][char]13 + $lineFeed } else { $lineFeed }

    $begin = '<!-- AI-Agent-Standards archive index: begin -->'
    $end = '<!-- AI-Agent-Standards archive index: end -->'
    $beginMatches = [regex]::Matches($body, [regex]::Escape($begin))
    $endMatches = [regex]::Matches($body, [regex]::Escape($end))
    $hasSection = $beginMatches.Count -gt 0 -or $endMatches.Count -gt 0
    if ($hasSection -and ($beginMatches.Count -ne 1 -or $endMatches.Count -ne 1 -or
        $beginMatches[0].Index -ge $endMatches[0].Index -or
        $body -cnotmatch ('(?m)^' + [regex]::Escape($begin) + '\r?$') -or
        $body -cnotmatch ('(?m)^' + [regex]::Escape($end) + '\r?$'))) {
        throw "Archive index markers are incomplete, repeated, out of order, or not on their own lines: $index"
    }

    $tasks = @(Get-ChildItem -LiteralPath $root -Directory -Force |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        ForEach-Object { Read-ArchiveTask -Directory $_ -Schema $schema } |
        Sort-Object -Property @{ Expression = { $_.Task.startDate }; Descending = $true }, DirectoryName)
    $rows = foreach ($record in $tasks) {
        $task = $record.Task
        $name = Format-ArchiveCell $task.taskName
        $agents = ($task.agents | ForEach-Object { Format-ArchiveCell $_ }) -join ', '
        $status = Format-ArchiveCell $task.status
        $linkText = Format-ArchiveCell $record.DirectoryName
        $linkPath = [uri]::EscapeDataString($record.DirectoryName)
        "| $name | $($task.startDate) | $($record.CompletionDate) | $agents | $status | [$linkText](./$linkPath/) |"
    }
    $table = @(
        $begin
        ''
        '| 任务名称 | 开始日期 | 完成日期 | 参与 Agent | 状态 | 归档路径 |'
        '| --- | --- | --- | --- | --- | --- |'
        $rows
        ''
        $end
    ) -join $newLine
    if ($hasSection) {
        $replacement = $body.Substring(0, $beginMatches[0].Index) + $table +
            $body.Substring($endMatches[0].Index + $end.Length)
    } elseif ($body.Length) {
        $separator = if ($body.EndsWith($lineFeed, [StringComparison]::Ordinal)) { $newLine } else { $newLine + $newLine }
        $replacement = $body + $separator + $table + $newLine
    } else {
        $replacement = '# 归档索引' + $newLine + $newLine + $table + $newLine
    }
    $replacement = $bom + $replacement
    $status = 'Current'
    if ($replacement -cne $original) {
        $status = 'Preview'
        if ($write) {
            $pending = Join-Path $root ('.archive-index-' + [guid]::NewGuid().ToString('N') + '.tmp')
            [IO.File]::WriteAllText($pending, $replacement, $script:Utf8)
            Assert-PlainPath $index
            $stillExists = Test-Path -LiteralPath $index
            if ($stillExists -ne $indexExists -or
                ($stillExists -and $script:Utf8.GetString([IO.File]::ReadAllBytes($index)) -cne $original)) {
                throw "Archive README changed during generation. Retry with the latest file: $index"
            }
            Publish-File -Pending $pending -Destination $index
            $actual = $script:Utf8.GetString([IO.File]::ReadAllBytes($index))
            if ($actual -cne $replacement) { throw "Archive index did not pass readback: $index" }
            $status = 'Updated'
        }
    }

    [pscustomobject]@{ Path = $index; TaskCount = $tasks.Count; Status = $status }
} finally {
    try {
        if ($pending -and (Test-Path -LiteralPath $pending)) { Remove-Item -LiteralPath $pending }
    } finally {
        if ($lock) { $lock.Dispose() }
    }
}
