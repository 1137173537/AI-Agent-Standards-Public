# Windows 本机部署

本项目支持安装、更新、检查、回滚和停用 v1.3 的本机规范副本。三款工具入口的接入和诊断见 [Windows 工具适配](adapters/README.md)。正式环境中的工具加载仍需单独验收。

## 每台设备安装一次，每个工具接入一次

- **设备安装。** 在同一台设备上运行一次 `scripts/install.ps1`，建立各工具共用的规范快照和本机归档配置。
- **工具接入。** 对需要启用规范的每个工具分别运行 `scripts/configure-adapter.ps1 -Tool <工具>`，先用 `-WhatIf` 预览。接入命令会写入所选工具的规则入口并登记该入口。以后增加一个工具时，使用同一份设备配置接入该工具即可。
- **更新与回滚。** 在设备上执行一次更新或回滚，项目会自动同步本机已登记的工具入口。换一台设备时，在那台设备上完成一次设备安装，再接入该设备选用的工具。

## 首次安装

需要 Windows、PowerShell 7.4 或更新版本，以及用户选定并已创建的归档目录。把项目完整复制到本机，从项目根目录打开 `pwsh`，用 `$PSVersionTable.PSVersion` 核对版本。找不到 `pwsh` 或版本不足时，先安装或更新 PowerShell 7，再运行部署脚本。替换下面的归档目录示例，先检查，再预览。用户授权后执行安装。

```powershell
$archiveRoot = 'D:\Your Archive Folder'
./scripts/doctor.ps1
./scripts/install.ps1 -ArchiveRoot $archiveRoot -WhatIf
./scripts/install.ps1 -ArchiveRoot $archiveRoot
./scripts/doctor.ps1
```

所有部署命令都可用 `-StateRoot` 指定同一个绝对路径，默认是 `%LOCALAPPDATA%\AI-Agent-Standards`。状态目录使用支持原子文件替换与独占文件锁的本地文件系统。修改状态的命令支持 `-WhatIf` 和 `-Confirm`。从其他目录运行时，使用脚本的绝对路径即可。

`doctor.ps1` 默认只读检查项目包、活动指针、快照完整性和归档目录可读取性。显式执行 `./scripts/doctor.ps1 -CheckArchiveWrite` 才会检测归档目录写入权限。安装、更新和回滚在预览或确认步骤之后、切换活动版本之前，也会创建并清理独立的探针目录。该结果适用于运行脚本的权限，实际 Agent 会话的归档权限仍需单独验证。`ToolCommandsFound` 仅反映命令是否出现在 PATH 上，编辑器插件与新会话加载由后续适配验收确认。

## 更新、回滚和卸载

逐步更新和接入检查见 [版本更新说明](UPDATE.md)。将新版本包完整复制到本机，从新包运行更新脚本。更新默认沿用当前归档目录，可用 `-ArchiveRoot` 指定新目录。旧快照按自己的清单验证，因此发布文件集变化后仍可回滚。用 `doctor.ps1` 的 `AvailableSnapshots` 查看通过完整性校验的版本 ID，用 `ActiveSnapshot` 查看正在使用的版本。

```powershell
./scripts/update.ps1 -WhatIf
./scripts/update.ps1
./scripts/doctor.ps1

$snapshotId = '<replace with a snapshot ID from doctor.ps1>'
./scripts/update.ps1 -Rollback $snapshotId -WhatIf
./scripts/update.ps1 -Rollback $snapshotId

./scripts/uninstall.ps1 -WhatIf
./scripts/uninstall.ps1
./scripts/doctor.ps1
```

已登记的工具入口会随更新和回滚自动同步。卸载会撤下这些入口中的托管块，清空活动版本指针，并保留登记、快照和归档。回滚可重新启用有效快照及其入口。失败时检查 `doctor.ps1` 或命令报告。切换失败时会保留原活动指针，部署中断可能保留 `.staging-*` 或 `.current-*.tmp` 供排查。

### 活动指针或快照损坏时

