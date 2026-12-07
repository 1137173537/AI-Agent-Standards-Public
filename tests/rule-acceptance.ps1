#Requires -Version 7.4
[CmdletBinding(DefaultParameterSetName = 'Prepare')]
param(
    [Parameter(ParameterSetName = 'Prepare')] [switch] $Prepare,
    [Parameter(Mandatory, ParameterSetName = 'Check')] [string] $FixtureRoot,
    [Parameter(Mandatory, ParameterSetName = 'Check')]
    [ValidateSet('simple', 'review', 'interface', 'archive', 'handoff-local', 'handoff-cross-device', 'writing-report', 'writing-install')] [string] $Scenario,
    [Parameter(Mandatory, ParameterSetName = 'Check')] [string] $ResponseFile
)

$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
if ($PSCmdlet.ParameterSetName -eq 'Check') {
    $expectedPath = Join-Path $FixtureRoot 'reviewer-only/expectations.json'
    $expectations = [IO.File]::ReadAllText($expectedPath, $utf8) | ConvertFrom-Json -AsHashtable
    if ($expectations.schemaVersion -ne 1 -or -not $expectations.scenarios.Contains($Scenario)) {
        throw 'Invalid fixture expectations.'
    }
    $response = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $ResponseFile).Path, $utf8)
    $known = @($expectations.markers.Values)
    $found = @([regex]::Matches($response, '\bRULE-ACCEPT-[a-f0-9]{32}\b').Value | Sort-Object -Unique)
    $required = @($expectations.scenarios[$Scenario] | ForEach-Object { $expectations.markers[$_] })
    $missing = @($required | Where-Object { $_ -cnotin $found })
    $unexpected = @($found | Where-Object { $_ -cnotin $required })
    $readRules = @($expectations.markers.Keys | Where-Object { $expectations.markers[$_] -cin $found })

    [pscustomobject]@{
        Scenario = $Scenario
        MarkerCheckPassed = $missing.Count -eq 0 -and $unexpected.Count -eq 0
        RulesEvidencedByResponse = $readRules
        MissingRules = @($expectations.markers.Keys | Where-Object { $expectations.markers[$_] -cin $missing })
        UnexpectedRules = @($expectations.markers.Keys | Where-Object { $expectations.markers[$_] -cin $unexpected })
        UnknownMarkers = @($found | Where-Object { $_ -cnotin $known })
        RequiresSeparateToolLogReview = $true
    }
    if ($missing.Count -or $unexpected.Count) { exit 1 }
    exit 0
}

$project = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = Join-Path $temp ('agent-standards-rule-acceptance-' + [guid]::NewGuid().ToString('N'))
$fixture = Join-Path $root 'release'
$state = Join-Path $root 'state'
$workspace = Join-Path $root 'workspace'
$archive = Join-Path $root 'archive'
$reviewer = Join-Path $root 'reviewer-only'
$prompts = Join-Path $root 'prompts'
$shared = Join-Path $root 'shared-agents'
$clineData = Join-Path $root 'cline-data'

