# Architecture

## Big picture
```
 game (Lua addon "Midas")                    your machine (WSL)
 ┌──────────────────────────────┐            ┌───────────────────────────┐
 │ scan AH → price DB, listings │  /reload   │ tools/ingest.py           │
 │ groups, shopping, posting    │ ─────────► │  SavedVariables/Midas.lua │
 │ UI + tooltips                │ SavedVars  │   → midas.sqlite (history)│
 └──────────────────────────────┘            └───────────────────────────┘
```
Addons cannot touch the network or arbitrary files. The game writes `SavedVariables/Midas.lua` (the global table
`MidasDB`) only on `/reload` or logout; `tools/ingest.py` parses that file and archives scans to SQLite.

All addon files share one private table (`local _, ns = ...`). **Load order is defined by `Midas.toc`**; functions are
looked up on `ns` at call time, so only top-level code (registering panels, hooking events) depends on order.

## Modules (in load order)
| File | Role |
|---|---|
| `Core.lua` | Creates `MidasDB`, `ns.Print`, the `/midas` slash command |
| `Settings.lua` | Setting defaults (`ns.defaults`), `ns.S(key)` / `ns.SetS(key, v)` |
| `Probe.lua` | `/midas probe` (which API functions/enums exist, deposits per duration), `/midas ahframe` (AH frame dump) |
| `Prices.lua` | Per-AH price database: `UpdatePrices`, `MarketValue`, `Trend`, `LookupItem`, listings store, money/age/number formatting, one-time key migration |
| `Scanner.lua` | AH identity/context, **full scan** (`ReplicateItems`), **quick scan** (browse), scan snapshots, progress hooks |
| `LiveSearch.lua` | Runner that searches a list of items live, one throttled query each (modes `fast` browse / `full` per-item listings); `opts.retry` retries failed items once, `onDone` gets `failedIds`, reasons go to `MidasDB.liveLog` |
| `Shop.lua` | Purchase state machine (quote → confirm → buy), price guard, game-error capture |
| `Post.lua` | Posting helpers (money parsing, suggested price, warnings, duration detection, item kind, sellable check) and the post state machine |
| `Tooltip.lua` | Item tooltip lines (AH price, lowest, trend, Shift total) and the Shift refresh |
| `Search.lua` | Item classification (class/subclass) and the query language |
| `Groups.lua` | Groups (items + saved searches), bag scanning, pasted-name parsing |
| `Chars.lua` | Character snapshots (`MidasDB.chars`): bags, bank, mail, auctions, gold history, professions; `/midas chars` |
| `Vendor.lua` | Vendor prices: reads an open merchant into `MidasDB.vendor` (per-item gold prices), raw samples into `probe.merchant` |
| `Queue.lua` | Crafting queue (`MidasDB.queue[guid]`): add/set/clear, `Summary` (reagents added up vs bags, today's cost, sale, profit, a shopping list of what's missing), counts down on `UNIT_SPELLCAST_SUCCEEDED` |
| `UI_Queue.lua` | The crafting queue window (its own movable frame, not a tab) |
| `Ledger.lua` | The ledger (`MidasDB.ledger[guid]`): Midas's confirmed buys, posts and cancels, and sales read from "auction successful" mail invoices (`GetInboxInvoiceInfo`) while the mailbox is open; raw mail answers in `probe.invoice` |
| `Reposts.lua` | The "to repost" list (`MidasDB.reposts[guid]`): a Cancel from My auctions is remembered once the game confirms it (`AUCTION_CANCELED`, or the auction gone from your list); a post of that item from the Post tab clears it |
| `Crafts.lua` | Recipe recorder: reads the open profession window (`C_TradeSkillUI`) into `MidasDB.recipes`, raw samples into `probe.craft`; `/midas craft` |
| `UI.lua` | UI toolkit and the main window (below) |
| `UI_Scan.lua` `UI_Prices.lua` `UI_Groups.lua` `UI_Shopping.lua` `UI_Post.lua` `UI_Auctions.lua` `UI_Craft.lua` `UI_Settings.lua` | One tab each (tab width shrinks to fit when there are more than 7: `UI.TabStep`) |
| `UI_AHTab.lua` | The "Midas" button on the auction house frame; docks the main window over the AH |

