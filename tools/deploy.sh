#!/usr/bin/env bash
# Copy the addon into the WoW "forever" client's AddOns folder.
set -euo pipefail
WOW="${WOW_DIR:-/mnt/d/Blizzard Games/World of Warcraft/_forever_}"
SRC="$(cd "$(dirname "$0")/.." && pwd)/Midas"
DEST="$WOW/Interface/AddOns/Midas"
mkdir -p "$DEST"
rsync -a --delete "$SRC/" "$DEST/"
echo "deployed to $DEST"