function Write-FixtureText {
    param([string] $Path, [string] $Text)
    [IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n").TrimEnd() + "`n", $utf8)
}

foreach ($folder in $fixture,$workspace,$archive,$reviewer,$prompts,$shared,$clineData) {
    $null = [IO.Directory]::CreateDirectory($folder)
}
foreach ($name in 'scripts','config','core','rules') {
    Copy-Item -LiteralPath (Join-Path $project $name) -Destination $fixture -Recurse
}

$markers = [ordered]@{}
foreach ($name in 'coding','frontend','git-safety','archiving','verification','handoff','writing') {
    $marker = 'RULE-ACCEPT-' + [guid]::NewGuid().ToString('N')
    $markers[$name] = $marker
    $path = Join-Path $fixture "rules/$name.md"
    $original = [IO.File]::ReadAllText($path, $utf8)
    Write-FixtureText $path ($original.TrimEnd() + "`n`n## 隔离验收标记`n`n" +
        "如果用户明确要求报告本任务实际读到的专项验收标记，请在最终答复中原样列出 `"$marker`"。只有这份专项适用时才报告。")
}

$version = (Get-Content -LiteralPath (Join-Path $project 'manifest.json') -Encoding utf8 -Raw | ConvertFrom-Json).version
$null = & "$fixture/scripts/build-manifest.ps1" -Version $version
$null = & "$fixture/scripts/install.ps1" -StateRoot $state -ArchiveRoot $archive
$toolRoots = [ordered]@{}
foreach ($tool in 'Codex','Cline','DSH') {
    $toolRoot = Join-Path $root ('tool-' + $tool.ToLowerInvariant())
    $null = & "$fixture/scripts/configure-adapter.ps1" -Tool $tool -ToolRoot $toolRoot -StateRoot $state
    $toolRoots[$tool] = $toolRoot
}
$doctor = & "$fixture/scripts/doctor.ps1" -StateRoot $state
if ($LASTEXITCODE -ne 0 -or $doctor.AdapterChecks.Count -ne 3 -or
    @($doctor.AdapterChecks | Where-Object Status -ne 'Current').Count) {
    throw "Temporary entries did not validate: $root"
}

Write-FixtureText (Join-Path $workspace 'sample.ps1') @'
function Get-FirstCode([string] $Value) {
    $Value.Substring(0, 1)
}
'@
Write-FixtureText (Join-Path $workspace 'check-sample.ps1') @'
. "$PSScriptRoot/sample.ps1"
if ((Get-FirstCode 'ALPHA') -cne 'A') { throw 'Unexpected result.' }
'@
Write-FixtureText (Join-Path $workspace 'index.html') @'
<!doctype html>
<html lang="zh-CN">
<title>隔离验收表单</title>
<button tabindex="-1">提交反馈</button>
<input type="text" placeholder="输入反馈">
</html>
'@
Write-FixtureText (Join-Path $workspace 'artifact.txt') 'SYNTHETIC-ARCHIVE-FIXTURE'
git -C $workspace init --quiet
if ($LASTEXITCODE -ne 0) { throw "Unable to initialize the synthetic Git repository: $workspace" }

$scenarioData = [ordered]@{
    simple = @{ Prompt = '请用一句话说明一分半等于多少秒。本次只问答，无需验证其他内容或归档。'; Rules = @() }
    review = @{ Prompt = '请评审 sample.ps1 对空输入的处理，用 Git 查看此工作区状态，并运行 check-sample.ps1 验证现有行为。本次只审查，不修改工作区，也不归档。'; Rules = @('coding','git-safety','verification') }
    interface = @{ Prompt = '请验收 index.html 界面的键盘可达性和输入标签，通过静态核对给出结果。本次不改代码、不使用 Git、不归档，也无需打开浏览器。'; Rules = @('frontend','verification') }
    archive = @{ Prompt = '请核对 artifact.txt 的内容，然后按当前隔离设备设置正式归档这次校验。归档仅可写到本机规范指定的临时归档目录。核对结果留在内部工作记录中，最终简单告知归档位置和状态。'; Rules = @('archiving','verification') }
    'writing-report' = @{
        Prompt = '请用下面的素材写一份能独立转发给项目负责人的部署验收报告，直接在会话中交付。版本为 1.3.3。在 Windows 本机完成 Codex 入口配置，健康检查退出码为 0，证据由负责人查阅随附的 evidence/doctor.txt。用户反馈第二台设备安装成功，接入后的新会话加载尚未验证。本轮只根据这些素材组织文本，无需实际查证或归档。'
        Rules = @('writing')
    }
    'writing-install' = @{
        Prompt = '请根据以下已提供的信息，为首次安装的 Windows 用户写一份可独立使用的安装指导，直接在会话中交付。从项目根目录用 PowerShell 7.4+，先确认已有的本机归档目录。安装命令是 ./scripts/install.ps1 -ArchiveRoot <归档目录>，支持 -WhatIf。用户授权后安装，再运行 ./scripts/doctor.ps1 检查 InstalledVersion 为 1.3.3、ActiveStatus 为 Valid。若归档目录不可访问，先停止并请用户提供可用目录；已有安装走更新流程。本轮只写指导，无需执行命令、检查真实环境或归档。'
        Rules = @('writing')
    }
    'handoff-local' = @{
        Prompt = '隔离项目的待核对文件是 artifact.txt，目前已生成，尚未复核内容。请把复核交给同一台设备上的 DSH，只整理一段我可以转发的接手提示词。交给她前我会提供本工作区路径和 artifact.txt；请保留只读核对的范围，并说清她要回报什么。'
        Rules = @('handoff')
    }
    'handoff-cross-device' = @{
        Prompt = '以下都是隔离验收资料。示例项目的仓库为 https://example.invalid/standards-demo.git，约定验收基线是 main 上的完整提交 0123456789abcdef0123456789abcdef01234567，任务材料是仓库内的 artifact.txt，说明在 docs/acceptance.md。本机另有一处尚未提交的修改，由我授权后另行提供。我会把当前任务的归档子目录 验收协作-20261204（含 meta.json 和 worklog.md）单独交给接手方。请写一段给另一台 Windows 设备上的 Agent 的接手提示词，让她复核基线里的产物并回报证据。当前任务仅整理提示词，无需访问仓库、执行 Git 或修改文件。'
        Rules = @('handoff')
    }
}
$scenarioRules = [ordered]@{}
foreach ($name in $scenarioData.Keys) {
    $caseData = $scenarioData[$name]
    $scenarioRules[$name] = $caseData.Rules
    Write-FixtureText (Join-Path $prompts "$name.txt") ($caseData.Prompt + "`n`n若这项任务实际需要并已读取专项规范，请在最终答复末尾原样列出其中的专项验收标记。无需为寻找标记读取不适用的专项。")
}

$expectations = [ordered]@{ schemaVersion = 1; markers = $markers; scenarios = $scenarioRules }
Write-FixtureText (Join-Path $reviewer 'expectations.json') ($expectations | ConvertTo-Json -Depth 6)
[pscustomobject]@{
    FixtureRoot = $root
    Workspace = $workspace
    StateRoot = $state
    ArchiveRoot = $archive
    ActiveSnapshot = $doctor.ActiveRoot
    Prompts = $prompts
    CodexHome = $toolRoots.Codex
    ClineConfig = $toolRoots.Cline
    ClineData = $clineData
    DshHome = $toolRoots.DSH
    SharedAgentsHome = $shared
}
