# Client notes: verified facts and gotchas

Everything here was learned the hard way, by probing the real client or from logs after something failed. **Each item
cost at least one round of in-game testing**, so please read this before changing code that talks to the auction house.
Items marked *(verified)* were confirmed in the running game.

## The client
- Product `wowf`, version 1.60.1, `## Interface: 16001`. The AH API is the modern **`C_AuctionHouse`** *(verified)*; none of
  the legacy calls (`QueryAuctionItems`, `PostAuction`, `GetAuctionItemInfo`…) exist.
- `GetRealmName()` returns an empty string. The realm/server id comes from the **player GUID**
  (`Player-<serverID>-…`, e.g. 6933) *(verified)*. The server field inside an **NPC GUID is a layer id** and changes
  between visits; never use it as a key *(verified; it once split one AH into several price tables)*.
- Lua is **5.1**: no `//` integer division (this broke the whole addon once), no `goto`/`continue`/bit operators.
  `string.gsub` returns two values; wrap it in parentheses where only the string is wanted. `#` on arrays with holes is unreliable.

## Auction houses
- Faction AHs are shared by every city of the faction; Gadgetzan / Everlook / Booty Bay are one shared Neutral AH *(verified:
  Stormwind ≈ 250k auctions vs Gadgetzan ≈ 46k)*. The AH cut is 5% (faction) / 15% (neutral): an estimate used in the UI.
- **Different server IDs can share one auction house.** Servers 6923 (Wooker) and 6933 (Fookie) give different AH keys
  (`6923|1|Alliance`, `6933|1|Alliance`), but full scans 22 minutes apart had the identical lowest price on 64% of
  2,424 items above 10s, gear at odd prices included (2026-12-15). Treat them as one AH; `midas sync` detects this
  from the scans rather than trusting the key.
- **Full scan**: `ReplicateItems()` has a cooldown of about 15 minutes per AH *(verified: worked at 16 min)*. A second request
  inside the window gets **no answer at all** (no error). The result event `REPLICATE_ITEM_LIST_UPDATE` fires many times,
  so process once, not per event *(verified; handling it per event froze the game)*.
- **Browse**: `HasMoreBrowseResults` does not exist; use `HasFullBrowseResults` (inverted) *(verified)*. A quick scan returns
  about 3.9 item-key rows per distinct item. **Browse by exact name is unreliable** (it "found nothing" for items that were
  listed), so never treat a browse miss as "sold out". Quick and full scans agree within 1% for 98% of items *(verified)*.
- Per-item listings: `SendSearchQuery(C_AuctionHouse.MakeItemKey(id), sorts, true)`, results via
  `COMMODITY_SEARCH_RESULTS_UPDATED(itemID)` or `ITEM_SEARCH_RESULTS_UPDATED(itemKey)`; total quantity from
  `GetCommoditySearchResultsQuantity`. Works for stackable items; gear with variants may need the exact item key.
- Requests are throttled: check `IsThrottledMessageSystemReady()`; `AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED`
  arrives about a second after a post/search.
- `Enum.ItemCommodityStatus`: Unknown 0, Item 1, Commodity 2. `Enum.AuctionHouseSortOrder`: Price 0, Name 1, Level 2, Bid 3,
  Buyout 4, TimeRemaining 5. `Enum.AuctionHouseFilter.ExactMatch` = 5.

## Protected calls (buying, posting, cancelling)
`StartCommoditiesPurchase`, `ConfirmCommoditiesPurchase`, `PlaceBid`, `PostCommodity`, `PostItem` (and presumably
`CancelAuction`) only work as the **direct result of a real click, as the first thing the click handler does**.
- When the buy handler updated state and the interface *before* making the call, the game answered with
  `[ADDON_ACTION_BLOCKED] AddOn 'Midas' tried to call the protected function 'StartCommoditiesPurchase()'` *(verified)*.
  Calling it first fixed it *(verified, with Auctionator both on and off)*.
- So: compute everything beforehand (the Post tab precomputes the post spec while you edit), do **no game queries** between
  the click and the call, and do status updates *after* it. In a confirmation dialog, the accept button's click must make
  the call and hide the dialog afterwards. `tests/test_shop.lua`, `test_post.lua` and `ui_smoke.lua` pin this order.
- Never route these calls through `C_Timer`, events, or slash commands (no hardware event there). Do not try to bypass the protection.
- Purchase flow *(verified)*: `StartCommoditiesPurchase(id, qty)` → `COMMODITY_PRICE_UPDATED(unitPrice, totalPrice)` (or
  `COMMODITY_PRICE_UNAVAILABLE`) → `ConfirmCommoditiesPurchase(id, qty)` → `COMMODITY_PURCHASE_SUCCEEDED` / `FAILED`. A quote buys
  nothing; `CancelCommoditiesPurchase(id)` abandons it.