## Saved data (`MidasDB`)
| Key | Shape | Purpose |
|---|---|---|
| `prices[ahKey][itemID]` | `{ m, q, t, st, h = {…}, ht = {…} }` | `m` latest lowest unit price, `q` quantity, `t` last seen, `h` recent price samples (oldest first, max 14, ≥6 h apart), `ht` the time of each sample, `st` time of the newest sample |
| `quality[itemID]` | number | Item quality (0 grey, 1 white, 2 green, ...): from each full scan's `GetReplicateItemInfo` (4th value), else `C_Item.GetItemInfo` once cached (`ns.ItemQuality`). Used to keep grey items out of the bargain list |
| `shopHistory` | array of strings | Recent Shopping filters, newest first, at most 15 (`ns.Shop.Remember` / `Recent`) |
| `bargains[ahKey]` | `{ t, mode, pct, list = { { id, p, mv, lately, q, off }… } }` | The last scan's bargains (`Prices.lua` `ns.FindBargains`, called in `Scanner.lua` before the prices update): lowest `p` at least `pct`% under market value `mv`; `off` = share under. Replaced by each scan |
| `depth[ahKey]` | `{ t, items = { [itemID] = { e1, e5, e20, e100 } } }` | From the last full scan: the average unit price of the cheapest 1 / 5 / 20 / 100 (0 = not that many listed). Only items with 5+ listed. Replaced by each full scan (`Prices.lua` `ns.DepthOf`, `ns.BuyEach`) |
| `listings[ahKey][itemID]` | `{ t, k, l = {{p,q,o,a}…} }` | Latest live listings (top 15): price, quantity, owner, auction id; `k` = `"commodity"` or `"item"`. Pruned after 3 days |
| `scans[]` | `{ time, realm, ctx, rows, mode, items[itemID] = {min,qty,n} }` | Recent scan snapshots (last 12) waiting to be ingested. `mode` = `full`, `quick`, `live-*` |
| `lastScan[ahKey]` | `{ full, quick, zone, quickRows }` | Times of the last scans and the row count of the last quick scan (for progress estimates) |
| `names[itemID]` | string | Item-name cache (names load lazily) |
| `groups[]` | `{ name, created, entries = {{type="item",id}, {type="query",text}} }` | Groups |
| `chars[playerGUID]` | `{ name, server, class, race, faction, level, money, gold = {{t,m}…}, bags, bank, mail = {[itemID]=count}, mailGold, auctions = {{id,q,p,sold}…}, profs = {{name,rank,max}…}, seen = {bags,bank,mail,auctions}, updated }` | One record per character (SavedVariables are account-wide). Each place is kept from its last visit: `seen[place]` says when. `gold`: at most one sample per hour, unchanged amounts once a day, 400 kept. `p` is the game's `buyoutAmount` as given |
| `charLog` | array of strings (capped) | Snapshot steps that failed |
| `recipes[playerGUID]` | `{ name, profs = { [professionName] = { t, id, skill, max, n, list = { [recipeID] = { n, out, qmin, qmax, learned, r = {{id,q}…}, skipped } } } } }` | Written each time a profession window is open (after its events stop for 1 s). `out` is nil for recipes that make no item; `r` holds only basic reagents; `skipped` counts optional/finishing slots. Linked/guild professions and empty lists are never saved |
| `craftLog` | array of strings (capped) | What each recording did, or why it didn't |
| `vendor[itemID]` | `{ p, s, t, lim }` | Merchant price per item in copper (`p` = price / `s` items per purchase), when seen, limited stock. Cheapest kept; a price over 30 days old is replaced |
| `liveLog` | array of strings (capped) | Live-search items that got no answer, and why |
| `queue[playerGUID]` | `{ { id = recipeID, prof, n }, ... }` | The crafting queue, in order; `n` crafts left |
| `queueLog` | array of strings (capped) | Crafts that counted down the queue |
| `ledger[playerGUID]` | `{ { t, k, id, n, q, u, tot, dep, cut, net, dur, ah, unsure }, ... }` | Oldest first, 5000 kept. `k` = `buy` / `post` / `cancel` / `sale`; `u` unit price, `tot` total (a sale's buyout), `dep` deposit, `cut` the AH cut, `net` what a sale mail paid, `dur` the duration index of a post. A sale's `t` is when its mail was sent (30 days minus days left), its `id` comes from the item-name cache (nil if unknown; `n` always set). `unsure`: a single-item buy with no success event |
| `ledgerLog` | array of strings (capped) | Every ledger entry and read failure |
| `probe.invoice` | `{ t, invoiceApi, mails = {{ sender, subject, money, daysLeft, itemCount, invoice = {...} }} }` | Raw answers from the first 5 mails, at most hourly, to check the mail API |
| `reposts[playerGUID]` | `{ { id, qty, price, t }, ... }` | Cancelled auctions waiting to be reposted: item, quantity, the advised price at cancel time (nil if there was none), when. Same item adds up; dropped after a week |
| `probe.craft[professionName]` | `{ t, base, recipes, samples = {{id, info, schematic}…} }` | Raw `GetBaseProfessionInfo` and, for 3 recipes with reagents, raw `GetRecipeInfo` / `GetRecipeSchematic` (6 levels deep) |
| `settings` | table | Only values the user changed (plus window position `pos`) |
| `serverID`, `keyVersion`, `activeAH`, `lastCtx`, `lastFullScan` | | Bookkeeping |
| `log`, `shopLog`, `postLog` | arrays of strings (capped) | Diagnostics; **the first thing to read when something fails** |
| `probe`, `ahFrame`, `browseFunctions`, `lastRawSample` | | Output of the probe commands |

### The AH key
`serverID|gameMode|Neutral-or-faction`, e.g. `6933|1|Alliance`. Each AH is its own market. Faction AHs are shared by all
cities of that faction; Gadgetzan/Everlook/Booty Bay form the shared "Neutral" AH. `serverID` is read from the
**player's own GUID**: the server field inside NPC GUIDs is a *layer* id and changes between visits (using it once
split one AH into several price tables).

