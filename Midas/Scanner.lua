local _, ns = ...

-- Full-AH scan via C_AuctionHouse.ReplicateItems (throttled server side, AH must be open).
-- Aggregates per itemID and stores a compact snapshot in MidasDB.scans.
local MAX_SCANS_IN_GAME = 12   -- the ingest script keeps full history outside the game
local CHUNK = 1500
local DEPTH_CHUNK = 400   -- items per frame when working out what buying several costs (sorting each one's auctions)

-- Always recorded in MidasDB.log and shown in the UI status line. Printed to chat only when
-- `important` is true or /midas debug is on.
local function log(msg, important)
  MidasDB.log = MidasDB.log or {}
  table.insert(MidasDB.log, date("%H:%M:%S ") .. msg)
  if ns.OnLog then ns.OnLog(msg) end
  while #MidasDB.log > 60 do table.remove(MidasDB.log, 1) end
  if important or ns.S("chatDebug") then ns.Print(msg) end
end

-- frac: 0..1 or nil for "unknown"; clear = true hides the bar. Consumed by the UI.
function ns.Progress(frac, text, clear)
  if ns.OnProgress then ns.OnProgress(frac, text, clear) end
end

local frame = CreateFrame("Frame")
local ahOpen, scanning, processing = false, false, false
local scanToken = 0

-- Capture everything that might identify WHICH auction house this is (faction vs neutral, ruleset).
local npcGuid
local function context()
  local c = {
    zone = GetRealZoneText and GetRealZoneText() or "", subzone = GetSubZoneText and GetSubZoneText() or "",
    faction = UnitFactionGroup("player") or "", realm = GetRealmName() or "",
    server = (UnitGUID("player") or ""):match("^Player%-(%d+)%-"),
    normRealm = GetNormalizedRealmName and GetNormalizedRealmName() or "", npc = npcGuid or "",
  }
  if C_AuctionHouse.GetAuctionHouseFaction then
    local ok, v = pcall(C_AuctionHouse.GetAuctionHouseFaction)
    c.ahFaction = ok and tostring(v) or "err"
  end
  for _, name in ipairs({ "C_GameRules", "C_Seasons", "C_RealmInfo" }) do
    local t = _G[name]
    if type(t) == "table" then
      c[name] = {}
      for fn, f in pairs(t) do
        if type(f) == "function" and fn:find("^Get") and not fn:find("Texture") then
          local ok, a, b = pcall(f)
          if ok and (type(a) ~= "table") then c[name][fn] = tostring(a) .. (b ~= nil and (", " .. tostring(b)) or "") end
        end
      end
    end
  end
  return c
end
-- AH identity: serverID (from the auctioneer GUID) | game mode | Neutral or faction.
-- No API reports faction-vs-neutral, so neutral AHs are recognised by location.
local NEUTRAL = { ["Tanaris"] = true, ["Winterspring"] = true, ["Booty Bay"] = true }
function ns.RealmKeyFor(c)
  c = c or {}
  -- NOTE: the server field inside an NPC GUID is a layer id, not the realm; use the player's GUID.
  local server = c.server or MidasDB.serverID or "?"
  if server ~= "?" then MidasDB.serverID = server end
  local mode = c.C_GameRules and c.C_GameRules.GetActiveGameMode or "?"
  local neutral = NEUTRAL[c.zone or ""] or NEUTRAL[c.subzone or ""]
  return server .. "|" .. mode .. "|" .. (neutral and "Neutral" or (c.faction or "?"))
end
function ns.RealmKey() return ns.RealmKeyFor(MidasDB.lastCtx) end

local function finish(agg, total, sample, mode)
  local items = {}
  for id, a in pairs(agg) do
    -- [1]=lowest unit buyout (copper), [2]=total quantity, [3]=number of auctions
    items[id] = { a.min, a.qty, a.n }
  end
  MidasDB.scans = MidasDB.scans or {}
  table.insert(MidasDB.scans, { time = time(), realm = ns.RealmKey(), ctx = MidasDB.lastCtx, rows = total, mode = mode or "full", items = items })
  while #MidasDB.scans > MAX_SCANS_IN_GAME do table.remove(MidasDB.scans, 1) end
  MidasDB.lastRawSample = sample  -- to verify how buyoutPrice relates to count
  scanning, processing = false, false
  if mode == "full" then MidasDB.lastFullScan = time() end
  -- Bargains first: against the market value from before this scan's prices go in. A failure here must not
  -- lose the scan, so it's wrapped.
  local bargains
  if ns.FindBargains and (ns.S("snipePct") or 0) > 0 then
    local bkey = ns.RealmKey()
    local ok, list = pcall(ns.FindBargains, items, MidasDB.prices and MidasDB.prices[bkey], ns.S("snipePct"))
    if ok then
      bargains = list
      MidasDB.bargains = MidasDB.bargains or {}
      MidasDB.bargains[bkey] = { t = time(), mode = mode or "full", pct = ns.S("snipePct"), list = list }
    else
      log("couldn't look for bargains: " .. tostring(list))
    end
  end
  ns.UpdatePrices(ns.RealmKey(), items, time())
  MidasDB.lastScan = MidasDB.lastScan or {}
  local key = ns.RealmKey()
  MidasDB.lastScan[key] = MidasDB.lastScan[key] or {}
  MidasDB.lastScan[key][mode or "full"] = time()
  MidasDB.lastScan[key].zone = (MidasDB.lastCtx and MidasDB.lastCtx.zone) or nil
  if mode == "quick" then MidasDB.lastScan[key].quickRows = total end
  ns.Progress(1, nil, true)
  if ns.OnScanDone then ns.OnScanDone(key, mode or "full") end
  log(("%s scan done: %d auctions, %d distinct items."):format(mode or "full", total, ns.CountKeys(items)), true)
  if bargains and #bargains > 0 then
    log(("%d bargain%s at least %d%% under market value: see the Scan tab."):format(#bargains,
      #bargains == 1 and "" or "s", ns.S("snipePct")), true)
  end
end

function ns.CountKeys(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- After a full scan: what buying 1 / 5 / 20 / 100 costs each, per item (ns.DepthOf), a few hundred items per
-- frame so the game doesn't freeze. Then `done`, which saves the scan. A failure here is logged and skips the
-- depth only: it must never lose the scan.
local function depthPass(agg, done)
  local ids = {}
  for id, a in pairs(agg) do
    if a.p and a.qty >= ns.DEPTH_N[2] then ids[#ids + 1] = id else a.p, a.c = nil, nil end
  end
  local depth, j = {}, 0
  local function step()
    local ok, err = pcall(function()
      local stop = math.min(j + DEPTH_CHUNK, #ids)
      while j < stop do
        j = j + 1
        local a = agg[ids[j]]
        depth[ids[j]] = ns.DepthOf(a.p, a.c)
        a.p, a.c = nil, nil   -- free the per-auction lists as we go
      end
    end)
    if not ok then
      log("couldn't work out buy-several prices: " .. tostring(err))
      depth, j = nil, #ids
    end
    if j < #ids then
      ns.Progress(j / #ids, ("Working out what buying several costs: %d%%"):format(math.floor(j / #ids * 100)))
      C_Timer.After(0, step)
    else
      if depth then ns.SetDepth(ns.RealmKey(), depth, time()) end
      done()
    end
  end
  step()
end

local function process()
  local num = C_AuctionHouse.GetNumReplicateItems()
  local agg, sample, i = {}, {}, 0
  log(("processing %d auctions..."):format(num))
  MidasDB.quality = MidasDB.quality or {}
  local qualities = MidasDB.quality
  local function step()
    local ok, err = pcall(function()
    local stop = math.min(i + CHUNK, num)
    while i < stop do
      local name, _, count, quality, _, _, _, minBid, _, buyout, _, _, _, _, _, _, itemID =
        C_AuctionHouse.GetReplicateItemInfo(i)
      i = i + 1
      -- item quality (0 = grey junk), for the bargain list; the quick scan's browse results don't carry it
      if itemID and type(quality) == "number" and qualities[itemID] == nil then qualities[itemID] = quality end
      if itemID and buyout and buyout > 0 and count and count > 0 then
        if #sample < 40 then sample[#sample + 1] = { itemID, name, count, minBid, buyout } end
        local unit = buyout / count
        local a = agg[itemID]
        if not a then a = { min = unit, qty = 0, n = 0, p = {}, c = {} }; agg[itemID] = a end
        if unit < a.min then a.min = unit end
        a.qty = a.qty + count
        a.n = a.n + 1
        a.p[a.n], a.c[a.n] = unit, count   -- every auction, for what buying several costs (depthPass)
      end
    end
    if i < num then
      ns.Progress(i / num, ("Processing auctions: %d%%"):format(math.floor(i / num * 100)))
      C_Timer.After(0, step)
    elseif ns.DepthOf then
      depthPass(agg, function() finish(agg, num, sample, "full") end)
    else
      finish(agg, num, sample, "full")
    end
    end)
    if not ok then scanning, processing = false, false; log("ERROR at row " .. i .. ": " .. tostring(err), true) end
  end
  step()
end

function ns.StartScan()
  if not ahOpen then return ns.Print("open the auction house first") end
  if scanning then return ns.Print("scan already running") end
  if ns.Live and ns.Live.IsActive() then return ns.Print("a live group search is running; cancel it first") end
  scanning, processing = true, false
  MidasDB.lastCtx = context()
  local ago = MidasDB.lastFullScan and (time() - MidasDB.lastFullScan)
  if ago and ago < 900 then
    log(("last full scan was %d min %d s ago; cooldown (~15 min) may still apply, trying anyway..."):format(math.floor(ago / 60), ago % 60))
  else
    log("requesting full scan...")
  end
  scanToken = (scanToken or 0) + 1
  local token = scanToken   -- stale timers from an earlier scan must not touch this one
  C_AuctionHouse.ReplicateItems()
  C_Timer.After(5, function()
    if token == scanToken and scanning and not processing then log("still waiting for the server...") end
  end)
  C_Timer.After(20, function()
    if token == scanToken and scanning and not processing then
      log("no answer after 20s. Still listening; this is either a slow server or the cooldown (~15 min).")
    end
  end)
  C_Timer.After(180, function()
    if token == scanToken and scanning and not processing then
      scanning = false
      log("no answer after 3 min: giving up. Try again later, or use /midas quick.", true)
    end
  end)
end

-- Quick scan: browse query, one row per item (lowest price + total quantity).
-- Uses the normal search throttle instead of the ~15 min replicate cooldown.
local browse = { active = false, lastProgress = 0 }

local function browseFinish()
  local results = C_AuctionHouse.GetBrowseResults() or {}
  local agg, total = {}, 0
  for _, r in ipairs(results) do
    local id = r.itemKey and r.itemKey.itemID
    if id and r.minPrice and r.minPrice > 0 then
      total = total + 1
      local a = agg[id]
      if not a then a = { min = r.minPrice, qty = 0, n = 0 }; agg[id] = a end
      if r.minPrice < a.min then a.min = r.minPrice end
      a.qty = a.qty + (r.totalQuantity or 0)
    end
  end
  browse.active = false
  MidasDB.lastBrowseSample = { results[1] and { results[1].itemKey, results[1].minPrice, results[1].totalQuantity } or nil }
  finish(agg, total, MidasDB.lastRawSample, "quick")
end

local function browseHasMore()
  if C_AuctionHouse.HasMoreBrowseResults then return C_AuctionHouse.HasMoreBrowseResults() end
  return not C_AuctionHouse.HasFullBrowseResults()
end

local function browseRequestMore()
  if not browse.active then return end
  browse.lastProgress = GetTime()
  if browseHasMore() then
    local n = #(C_AuctionHouse.GetBrowseResults() or {})
    local ls = MidasDB.lastScan and MidasDB.lastScan[ns.RealmKey()]
    local expected = ls and ls.quickRows
    local estimated = false
    if not (expected and expected > 0) then
      -- no earlier quick scan of this AH: estimate from the item count (about 3.9 browse rows per item seen so far)
      local db = MidasDB.prices and MidasDB.prices[ns.RealmKey()]
      local items = 0
      if db then for _ in pairs(db) do items = items + 1 end end
      if items > 0 then expected = math.floor(items * 3.85); estimated = true end
    end
    if expected and expected > 0 then
      local frac = math.min(0.99, n / expected)
      ns.Progress(frac, ("Quick scan: %d%%  (%d of ~%d items%s)"):format(math.floor(frac * 100), n, expected, estimated and ", rough estimate" or ""))
    else
      ns.Progress(nil, ("Quick scan: %d items so far..."):format(n))
    end
    if C_AuctionHouse.IsThrottledMessageSystemReady() then
      browse.throttleShown = false
      C_AuctionHouse.RequestMoreBrowseResults()
    elseif not browse.throttleShown then
      browse.throttleShown = true   -- say it once per throttle, not on every event
      log("search is throttled by the server, waiting...")
    end -- AUCTION_HOUSE_THROTTLED_SYSTEM_READY will call us again
  else
    browse.active = false
    C_Timer.After(0.3, browseFinish)
  end
end

local function browseWatchdog()
  if not browse.active then return end
  if GetTime() - browse.lastProgress > 15 then
    browse.active = false
    ns.Progress(nil, nil, true)
    log("quick scan timed out (no progress for 15s)", true)
  else
    C_Timer.After(3, browseWatchdog)
  end
end

function ns.StartQuickScan()
  if not ahOpen then return ns.Print("open the auction house first") end
  if scanning or browse.active then return ns.Print("a scan is already running") end
  if ns.Live and ns.Live.IsActive() then return ns.Print("a live group search is running; cancel it first") end
  local missing = {}
  for _, fn in ipairs({ "SendBrowseQuery", "GetBrowseResults", "RequestMoreBrowseResults", "IsThrottledMessageSystemReady" }) do
    if type(C_AuctionHouse[fn]) ~= "function" then missing[#missing + 1] = fn end
  end
  if not (C_AuctionHouse.HasMoreBrowseResults or C_AuctionHouse.HasFullBrowseResults) then
    missing[#missing + 1] = "HasFullBrowseResults/HasMoreBrowseResults"
  end
  if #missing > 0 then
    local names = {}
    for k, v in pairs(C_AuctionHouse) do if type(v) == "function" and (k:find("Browse") or k:find("Throttl")) then names[#names + 1] = k end end
    table.sort(names)
    MidasDB.browseFunctions = names
    return log("quick scan unavailable, missing: " .. table.concat(missing, ", "), true)
  end
  browse.active, browse.lastProgress = true, GetTime()
  MidasDB.lastCtx = context()
  log("requesting quick scan (browse)...")
  local sorts = {}
  if Enum and Enum.AuctionHouseSortOrder then sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } } end
  C_AuctionHouse.SendBrowseQuery({ searchString = "", sorts = sorts, filters = {}, itemClassFilters = {} })
  C_Timer.After(3, browseWatchdog)
end

frame:RegisterEvent("AUCTION_HOUSE_SHOW")
frame:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
frame:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED")
frame:RegisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
frame:RegisterEvent("AUCTION_HOUSE_CLOSED")
frame:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
local QUIET = { REPLICATE_ITEM_LIST_UPDATE = true, AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = true,
  AUCTION_HOUSE_BROWSE_RESULTS_ADDED = true, AUCTION_HOUSE_THROTTLED_SYSTEM_READY = true }
frame:SetScript("OnEvent", function(_, event)
  if not QUIET[event] then log("event " .. event) end
  if browse.active and (event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED"
      or event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY") then
    browseRequestMore()
  end
  if event == "AUCTION_HOUSE_SHOW" then ahOpen = true; npcGuid = UnitGUID("npc")
  elseif event == "AUCTION_HOUSE_CLOSED" then ahOpen = false; scanning, processing, browse.active = false, false, false
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" and scanning and not processing then
    processing = true            -- the event fires repeatedly; only run one pass
    C_Timer.After(1, process)    -- let the data settle first
  end
end)

function ns.Context() return context() end
function ns.CurrentAHKey() return ns.RealmKeyFor(context()) end
function ns.IsAHOpen() return ahOpen end
function ns.IsScanning() return scanning or browse.active end
