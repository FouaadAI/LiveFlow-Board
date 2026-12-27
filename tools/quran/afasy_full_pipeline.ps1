# =============================================================================
# Al-Afasy Audio-Pack - komplette Pipeline in EINEM Lauf (Windows / PowerShell)
#
# Fuehrt nacheinander aus:
#   0. Vorbedingungen pruefen (Python 3, GitHub CLI 'gh' + Anmeldung)
#   1. Repo-Stand pruefen (git fetch; bei Rueckstand Stopp mit Hinweis -
#      KEIN Auto-Pull; bitte vorher selbst 'git pull' ausfuehren)
#   2. Download aller 6.236 Al-Afasy-MP3s (tools/quran/download_afasy_full.py,
#      Resume: vorhandene Dateien werden uebersprungen)
#   3. Fixture-DB erzeugen (echtes DDL aus tools/build_sacred_dbs.py)
#   4. Pack bauen (tools/quran/build_afasy_pack.py, unveraendert)
#   5. ENDPRUEFUNG (Pflicht vor Upload): alle 6.236 SHA-256 + Groessen des
#      lokal gebauten Manifests gegen das Manifest im Release 'audio-v1'
#      vergleichen; zusaetzlich Groesse + SHA-256 jeder Tar-Datei gegen
#      afasy_pack_entry.json pruefen. Nur bei 100 % Uebereinstimmung geht es
#      weiter - sonst Abbruch OHNE Upload.
#   6. Upload der Tar-Datei(en) ins bestehende Release 'audio-v1' und
#      Kontrolle per 'gh release view'.
#
# Resume: Liegt unter afasy_work\pack-out bereits ein gebautes Pack, das die
# Endpruefung (Schritt 5) besteht, werden Download und Bau uebersprungen.
#
# Arbeitsverzeichnis: <RepoRoot>\afasy_work\ (per .gitignore ausgeschlossen,
# bleibt lokal). Erwartete Dauer beim ersten Lauf: ca. 1-2 Stunden
# (Download von 6.236 Dateien, ca. 860 MB; danach Bau von ca. 865 MB Tar).
#
# Aufruf (aus dem Repo-Root, nach 'git pull'):
#   powershell -ExecutionPolicy Bypass -File tools\quran\afasy_full_pipeline.ps1
# =============================================================================

$ErrorActionPreference = 'Stop'

$RepoSlug   = 'FouaadAI/LiveFlow-Board'
$ReleaseTag = 'audio-v1'
$ReleaseUrl = "https://github.com/$RepoSlug/releases/tag/$ReleaseTag"

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host "=== $Text ===" -ForegroundColor Cyan
}
function Write-Ok([string]$Text) {
    Write-Host "[OK] $Text" -ForegroundColor Green
}
function Write-Note([string]$Text) {
    Write-Host "[HINWEIS] $Text" -ForegroundColor Yellow
}
function Stop-WithError([string]$Text) {
    Write-Host ''
    Write-Host "[FEHLER] $Text" -ForegroundColor Red
    exit 1
}

# Native Programme (python/gh/git) ueber diese Huelle aufrufen:
# Ausgabe geht direkt auf die Konsole, zurueck kommt nur der Exit-Code.
function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments | Out-Host
    return $LASTEXITCODE
}

# -----------------------------------------------------------------------------
# Repo-Root + Verzeichnisse
# -----------------------------------------------------------------------------
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $RepoRoot
Write-Host "Al-Afasy Pipeline - Repo: $RepoRoot"

$WorkDir    = Join-Path $RepoRoot 'afasy_work'
$Mp3Root    = Join-Path $WorkDir 'mp3'
$PackOut    = Join-Path $WorkDir 'pack-out'
$CheckDir   = Join-Path $WorkDir 'check'
$FixtureDb  = Join-Path $WorkDir 'fixture_sacred_islam.db'
$Downloader = Join-Path $RepoRoot 'tools\quran\download_afasy_full.py'
$PackScript = Join-Path $RepoRoot 'tools\quran\build_afasy_pack.py'
foreach ($d in @($WorkDir, $Mp3Root, $PackOut, $CheckDir)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}

