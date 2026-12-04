# Windows 工具适配

适配入口由活动快照生成。核心规范正文进入工具原生规则文件，专项规范仍由 Agent 按任务读取。源规范继续由 `core/` 和 `rules/` 统一维护。

## 全局入口与已核对的行为

| 工具 | 拟用的独立入口 | 已核对的加载行为 |
| --- | --- | --- |
| Codex | `$CODEX_HOME/AGENTS.md`，默认 `~/.codex/AGENTS.md` | 全局下选首个非空候选，`AGENTS.override.md` 优先。项目规则按目录收集，32 KiB 是默认项目指令预算。验收时分别核对全局正文完整性和项目规则截断行为。 [官方指南](https://learn.chatgpt.com/docs/agent-configuration/agents-md) · [全局加载实现](https://github.com/openai/codex/blob/main/codex-rs/codex-home/src/instructions/mod.rs) |
| Cline | `~/.cline/rules/AI-Agent-Standards.md` | 官方指南列出 `~/.cline/rules`、Windows 的 Documents 规则目录等位置。Cline 也读取共享的 `~/.agents/AGENTS.md`，工作区规则冲突时优先。仍需用目标 Cline 版本的规则面板和新会话确认所选位置。 [官方规则指南](https://docs.cline.bot/customization/cline-rules) · [配置目录](https://docs.cline.bot/getting-started/config#configuration-directory-layout) |
| DSH | `$DSH_HOME/AGENTS.md`，默认 `~/.dsh/AGENTS.md` | 本机安装的 DeepSeek Harness 0.2.2-rc.3 随附指令包说明显示，先加载 DSH home，再加载 `$DSH_AGENTS_HOME/AGENTS.md`（默认 `~/.agents/AGENTS.md`），最后加载项目规则。该版本的基础配置对全局链和项目链分别限 65,536 字节。在本机 1.3.3 配置下，已用新的 headless 会话验证完整加载和交接专项读取。 |

Cline 和 DSH 都可能读取 `~/.agents/AGENTS.md`。使用独立入口可以避免项目向共享文件写入重复规范。部署前仍需检查用户已配置的共享规则及冲突。Codex 出现全局 override 时，应先确认当前实际文件，再决定如何接入。

## 预览

先用临时目录安装本机规范快照，再运行以下命令。预览读取活动快照，返回候选入口、核心正文、字节数和现有文件提示。它也指出该入口对应的快照根目录和设备配置。支持以 `-ToolRoot` 指定隔离的工具目录。

```powershell
./scripts/preview-adapter.ps1 -Tool Codex -StateRoot $testStateRoot -ToolRoot $testCodexHome
```

## 写入、同步与移除

使用同一个 `-StateRoot` 和 `-ToolRoot` 先预览，再执行对应操作。下面用 Codex 的隔离目录示例。Cline 和 DSH 可传入相应的 `-Tool`。

```powershell
./scripts/configure-adapter.ps1 -Tool Codex -StateRoot $testStateRoot -ToolRoot $testCodexHome -WhatIf
./scripts/configure-adapter.ps1 -Tool Codex -StateRoot $testStateRoot -ToolRoot $testCodexHome
./scripts/configure-adapter.ps1 -Tool Codex -StateRoot $testStateRoot -ToolRoot $testCodexHome -Remove -WhatIf
./scripts/configure-adapter.ps1 -Tool Codex -StateRoot $testStateRoot -ToolRoot $testCodexHome -Remove
```

- 已有规则保留在原文件前面，项目规则追加为可单独识别的托管块。实际改动前把原文件按字节备份到状态目录的 `adapter-backups/`。Codex 的非空全局 override 会阻止写入，以免出现配置已写但未加载的情况。
- 配置命令会登记工具及入口路径。之后更新和回滚会自动同步已登记的入口，卸载会撤下托管块并保留登记，供快照恢复时重新接入。早先用只支持手动同步的脚本创建的入口，需要用新脚本再配置一次，才能进入自动同步。
- 显式移除时保留原文件和用户前置内容，纯项目生成的入口文件会移除。显式移除还会取消登记，后续更新和恢复都不会重新创建该入口。检测到托管块被编辑、迁走或来自其他状态目录时，脚本会停止并保留现场。
- 入口写入失败时，脚本用备份撤销本次已经写入的入口，活动指针保持原样。`doctor.ps1` 会报告入口状态和待恢复的过渡记录。遇到中断，先检查 `PendingAdapterTransition`，再重试原操作。预览和诊断保持只读。

每款工具用隔离设置开启新会话，验证核心尾部条款能被识别、专项文件能按任务读取、配置路径指向正确的快照。再检查项目规则优先级和加载限制。接入实际全局配置需获得用户授权。

## 当前验证结果

- Windows PowerShell 7.6.9 的隔离测试通过了入口预览、原文件字节备份、快照切换后同步、Codex override 保护、拒绝覆盖托管块内的手工改动，以及移除后的用户规则保留。
- Windows Codex CLI 0.173.0-alpha.4.1 在临时 `CODEX_HOME` 下通过 `codex debug prompt-input` 验证了核心末尾内容、用户原有全局规则和项目规则同时出现在新会话的输入中。已验证全局 override 优先和移除后的输入。专项文本不会随核心自动加载，实际按需读取仍需会话验证。
- Cline CLI 3.0.76 使用官方 Windows 临时副本，将首轮请求送往本机模拟接口。写入适配入口后，请求包含活动快照、核心末尾、原有共享规则和项目规则。移除入口后，仍包含原有共享和项目规则。两次 CLI 退出码均为 0。
- DeepSeek Harness 0.2.2-rc.3 的原生指令加载模块，从临时目录按 DSH 全局、共享、项目的顺序读入文件，并在基线中包含托管核心末尾。移除后，原有规则仍可加载。
- 隔离回归测试补充验证了三个入口的自动同步、写入失败后的撤销、中断重试、卸载和恢复、取消登记，以及保留原始规则。
- 1.3.3 已在实际设备接入 Codex 和 DSH。新会话与按需读取证据见 [专项规范验收记录](../tests/RULE-ACCEPTANCE.md)。Cline 的真实模型验收暂缓。