### SQLite (`midas.sqlite`, created by `tools/ingest.py`)
- `scans(id, time, realm, rows, ctx, mode)` with `UNIQUE(time, realm)`; `realm` is the AH key, `ctx` the JSON context.
- `prices(scan_id, item_id, min_buyout, quantity, num_auctions)` with primary key `(scan_id, item_id)`.
- `ledger(key, guid, t, kind, item_id, name, qty, unit, total, deposit, cut, net, duration, ah, unsure)`, written
  only by the desktop app (`midas-core/src/ledger.rs`): one row per `MidasDB.ledger` entry. `key` (GUID, time,
  kind, item, name, count, total) is the primary key, so loading the same file again adds nothing. Money is in
  copper. The app reads every row back and adds the file's newer entries.
- Ingest skips scans whose timestamp already exists, so it is safe to run repeatedly. It normalises older scans'
  server id to the real one.
- `ah_links(a, b, compared, identical, t)`: pairs of AH keys `midas sync` found to be one auction house (scans
  with the same lowest prices), so later syncs keep them linked when the two accounts' last scans are far apart.

### The portal (`tools/portal.py`, `tools/portal.html`)
- `http.server` on `127.0.0.1` only (default port 8787, `--port`, `MIDAS_PORT`); requests whose `Host` is not
  localhost are refused, so other web pages can't read the data. Uses `ingest.py`'s parser and `archive()`
  (`--no-ingest` turns archiving off).
