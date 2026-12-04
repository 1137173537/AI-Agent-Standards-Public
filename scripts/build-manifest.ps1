#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)] [ValidatePattern('^\d+\.\d+\.\d+$')] [string] $Version)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/deployment.ps1"
$files = [ordered]@{}
foreach ($relativePath in $script:ReleaseFiles) {
    $path = Join-Path $script:SourceRoot $relativePath
    Assert-PlainPath $path
    $files[$relativePath] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

$manifest = Join-Path $script:SourceRoot 'manifest.json'
$pending = Join-Path $script:SourceRoot ('.manifest-' + [guid]::NewGuid().ToString('N') + '.tmp')
try {
    Write-JsonObject $pending ([ordered]@{ schemaVersion = 1; version = $Version; files = $files })
    $release = Get-Release -Root $script:SourceRoot -ManifestPath $pending
    Publish-File -Pending $pending -Destination $manifest
    $release
} finally {
    if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending }
}
