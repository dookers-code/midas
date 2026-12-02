# Midas

A personal gold-making addon for the World of Warcraft **"forever" client** (product `wowf`, Interface 16001),
plus a small toolchain that keeps scan history outside the game. Think "a TSM-style toolkit, written from
scratch": scan the auction house, track prices and trends, build item groups, shop, and post auctions from your bags.

**Status:** personal project, in daily use. Most features are verified in the real game; see
[docs/FEATURES.md](docs/FEATURES.md) for exactly what is verified, what is only tested in simulation, and what is
still an idea.

## Documentation
| Document | What it covers |
|---|---|
| [docs/FEATURES.md](docs/FEATURES.md) | What exists (with verification status), known gaps, and the roadmap/ideas list |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Module map, saved-data model, how scanning, prices, groups, shopping and posting work, the SQLite schema, the tests |
| [docs/CLIENT-NOTES.md](docs/CLIENT-NOTES.md) | Verified facts and gotchas about this game client's API, plus a troubleshooting guide. **Read this before changing anything that talks to the auction house.** |

## Requirements
- The "forever" WoW client. This repo is developed in WSL2 with the game installed on Windows
  (default path `/mnt/d/Blizzard Games/World of Warcraft/_forever_`; override with `WOW_DIR`).
- For tools and tests: `python3` (standard library only), `rsync`, and `lua5.1` (`luac5.1`) for the tests.
  `sudo apt install lua5.1` on Debian/Ubuntu.

## Quick start
```bash
tools/deploy.sh                      # copy Midas/ into the game's AddOns folder (Windows: tools\deploy.ps1, see Everyday workflow)
# in game: /reload, open an auction house, /midas, Scan tab -> Quick scan (or Full scan)
# then /reload once more so the game writes SavedVariables to disk
tools/ingest.py                      # add the new scans to midas.sqlite (price history)
tools/portal.py                      # or: browse everything at http://127.0.0.1:8787 (also archives new scans)
```

In game, **`/midas`** opens the window; at an auction house there is also a **Midas** tab on the AH frame that docks
the same window over the AH. Tabs: **Scan, Prices, Groups, Shopping, Post, My auctions, Settings**.
Other commands: `/midas scan`, `quick`, `price <item id or link>`, `ah`, `debug` (toggle chat output), `probe`
(records which API functions exist, for diagnosis), `ahframe` (dumps the AH frame structure), `help`.

## Everyday workflow
1. Edit the addon in `Midas/`.
2. `luac5.1 -p Midas/*.lua` and the tests (below), then deploy (`tools/deploy.sh` in WSL, or on Windows
   `powershell -ExecutionPolicy Bypass -File tools\deploy.ps1`), then `/reload` in game.
3. Scan at an auction house, `/reload`, run `tools/ingest.py` to archive the scans.
4. If something misbehaves, see the troubleshooting section of [docs/CLIENT-NOTES.md](docs/CLIENT-NOTES.md):
   almost every problem so far was diagnosed from `!BugGrabber.lua` and the logs inside `Midas.lua`.

## Tests
```bash
luac5.1 -p Midas/*.lua                           # syntax (the game runs Lua 5.1)
for t in tests/*.lua; do lua5.1 "$t" || break; done
python3 tests/test_portal.py                     # the portal's Python port of prices/search
```
The tests stub the WoW API. `tests/ui_smoke.lua` loads the whole addon in TOC order, builds every tab and scripts
complete flows (scan, search, buy, post) against a simulated auction house. Passing tests do **not** prove the game
agrees: several bugs only showed up in the real client. Keep the stubs faithful to the behaviours recorded in
[docs/CLIENT-NOTES.md](docs/CLIENT-NOTES.md).

## Repository layout
```
Midas/        the addon (Lua 5.1 only: no //, goto, continue, bit operators)
tools/        deploy.sh / deploy.ps1 (copy to the game), ingest.py (SavedVariables -> SQLite), portal.py + portal.html (local web page)
tests/        unit tests, plus ui_smoke.lua (end-to-end against a simulated client)
docs/         the documentation above
midas.sqlite  your scan history (git-ignored; back it up yourself)
```

## Legal
All rights reserved; published for viewing only (see `LICENSE`). Auctionator and TSM are proprietary and were
deliberately **not** used as references; everything here was written from Blizzard's API documentation and from
probing the game client directly. Not affiliated with Blizzard Entertainment.
