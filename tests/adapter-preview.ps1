#Requires -Version 7.4
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$root = Join-Path $temp ('agent-standards-preview-tests-' + [guid]::NewGuid().ToString('N'))
$state = Join-Path $root 'state'
$archive = Join-Path $root '归档'
$passed = $false
try {
    $null = [IO.Directory]::CreateDirectory($archive)
    $installed = & "$project/scripts/install.ps1" -ArchiveRoot $archive -StateRoot $state
    $doctor = & "$project/scripts/doctor.ps1" -StateRoot $state
    if ($LASTEXITCODE -ne 0 -or $doctor.ActiveSnapshot -ne $installed.ActiveSnapshot) { throw 'Temporary installation failed.' }
    $core = Get-Content -LiteralPath (Join-Path $doctor.ActiveRoot 'core/AGENTS.md') -Encoding utf8 -Raw
    foreach ($tool in 'Codex', 'Cline', 'DSH') {
        $toolRoot = Join-Path $root $tool
        $expected = if ($tool -eq 'Cline') { Join-Path $toolRoot 'rules/AI-Agent-Standards.md' } else { Join-Path $toolRoot 'AGENTS.md' }
        $result = & "$project/scripts/preview-adapter.ps1" -Tool $tool -ToolRoot $toolRoot -StateRoot $state
        if ($result.TargetPath -ne $expected -or $result.ExistingTarget -or (Test-Path -LiteralPath $toolRoot) -or
            $result.SnapshotId -ne $doctor.ActiveSnapshot -or
            -not $result.Content.EndsWith($core) -or -not $result.Content.Contains($result.SettingsPath) -or
            $result.EntryBytes -ne [Text.Encoding]::UTF8.GetByteCount($result.Content)) {
            throw "Unexpected or mutating preview for $tool."
        }
    }

    $codexRoot = Join-Path $root 'Codex'
    $null = [IO.Directory]::CreateDirectory($codexRoot)
    $existing = Join-Path $codexRoot 'AGENTS.md'
    $override = Join-Path $codexRoot 'AGENTS.override.md'
    [IO.File]::WriteAllText($existing, 'User instructions')
    [IO.File]::WriteAllText($override, 'Temporary user override')
    $result = & "$project/scripts/preview-adapter.ps1" -Tool Codex -ToolRoot $codexRoot -StateRoot $state
    if (-not $result.ExistingTarget -or $result.PossibleCodexOverride -ne $override -or
        [IO.File]::ReadAllText($existing) -cne 'User instructions' -or
        [IO.File]::ReadAllText($override) -cne 'Temporary user override') { throw 'Codex preview did not preserve existing instructions.' }

    $passed = $true
    'PASS: Codex, Cline, and DSH preview rendered the full core and created no tool entries.'
} finally {
    if ($passed -and (Split-Path -Parent $root) -ceq $temp -and
        (Split-Path -Leaf $root) -cmatch '^agent-standards-preview-tests-[a-f0-9]{32}$' -and
        -not ((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    } else {
        Write-Warning "Preview test files retained for inspection: $root"
    }
}
