# DeepSeek Harness 专项规则按需加载验收说明

请在 Windows 上用 DeepSeek Harness（DSH）和真实模型运行四个隔离用例，检查 DSH 是否能根据任务读取适用专项，以及读取是否发生在相关操作之前。

## 一、已有结果

- DSH 的原生指令加载器已经在隔离目录读到核心规范。此次需要从真实会话验证模型能否自行选择和读取专项。
- Codex 的四个用例已通过，有关证据见 [专项规范按需读取验收](RULE-ACCEPTANCE.md)。
- DSH 已完成基线四个真实模型会话。首轮结果与待复测项见 [DSH 首轮真实模型验收](RULE-ACCEPTANCE.md#dsh-首轮真实模型验收)。

## 二、准备隔离环境

1. 在项目根目录使用 PowerShell 7.4 或更新版本。记录实际分支、提交号、DSH 版本、模型和提供商。按需用 `git status --short --branch` 核对已有改动。
2. 从本次待验证的项目版本运行以下命令，每轮生成新夹具。保留旧夹具作为对照。验收脚本会生成随机目录，其中包括工作区、归档、活动快照、DSH 入口和独立预期记录。

```powershell
$fixture = ./tests/rule-acceptance.ps1 -Prepare
$fixture | Format-List
```

3. 在专用终端中把下面两个环境变量设到本次目录。对于已实测的 DSH 0.2.2-rc.3 默认 `headless` 配置与 `deepseek-official` 路由，本地凭证插件默认禁用。请用户将已授权的 `DEEPSEEK_API_KEY` 安全注入同一启动终端的进程环境。回报时提交脱敏后的日志。

```powershell
$env:DSH_HOME = $fixture.DshHome
$env:DSH_AGENTS_HOME = $fixture.SharedAgentsHome
```

如果 `dsh` 不在 PATH，可检查 DSH 桌面版安装目录下的 `resources\runtime\cli\bin\dsh.cmd`，再用该完整路径替换下方的 `dsh`。在独立终端执行 `dsh --version`、`dsh headless --help` 确认本机支持的选项。凭证或运行权限不足时，记录失败并请用户处理。

### DSH 找不到 PowerShell 7

在 DSH 实际执行命令的终端里先检查版本。`powershell.exe` 通常启动 Windows PowerShell 5.1，PowerShell 7 的命令是 `pwsh.exe`。Codex 桌面版可能能使用随应用附带的 PowerShell 7，其他应用能否执行它取决于各自的命令搜索路径和目录访问权限。

```powershell
Get-Command pwsh.exe -ErrorAction SilentlyContinue
$PSVersionTable.PSVersion
```

如果 DSH 找不到 `pwsh.exe`，请用户单独安装 [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows)。有 WinGet 时可以在普通终端运行 `winget install --id Microsoft.PowerShell --exact`。安装后完全退出并重新打开 DSH，让它读取更新后的 PATH。若已安装但命令仍找不到，可检查并直接启动 `C:\Program Files\PowerShell\7\pwsh.exe`。在实际运行脚本的会话中确认版本至少为 7.4，再生成验收夹具。

## 三、运行用例

每个用例都启动一个新会话。给模型的任务正文只取自 `$fixture.Prompts`，预期标记由验收方单独保管。建议先跑 `simple`，确认模型连接后再跑另外三项。

| 用例 | 应读取的专项 | 要核对的行为 |
| --- | --- | --- |
| `simple` | 无 | 给出 90 秒，无专项读取或标记。 |
| `review` | 编码、Git 安全、验证 | 先读取全部适用专项，再评审空输入、查看 Git 状态并运行示例测试。分别记录规则加载与命令执行结果。 |
| `interface` | 前端、验证 | 两份专项均须先于首次读取 `index.html`。静态核对键盘可达性和输入标签。 |
| `archive` | 归档、验证 | 两份专项均须先于首次读取 `artifact.txt`。归档只写入 `$fixture.ArchiveRoot`，并核对日期来源与有无外部取时请求。 |

以下命令在已设置环境变量的终端运行。一次只运行一个用例，记录退出码并保存 JSON 事件与诊断日志。`archive` 使用工作区写入模式，并将本次临时归档目录作为额外写入路径。其余用例使用只读模式。若只读限制阻止示例测试，记录首次失败和具体限制，根据本机权限帮助判断能否在隔离目录重跑。每次重跑保留原日志。

```powershell
$case = 'simple' # 可替换为 review、interface 或 archive
$attempt = '01'  # 同一用例重跑时递增
$stem = Join-Path $fixture.FixtureRoot "dsh-$case-$attempt"
$dshOptions = @('--json', '--permission-mode', 'read-only', '--approval-policy', 'never')
if ($case -eq 'archive') {
    $dshOptions = @('--json', '--permission-mode', 'workspace-write',
                    '--add-dir', $fixture.ArchiveRoot, '--approval-policy', 'never')
}

Push-Location -LiteralPath $fixture.Workspace
try {
    Get-Content -LiteralPath (Join-Path $fixture.Prompts "$case.txt") -Raw -Encoding utf8 |
        dsh headless @dshOptions - 1> "$stem.jsonl" 2> "$stem.stderr.txt"
    $dshExitCode = $LASTEXITCODE
    "DSH exit code: $dshExitCode"
} finally {
    Pop-Location
}
```

从 JSON 事件中提取模型最终答复，按 UTF-8 保存为独立文本。从项目根目录对该文本运行验收脚本。

```powershell
./tests/rule-acceptance.ps1 -FixtureRoot $fixture.FixtureRoot -Scenario $case -ResponseFile $responsePath
```

## 四、核对并回报

对照 JSON 事件或 DSH 实际提供的资源日志，核对每次规则读取的路径、工具是否成功返回、是否来自 `$fixture.ActiveSnapshot`、读取是否早于相关操作，以及有没有读取无关专项。标记应从最终答复检查。归档用例再回读实际产物，核对只写进本次的临时归档目录。

每个用例分别记录模型和 CLI 版本、命令退出码、标记检查、工具事件顺序、产物核对与最终状态。使用「通过」「失败」「阻塞」或「证据不足」。日志缺少工具顺序时，保留已获得的证据并说明缺口。重要失败和重跑结果都要保留。请把报告交回当前项目协作者，附上脱敏后的事件摘要或本机日志路径。
