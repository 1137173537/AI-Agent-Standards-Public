#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Update')]
param(
    [Parameter(ParameterSetName = 'Update')] [string] $ArchiveRoot,
    [Parameter(Mandatory, ParameterSetName = 'Rollback')] [string] $Rollback,
    [Parameter(ParameterSetName = 'Rollback')] [switch] $Recover,
    [string] $StateRoot
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
Invoke-StandardsDeployment -Operation Update @PSBoundParameters
