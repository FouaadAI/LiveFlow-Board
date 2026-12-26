<#
.SYNOPSIS
Runs the full LiveFlow verification suite: Flutter analyze + tests and the
Python core regression tests.

.DESCRIPTION
From the repository root:
  1. `flutter pub get`, `flutter analyze`, `flutter test` in `app/`
  2. `python -m pytest -q` for the Python core (1,482 tests expected)

The Python suite always uses an explicit `--basetemp` below the user temp
directory, because pytest's default temp folder can be locked on Windows.

.PARAMETER Flutter
Path to the flutter executable (default: `flutter`).

.PARAMETER Python
Python interpreter used for pytest and the asset generator (default: `python`).

.PARAMETER Basetemp
Explicit pytest basetemp (default: `<TEMP>/opencode/pytest-tmp`).

.PARAMETER SkipFlutter
Only run the Python suite.

.PARAMETER SkipPython
Only run the Flutter checks.

.EXAMPLE
./tools/flutter/test_all.ps1
./tools/flutter/test_all.ps1 -SkipPython
#>
[CmdletBinding()]
param(
    [string]$Flutter = 'flutter',
    [string]$Python = 'python',
    [string]$Basetemp = '',
    [switch]$SkipFlutter,
    [switch]$SkipPython
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$appDir = Join-Path $repoRoot 'app'
$failed = @()

if (-not $SkipFlutter) {
    Push-Location $appDir
    try {
        Write-Host '==> flutter pub get'
        & $Flutter pub get
        if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }

        Write-Host '==> flutter analyze'
        & $Flutter analyze
        if ($LASTEXITCODE -ne 0) { $failed += 'flutter analyze' }

        Write-Host '==> flutter test'
        & $Flutter test
        if ($LASTEXITCODE -ne 0) { $failed += 'flutter test' }
    } finally {
        Pop-Location
    }
}

if (-not $SkipPython) {
    if (-not $Basetemp) {
        $Basetemp = Join-Path ([System.IO.Path]::GetTempPath()) 'opencode\pytest-tmp'
    }
    $previousUtf8 = $env:PYTHONUTF8
    $env:PYTHONUTF8 = '1'
    Push-Location $repoRoot
    try {
        Write-Host "==> python -m pytest (basetemp: $Basetemp)"
        & $Python -m pytest -q -p no:cacheprovider -o addopts="" --basetemp="$Basetemp"
        if ($LASTEXITCODE -ne 0) { $failed += 'python pytest' }
    } finally {
        Pop-Location
        $env:PYTHONUTF8 = $previousUtf8
    }
}

Write-Host ''
if ($failed.Count -gt 0) {
    Write-Host "FAILED: $($failed -join ', ')"
    exit 1
}
Write-Host '==> All requested checks passed.'
