#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param([string] $StateRoot)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
Invoke-StandardsDeployment -Operation Uninstall @PSBoundParameters