1. 运行 `./scripts/doctor.ps1 | Format-List`，查看 `PointerStatus`、`ActiveStatus`、错误信息和通过校验的 `AvailableSnapshots`。即使活动指针损坏，诊断仍会检查备份，并以非零退出码提示故障。
2. 从可用 ID 中选定要恢复的快照，先预览 `./scripts/update.ps1 -Rollback $snapshotId -Recover -WhatIf`。目录、锁或快照缺失导致无法安全恢复时，保留错误、文件和用户改动，先处理该具体阻碍。
3. 确认后运行 `./scripts/update.ps1 -Rollback $snapshotId -Recover`。这会启用所选快照，将旧指针保存在状态目录的 `.recovery-<ID>-current.json`，并保留旧快照及其现有内容。重新运行 `doctor.ps1` 核对活动版本。

健康或已停用的安装使用普通回滚。所有步骤沿用原安装的 `-StateRoot`。若没有通过校验的备份，保留现场再决定恢复来源。

## 本机状态与发布维护

| 路径 | 内容 |
| --- | --- |
| `current.json` | 当前快照 ID 和安装状态的哈希。卸载时当前 ID 为空。 |
| `snapshots/<ID>/` | 该版本的核心、专项规范、发布清单、`settings.json` 和 `install-state.json`。旧快照也是备份。 |
| `deployment.lock` | 用于串行化安装、更新、回滚、卸载和入口配置的锁文件。 |
| `adapter-registrations/` 与 `adapter-backups/` | 已登记的入口地址及写入前的文件备份。 |
| `adapter-transition.json` | 尚未完成的入口切换记录。若出现中断，先用 `doctor.ps1` 核对，再重试原操作。 |

工具适配层应以 `current.json` 判定活动版本，从对应快照读取配置和规范。规范可以在中央项目中持续维护，设备快照保持原样以便验证和恢复。迁移设备时复制项目包，再按新设备的归档位置重新安装。

修改发布内容后重建 `manifest.json` 并运行隔离验证。清单记录发布文件的 SHA-256，对照清单可检查文件完整性。发布文件使用 UTF-8 和 LF 行尾，保留原始字节有助于在不同设备上通过校验。

```powershell
./scripts/build-manifest.ps1 -Version 1.3.4
./tests/deployment.ps1
```

## 复制给 Agent 的安装提示词

把下面的提示词粘贴到目标设备的 Agent 会话，并填写项目路径、归档路径及要接入的工具。项目副本尚未获得时，另行提供具备访问权限的仓库地址和指定版本。

```text
请在这台 Windows 设备上部署 AI-Agent-Standards。

项目根目录：<本机项目的绝对路径>
归档根目录：<本机已创建的归档目录绝对路径>
接入工具：<Codex、Cline、DSH 中要接入的工具>
本次授权：<仅检查和预览；或检查和预览符合以下范围后即可安装及接入所选工具>

先读项目中的 INSTALL.md 和 adapters/README.md。若路径、工具或授权范围尚未填写，请向我确认缺失项。 同一设备安装一次共享配置，再分别接入我选择的工具。更新或回滚会同步已登记的入口，预览时请核对这些入口。

1. 使用实际执行脚本的 pwsh 检查 PowerShell 版本至少为 7.4。确认项目和归档路径可访问，运行 scripts/doctor.ps1 查看发布包、活动快照和现有工具入口。核对所选工具是否安装，以及现有规则或 override 是否会影响加载。
2. 新装先运行 scripts/install.ps1 -ArchiveRoot <归档根目录> -WhatIf。已有活动安装时，先报告当前版本、归档路径和已登记工具。如果需要更新，先读 UPDATE.md，再使用 scripts/update.ps1 -WhatIf 预览，默认沿用当前归档设置。遇到损坏的快照、需改用其他归档根或授权范围不明确，说明影响，待确认后继续相关步骤。
3. 按本次授权执行。如果只授权检查和预览，回报结果并等待安装授权。允许安装时，按预览执行相应命令，再对所选工具逐一运行 scripts/configure-adapter.ps1 -Tool <工具> -WhatIf，核对将写入的位置后执行。显式使用 -StateRoot 或 -ToolRoot 时，各步骤沿用核对过的路径。保留用户规则和历史归档；涉及迁移归档、调整权限、处理现有 override 或覆盖已有内容时，先向我说明并确认。
4. 再次运行 scripts/doctor.ps1，回报版本、活动快照、实际归档路径、已接入的入口路径和备份情况。按工具的正常方式开启新会话，核对核心规则加载和一项专项按需读取。需要我在界面中验证时，给出具体步骤和预期结果。说明实际完成的检查、失败或未验证的项目，以及需要我处理的事项。
```