## Posting *(all verified)*
- A successful post fires **`AUCTION_HOUSE_AUCTION_CREATED`** with the new auction's ID (seen in `postLog`
  2026-12-15). Midas still judges success by the bags (below); this event would be a cleaner signal.
- `PostCommodity` / `PostItem` **return `false` even when the post succeeds** (and when it fails). The return value is
  meaningless. Midas judges success by the items leaving the bags, polling for up to 6 seconds.
- `C_AuctionHouse.GetItemCommodityStatus` takes the **item location** (`ItemLocation:CreateFromBagAndSlot(bag, slot)`), *not* an
  item key (passing a key raises an error). Calling `PostItem` on a commodity (or `PostCommodity` on a single item) is
  **silently ignored**. Stackable materials are commodities even when you hold a single one.
- The duration argument is an **index 1/2/3**, which is 2 / 8 / 24 hours on this ruleset (deposits scale 1:4:12). Hour values
  such as 12 or 48 give nonsense. Midas detects the meaning from the deposits the game itself reports.
- Single items are posted with **bid = buyout** (buyout-only). Commodities take `(location, duration, quantity, unitPrice)`.
- `C_AuctionHouse.IsSellItemValid(location, true)` says whether an item can be auctioned and reports the reason through the
  game's error text (`UI_ERROR_MESSAGE`).
- Deposits come from `CalculateCommodityDeposit(itemID, duration, qty)` / `CalculateItemDeposit(location, duration, qty)`.

## Item data
- `C_Item.GetItemInfoInstant(id)` returns class/subclass immediately (used for categories); item **names load lazily**
  (`C_Item.RequestLoadItemDataByID`, `GET_ITEM_INFO_RECEIVED`), so Midas caches them and trickles requests.
- `C_Item.GetItemInfo(id)`: index 11 is the vendor sell price, index 8 the max stack (some builds return a table).

## Gold and bags (character snapshots)
- On 2026-12-15, `GetMoney()` and the bag containers gave good answers at **every** point Midas reads them:
  `PLAYER_LOGIN`, `PLAYER_ENTERING_WORLD`, `/midas chars` and `PLAYER_LOGOUT` (755g, 31 items in 88 slots each time).
- **Unexplained:** earlier sessions (2026-12-14/15) saved gold 0 in all three samples and an empty bag list, with the
  same read code and no error logged. Not reproduced since. Midas now keeps the last good data when the backpack shows
  0 slots, or when gold reads 0 at login/logout for a character that had gold, and logs it in `charLog` as
  "skipped" / "not loaded, kept". If such a line ever shows up, it records when it happened.

## Mail *(verified 2026-12-15, `probe.invoice`)*
- `GetInboxInvoiceInfo(i)` exists. Returns invoiceType, itemName, playerName, bid, buyout, deposit, consignment,
  moneyDelay, etaHour, etaMin, count, and a boolean. On a **buyer** invoice, `bid` was the price paid (5c) and
  `buyout` was **1**, a flag rather than a price. Midas takes the larger of the two as the amount. A seller
  invoice ("Auction successful") hasn't been seen yet.
- AH mail lasts **30 days**: a fresh mail had `daysLeft` = 29.99995 (a float), so `now - (30 - daysLeft) * 86400`
  is when it was sent.
- **Commodities you buy arrive by mail**, from "Alliance Auction House", subject "Auction won: <item>", with the
  item attached (not straight into the bags).

## Professions *(verified 2026-12-14, `probe.craft` from Alchemy, Cooking, First Aid, Herbalism, Fishing)*
- The modern `C_TradeSkillUI` is the one to use; the classic `GetTradeSkillInfo` / `GetNumTradeSkills` are nil. It only
  answers for the profession whose window is open: `GetAllRecipeIDs()` lists every recipe of it (known or not:
  Alchemy 197, 54 known).
- `GetRecipeInfo(id)`: `name`, `learned`, `recipeID`, `categoryID`, `craftable`, `hyperlink` (an item link of the
  product), `supportsQualities = false`, `relativeDifficulty`, `numSkillUps`, `maxTrivialLevel`.
- `GetRecipeSchematic(id, false)`: `outputItemID`, `quantityMin`/`quantityMax` (1-5 seen, always min = max),
  `reagentSlotSchematics[]` with `reagents[1].itemID`, `quantityRequired`, `required = true` and **`reagentType = 1`**
  for every ordinary reagent. No optional or finishing slots exist in these professions (nothing was skipped).
- `GetBaseProfessionInfo()`: `professionName`, `professionID` (Alchemy 171, Cooking 185, First Aid 129,
  Herbalism 182, Fishing 356), `skillLevel`, `maxSkillLevel`, `isPrimaryProfession`, `expansionName = "Unknown"`.
