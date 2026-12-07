# Windows 版本更新

本说明适用于已经安装 AI-Agent-Standards 的 Windows 设备。每台设备执行一次更新，已登记的工具入口会随活动快照同步。首次部署见 [安装说明](INSTALL.md#首次安装)。

## 1. 准备新版本并记录当前状态

在项目目录打开 PowerShell 7.4 或更新版本。Git 用户先核对当前分支和本地改动，从原仓库取得目标版本。工作区干净且分支可以快进时，可运行 `git pull --ff-only`。使用下载包时，把完整的新版本解压到新目录，再从该目录执行后续命令。

在新版本的项目根目录运行健康检查。

```powershell
$before = ./scripts/doctor.ps1
$before | Select-Object SourceStatus, SourceVersion, InstalledVersion, ActiveSnapshot, ArchiveRoot, PointerStatus, ActiveStatus, PendingAdapterTransition
$before.AdapterChecks | Format-Table Tool, Status, Path
```

确认 `SourceStatus` 为 `Valid`，`SourceVersion` 是计划启用的版本，当前指针和活动快照状态均为 `Valid`。记下当前 `InstalledVersion`、`ActiveSnapshot`、归档根和工具入口。若还没有活动安装，按首次安装流程处理。若指针、快照或工具入口有异常，先保留诊断结果，按 [故障恢复](INSTALL.md#活动指针或快照损坏时) 核对现状。

本说明的命令使用默认设备状态目录。原安装指定了 `-StateRoot` 时，在健康检查、更新和回滚命令中都使用同一个原状态目录。

## 2. 预览并更新

```powershell
./scripts/update.ps1 -WhatIf
```

在预览中核对目标版本、归档根和将同步的已登记工具入口。更新默认沿用当前归档目录。确需改用另一个已创建的归档目录时，取得授权后在预览和正式更新中使用相同的 `-ArchiveRoot` 参数。

预览符合计划且已取得授权后，执行更新。

```powershell
./scripts/update.ps1
```

## 3. 验证更新

```powershell
$after = ./scripts/doctor.ps1
$after | Select-Object SourceVersion, InstalledVersion, ActiveSnapshot, PointerStatus, ActiveStatus, ArchiveRoot, ArchiveReadStatus
$after.AdapterChecks | Format-Table Tool, Status, Path
```

确认 `InstalledVersion` 为计划启用的版本，`PointerStatus` 和 `ActiveStatus` 均为 `Valid`，归档根符合计划且可读取，已登记的入口均为 `Current`。随后用正常方式开启所选工具的新会话，核对新版本的核心规则或一项新增专项能否读取。健康检查用于确认文件和配置状态，新会话用于确认工具实际加载了规则。

## 4. 更新失败或需要回滚

保留失败输出，并重新运行 `doctor.ps1`，确认当前活动快照和工具入口状态。若需回到原版本，从 `AvailableSnapshots` 中找到更新前记录的健康快照 ID，先预览并核对该快照的归档路径和入口影响。更新前的归档目录需要可访问。

```powershell
$snapshotId = '<更新前记录的快照 ID>'
./scripts/update.ps1 -Rollback $snapshotId -WhatIf
```

预览无误且已取得回滚授权后，去掉 `-WhatIf` 执行同一命令。再按上节方法核对原版本和工具入口，开启新会话确认加载结果。若活动指针损坏或状态无法确认，按 [故障恢复](INSTALL.md#活动指针或快照损坏时) 处理。

## 复制给 Agent 的更新提示词

```text
请更新本机的 AI-Agent-Standards。新版本项目根目录为 <项目路径>，目标版本为 <版本>。设备状态目录使用 <默认位置或填写原状态目录>。本次授权为 <只检查和预览，或预览符合范围后可更新>。

先读 UPDATE.md，记录当前版本、快照 ID、归档根和已登记工具。预览更新并核对版本、归档路径与将同步的入口。按照授权执行，沿用本机归档设置。完成后报告实际启用的版本、入口状态和新会话加载验证。遇到异常时保留诊断输出，说明当前活动版本以及可用的回滚快照。
```
