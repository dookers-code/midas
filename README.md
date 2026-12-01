# Midas

Personal gold-making addon for the WoW "forever" client (product `wowf`, Interface 16001),
plus a small toolchain for keeping scan history outside the game.

## Layout
- `Midas/` is the addon. It is Lua 5.1 only (no `//`, `goto`, `continue`).
- `tools/deploy.sh` copies the addon into the game's `Interface/AddOns` folder.
- `tools/ingest.py` reads `SavedVariables/Midas.lua` and appends new scans to `midas.sqlite`.

## Workflow
1. Edit the addon, then run `tools/deploy.sh` and `/reload` in game.
2. Scan at an auction house (`/midas`, Scan tab), then `/reload` to flush SavedVariables to disk.
3. Run `tools/ingest.py` to add the scans to the SQLite history.

Set `WOW_DIR` if the game is not at `/mnt/d/Blizzard Games/World of Warcraft/_forever_`.

## Tests
`for t in tests/*.lua; do lua5.1 $t || break; done`, and `luac5.1 -p Midas/*.lua` for syntax.
`tests/ui_smoke.lua` loads the whole addon against a stand-in API, builds every tab and scripts a full shop-and-buy flow. The tests stub the WoW API; in-game behaviour still has to be checked in the client.

## Commands
`/midas` opens the window. Others: `scan`, `quick`, `price <item>`, `ah`, `debug`, `probe`, `ahframe`.

## Notes
- AH identity is `serverID|gameMode|Neutral/faction`, using the player's own GUID. The server id
  inside NPC GUIDs is a layer id and must not be used.
- Full scans (`ReplicateItems`) have roughly a 15 minute cooldown per AH; quick scans use browse queries.
- Auctionator and TSM are proprietary and are not used as references.

## License
All rights reserved; published for viewing only. See `LICENSE`.
