#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $ArchiveRoot,
    [string] $StateRoot
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
Invoke-StandardsDeployment -Operation Install @PSBoundParameters
