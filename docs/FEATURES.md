# Features

Status key: **Verified** = confirmed working in the real game. **Simulated** = covered by the test suite only; not
yet seen working in the client. **Idea** = not built.

## What exists

### Scanning and price history
| Feature | Status | Notes |
|---|---|---|
| Full scan (`ReplicateItems`) | Verified | Every auction; ~15 min cooldown per AH. 250k+ auctions process in about a second. |
| Quick scan (browse query) | Verified | One row per item (lowest price + quantity); much less throttled. Progress bar with an estimated total. |
| Per-AH price database | Verified | AH identity = `server|mode|Neutral/faction`. Samples at most one per 6 h, 14 kept; market value = robust average (outliers dropped) of the last 7 days of samples (counted from the item's newest sample; the newest 3 when fewer). The week was added 2026-12-16, after crashed Craftsman's Writs kept their old value: it moved 36% of items by over 10%. |
| Scan history in SQLite | Verified | `tools/ingest.py`; the in-game DB only keeps recent data. |
| Price **trend** (7-day change) | Simulated | Needs per-sample timestamps, which exist only from 2026-12-01; first real trends appear after the next day's scan. |

### Tooltips
| Feature | Status |
|---|---|
| `AH price`, `Lowest`, trend line, "N listed, scanned Xh ago" | Verified (layout), trend Simulated |
| Hold **Shift**: one line swaps to the value of everything in your bags (no layout shift) | Simulated |
| Coin icons instead of g/s/c (setting `moneyIcons`) | Verified |
| **Buying 20 / Buying 100** (#22): what the cheapest 20 and 100 cost each and how far above the lowest, from a live search within the hour or else the last full scan (`MidasDB.depth`); hidden when it's the same as the lowest | Simulated (`tests/test_depth.lua`, a stubbed full scan included); not yet seen in game |

### Windows
| Tab | What it does | Status |
|---|---|---|
| **Scan** | Full/Quick scan buttons, live status and progress, per-AH last scan, cooldown estimate | Verified |
| **Scan: Bargains** (#23) | After every scan (quick or full): items whose lowest is at least `snipePct`% (default 50) under the market value from *before* that scan, and also at least that much under the price *lately* (the median of the newest 3 samples), which itself must not be under half the market value (that's a crash, not a bargain: the writs again); no grey (junk) items; 1s+ items with 3+ recent samples only, deepest 50 kept. Chat says how many; a row click or *Search them all* opens Shopping on just those items (buying stays Buy, Confirm). Setting in Settings, 0 = off | Seen in game 2026-12-16 (50 found after a full scan; the list, chat line and layout showed). The crash rules and the list moved up (6 rows) are Simulated until the next scan |
| **Prices** | Every scanned item with market value, lowest price, quantity, age. Category/type menus built from your data; search language (`mv>5g qty>100 age<2d t:herb g:mygroup`); sortable | Verified |
| **Groups** | Named groups of items and **saved searches**; add from Prices results, bags (picker), pasted names/ids/links | Verified |
| **Shopping** | Pick a group or filter, press Search: every listing of every item appears, best deals first. Click a listing, choose quantity, **Buy**, then **Confirm** (two clicks). Price guard: Confirm needs Shift if the quote is >10% above the listings you saw | Verified for stackable items; single-auction buying is **untested** |
| Shopping shows **one item at a time** (#21): no "All items" row; the first item is picked when a search starts, its listings on the right (no Item column). Clicking an item that hasn't been searched yet moves it to the front of the running search (`Live.Prioritize`) | Seen in game 2026-12-16 | The All items view merged and re-sorted every item's listings on each search step, which the user found slow |
| Shopping **recent filters**: up to 15 searched filters (`MidasDB.shopHistory`) come up under the filter box while typing (starting with what's typed first, then containing it) and when clicking into an empty box; picking one searches it | Seen in game 2026-12-16 | |
| Shopping **3 days vs 7 days**: picking a group lists its items straight away; each item row shows its market over the last 3 days against the last 7 (`ns.MarketCompare`; red up, green down, like the app), and the selected item's line shows both values | Seen in game 2026-12-16 | Needs samples older than 3 days within the 7, else blank |
| **Post** | Pick an item from your bags, see the cheapest listings, set quantity / price / duration, see deposit and what you net, post. Warnings (popup) for: price below vendor, net below vendor after the AH cut, far below market (default 30%), under half the cheapest listing | Verified (stackable items and single items) |
| **My auctions** | Your listings with **repost advice** per auction (`Post.RepostAdvice`): *repost at X* when repricing gains at least 5s and more than the deposit a cancel forfeits, *wait (dump)* when someone sells far under the usual price, *leave it* for small undercuts or when matching would go under your crafting break-even, *lowest*, *sold*; repost first, hover for the reasoning; Cancel per row. **Repost step** (`Reposts.lua`): a confirmed Cancel goes on a "To repost" line (item, quantity, in bags or still in the mailbox); **Repost next** opens the Post tab on it with that quantity and the advised price (then today's suggestion once listings are checked); such items are orange and first in the Post tab's bag list; posting clears them | Listing, advice and **Cancel Verified** 2026-12-14 (cancelled the two "repost" auctions from Midas); **repost step Verified** 2026-12-15 (Wooker: cancelled 4 Forest Mushroom Cap, Repost next filled in the Post tab, posted at 50c, the list cleared) |
| My auctions **Check prices**: a live search of just the items you have up (each once), so the repost advice uses the listings as they are now instead of the last scan; the button shows progress and stops the search; the summary says *prices checked Xm ago* or *from the last scan*. The lowest found includes your own auctions (yours cheapest = *lowest*) | Seen in game 2026-12-16 | Items the server doesn't answer for keep their last-scan price (chat says how many) |
| **Settings** | undercut, stale hours, price guard, low-price warning %, buying on/off, coin icons, tooltip on/off, purchase-quote diagnostic | Verified |
| **AH tab** | A "Midas" tab on the auction house frame that docks the window over it | Verified (position/growth tweak Simulated) |
| AH tab button styled like the row's other tab buttons: dark, thin gold border, gold text; selected: bright gold border, gold glow from the bottom, white text (#21) | Seen in game 2026-12-16 | Drawn by Midas (no Blizzard tab template, so no taint risk) |
| Post tab header (#21): the item and count, then one line each for the market facts (short amounts), crafting and a waiting repost, each cut with "..." rather than wrapped; the chosen duration shows in gold instead of greyed out | Seen in game 2026-12-16 | The layout report missed the overlaps the user saw in game (its text widths are estimates) |
| **Tab split** (#21): the AH's Midas tab has Scan, Shopping, Post, My auctions, Craft; the `/midas` window has Prices, Groups, Craft, Settings. Each place reopens on its last tab. An AH tab asked for from the window (Craft's *Shop for reagents*, the queue's *Shop for missing*) docks onto the open AH, or says to open it | Seen in game 2026-12-16 (both tab sets); docking from Craft's *Shop for reagents* Simulated | |
| **The look** (#21): the desktop app's dark palette, Arial Narrow, flat buttons, underlined tabs, short money in lists (11g 24s) | Seen in game 2026-12-16 | Restyles every tab at once; the AH tab button, the tab split and the busy Post and Craft tabs come next |

### Portal (local web page)
| Feature | Status | Notes |
|---|---|---|
| `tools/portal.py`: browse Midas data in a browser at `http://127.0.0.1:8787` | Verified against real saved data (rendered in Edge) | Standard library only, local-only. Re-reads `Midas.lua` whenever the game writes it and archives new scans to SQLite like `ingest.py` |
| **Items**: search with the same query language as the Prices tab, sortable columns, per-AH picker | Verified | `t:`/`c:`/`s:` category terms are ignored (categories come from the game client, not saved data). Extra filter `trend<-10` |
| **Item page**: lowest / market value / 7-day change / quantity, price-over-time chart (scan history + price DB samples), saved listing ladder with cumulative cost, every archived scan of the item | Verified | Seller names are left out, as in the tooltip |
| **Groups**, **Scans**, **Logs** pages | Verified | Logs have UI escape codes stripped |
| `rust/midas-app`: the same page in a native window, answered by Rust (`cargo run -p midas-app`) | Built; every view checked in the app's WebView over DevTools, not yet seen by the user | Same JSON as the Python portal on real data. Redraws by itself within ~2 s when the game writes `Midas.lua`, archives new scans on load, installs from an `.msi` (`cargo tauri build`). Meant to replace `tools/portal.py` on Windows; the Python portal stays as the reference implementation |
| **Characters** page (app only, #18): totals (gold, items at market value, on the AH), a card per character (gold, mailbox gold, item value priced on that character's own server and faction, active auctions, professions, when each place was seen, account folder), a gold chart, and **Where is it?** (an item across every character's bags, bank, mail and auctions; empty = most valuable holdings) | Built; checked in the app window over DevTools on real data (Fookie and Wooker, two accounts), not yet seen by the user | Reads `MidasDB.chars` from every account's file. Fookie's chart starts with three 0 samples saved before the #16 fix |
| **Price sync between accounts** (#28): `midas sync` shows, `midas sync --write` writes every account's price history (merged by the addon's sample rules), item names and cheaper vendor prices into every account's `Midas.lua`; AH keys of connected servers are recognised from matching scans | Verified (2026-12-16: Wooker saw Fookie's price history in tooltips) | Run it again whenever both accounts have new scans: the game never syncs by itself. Refuses while WoW runs; backs up each file (`Midas.lua.midas-sync.bak`) and checks the written file reads back the same before replacing it. Links between AH keys are remembered in `midas.sqlite` |
| **Sync button in the app**: a section on the Scans page runs the same sync (`sync::run_all`). A dry run when the page opens (each account's AH, what it gets prices from, items new and updated); **Sync now**, then **Confirm**, writes, and only with the game closed | **Verified** 2026-12-16 (Sync now, Confirm with the game closed: both files written with backups, the next check found nothing left to sync) | Same safety as the command: each file backed up, written to a temp file, read back and compared, then renamed |
| **Timing** page (app only, #24): the market's week and the items with the biggest steady weekday swing (buy on / sell on), and a "Best day to buy and sell" section on each item page; days by your own clock, the US reset marked | Built; checked in the app on real data (15 days of scans, Monday and Tuesday only so far) | A day counts once seen in two weeks; a cheapest/dearest day is named only if every week agrees and the price was steady (under 2x drift). Patterns firm up after about four weeks of scans on varied weekdays |

### Character snapshots (`Chars.lua`, for the app's character pages)
| Feature | Status | Notes |
|---|---|---|
| Per-character record in `MidasDB.chars`: name, class, level, gold, bags, professions (login, after loading screens, logout, `/reload`; bags also after bag changes) | **Verified** 2026-12-15 (gold, bags and professions saved correctly at login, world load, `/midas chars` and logout) | Earlier sessions saved gold 0 and empty bags; the cause wasn't reproduced (see CLIENT-NOTES "Gold and bags"). A read with a 0-slot backpack, or 0 gold at login/logout for a character that had gold, keeps the last good data, and every read is logged in `charLog` (#16). The old gold history still starts with three 0 samples. Professions come from `GetProfessions` or, on older clients, the skill list's English "Professions" / "Secondary Skills" headers |
| Bank contents (while the bank is open), mail attachments and gold (while the mailbox is open) | Simulated | Bank container ids come from `NUM_BAG_SLOTS` etc.; `/midas probe` records them so they can be checked |
| Your auctions, asked for 3 s after the AH opens (skipped during scans or when throttled) | Seen in game 2026-12-14 | Stores the game's `buyoutAmount` as given: **per item for an active commodity auction, but the total of the sale for a sold one** (sold 2 Mongoose at 82s 50c = 1g 65s). Sold entries have `sold = true` |
| Gold history (one sample per hour at most, 400 kept) and `/midas chars` (every character, richest first, total) | Simulated | |

### Crafting (`Crafts.lua`; step 1 of the crafting-profit feature)
| Feature | Status | Notes |
|---|---|---|
| Opening a profession window records its recipes in `MidasDB.recipes[guid].profs[name]`: output item and amount, basic reagents with amounts, known or not, skill | Verified (2026-12-14: 5 professions, 367 recipes) | Field names confirmed by the probe (see CLIENT-NOTES "Professions"). Optional/finishing reagents would be skipped (counted in `skipped`); none exist in these professions |
| Linked or guild professions are never recorded as yours; an empty list (window still loading) overwrites nothing | Simulated | |
| Raw answers for 3 recipes per profession in `MidasDB.probe.craft[name]`, log in `craftLog`, `/midas craft` | Verified | |
| **Craft tab**, list + detail: every recipe this character knows (untick "Known only" for all), by profession, sortable by profit **today** (selling at the current lowest listing) or **at market value**, with a warning mark | Simulated | Prices from the open AH, otherwise the last one used: market value, or the lowest listing for items without history. Recipes that make no item are left out. Math in `Crafts.R.Evaluate` (tested) |
| Detail pane: what to **buy** (each reagent with the most to pay = its market value, tagged *cheap now* / *pricey now*), what to **sell** at (the lowest listing, never above market), **don't go below** (break-even after the 5% AH cut), listed count and scan age, profit today and at market | Simulated | Vendor prices for reagents are step 2 (not built), so AH prices are used for vials etc. |
| Warnings: no price for a reagent or the product; product's lowest under 60% of market (dumping or a mistake); selling at the lowest loses money; reagent lowest over 120% / under 80% of market; prices over `staleHours` old | Simulated | Reagent and dumping warnings need the gap to be worth 1 silver per craft (copper swings were noise: 108 notes on real data before, 40 after). "Loses money" shows in the detail only, not as a list mark |
| **Shop for reagents**: "Crafts: N" + a button under the detail pane opens the Shopping tab with that recipe's reagents (needed amounts for N crafts, the most to pay = market value) and searches them if the AH is open. Reagent rows show how many are still needed and their lowest in green (at or under the max) or orange; listing prices are coloured the same way; clicking a reagent fills the quantity box; the buy line shows what that quantity costs now and warns when it's over the max; the confirm step repeats the warning; purchases count against the list ("done") | Simulated | Buying itself is unchanged (Buy -> Confirm, protected calls first). Picking a group or typing a filter leaves the list |
| Shopping-list prices are judged twice: **green** at or under the usual price (market value), **yellow** over it but under the reagent's **break-even** (the most it can cost, other reagents at usual prices, before the craft loses money at today's sale price), **red** over break-even. The header, the buy line and the confirm step say which; the Craft detail shows the break-even budget for all reagents | Simulated | On real data: Flask of Chromatic Resistance's Black Lotus breaks even at 14.89g vs 15.61g listed (red). The sale price is the lower of market value and the lowest listing, so a product listed above its average is valued conservatively |
| Shopping's live search retries every item that got no answer once at the end; items that still fail show **no answer** (not "no listings") and are named in the status; why is logged in `MidasDB.liveLog` | Simulated | Mountain Silversage showed no listings after a quick scan had kept the search throttle busy (most likely cause; the saved data from that session was written before the search) |
| **Vendor prices** (`Vendor.lua`, crafting step 2): opening a merchant saves what it sells for gold, per item (5 for 22s = 4s 40c each); limited stock is marked; the cheaper of two merchants is kept. Recipes cost a reagent at the vendor price when that's cheaper than the AH (tagged *vendor* in the Craft detail), and Shopping lists it under "From a vendor" instead of searching the AH | Simulated | Supports `C_MerchantFrame.GetItemInfo` and `GetMerchantItemInfo`; which one this client has, and raw samples, go to `probe.merchant`. Items bought with a currency are skipped |
| Craft tab recalculates when you open it, open a profession window, read a merchant, or a scan / live search changes prices while it's open; the summary says when the prices were scanned | Seen in game 2026-12-14 ("scanned just now") | The Refresh button was removed in the #21 tidy-up (it only repeated this) |
| Craft tab tidy-up (#21): top bar is the profession picker, Known only, a one-line summary and Queue (N); the detail's Buy block is a table (reagent, *usually* when it differs or *vendor*, *today*), so nothing is cut off | Simulated | |
| **Today** means buying the reagents at today's prices too: each reagent at its fresh listing ladder (Shopping's live search, under an hour old: what 20 really cost), else its lowest listing from the last scan, else its usual price; vendor items at the vendor price. The Buy list shows today's price (green at or under usual, orange over) with "usually X" beside it; "Don't go below" and "Selling now loses money" use today's reagent cost. **At market** stays the long-run view (usual prices both ways) | Simulated | Before, Today only priced the product today and reagents at their 2-week average, so it matched At market (Flask +1g 42s both). On the 18:34 data: Flask at market +1.36g, today -1.87g (Black Lotus 16.68g vs usually 13.36g). The vendor price was seen working in game (Crystal Vial tagged vendor, 4s 50c) |
| **Post tab knows what you craft**: posting an item this character makes shows "Break-even Z   crafted: X each today (usually Y)", adds **Craft profit** (what's left after the AH cut, the deposit and the crafting cost) to the cost block, and warns first when the price is under break-even | Seen in game 2026-12-14; the line was cut off and the cost block showed one line, both fixed (break-even first, one row per amount) | Same numbers as the Craft tab (`Crafts.R.ForProduct`: a known recipe first, then the cheapest per item). Cost is today's reagent prices, not what you actually paid: purchases aren't tracked yet |
| **Crafting queue** (`Queue.lua`, `UI_Queue.lua`): **Queue** on the Craft detail adds N crafts; a separate movable window (Craft tab **Queue (N)**, or `/midas queue`) lists what's queued (- / + / x, profit today per entry), every reagent added up across recipes with what's in your bags and what's left to buy at today's price (vendor items marked), and totals (still to buy, every reagent, sells for, profit). **Shop for missing** sends only what's still needed to Shopping with the usual / break-even colours. Each finished craft takes one off | Verified 2026-12-14 (queued 20 Mongoose, crafted them, the queue counted to 0) | A recipe's ID is its craft spell ID (`UNIT_SPELLCAST_SUCCEEDED`, see CLIENT-NOTES); each count-down is logged in `queueLog`. Bags only (not the bank). A reagent shared by two recipes uses the lower break-even |
| Shopping buy area: one-line rows (selection, then the list line with need / usual / break-even or the vendor items, then quantity + Buy), messages grow downward under them | Simulated | Before: the header wrapped and the warning grew upward over the quantity box and the Buy button |
| **Desktop app: Crafting tab** (#20): each character's recipes priced like the Craft tab (same maths, ported to `midas-core/src/crafting.rs`), by profession, sortable, with a detail per recipe (reagents with usual / lowest / today / break-even, list-at, don't-sell-under, warnings) and the queue with reagent totals | Simulated | On Fookie's file, all 105 known recipes match the addon's own `R.Evaluate` exactly. The queue's "Have" is the last bags snapshot, not the bags right now |

### Ledger (`Ledger.lua`, step 1 of #19)
| Feature | Status | Notes |
|---|---|---|
| Records Midas's **buys** (on the game's purchase success; single items marked *unsure*), **posts** (once the items left the bags, with deposit) and **cancels** (once confirmed) in `MidasDB.ledger[guid]` | Buy and post **Verified** 2026-12-15 (Wooker: bought 1 Charred Wolf Meat for 5c, posted it at 4c with a 1c deposit); cancel Simulated | Purchases made in Blizzard's own AH window are not recorded (their "Auction won" mails could be: see CLIENT-NOTES "Mail") |
| **Sales** from the mailbox: each "auction successful" mail's invoice (item, count, buyout, AH cut, deposit back, what the mail pays), dated by when it was sent; the same mail read again isn't counted twice, an identical later sale is | **Verified** 2026-12-16 (Fookie: 11 sale mails read in one visit, each matching its post's item, count and price; net = buyout − 5% cut + deposit back, every item ID found, none unsure) | Confirmed in game: `GetInboxInvoiceInfo` exists and AH mail lasts 30 days. A buyer invoice had buyout = 1 (a flag), so the amount is the larger of bid and buyout. Item IDs come from the name cache |
| Desktop app: every entry archived in `midas.sqlite` (table `ledger`), so the history outlives the addon's 5000-entry cap; a **Ledger** page with spent / deposits / received / net tiles, money per day and per item, and the newest 200 entries (step 2) | Archiving **Verified** 2026-12-16 (the installed app archived the 11 sales by itself after a `/reload`); the page itself Simulated | Checked on the real files (Wooker's buy and post archived and shown). Net is money in minus money out: items still held count as spent |
| Desktop app: **what you paid** (step 3): reagents you hold (bags, bank, mail) are matched to your newest recorded buys; recipes show "On your stock" (profit today with those reagents at what you paid), "You paid" per reagent, and the queue a "Profit on your stock" | Simulated | Only this character's buys count; units without a recorded buy use today's price. Fookie has no recorded buys yet |

### Safety rules built in
- A purchase is always two clicks (Buy, Confirm) and shows the final total and "% of market" first.
- Posting below the vendor price, or far below market, always asks for confirmation.
- Protected game calls (buy/post) are made as the very first thing a click does; see
  [CLIENT-NOTES.md](CLIENT-NOTES.md) for why this matters.

## Known gaps
- Single-auction (non-stackable) **buying** uses `PlaceBid` and has never been tried in game.
- Posting is one item at a time; no bulk "post everything in this group".
- The "Lowest" figure is the single cheapest listing, not quantity-weighted ("what would 20 cost").
- Item names are only available once the client has loaded them (trickled in the background), so name search
  improves over the first minutes.
- No tracking of other characters, sales history or crafting yet (see roadmap).

## Roadmap / ideas
Roughly in the order they would be most useful. None of these are built.

1. **Cancel + repost undercut auctions**: advice and Cancel work (My auctions, verified); the repost step is built
   (verified in game 2026-12-15). Later: take cancelled items from the mailbox for you (with roadmap item 6, mailing).
2. **Group operations / bulk posting**: attach posting rules (undercut, min/max price, duration, stack size) to a
   group and post it item by item with one click each.
3. **Character portal** (below). The market-data half exists (the app and `tools/portal.py`); the addon's snapshot
   module is verified in game (step 6a) and the app's Characters page is built (step 6b, #18), as is the Ledger page
   (step 7, #19) and the Crafting page (step 8, #20).
4. **Ledger**: record sales and purchases (mail and AH events) into the database; profit per day and per item.
   All three steps are built (recording, the Ledger page, crafting cost from what you paid); buys, posts and sales
   are verified in game (#19 closed 2026-12-16).
5. **Crafting profit**: (1) record recipes from the profession window (built, `Crafts.lua`, not yet seen in game);
   (2) record vendor prices while a merchant is open (built, not yet seen in game); (3) a Craft tab (built, seen in game 2026-12-14): cost from
   reagent prices, sale value after the 5% AH cut, profit per craft, sortable; (4) a crafting page in the desktop
   app across all characters (built, #20). The crafting queue is built too (`Queue.lua`).
6. **Mailing**: send items to alts by group, with the mailbox open.
7. **Sniper / alerts**: flag listings far below market during a quick scan. Built (#23, see Scan: Bargains).
8. **Quantity-aware price**: "buying N would cost X each", from the listing ladder. Tooltip lines built (#22, see Tooltips); the Shopping tab's buy box already showed it for live searches. Not yet on the Prices tab.
9. **Price formulas** (TSM-style custom prices such as `min(avgprice*1.2, craftcost)`).
10. **Destroying helper**: milling / prospecting / disenchanting value vs selling.
11. **Charts**: price history graphs per item from the SQLite history.
12. **Offline AH snapshots from Blizzard's web API** (below). Price history keeps growing while the game is closed.
    Planned for after the Rust app is finished.
13. **Best day to buy and sell**: from the price history (samples every 6 h, every scan archived by the desktop app), show each item's typical price by weekday and around the weekly reset, so reagents get bought on cheap days and products posted on dear ones. Needs a few weeks of regular scans first; a chart page in the desktop app.

## Idea: the character half of the portal
Inspired by a friend's TSM Viewer (a local web page showing all of his characters). This is an *idea list*, not a
copy of anything: it is designed from scratch around Midas's own data.

**What it would show**
- **Overview:** total gold across characters, inventory value (priced from Midas's AH data), gold on the AH,
  a card per character (gold, item value, active auctions, professions and skill levels).
- **Gold history** chart per character and in total.
- **Most valuable holdings** across all characters, and an **Inventory** search ("where is my Peacebloom?").
- Later: **Ledger** (sales vs purchases) and **Crafting** pages once those features exist.

**What the addon would need to record** (now built as `Chars.lua`, see "Character snapshots" above):
- A per-character snapshot saved at logout and when the bank, mail or AH are opened:
  `name, realm, class, faction, level, money, time`, item counts for **bags / bank / mail / own auctions**, and
  professions with skill ranks. SavedVariables are account-wide, so one `MidasDB.chars[...]` table can hold all alts.
- A gold history list (sampled on login/logout) per character.
- Data is only as fresh as the last time that character was logged in (and opened its bank/mail).

**What the tool would be**
- New pages in the existing `tools/portal.py` (which already reloads when the game writes the SavedVariables and
  draws charts in plain SVG). It would store the character snapshots in SQLite next to the scan history and price
  items with the newest AH price.

**Rough size:** the addon snapshot is small (one module plus a slash command); the portal pages are a few
hundred lines on top of what exists. "Inventory across alts" (already on the wish list) is the same data and a natural first step.

## Idea: offline auction snapshots from Blizzard's web API
Blizzard's Game Data API serves a snapshot of every auction on an auction house, refreshed about once an hour,
without the game running. It is official and allowed (unlike automating the client). Planned for **after the Rust
app is finished**, as part of it.

**What is known (community reports from late November 2026, not yet in Blizzard's docs; verify first):**
- Forever has no realms in the API. Auction houses sit under **rulesets**, in namespace `dynamic-forever-{region}`:
  `/data/wow/ruleset/{id}/auctions/` lists the houses, and each house has its own items and commodities endpoints.
- The Classic paths (`/data/wow/auctions/commodities`, connected realms) return 404 for Forever.
- Each ruleset lists the same 15 house IDs, and one set is always empty, so the ruleset/house mapping is still unclear.
  Midas's AH key (`6933|1|Alliance`) may map onto these IDs; unconfirmed.
- The Forever item endpoint 404s for many item IDs (43% in one report), so names should fall back to Midas's own
  `names` cache.
- Access needs a free developer client at develop.battle.net (client ID + secret, OAuth "client credentials" flow).
- References: [Forever API notes (wowdb)](http://wowdb.dev/forever-api),
  [Blizzard forum thread](https://us.forums.blizzard.com/en/blizzard/t/wow-forever-api-what-works-so-far-plus-a-ts-client/60334).

**What it would be (in the Rust app):**
1. A probe command that fetches the house index and one house's auctions, and prints what really comes back.
2. A scheduled fetch (hourly) that archives each snapshot into `midas.sqlite` as a scan with `mode = "api"`, so
   charts, trends and market values cover the hours the game was closed.
3. In-game scans stay the source for "right now" prices when buying and posting; the API snapshot is an hour old
   at best.

**Rust it would teach:** HTTP requests (`reqwest`), async code (`tokio`), OAuth tokens, keeping the client
secret out of git (a local config file).