# -----------------------------------------------------------------------------
# Schritt 0a: Repo-Stand pruefen (Hinweis + Stopp bei Rueckstand, kein Auto-Pull)
# -----------------------------------------------------------------------------
Write-Step 'Schritt 0a: Repo-Stand pruefen'
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if ($gitCmd) {
    $fetchCode = Invoke-Native 'git' @('fetch', 'origin', 'main')
    if ($fetchCode -eq 0) {
        $behindText = & git rev-list --count 'HEAD..origin/main'
        $behindCount = "$behindText".Trim()
        if ($LASTEXITCODE -ne 0 -or $behindCount -notmatch '^\d+$') {
            Write-Note 'Der Stand konnte nicht verglichen werden - die Stand-Pruefung wurde uebersprungen.'
        } elseif ([int]$behindCount -gt 0) {
            Stop-WithError ("Dein lokaler Stand ist $behindCount Commit(s) hinter GitHub. " +
                "Bitte zuerst 'git pull' im Repo-Root ausfuehren und dieses Skript danach erneut starten. " +
                '(Dieses Skript macht bewusst keinen Auto-Pull.)')
        } else {
            Write-Ok 'Lokaler Stand ist aktuell (kein neuerer Stand auf GitHub).'
        }
    } else {
        Write-Note 'git fetch war nicht moeglich - die Stand-Pruefung wurde uebersprungen.'
    }
} else {
    Write-Note 'git wurde nicht gefunden - die Stand-Pruefung wurde uebersprungen.'
    Write-Note 'Fuer den Abgleich mit GitHub ggf. Git installieren: winget install -e --id Git.Git'
}

# -----------------------------------------------------------------------------
# Schritt 0b: Vorbedingungen (Python 3, gh + Anmeldung, freier Speicher)
# -----------------------------------------------------------------------------
Write-Step 'Schritt 0b: Vorbedingungen pruefen'

$PythonExe = $null
$PythonPrefix = @()
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
if (Get-Command python -ErrorAction SilentlyContinue) {
    $pyVer = & python --version
    if ($LASTEXITCODE -eq 0 -and "$pyVer" -match '^Python 3\.') { $PythonExe = 'python' }
}
if (-not $PythonExe -and (Get-Command py -ErrorAction SilentlyContinue)) {
    $pyVer = & py -3 --version
    if ($LASTEXITCODE -eq 0 -and "$pyVer" -match '^Python 3\.') {
        $PythonExe = 'py'
        $PythonPrefix = @('-3')
    }
}
$ErrorActionPreference = $prevEap
if (-not $PythonExe) {
    Write-Host '[FEHLER] Python 3 wurde nicht gefunden.' -ForegroundColor Red
    Write-Host 'Bitte Python installieren:'
    Write-Host '  winget install -e --id Python.Python.3.12'
    Write-Host 'Danach diese Konsole neu oeffnen und das Skript erneut starten.'
    exit 1
}
Write-Ok "Python gefunden ($PythonExe)."

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Write-Host '[FEHLER] Die GitHub CLI (gh) wurde nicht gefunden.' -ForegroundColor Red
    Write-Host 'Bitte installieren:'
    Write-Host '  winget install -e --id GitHub.cli'
    Write-Host "Danach Konsole neu oeffnen, einmal 'gh auth login' ausfuehren und das Skript erneut starten."
    exit 1
}
$ghAuthCode = Invoke-Native 'gh' @('auth', 'status')
if ($ghAuthCode -ne 0) {
    Write-Host '[FEHLER] gh ist nicht angemeldet.' -ForegroundColor Red
    Write-Host "Bitte einmal 'gh auth login' ausfuehren (im Browser anmelden) und das Skript danach erneut starten."
    exit 1
}
Write-Ok 'GitHub CLI gefunden und angemeldet.'

try {
    $driveLetter = $RepoRoot.Substring(0, 1)
    $freeBytes = (Get-PSDrive -Name $driveLetter).Free
    if ($freeBytes -lt 4GB) {
        Write-Note ("Wenig freier Speicher auf Laufwerk ${driveLetter}: noch " +
            ('{0:N1} GB' -f ($freeBytes / 1GB)) +
            ' frei. Die Pipeline braucht ca. 2 GB (MP3s + Tar) plus Reserve.')
    }
} catch {
    Write-Note 'Freier Speicher konnte nicht geprueft werden - weiter.'
}

function Invoke-Python {
    param([string[]]$PyArguments)
    $allArgs = @() + $PythonPrefix + $PyArguments
    & $PythonExe @allArgs | Out-Host
    return $LASTEXITCODE
}