- On every request it compares the SavedVariables' modification time and reloads (about 1.5 s) when the game wrote it.
- Ports of `ns.MarketValue` and the query language live in `portal.py`; keep them in step with `Prices.lua` and
  `Search.lua` (`tests/test_portal.py`). Its trend uses scan history from SQLite as well as the price DB samples, so it
  shows a 7-day change sooner than the in-game tooltip.
- History is matched across AH keys by the last part of the key (`Alliance`, `Horde`, `Neutral`), which also
  covers scans archived under older key formats.
- JSON API: `/api/state`, `/api/search?q=&ah=&sort=&desc=&limit=`, `/api/item?id=`, `/api/groups?ah=`, `/api/scans`,
  `/api/logs`, `/api/reload`. The page is plain JavaScript with no external files; charts are hand-drawn SVG.

### The Rust app (`rust/`)
A Cargo workspace replacing the portal step by step (Tauri + SQLite are the chosen stack; see `rust/README.md`).
- `midas-core`: `prices` (ports of `market_value`, `trend`, `ah_label`) and `saved` (loads `Midas.lua` by running
  it in a sandboxed Lua 5.4 with no standard libraries, then converting `MidasDB` to typed structs with serde;
  unknown keys are ignored, missing keys default to empty).
- `midas-core` also has `query` (the search language: words, `field op value` filters, `g:` groups; category
  words are reported, not applied) and `data` (merges accounts like the portal, builds one row per item with market
  value and 7-day trend, item price points, group resolution, search with the portal's sort rules).
- `archive` reads and writes the same `midas.sqlite` format as `tools/ingest.py` (same schema and migrations,
  same skip-if-time-exists rule, same server-ID fix for old keys). `data::load` mirrors the portal's loading:
  archive history first, then scans still waiting in `Midas.lua` whose time isn't archived; problems become
  warnings, not failures.
- `portal` ports the rest of the portal's `Data`: `Portal` re-reads `Midas.lua` when a file's mtime changes
  (`maybe_reload`), and its `Snapshot` answers `state`, `search`, `item`, `groups`, `scans` and `logs` with serde
  structs whose JSON keys match what `portal.html` reads (`m`, `q`, `t`, `activeAH`...). `plain()` strips log
  escape codes with the same regexes as Python. `examples/portal_json.rs` prints any view for comparison.
- `chars` (app only, no Python version): `overview` gives one card per character from `MidasDB.chars` (all
  accounts; `CharRec::account` is the account folder), items priced at market value (else lowest) on the AH whose
  key matches the character's server and faction (`ah_for`); `where_is` finds an item across every character and
  place, most valuable first. Served as `chars` and `holdings?q=&limit=`; the page shows the Characters tab only
  inside the app.
- `midas-app` (Tauri 2): `tools/portal.html` (copied to `ui/` by `build.rs`) in a native window. Its `api()`
  calls `window.__TAURI__.core.invoke("<name>", params)` when running in the app (`withGlobalTauri`), else
  `fetch("/api/<name>")`, so one page serves both. The commands (`state`, `search`, `item`, `groups`, `scans`,
  `logs`, `chars`, `holdings`, `reload`) share one `Mutex<Portal>` and are `async` so a slow load never blocks the window thread.
  A watcher thread checks the SavedVariables times every 2 s (`Portal::files_changed`); on a change it reloads,
  archiving new scans (`ArchiveMode::AddNewScans`), and emits `data-changed`, which makes the page call `render()`.
  `cargo tauri build` (from `rust/midas-app`) makes the `.msi`.
- `midas-cli`: the `midas` command (`stats`, `search`, `archive`, with clap). Defaults to the Windows game folder
  (`WOW_DIR` overrides) and to `midas.sqlite` at the repo root (`MIDAS_DB` or `--db` override). Only `archive` writes.
- Its output must match the Python portal. Checked on real data: `midas stats` against `ingest.load_saved`;
  `midas search --tsv` against `Data.search` on 17 queries with `midas.sqlite` on both sides (identical, trends
  included); `midas archive` against `ingest.archive` filling empty databases (identical rows, context and types);
  `portal_json` against `Data.state/item/groups/scan_list/logs/search` (identical JSON for 43 items and every view).

## How the main features work

### Scanning
- **Full scan:** `C_AuctionHouse.ReplicateItems()`; the game then fires `REPLICATE_ITEM_LIST_UPDATE` **many times**, so the
  scanner starts one processing pass one second after the first event. Processing is chunked (1,500 rows per frame).
  Aggregates per item: lowest unit buyout, total quantity, auction count.
- **Quick scan:** `SendBrowseQuery` with an empty search, paging with `RequestMoreBrowseResults` while the search
  throttle allows; rows are item keys (about 3.9 per item), each with lowest price and total quantity.
- Both write a snapshot to `MidasDB.scans` and update the price DB (`ns.UpdatePrices`).

### Prices, market value, trend
`UpdatePrices` keeps at most one sample per 6 hours (a rescan inside that window refreshes the latest sample).
`MarketValue(h, ht)` averages the samples within a factor of two of their median, taking only the samples from the
7 days before the item's newest sample (`RecentSamples`; the newest 3 when fewer are recent; a sample without a time
counts as old; with no times at all, every sample). Without the week, 14 samples 6 hours apart could reach back weeks
and a crashed price kept its old value for days. `portal.py` (`recent_samples`) and `prices.rs` (`recent_samples`,
`PriceRec::market_value`) follow the same rule, checked to agree on all 7,755 items of a real file. `Trend(rec, days)` compares the latest
price with the oldest *timestamped* sample inside the window (needs two samples ≥ 6 h apart).

