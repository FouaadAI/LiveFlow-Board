# fetch_native_sources.ps1 — downloads the pinned native engine sources
# (llama.cpp and whisper.cpp) into app/android/third_party/, where the
# CMakeLists of the :native_llama and :native_whisper modules expect them.
#
# Pins (verified 2026-12-27 via the GitHub API tags endpoints and by
# checking every symbol used by lf_llama.cpp / lf_whisper.cpp against the
# pinned headers include/llama.h and include/whisper.h):
#
#   llama.cpp   tag v1.2.0
#               commit 7b923e60af99239b876f33c192b736623ab573cf
#               https://api.github.com/repos/ggml-org/llama.cpp/tags
#   whisper.cpp tag v1.9.6
#               commit 96ec4d9823e9d0211944172da35f9f29134af990
#               https://api.github.com/repos/ggml-org/whisper.cpp/tags
#
# Note on the llama.cpp pin: at v1.2.0 the llama_batch_ext_* API and
# llama_process() used by lf_llama.cpp are the current upstream API;
# llama_batch_init / llama_decode are marked DEPRECATED in llama.h in
# favour of them. Do not "fix" lf_llama.cpp back to the old API.
# See docs/flutter_native_ai.md.
#
# Usage (from the repository root):
#   powershell -ExecutionPolicy Bypass -File tools\flutter\fetch_native_sources.ps1
#
# The script is idempotent: existing target directories are replaced.
# It needs no git installation; sources are fetched as release archives.

$ErrorActionPreference = 'Stop'

$llamaTag   = 'v1.2.0'
$llamaSha   = '7b923e60af99239b876f33c192b736623ab573cf'
$whisperTag = 'v1.9.6'
$whisperSha = '96ec4d9823e9d0211944172da35f9f29134af990'

$repoRoot   = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$thirdParty = Join-Path $repoRoot 'app\android\third_party'
$tmpRoot    = Join-Path ([System.IO.Path]::GetTempPath()) ('liveflow-native-' + [System.Guid]::NewGuid().ToString('N'))

function Fetch-Source {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$MarkerFile,
        [Parameter(Mandatory = $true)][string]$TargetDir
    )

    $zipPath = Join-Path $tmpRoot "$Name.zip"
    $extract = Join-Path $tmpRoot $Name
    Write-Host "Downloading $Name from $Url"
    Invoke-WebRequest -Uri $Url -OutFile $zipPath
    Expand-Archive -Path $zipPath -DestinationPath $extract -Force

    $inner = Get-ChildItem -Path $extract -Directory | Select-Object -First 1
    if ($null -eq $inner) {
        throw "$Name archive did not contain a source directory."
    }
    $marker = Join-Path $inner.FullName $MarkerFile
    if (-not (Test-Path $marker)) {
        throw "$Name archive is missing the expected marker file $MarkerFile - wrong archive layout, aborting."
    }

    if (Test-Path $TargetDir) {
        Remove-Item -Path $TargetDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
    Copy-Item -Path (Join-Path $inner.FullName '*') -Destination $TargetDir -Recurse -Force
    Write-Host "$Name installed to $TargetDir"
}

try {
    New-Item -ItemType Directory -Path $thirdParty -Force | Out-Null
    New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

    Fetch-Source -Name 'llama.cpp' `
        -Url "https://github.com/ggml-org/llama.cpp/archive/refs/tags/$llamaTag.zip" `
        -MarkerFile 'include\llama.h' `
        -TargetDir (Join-Path $thirdParty 'llama.cpp')

    Fetch-Source -Name 'whisper.cpp' `
        -Url "https://github.com/ggml-org/whisper.cpp/archive/refs/tags/$whisperTag.zip" `
        -MarkerFile 'include\whisper.h' `
        -TargetDir (Join-Path $thirdParty 'whisper.cpp')

    Write-Host ''
    Write-Host "Pinned sources ready (llama.cpp $llamaTag @ $llamaSha, whisper.cpp $whisperTag @ $whisperSha)."
    Write-Host 'Next step: flutter build apk --release (see docs/flutter_native_ai.md).'
}
finally {
    if (Test-Path $tmpRoot) {
        Remove-Item -Path $tmpRoot -Recurse -Force
    }
}