# -----------------------------------------------------------------------------
# Endpruefung (wird fuer Resume-Check UND als Pflicht-Schritt vor Upload genutzt)
# -----------------------------------------------------------------------------
$LocalManifest = Join-Path $PackOut 'afasy_manifest.json'
$LocalEntry    = Join-Path $PackOut 'afasy_pack_entry.json'

function Test-PackVerified {
    # Laedt das Manifest aus dem Release und vergleicht ALLE Hashes/Groessen
    # mit dem lokalen Manifest; prueft danach Groesse + SHA-256 jeder
    # Tar-Datei gegen afasy_pack_entry.json. $true nur bei voller Deckung.
    $checkManifest = Join-Path $CheckDir 'afasy_manifest.json'
    if (Test-Path $checkManifest) { Remove-Item $checkManifest -Force }
    $dlCode = Invoke-Native 'gh' @('release', 'download', $ReleaseTag, '-R', $RepoSlug,
                                   '--pattern', 'afasy_manifest.json',
                                   '--dir', $CheckDir, '--clobber')
    if ($dlCode -ne 0) {
        Write-Note 'Das Release-Manifest konnte nicht heruntergeladen werden.'
        return $false
    }
    $cmpCode = Invoke-Python @($Downloader, '--compare-manifests',
                               $LocalManifest, $checkManifest)
    if ($cmpCode -ne 0) {
        Write-Note 'Manifest-Vergleich fehlgeschlagen (siehe Meldungen oben).'
        return $false
    }
    try {
        $entry = Get-Content $LocalEntry -Raw | ConvertFrom-Json
    } catch {
        Write-Note "afasy_pack_entry.json ist nicht lesbar: $_"
        return $false
    }
    foreach ($archive in $entry.archives) {
        foreach ($part in $archive.parts) {
            $tarPath = Join-Path $PackOut $part.name
            if (-not (Test-Path $tarPath)) {
                Write-Note "Tar-Datei fehlt: $($part.name)"
                return $false
            }
            $fi = Get-Item $tarPath
            if ($fi.Length -ne [int64]$part.size_bytes) {
                Write-Note "Groesse weicht ab: $($part.name)"
                return $false
            }
            $hash = (Get-FileHash -Path $tarPath -Algorithm SHA256).Hash.ToLower()
            if ($hash -ne "$($part.sha256)".ToLower()) {
                Write-Note "SHA-256 weicht ab: $($part.name)"
                return $false
            }
        }
    }
    return $true
}

# -----------------------------------------------------------------------------
# Resume: bereits gebautes + geprueftes Pack nicht neu bauen
# -----------------------------------------------------------------------------
$PackVerified = $false
$existingTars = @()
if (Test-Path $PackOut) {
    $existingTars = @(Get-ChildItem -Path $PackOut -Filter 'afasy-audio-*.tar' -File)
}
if ((Test-Path $LocalManifest) -and (Test-Path $LocalEntry) -and $existingTars.Count -ge 1) {
    Write-Step 'Vorhandenes Pack gefunden - pruefe, ob es schon vollstaendig geprueft ist'
    if (Test-PackVerified) {
        $PackVerified = $true
        Write-Ok 'Das vorhandene Pack ist bereits gebaut und vollstaendig geprueft - Download und Bau werden uebersprungen.'
    } else {
        Write-Note 'Das vorhandene Pack ist nicht (mehr) vollstaendig geprueft - die Pipeline laeuft komplett.'
    }
}

