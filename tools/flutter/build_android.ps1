<#
.SYNOPSIS
Builds the LiveFlow Flutter Android APK(s) and reports size + SHA-256.

.DESCRIPTION
Runs `flutter pub get` (unless -SkipPubGet) and `flutter build apk` inside
`app/`. Works with any Flutter channel (the pinned toolchain is documented in
`docs/flutter_app_architecture.md`).

.PARAMETER Mode
Build mode: debug, profile or release.

.PARAMETER Flutter
Path to the flutter executable (default: `flutter` from PATH).

.PARAMETER BuildName
Optional version name override (e.g. 1.0.0), passed as --build-name.

.PARAMETER BuildNumber
Optional version code override (e.g. 1), passed as --build-number.

.PARAMETER SplitPerAbi
Build per-ABI APKs (release/profile only; debug ignores this switch).

.PARAMETER OutDir
Optional output directory. When set, the built APK(s) plus a
`SHA256SUMS.txt` are copied there (relative paths resolve from the repo root).

.PARAMETER SkipPubGet
Skips `flutter pub get`.

.EXAMPLE
./tools/flutter/build_android.ps1
./tools/flutter/build_android.ps1 -Mode release -BuildName 1.0.0 -BuildNumber 1 -OutDir app/build/release-artifacts
#>
[CmdletBinding()]
param(
    [ValidateSet('debug', 'profile', 'release')]
    [string]$Mode = 'debug',
    [string]$Flutter = 'flutter',
    [string]$BuildName = '',
    [string]$BuildNumber = '',
    [switch]$SplitPerAbi,
    [string]$OutDir = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$appDir = Join-Path $repoRoot 'app'

Push-Location $appDir
try {
    if (-not $SkipPubGet) {
        Write-Host '==> flutter pub get'
        & $Flutter pub get
        if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }
    }

    $buildArgs = @('build', 'apk', "--$Mode")
    if ($BuildName) { $buildArgs += "--build-name=$BuildName" }
    if ($BuildNumber) { $buildArgs += "--build-number=$BuildNumber" }
    if ($SplitPerAbi -and $Mode -ne 'debug') { $buildArgs += '--split-per-abi' }

    Write-Host "==> flutter $($buildArgs -join ' ')"
    & $Flutter @buildArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter build apk --$Mode failed" }

    $apkDir = Join-Path $appDir 'build\app\outputs\flutter-apk'
    $apks = @(Get-ChildItem -Path $apkDir -Filter "app-$Mode*.apk" | Sort-Object Name)
    if ($apks.Count -eq 0) { throw "No APK found in $apkDir for mode '$Mode'" }

    if ($OutDir) {
        if (-not [System.IO.Path]::IsPathRooted($OutDir)) {
            $OutDir = Join-Path $repoRoot $OutDir
        }
        New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
        foreach ($apk in $apks) {
            Copy-Item -Force -Path $apk.FullName -Destination (Join-Path $OutDir $apk.Name)
        }
        $sums = foreach ($apk in $apks) {
            $hash = (Get-FileHash -Algorithm SHA256 -Path (Join-Path $OutDir $apk.Name)).Hash.ToLowerInvariant()
            "$hash  $($apk.Name)"
        }
        $sumsFile = Join-Path $OutDir 'SHA256SUMS.txt'
        Set-Content -Encoding ascii -Path $sumsFile -Value $sums
        Write-Host "==> Artifacts copied to $OutDir"
        Write-Host "==> Checksums written to $sumsFile"
        foreach ($apk in $apks) {
            $full = Join-Path $OutDir $apk.Name
            $hash = (Get-FileHash -Algorithm SHA256 -Path $full).Hash.ToLowerInvariant()
            Write-Host ("    {0}  {1:N2} MB  sha256={2}" -f $apk.Name, ((Get-Item $full).Length / 1MB), $hash)
        }
    } else {
        foreach ($apk in $apks) {
            $hash = (Get-FileHash -Algorithm SHA256 -Path $apk.FullName).Hash.ToLowerInvariant()
            Write-Host ("==> {0}  {1:N2} MB  sha256={2}" -f $apk.FullName, ($apk.Length / 1MB), $hash)
        }
    }
} finally {
    Pop-Location
}
