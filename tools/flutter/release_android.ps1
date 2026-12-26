<#
.SYNOPSIS
Release pipeline for the LiveFlow Android app.

.DESCRIPTION
Steps:
  1. Optionally regenerate assets/fixtures from the Python core (-GenerateAssets)
     and verify they did not change (deterministic output).
  2. Run the verification suite (`tools/flutter/test_all.ps1`).
  3. Build the release APK(s) and copy them with `SHA256SUMS.txt` into
     `app/build/release-artifacts/` (or -OutDir).

The generated APKs stay below `app/build/` by default and are not committed.
For store distribution configure a real signing config (see
`docs/flutter_release_checklist.md`); the Flutter template currently signs
release builds with the debug keystore.

.PARAMETER Version
Version name for the build (default: read from app/pubspec.yaml).

.PARAMETER BuildNumber
Version code for the build (default: read from app/pubspec.yaml, e.g. 1).

.PARAMETER Flutter
Path to the flutter executable (default: `flutter`).

.PARAMETER Python
Python interpreter for pytest / asset generation (default: `python`).

.PARAMETER OutDir
Output directory for APKs + SHA256SUMS.txt, relative to the repo root unless
absolute (default: `app/build/release-artifacts`).

.PARAMETER SplitPerAbi
Build per-ABI APKs.

.PARAMETER GenerateAssets
Re-run `tools/flutter/generate_assets.py` before testing.

.PARAMETER SkipTests
Skip the verification suite (not recommended).

.PARAMETER SkipPythonTests
Only run Flutter checks in the verification suite.

.EXAMPLE
./tools/flutter/release_android.ps1
./tools/flutter/release_android.ps1 -Version 1.0.0 -BuildNumber 1 -SplitPerAbi -GenerateAssets
#>
[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$BuildNumber = '',
    [string]$Flutter = 'flutter',
    [string]$Python = 'python',
    [string]$OutDir = 'app/build/release-artifacts',
    [switch]$SplitPerAbi,
    [switch]$GenerateAssets,
    [switch]$SkipTests,
    [switch]$SkipPythonTests
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$appDir = Join-Path $repoRoot 'app'

# Resolve version/build number from pubspec.yaml when not provided.
$pubspec = Get-Content -Raw -Path (Join-Path $appDir 'pubspec.yaml')
if (-not $Version -or -not $BuildNumber) {
    if ($pubspec -match '(?m)^version:\s*([0-9][0-9A-Za-z.\-+]*)\s*$') {
        $parts = $Matches[1].Split('+', 2)
        if (-not $Version) { $Version = $parts[0] }
        if (-not $BuildNumber -and $parts.Count -gt 1) { $BuildNumber = $parts[1] }
    }
}
if (-not $BuildNumber) { $BuildNumber = '1' }
Write-Host "==> Release version: $Version+$BuildNumber"

if ($GenerateAssets) {
    Write-Host '==> Regenerating assets/fixtures from the Python core'
    $previousUtf8 = $env:PYTHONUTF8
    $env:PYTHONUTF8 = '1'
    Push-Location $repoRoot
    try {
        & $Python tools/flutter/generate_assets.py
        if ($LASTEXITCODE -ne 0) { throw 'generate_assets.py failed' }
    } finally {
        Pop-Location
        $env:PYTHONUTF8 = $previousUtf8
    }
    $dirty = git -C $repoRoot status --porcelain -- app/assets app/test/fixtures
    if ($dirty) {
        Write-Host 'WARNING: generated assets/fixtures differ from the committed files:'
        Write-Host $dirty
        throw 'Generated assets are not deterministic/up to date. Commit them before releasing.'
    }
}

if (-not $SkipTests) {
    $testArgs = @{ Flutter = $Flutter; Python = $Python }
    if ($SkipPythonTests) { $testArgs['SkipPython'] = $true }
    & (Join-Path $PSScriptRoot 'test_all.ps1') @testArgs
    if ($LASTEXITCODE -ne 0) { throw 'Verification suite failed' }
}

$buildArgs = @{
    Mode        = 'release'
    Flutter     = $Flutter
    BuildName   = $Version
    BuildNumber = $BuildNumber
    OutDir      = $OutDir
}
if ($SplitPerAbi) { $buildArgs['SplitPerAbi'] = $true }
& (Join-Path $PSScriptRoot 'build_android.ps1') @buildArgs
if ($LASTEXITCODE -ne 0) { throw 'Release build failed' }

Write-Host ''
Write-Host '==> Release build finished. Next steps: sign the APK/AAB with the production'
Write-Host '    keystore, verify on real devices and follow docs/flutter_release_checklist.md.'