if (-not $PackVerified) {
    # -------------------------------------------------------------------------
    # Schritt 1: Download aller 6.236 MP3s (mit Resume)
    # -------------------------------------------------------------------------
    Write-Step 'Schritt 1: Download aller 6.236 Al-Afasy-MP3s (kann 1-2 Stunden dauern)'
    $dlRunCode = Invoke-Python @($Downloader, '--root', $Mp3Root, '--work-dir', $WorkDir)
    if ($dlRunCode -ne 0) {
        Stop-WithError 'Der Download ist fehlgeschlagen oder unvollstaendig (siehe Meldungen oben). Einfach erneut starten - vorhandene Dateien werden uebersprungen (Resume).'
    }
    Write-Ok 'Download vollstaendig und geprueft.'

    # -------------------------------------------------------------------------
    # Schritt 2: Fixture-DB erzeugen (echtes DDL, 6.236 Segment-Zeilen)
    # -------------------------------------------------------------------------
    Write-Step 'Schritt 2: Fixture-DB fuer die Pack-Validierung erzeugen'
    $fxCode = Invoke-Python @($Downloader, '--make-fixture-db', $FixtureDb)
    if ($fxCode -ne 0) {
        Stop-WithError 'Die Fixture-DB konnte nicht erzeugt werden (siehe Meldungen oben).'
    }
    Write-Ok 'Fixture-DB erzeugt.'

    # -------------------------------------------------------------------------
    # Schritt 3: Pack bauen (build_afasy_pack.py, unveraendert)
    # -------------------------------------------------------------------------
    Write-Step 'Schritt 3: Pack bauen (Tar + Manifest)'
    $buildCode = Invoke-Python @($PackScript, '--source', $Mp3Root,
                                 '--db', $FixtureDb, '--out', $PackOut)
    if ($buildCode -ne 0) {
        Stop-WithError 'Der Pack-Bau ist fehlgeschlagen (siehe Meldungen oben).'
    }
    Write-Ok 'Pack gebaut.'

    # -------------------------------------------------------------------------
    # Schritt 4: ENDPRUEFUNG (Pflicht vor Upload)
    # -------------------------------------------------------------------------
    Write-Step 'Schritt 4: Endpruefung gegen das Release-Manifest (alle 6.236 Hashes)'
    if (-not (Test-PackVerified)) {
        Stop-WithError 'Die Endpruefung ist fehlgeschlagen. Es wurde NICHTS hochgeladen. Bitte die Meldungen oben pruefen und das Skript erneut starten.'
    }
    Write-Ok 'Endpruefung bestanden: alle 6.236 SHA-256 + Groessen stimmen mit dem Release-Manifest ueberein, Tar-Datei(en) verifiziert.'
}

# -----------------------------------------------------------------------------
# Schritt 5: Upload ins Release audio-v1 + Kontrolle
# -----------------------------------------------------------------------------
Write-Step "Schritt 5: Upload ins Release '$ReleaseTag'"

$entry = Get-Content $LocalEntry -Raw | ConvertFrom-Json
$partNames = @()
foreach ($archive in $entry.archives) {
    foreach ($part in $archive.parts) { $partNames += $part.name }
}
if ($partNames.Count -eq 0) {
    Stop-WithError "Keine Tar-Dateien in $LocalEntry gefunden - Upload abgebrochen."
}
foreach ($name in $partNames) {
    $tarPath = Join-Path $PackOut $name
    Write-Host "Lade hoch: $name ..."
    $upCode = Invoke-Native 'gh' @('release', 'upload', $ReleaseTag, $tarPath,
                                   '-R', $RepoSlug, '--clobber')
    if ($upCode -ne 0) {
        Stop-WithError "Der Upload von $name ist fehlgeschlagen (siehe Meldungen oben). Erneut starten ist sicher - der Upload wird dann wiederholt."
    }
    Write-Ok "$name hochgeladen."
}

# Kontrolle: Release ansehen und Asset-Liste pruefen
$viewJson = & gh release view $ReleaseTag -R $RepoSlug --json 'assets,url'
if ($LASTEXITCODE -ne 0) {
    Stop-WithError 'Die Abschluss-Kontrolle (gh release view) ist fehlgeschlagen.'
}
$view = "$viewJson" | ConvertFrom-Json
$assetNames = @($view.assets | ForEach-Object { $_.name })
$missingAssets = @()
foreach ($name in $partNames) {
    if ($assetNames -notcontains $name) { $missingAssets += $name }
}
if ($assetNames -notcontains 'afasy_manifest.json') { $missingAssets += 'afasy_manifest.json' }
if ($missingAssets.Count -gt 0) {
    Stop-WithError ("Nach dem Upload fehlen im Release diese Assets: " +
        ($missingAssets -join ', '))
}

Write-Host ''
Write-Host '============================================================' -ForegroundColor Green
Write-Ok 'FERTIG: Das Al-Afasy-Pack ist vollstaendig im Release verfuegbar.'
Write-Host "Release: $ReleaseUrl"
Write-Host 'Hinweis: Der Pack-Eintrag in app/assets/data/liveflow_manifest.json'
Write-Host 'wird als separater Schritt eingespielt (nicht Teil dieses Skripts).'
