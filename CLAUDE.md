# Midas

A personal gold-making addon for the WoW "forever" client (product `wowf`, Interface 16001, Lua 5.1), plus local
tools that read its saved data. A solo project used every day in the real game.

## Read before working
- **Changing anything that talks to the auction house** (`Midas/*.lua`): read [docs/CLIENT-NOTES.md](docs/CLIENT-NOTES.md)
  first. Each fact there cost a round of in-game testing, and several contradict the official API docs (for example,
  posts return `false` even when they work).
- **Module map, saved-data shapes (`MidasDB`), SQLite schema, portal API**: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
- **What is verified in game vs only simulated, and the roadmap**: [docs/FEATURES.md](docs/FEATURES.md). Keep its
  status column honest: a feature is *Verified* only once the user has seen it work in the client.

## Hard rules
- **Clean-room only.** Build from Blizzard's API documentation and probes of this client (`/midas probe`). Auctionator
  and TSM are proprietary: never read, copy or adapt their source, even though Auctionator is installed in the game folder.
- **Protected AH calls** (buy, post, bid, cancel) must be the first statement in their click handler, before any
  state or UI update. Otherwise the game blocks them.
- **The tests are not the game.** Passing tests prove only the stubs; give the user exact in-game steps to confirm a
  change, and read the logs inside `SavedVariables/Midas.lua` and `!BugGrabber.lua` when something fails.

## Where things live
| | WSL (addon + Python tools) | Windows |
|---|---|---|
| Repo | `/home/jfuqua/wow` | clone of `github.com/dookers-code/midas` |
| Game | `/mnt/d/Blizzard Games/World of Warcraft/_forever_` (`WOW_DIR`) | `D:\Blizzard Games\World of Warcraft\_forever_` |
| Saved data | `WTF/Account/*/SavedVariables/Midas.lua` under the game folder | same |

Deploy (copy `Midas/` into the game's AddOns folder) from either side: `tools/deploy.sh` (bash + rsync) in WSL, or
`powershell -ExecutionPolicy Bypass -File tools\deploy.ps1` (robocopy) on Windows; both copy the clone they live in.
Install or update the desktop app: `powershell -ExecutionPolicy Bypass -File tools\install-app.ps1 -Launch`
(builds, then installs for this user). Run it in the user's own terminal, not from Claude's shell: the
installer writes to `%LOCALAPPDATA%`, which Claude's shell sees only as a private copy.
The Lua tests still need `lua5.1`, which is installed in WSL: run them there against `/mnt/f/WoW Stuff/midas`.
The game writes SavedVariables only on `/reload` or logout.

## Checks
```bash
luac5.1 -p Midas/*.lua && for t in tests/*.lua; do lua5.1 "$t" || break; done
python3 tests/test_portal.py
lua5.1 tools/layout_report.lua   # estimated overlaps per tab, from the smoke test's anchors
```
Rust (Windows, from `rust/`): `cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test`.

## The Rust app (`rust/`: plan steps 1 and 2 built; step 3 started: the addon's `Chars.lua` snapshot module)
The user is learning Rust and wants a native Windows desktop app to replace the browser portal
(`tools/portal.py` + `tools/portal.html`). Work on it in a Windows clone, built natively, edited in VS Code.
- **Teach as you go:** the user doesn't know Rust yet. Explain each new concept (ownership, borrowing, `Result`,
  traits, crates) the first time it shows up, keep each step small enough to run, and let the user type or change
  parts themselves when they want to.
- **Plan:** (1) a CLI that loads `Midas.lua` (the `mlua` crate can run the file as Lua) and answers searches in the
  Midas query language; (2) a GUI around the same core: egui/eframe, or Tauri to reuse `portal.html`;
  (3) character pages (alts, gold, "where is my item"), which first need a snapshot module in the addon
  (see the portal section of docs/FEATURES.md).
- **The Python portal is the reference implementation:** match its search results and market values, and port
  `tests/test_portal.py` as the first Rust tests.