### Search language (`Search.lua`)
Space-separated terms, all must match: name words, `mv>5g`, `min<50s`, `qty>100`, `age<2d`, `id=2447`,
`t:herb` (category or type), `c:` (category), `s:` (type), `g:groupname`. Money accepts `g/s/c`, ages `m/h/d`.
Category data comes from `C_Item.GetItemInfoInstant`, so it works without loading items.

### Groups
A group is a list of entries: a specific item or a **saved search** (same language as above). `Groups.Resolve`
turns a group into item ids against the current price data, so saved searches follow new scans.

### Live search (`LiveSearch.lua`)
Takes a list of item ids and queries each with `SendSearchQuery` (waiting for `IsThrottledMessageSystemReady`, with
per-item timeouts), reading `COMMODITY_SEARCH_RESULTS_UPDATED` / `ITEM_SEARCH_RESULTS_UPDATED`. Results update the
price DB and store the top 15 listings. Mode `fast` (browse by exact name) exists but is **unreliable**; the UI uses `full`.

### Shopping and buying (`UI_Shopping.lua`, `Shop.lua`)
Resolve a group/filter → live search every item → show all listings sorted by price vs market. Buying stackable items:
`StartCommoditiesPurchase` (quote) → the user sees the exact total → `ConfirmCommoditiesPurchase`. States:
`idle → quoting → confirm → buying → done | failed`. The **price guard** compares the quote with what the listings
we saw would cost (`Shop.LadderCost`) and requires Shift on Confirm if it is more than the setting % above.

**Shopping list from the Craft tab:** `ns.ShopForPlan(plan)` takes a list from `Crafts.R.ShoppingPlan(evaluated recipe,
crafts)` = `{ title, crafts, ids, items = { [id] = { need, max, limit, bought } } }` (`max` = usual price, `limit` = break-even). While `panel.plan` is set and no group or
filter is chosen, `resolveIds` returns its reagents. It only colours prices against `max`, pre-fills the quantity box
with what's still needed, prices that quantity with `LadderCost`, and adds a note at Confirm when the quote is over
`max`; a `done` purchase adds to `bought` once (`st.countedForPlan`). The Buy/Confirm click handlers are untouched.

