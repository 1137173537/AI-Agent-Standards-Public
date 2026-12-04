#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('Codex', 'Cline', 'DSH')] [string] $Tool,
    [string] $StateRoot,
    [string] $ToolRoot
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
. "$PSScriptRoot/adapter.ps1"
$paths = Get-DeploymentPaths -StateRoot $StateRoot
$target = Get-AdapterTarget -Tool $Tool -ToolRoot $ToolRoot
Get-AdapterPreview -Tool $Tool -Target $target -Paths $paths
