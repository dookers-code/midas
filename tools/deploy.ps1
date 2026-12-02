# Copy the addon into the WoW "forever" client's AddOns folder (Windows version of deploy.sh).
#   powershell -ExecutionPolicy Bypass -File tools\deploy.ps1
# WOW_DIR overrides the game folder; -Destination copies somewhere else instead (used to test this script).
param([string]$Destination)

$ErrorActionPreference = 'Stop'
if (-not $Destination) {
    $wow = if ($env:WOW_DIR) { $env:WOW_DIR } else { 'D:\Blizzard Games\World of Warcraft\_forever_' }
    if (-not (Test-Path -LiteralPath $wow)) { throw "WoW folder not found: $wow (set WOW_DIR)" }
    $Destination = Join-Path $wow 'Interface\AddOns\Midas'
}
$src = Join-Path (Split-Path -Parent $PSScriptRoot) 'Midas'

# /MIR makes the destination an exact copy, deleting files that are no longer in Midas\ (like rsync --delete).
# The other switches just keep robocopy quiet.
robocopy $src $Destination /MIR /NJH /NJS /NDL /NFL /NP | Out-Null
# robocopy's exit codes 0-7 all mean success (they describe what was copied); 8 and up are failures.
if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }
Write-Host "deployed to $Destination"
exit 0