### Posting (`UI_Post.lua`, `Post.lua`)
Select a bag item → `Post.Kind` asks the game (by item location) whether it is a *commodity* or a single *item* →
`CheckSellable` → a live search shows the competition and suggests a price → warnings are computed continuously →
`Post.Submit` makes the protected call (`PostCommodity` or `PostItem`, bid = buyout) → success is detected by the
items leaving the bags (polling), because the return value and events are not reliable (see CLIENT-NOTES).

### The UI toolkit (`UI.lua`)
No Blizzard scroll templates: `UI.List` is a virtual list (a few row buttons + an offset, mouse wheel scrolling,
a thin scrollbar). Also `UI.Menu` (popup list), `UI.Prompt` (text input dialog), `UI.Confirm` (warning dialog),
`UI.Box`, `UI.Button`, `UI.EditBox`, `UI.Check`, `UI.Tab`, `UI.Text`. Panels register with `UI.RegisterPanel(key, label, build, onShow, tick)`
and build lazily. The main window can **dock** into another frame (`UI.Dock/Undock`), which is how the AH tab works.
`UI.WHERE` says where each tab lives (`"ah"`: docked only, `"window"`: `/midas` only, unlisted: both); `UI.Select` of a
tab from the other place docks or undocks, and `UI.last` remembers the last tab in each place.

**The look** matches the desktop app (#21): `UI.C` is the app's dark palette (`tools/portal.html` `:root`), and
`UI.SELECTED` is a selected row. The font is Arial Narrow (`Fonts\\ARIALN.TTF`, in every client), as the font objects
`MidasFont*`. `UI.Text` swaps the game's template names for them (`GameFontNormal` becomes the gold `MidasFontAccent`),
so panels still say which role a text has. Buttons are flat (no `UIPanelButtonTemplate`); `UI.Primary(button)` marks
a tab's main action in gold. Tabs are text with a gold underline. Lists show **short money** (`ns.MoneyShort`: from 1g
up, rounded to the silver, so 11g 24s), and detail panes, totals, the post price and purchase costs stay exact
(`ns.Money`).

## Tests (`tests/`)
| File | Covers |
|---|---|
| `test_search.lua` | Query language, item classification, money formatting |
| `test_prices.lua` | Sample timestamps, trimming, trend, legacy records, number formatting |
| `test_groups.lua` | Group model, saved searches, pasted names, bag stacks |
| `test_chars.lua` | Character snapshots: container ids, counting, gold history rules, bank/mail/auction events, the owned-auctions request, failures logged |
| `test_ledger.lua` | The ledger: buys, posts, cancels, sales from mail invoices (sent time, no double counting, identical later sales), the probe, no invoice API, the cap |
| `test_reposts.lua` | The repost list: adding, posting, pruning, confirming cancels (event, gone from the list, failed) |
| `test_live.lua` | Live search runner: throttling, timeouts, cancel, summaries |
| `test_shop.lua` | Purchase state machine, price guard, game errors, call ordering |
| `test_post.lua` | Money parsing, suggestions, warnings, duration detection, item kind, post state machine |
| `test_tooltip.lua` | Tooltip content, trend colours, Shift line (no layout shift), Shift refresh |
| `test_portal.py` | The portal's Python port of market value, trend and the query language; log cleanup |
| `ui_smoke.lua` | Loads all files in TOC order, builds every tab, scripted end-to-end flows against a fake auction house |

Conventions that paid off: after writing a test, **break the code on purpose** (a "mutation") and confirm the test
fails; keep stubs faithful to the real client (e.g. fake edit boxes fire `OnTextChanged` on `SetText`, post calls
return `false`, `GetItemCommodityStatus` takes an item *location*).
