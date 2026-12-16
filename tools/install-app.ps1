# Build the Midas desktop app and install it for this Windows user (no admin prompt). Run it again after
# pulling changes to update: the installer replaces the old copy and keeps the Start menu shortcut.
#
#   powershell -ExecutionPolicy Bypass -File tools\install-app.ps1            # build, install
#   powershell -ExecutionPolicy Bypass -File tools\install-app.ps1 -Launch    # ...and start it
#   powershell -ExecutionPolicy Bypass -File tools\install-app.ps1 -SkipBuild # install the last build again
#
# Your data stays where it is: the app reads Midas.lua from the game folder and midas.sqlite from this repo.
param(
  [switch]$Launch,
  [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$rust = Join-Path $repo 'rust'
$bundleDir = Join-Path $rust 'target\release\bundle\nsis'

if (-not $SkipBuild) {
  # cargo tauri comes from tauri-cli; tell the user how to get it instead of failing on a cryptic error
  & cargo tauri --version *> $null
  if ($LASTEXITCODE -ne 0) {
    Write-Host 'tauri-cli is missing. Install it once (takes a few minutes), then run this again:' -ForegroundColor Yellow
    Write-Host '  cargo install tauri-cli --version "^2" --locked'
    exit 1
  }
  Write-Host 'Building the release app (a few minutes the first time, less after)...' -ForegroundColor Cyan
  Push-Location (Join-Path $rust 'midas-app')
  try {
    & cargo tauri build --bundles nsis
    if ($LASTEXITCODE -ne 0) { throw "cargo tauri build failed (exit $LASTEXITCODE)" }
  } finally {
    Pop-Location
  }
}

$setup = Get-ChildItem -Path $bundleDir -Filter '*-setup.exe' -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $setup) { throw "No installer found in $bundleDir. Run without -SkipBuild." }

# the installer can't replace a running app
$running = Get-Process -Name 'midas-app', 'Midas' -ErrorAction SilentlyContinue
if ($running) {
  Write-Host 'Closing the running Midas app...'
  $running | Stop-Process -Force
  Start-Sleep -Seconds 1
}

Write-Host "Installing $($setup.Name)..." -ForegroundColor Cyan
$p = Start-Process -FilePath $setup.FullName -ArgumentList '/S' -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "The installer failed (exit $($p.ExitCode))" }

# where it went, from the uninstall entry the installer writes
$entry = Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
  Get-ItemProperty | Where-Object { $_.DisplayName -eq 'Midas' } | Select-Object -First 1
$exe = $null
if ($entry -and $entry.InstallLocation) {
  $dir = $entry.InstallLocation.Trim('"')
  $exe = Get-ChildItem -Path $dir -Filter '*.exe' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notlike 'uninstall*' } | Select-Object -First 1
  Write-Host "Installed Midas $($entry.DisplayVersion) in $dir" -ForegroundColor Green
} else {
  Write-Host 'Installed. Find Midas in the Start menu.' -ForegroundColor Green
}

if ($Launch) {
  if ($exe) { Start-Process -FilePath $exe.FullName } else { Write-Host 'Start it from the Start menu.' }
}