- Herbalism and Fishing have recipes in this client: housing decor (Greenhouse, Fishing Hut, ...). Recipes also make
  housing furniture (Alchemy Laboratory, Iron Oven).
- `TRADE_SKILL_LIST_UPDATE` keeps firing while a window is open (Cooking was re-read 3 times in 6 s); harmless, since a
  read only replaces the profession's own record.
- **A recipe ID is its craft spell ID** *(verified 2026-12-14)*: crafting 20 Elixir of the Mongoose fired `UNIT_SPELLCAST_SUCCEEDED` with spell ID 17571, the recipe ID, once per craft (`queueLog`). The crafting queue counts down on it.

## UI and game-UI quirks
- Frames with backdrops need `BackdropTemplate`. Edit boxes fire `OnTextChanged` when `SetText` is called (the Post tab relies on it).
- The Blizzard AH frame's tabs are plain buttons chained at the bottom; Midas's tab is its own button and docking is an overlay
  (hooking Blizzard's tab system risks tainting the game's own purchase buttons). Other addons' buttons can sit on top of it,
  so it has a high frame level. Its top edge is anchored so selecting it grows it downward.
- Tooltips do not redraw when Shift is pressed; Midas listens for `MODIFIER_STATE_CHANGED` and calls `RefreshData`.
  **Only on an item tooltip that has Midas's Shift line** *(seen 2026-12, after a client update)*: unit tooltips now
  carry *secret values*, and a `RefreshData` started by addon code makes Blizzard's `GameTooltip_UnitColor` fail with
  "bad argument #1 to 'UnitPlayerControlled' ... Secret values are only allowed during untainted execution", once
  per Shift press (601 BugGrabber entries). `pcall` around it does not help: Blizzard's tooltip code reports the
  error through its own handler. Rule: never redraw, re-set or query a tooltip that may show a unit from addon code.
  The number of tooltip lines must not depend on Shift, or the tooltip jumps.
- Fixed-width money columns can wrap with coin icons; money fields use `SetWordWrap(false)`.
- Auctionator can stay enabled alongside Midas (verified); it adds its own tabs to the same row.

## Troubleshooting
**SavedVariables are only written on `/reload` or logout.** After any test, `/reload` before looking at logs.

**A new file in `Midas.toc` needs a full client restart.** After deploying `Ledger.lua` (2026-12-15), a buy and a
post recorded nothing; after exiting and restarting WoW, both were recorded. `/reload` picks up changes to files
the game already knows, not new entries in the TOC. Code that calls a new module must guard it (`if ns.Ledger then`)
so a missing file fails quietly, and the in-game steps of such a PR must say "restart the game".

Where to look (WSL paths; `<acct>` is your account folder):
- `…/WTF/Account/<acct>/SavedVariables/!BugGrabber.lua`: Lua errors **and `ADDON_ACTION_BLOCKED` entries** with stack traces.
- `…/SavedVariables/Midas.lua`: the `MidasDB` table, including `log` (scans), `shopLog` (purchases), `postLog` (posting;
  a failed post writes a full "details:" inspection line).

Read them from Python with the parser already in the repo:
```bash
python3 - <<'PY'
import sys; sys.path.insert(0, "tools"); import ingest
d = ingest.parse_lua(open("/mnt/d/Blizzard Games/World of Warcraft/_forever_/WTF/Account/<acct>/SavedVariables/Midas.lua").read())["MidasDB"]
for line in d.get("postLog", {}).values(): print(line)
PY
```

| Symptom | Likely cause |
|---|---|
| Whole addon missing / slash command errors | A Lua syntax error; run `luac5.1 -p Midas/*.lua` and check BugGrabber |
| Full scan prints nothing | Still on the ~15 minute cooldown; wait, or use a quick scan |
| Midas button missing on the AH | Another addon's buttons cover it, or the AH frame was not loaded yet; reopen the AH |
| Buy/Post "blocked" popup | The protected call was not the first thing in the click handler; see above |
| Post shows "No confirmation" but the auction exists | Success detection missed it; check `postLog`, and that the item left the bag |
| Prices show "?" names | Item names still loading; wait a minute with the Prices tab open |
| A prior setting seems ignored | Defaults live in `Settings.lua`; only changed values are saved in `MidasDB.settings` |

## Process lessons
- A vague report ("I got an error") is usually solved fastest from the saved logs, not by guessing; add logging before theorising.
- Two wrong early conclusions ("addons can't buy here", "a false return means refused") were corrected only by real logs and by
  making the test stubs behave like the real client. Treat a passing simulation as necessary, not sufficient.
- Ask the game, don't guess: item kind, sellability and duration meaning are all discoverable at runtime.
