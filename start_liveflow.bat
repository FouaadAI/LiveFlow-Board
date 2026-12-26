@echo off
setlocal
rem LiveFlow v6 - Frisch-gekauft / First-Boot (echtes Geraet auf dem Laptop)
rem Reiner 800x1280 Kiosk im Edge/Chrome --app-Fenster (ohne Browser-Leisten).
rem DB-Kopien unter .firstboot_runtime (storage/ bleibt unberuehrt).
rem Jeder Start (ohne Option) = Neues Geraet: Einrichtung startet von vorn.
rem Fortsetzen einer begonnenen Einrichtung: start_liveflow.bat --keep-runtime

set "PYTHONUTF8=1"
set "PYTHONIOENCODING=utf-8"

set "REPO=%~dp0"
set "PYTHON_EXE="
if exist "%REPO%\.venv-printable\Scripts\python.exe" (
    set "PYTHON_EXE=%REPO%\.venv-printable\Scripts\python.exe"
) else (
    where python >nul 2>nul && set "PYTHON_EXE=python"
)

if "%PYTHON_EXE%"=="" (
    echo [LiveFlow] Kein Python gefunden. Bitte installieren.
    pause
    exit /b 1
)

echo [LiveFlow] Erstinbetriebnahme: echtes Kiosk-Geraet startet ...
"%PYTHON_EXE%" "%REPO%tools\first_boot_device.py" --port 8725 %*

endlocal
