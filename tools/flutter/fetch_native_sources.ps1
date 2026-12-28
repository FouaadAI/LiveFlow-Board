# fetch_native_sources.ps1 — downloads the pinned native engine sources
# (llama.cpp, whisper.cpp, piper1-gpl, espeak-ng) and the pinned prebuilt
# onnxruntime-android library into app/android/third_party/, where the
# CMakeLists of the :native_llama, :native_whisper and :native_piper
# modules expect them.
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
# Pins added 2026-12-28 for :native_piper (Change-Set 4b), verified
# against the symbols lf_piper.cpp uses (piper_create /
# piper_default_synthesize_options / piper_synthesize_start /
# piper_synthesize_next / piper_free in libpiper/include/piper.h):
#
#   piper1-gpl    tag v1.9.2
#                 commit d38c23a6bfcd8f35341a01f44136883a622402bd
#                 https://api.github.com/repos/OHF-Voice/piper1-gpl/tags
#   espeak-ng     commit 212928b394a96e8fd2096616bfd54e17845c48f6
#                 (the pin libpiper v1.9.2's own build uses for espeak-ng;
#                 the compiled espeak-ng-data bundled as :native_piper
#                 assets was generated from this same commit, see
#                 tools/flutter/build_espeak_data.sh)
#   onnxruntime   1.22.0 (libpiper's pinned onnxruntime version)
#                 official Maven AAR com.microsoft.onnxruntime:
#                 onnxruntime-android:1.22.0, SHA-256
#                 04a4617a9c797cf49225595e45b5546081cb34c86ac817581141577d3b7dbfe2
#                 Only headers/ and jni/arm64-v8a/libonnxruntime.so are
#                 staged; the AAR ships no Prefab metadata.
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
$piperTag   = 'v1.9.2'
$piperSha   = 'd38c23a6bfcd8f35341a01f44136883a622402bd'
$espeakSha  = '212928b394a96e8fd2096616bfd54e17845c48f6'
$ortVersion = '1.22.0'
$ortAarSha256 = '04a4617a9c797cf49225595e45b5546081cb34c86ac817581141577d3b7dbfe2'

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

function Fetch-OnnxRuntimeAndroid {
    param(
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$Sha256,
        [Parameter(Mandatory = $true)][string]$TargetDir
    )

    $aarPath = Join-Path $tmpRoot 'onnxruntime-android.aar'
    $zipPath = Join-Path $tmpRoot 'onnxruntime-android.zip'
    $extract = Join-Path $tmpRoot 'onnxruntime-android'
    $url = "https://repo1.maven.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/$Version/onnxruntime-android-$Version.aar"
    Write-Host "Downloading onnxruntime-android $Version from $url"
    Invoke-WebRequest -Uri $url -OutFile $aarPath

    $actual = (Get-FileHash -Path $aarPath -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $Sha256.ToLower()) {
        throw "onnxruntime-android AAR SHA-256 mismatch: expected $Sha256, got $actual - aborting."
    }

    # Expand-Archive needs a .zip extension; an AAR is a zip archive.
    Copy-Item -Path $aarPath -Destination $zipPath -Force
    Expand-Archive -Path $zipPath -DestinationPath $extract -Force

    $so = Join-Path $extract 'jni\arm64-v8a\libonnxruntime.so'
    $header = Join-Path $extract 'headers\onnxruntime_c_api.h'
    if (-not (Test-Path $so) -or -not (Test-Path $header)) {
        throw 'onnxruntime-android AAR is missing headers/ or jni/arm64-v8a/libonnxruntime.so - wrong archive layout, aborting.'
    }

    if (Test-Path $TargetDir) {
        Remove-Item -Path $TargetDir -Recurse -Force
    }
    $includeDir = Join-Path $TargetDir 'include'
    $jniDir = Join-Path $TargetDir 'jni\arm64-v8a'
    New-Item -ItemType Directory -Path $includeDir -Force | Out-Null
    New-Item -ItemType Directory -Path $jniDir -Force | Out-Null
    Copy-Item -Path (Join-Path $extract 'headers\*') -Destination $includeDir -Recurse -Force
    Copy-Item -Path $so -Destination $jniDir -Force
    Write-Host "onnxruntime-android $Version installed to $TargetDir"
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

    Fetch-Source -Name 'piper1-gpl' `
        -Url "https://github.com/OHF-Voice/piper1-gpl/archive/refs/tags/$piperTag.zip" `
        -MarkerFile 'libpiper\include\piper.h' `
        -TargetDir (Join-Path $thirdParty 'piper1-gpl')

    Fetch-Source -Name 'espeak-ng' `
        -Url "https://github.com/espeak-ng/espeak-ng/archive/$espeakSha.zip" `
        -MarkerFile 'src\include\espeak-ng\speak_lib.h' `
        -TargetDir (Join-Path $thirdParty 'espeak-ng')

    Fetch-OnnxRuntimeAndroid -Version $ortVersion `
        -Sha256 $ortAarSha256 `
        -TargetDir (Join-Path $thirdParty 'onnxruntime-android')

    Write-Host ''
    Write-Host "Pinned sources ready (llama.cpp $llamaTag @ $llamaSha, whisper.cpp $whisperTag @ $whisperSha, piper1-gpl $piperTag @ $piperSha, espeak-ng @ $espeakSha, onnxruntime-android $ortVersion)."
    Write-Host 'Next step: flutter build apk --release (see docs/flutter_native_ai.md).'
}
finally {
    if (Test-Path $tmpRoot) {
        Remove-Item -Path $tmpRoot -Recurse -Force
    }
}
