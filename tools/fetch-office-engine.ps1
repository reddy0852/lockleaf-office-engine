# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.
<#
.SYNOPSIS
  Downloads a Lockleaf office engine release, verifies its SHA-256 and extracts it.

.DESCRIPTION
  Downloads one release asset (the engine zip of one ABI) and SHA256SUMS of the given tag from the
  GitHub repository reddy0852/lockleaf-office-engine, checks the zip against
  SHA256SUMS (and against -ExpectedSha256 when given, which should be the value
  pinned in the Lockleaf repository), then extracts it into -Destination\<Tag>. Each zip holds one folder
  lockleaf-office-engine-<abi>, so both ABIs of a tag can sit side by side.
  Pick the ABI with -Abi (arm64-v8a or x86_64) or name the asset with -Asset.
  Uses `gh` when it is installed and logged in, otherwise Invoke-WebRequest.

.EXAMPLE
  powershell -File tools/fetch-office-engine.ps1 -Tag engine-v0.2-abc1234 -Abi x86_64 `
      -ExpectedSha256 0123...cdef -Destination third_party/collabora/out
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Tag,
    [string]$Destination = (Join-Path $PSScriptRoot '..\third_party\collabora\out'),
    [string]$ExpectedSha256 = '',
    [string]$Repo = 'reddy0852/lockleaf-office-engine',
    [string]$Asset = 'lockleaf-office-engine-arm64-v8a.zip',
    [ValidateSet('', 'arm64-v8a', 'x86_64')][string]$Abi = '',
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Abi) { $Asset = "lockleaf-office-engine-$Abi.zip" }
$Destination = [System.IO.Path]::GetFullPath($Destination)
$target = Join-Path $Destination $Tag
$extracted = Join-Path $target ([System.IO.Path]::GetFileNameWithoutExtension($Asset))
if ((Test-Path $extracted) -and -not $Force) {
    Write-Host "Already extracted: $extracted (use -Force to replace)"
    exit 0
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("office-engine-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    $usedGh = $false
    if ($gh) {
        & gh release download $Tag -R $Repo -p $Asset -p 'SHA256SUMS' -D $tmp 2>$null
        $usedGh = ($LASTEXITCODE -eq 0)
    }
    if (-not $usedGh) {
        $base = "https://github.com/$Repo/releases/download/$Tag"
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$Asset" -OutFile (Join-Path $tmp $Asset)
        Invoke-WebRequest -UseBasicParsing -Uri "$base/SHA256SUMS" -OutFile (Join-Path $tmp 'SHA256SUMS')
    }

    $zip = Join-Path $tmp $Asset
    $actual = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash.ToLowerInvariant()

    $line = Get-Content (Join-Path $tmp 'SHA256SUMS') | Where-Object { $_ -match ("\s\*?" + [regex]::Escape($Asset) + "$") } | Select-Object -First 1
    if (-not $line) { throw "SHA256SUMS has no entry for $Asset" }
    $listed = ($line -split '\s+')[0].ToLowerInvariant()
    if ($actual -ne $listed) { throw "SHA-256 mismatch: file $actual, SHA256SUMS $listed" }
    if ($ExpectedSha256 -and ($actual -ne $ExpectedSha256.ToLowerInvariant())) {
        throw "SHA-256 mismatch: file $actual, pinned $ExpectedSha256"
    }
    if (-not $ExpectedSha256) {
        Write-Warning "No -ExpectedSha256 given: only checked against the release's own SHA256SUMS. Pin $actual in the repository."
    }

    if (Test-Path $extracted) { Remove-Item -Recurse -Force $extracted }
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Expand-Archive -Path $zip -DestinationPath $target
    if (-not (Test-Path $extracted)) { throw "zip did not contain the expected folder $extracted" }
    Write-Host "OK  $Asset  sha256=$actual"
    Write-Host "Extracted to $extracted"
}
finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
