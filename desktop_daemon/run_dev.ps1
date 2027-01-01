# LiveFlow desktop daemon - dev-mode starter (decision D1: dev mode now).
# Generates a fresh session token for THIS shell session only, sets the
# daemon environment and starts the daemon in the foreground.
# Stop with Ctrl+C or POST /v1/shutdown (the app's normal path).
$ErrorActionPreference = 'Stop'

$daemonRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$runtimeDir = Join-Path $env:LOCALAPPDATA 'LiveFlow\daemon'
New-Item -ItemType Directory -Force -Path $runtimeDir | Out-Null

# 32 random bytes -> 64 hex chars, same shape the app generates.
$bytes = New-Object byte[] 32
[System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$env:LIVEFLOW_DAEMON_TOKEN = -join ($bytes | ForEach-Object { $_.ToString('x2') })
$env:LIVEFLOW_DAEMON_RUNTIME_DIR = $runtimeDir
$env:PYTHONPATH = Join-Path $daemonRoot 'src'

Write-Host "Starting LiveFlow daemon (dev mode) - runtime dir: $runtimeDir"
python -m liveflow_daemon
