local _, ns = ...

-- Live search: run a list of items against the open auction house, one query per item, and fold the
-- fresh results into the price DB.
--   "fast": a browse query (exact name) per item -> lowest price + total quantity
--   "full": a per-item search -> every listing (top listings are kept for the tooltip)
-- Queries respect the server's search throttle; each item has a timeout.
local L = {}
ns.Live = L

local TIMEOUT = 10          -- seconds to wait for one item's results
local THROTTLE_WAIT = 30    -- seconds to wait for the search throttle before giving up on an item
local MAX_LISTINGS = 15     -- listings stored per item in full mode
local MAX_READ = 40         -- listings read per item in full mode

local state = { active = false, token = 0 }

function L.IsActive() return state.active end

---------------------------------------------------------------------------
-- pure helpers (unit tested)
---------------------------------------------------------------------------
-- Lowest price and total quantity from a browse result list, for one item id (all variants combined).
function L.SummarizeBrowse(results, itemID)
  local min, qty
  for _, r in ipairs(results or {}) do
    if r.itemKey and r.itemKey.itemID == itemID and r.minPrice and r.minPrice > 0 then
      if not min or r.minPrice < min then min = r.minPrice end
      qty = (qty or 0) + (r.totalQuantity or 0)
    end
  end
  return min, qty
end

-- listings: array of { p = unit price, q = quantity, o = owner } -> lowest price, summed quantity
function L.SummarizeListings(listings)
  local min, qty = nil, 0
  for _, l in ipairs(listings) do
    if l.p and l.p > 0 and (not min or l.p < min) then min = l.p end
    qty = qty + (l.q or 0)
  end
  return min, qty
end

---------------------------------------------------------------------------
-- runner
---------------------------------------------------------------------------
local nextItem, finishRun

local function progress(text, clear)
  local frac = state.total and state.total > 0 and (state.idx - 1) / state.total or 0
  if clear then ns.Progress(nil, nil, true) else ns.Progress(frac, text) end
  if L.OnProgress then L.OnProgress(frac, text, clear) end
  if state.opts and state.opts.onProgress then state.opts.onProgress(frac, text, clear) end   -- the caller's own
end

local function record(id, min, qty, listings, kind)
  local now = time()
  if min then
    local row = { min, qty or 0, listings and #listings or 0 }
    state.results[id] = row
    if listings then ns.SetListings(state.ahKey, id, listings, now, kind) end
    ns.UpdatePrices(state.ahKey, { [id] = row }, now)
    state.stats.updated = state.stats.updated + 1
  else
    ns.MarkNoListings(state.ahKey, id, now)
    state.stats.soldOut = state.stats.soldOut + 1
  end
end

local function advance(tok, delay)
  if tok ~= state.token then return end
  state.idx = state.idx + 1
  state.waiting = nil
  C_Timer.After(delay or 0.15, function() nextItem(tok) end)
end

-- Small capped log of items that didn't get an answer, so a "no listings" in Shopping can be explained from
-- the saved data (MidasDB.liveLog).
function L.Log(msg)
  MidasDB.liveLog = MidasDB.liveLog or {}
  table.insert(MidasDB.liveLog, date("%m-%d %H:%M:%S ") .. msg)
  while #MidasDB.liveLog > 40 do table.remove(MidasDB.liveLog, 1) end
end

-- One item got no usable answer: count it, remember it (for the retry and for the caller), and log why.
local function markFailed(id, why)
  state.stats.failed = state.stats.failed + 1
  state.failedIds[#state.failedIds + 1] = id
  L.Log(("item %s (%s): %s"):format(tostring(id), ns.ItemName(id) or "?", why))
end

local function fail(tok, w)
  if tok ~= state.token or state.waiting ~= w then return end
  markFailed(w.id, ("no answer within %ds"):format(TIMEOUT))
  advance(tok)
end

function nextItem(tok)
  if not state.active or tok ~= state.token then return end
  if state.idx > state.total then
    -- opts.retry: give every failed item one more try at the end (a busy server often answers the second time)
    if state.opts.retry and not state.retried and #state.failedIds > 0 then
      state.retried = true
      local again = state.failedIds
      state.failedIds = {}
      state.stats.failed = state.stats.failed - #again
      for _, id in ipairs(again) do state.queue[#state.queue + 1] = id end
      state.total = #state.queue
      L.Log(("retrying %d item(s)"):format(#again))
      return C_Timer.After(1, function() nextItem(tok) end)
    end
    return finishRun(tok)
  end
  if not ns.IsAHOpen() then return L.Cancel("the auction house closed") end

  local id = state.queue[state.idx]
  if not C_AuctionHouse.IsThrottledMessageSystemReady() then
    state.throttleSince = state.throttleSince or GetTime()
    if GetTime() - state.throttleSince > THROTTLE_WAIT then
      state.throttleSince = nil
      markFailed(id, ("the server's search throttle stayed busy for %ds"):format(THROTTLE_WAIT))
      return advance(tok, 0)
    end
    return C_Timer.After(0.3, function() nextItem(tok) end)
  end
  state.throttleSince = nil

  local name = ns.ItemName(id)
  local w = { id = id, sentAt = GetTime(), kind = (state.mode == "fast") and "browse" or "search" }
  if w.kind == "browse" then
    if not name then
      state.stats.skipped = state.stats.skipped + 1
      return advance(tok, 0)
    end
    state.waiting = w
    progress(("Live search (fast) %d/%d: %s"):format(state.idx, state.total, name))
    C_AuctionHouse.SendBrowseQuery({
      searchString = name,
      sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } },
      filters = { Enum.AuctionHouseFilter.ExactMatch },
      itemClassFilters = {},
    })
  else
    state.waiting = w
    progress(("Live search (full) %d/%d: %s"):format(state.idx, state.total, name or ("item:" .. id)))
    C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(id),
      { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }, true)
  end
  C_Timer.After(TIMEOUT, function() fail(tok, w) end)
end

function finishRun(tok)
  if tok ~= state.token then return end
  state.active = false
  local n = 0
  for _ in pairs(state.results) do n = n + 1 end
  local quiet = state.opts and state.opts.quiet
  if n > 0 and not quiet then   -- keep a snapshot so the SQLite ingest can store live results too
    MidasDB.scans = MidasDB.scans or {}
    table.insert(MidasDB.scans, { time = time(), realm = state.ahKey, ctx = MidasDB.lastCtx, rows = n,
      mode = "live-" .. state.mode, items = state.results })
    while #MidasDB.scans > 12 do table.remove(MidasDB.scans, 1) end
  end
  local s = state.stats
  progress(nil, true)
  local secs = math.floor(GetTime() - state.startedAt)
  if not quiet then
    ns.Print(("Live search done in %ds: %d updated, %d sold out, %d skipped (name not loaded), %d failed."):format(
      secs, s.updated, s.soldOut, s.skipped, s.failed))
  end
  if ns.OnPricesChanged then ns.OnPricesChanged() end
  if ns.OnGroupsChanged then ns.OnGroupsChanged() end
  s.failedIds = state.failedIds   -- the items that still failed, for the caller to show
  if state.opts and state.opts.onDone then state.opts.onDone(s, false) end
end

function L.Cancel(reason)
  if not state.active then return end
  state.active = false
  state.token = state.token + 1
  progress(nil, true)
  if not (state.opts and state.opts.quiet) then ns.Print("Live search stopped" .. (reason and (": " .. reason) or ".")) end
  if ns.OnGroupsChanged then ns.OnGroupsChanged() end
  if state.opts and state.opts.onDone then state.opts.onDone(state.stats, true) end
end

-- Search this item next, if it's still waiting in the running search's queue (Shopping: the item you clicked).
-- The item being searched right now finishes first. Returns true if it moved.
function L.Prioritize(id)
  if not state.active then return false end
  for i = state.idx + 1, #state.queue do
    if state.queue[i] == id then
      if i == state.idx + 1 then return true end
      table.remove(state.queue, i)
      table.insert(state.queue, state.idx + 1, id)
      return true
    end
  end
  return false
end

-- ids: item ids to search; mode: "fast" or "full"
function L.Start(ids, mode, opts)
  if state.active then return ns.Print("a live search is already running") end
  if not ns.IsAHOpen() then return ns.Print("open the auction house first") end
  if ns.IsScanning() then return ns.Print("a scan is running; wait for it to finish") end
  if #ids == 0 then return ns.Print("nothing to search") end
  local api = C_AuctionHouse
  if not (api.SendBrowseQuery and api.SendSearchQuery and api.MakeItemKey and api.IsThrottledMessageSystemReady) then
    return ns.Print("this client is missing the auction house search calls")
  end
  MidasDB.lastCtx = ns.Context()
  ns.PruneListings(3 * 86400)
  state.token = state.token + 1
  state.active = true
  state.opts = opts or {}
  state.mode = (mode == "full") and "full" or "fast"
  state.queue = {}   -- a copy: a retry appends to it, and the caller's list must not change
  for i, id in ipairs(ids) do state.queue[i] = id end
  state.idx, state.total = 1, #ids
  state.ahKey = ns.RealmKey()
  state.results = {}
  state.stats = { updated = 0, soldOut = 0, skipped = 0, failed = 0 }
  state.failedIds, state.retried = {}, false
  state.startedAt = GetTime()
  state.waiting, state.throttleSince = nil, nil
  nextItem(state.token)
end

---------------------------------------------------------------------------
-- result events
---------------------------------------------------------------------------
local function evaluateBrowse(tok, w)
  if tok ~= state.token or state.waiting ~= w then return end
  w.evalScheduled = false
  local min, qty = L.SummarizeBrowse(C_AuctionHouse.GetBrowseResults(), w.id)
  if min then
    record(w.id, min, qty)
    advance(tok)
  elseif C_AuctionHouse.HasFullBrowseResults() then
    local age = GetTime() - w.sentAt
    if age > 1.0 then
      -- A browse-by-name query that finds nothing is NOT proof the item is sold out (the name match can
      -- miss), so count it as a failed lookup and leave the stored price data alone.
      markFailed(w.id, "the browse-by-name search found nothing")
      advance(tok)
    else                  -- too early to trust an empty list (it could be the previous query's); look again shortly
      w.evalScheduled = true
      C_Timer.After(1.05 - age, function() evaluateBrowse(tok, w) end)
    end
  end                     -- otherwise keep waiting; the timeout covers it
end

local function onBrowse()
  local w = state.waiting
  if not (state.active and w and w.kind == "browse") or w.evalScheduled then return end
  w.evalScheduled = true
  local tok = state.token
  C_Timer.After(0.5, function() evaluateBrowse(tok, w) end)
end

local function onCommodity(itemID)
  local w = state.waiting
  if not (state.active and w and w.kind == "search" and w.id == itemID) then return end
  local list = {}
  local n = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
  for i = 1, math.min(n, MAX_READ) do
    local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if info then
      list[#list + 1] = { p = info.unitPrice, q = info.quantity, o = info.ownerName or (info.owners and info.owners[1]) or "?" }
    end
  end
  local min, qty = L.SummarizeListings(list)
  local total = C_AuctionHouse.GetCommoditySearchResultsQuantity and C_AuctionHouse.GetCommoditySearchResultsQuantity(itemID)
  while #list > MAX_LISTINGS do table.remove(list) end
  record(itemID, min, total or qty, min and list or nil, "commodity")
  advance(state.token)
end

local function onItemSearch(itemKey)
  local w = state.waiting
  if not (state.active and w and w.kind == "search" and itemKey and itemKey.itemID == w.id) then return end
  local list = {}
  local n = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
  for i = 1, math.min(n, MAX_READ) do
    local info = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    if info and info.buyoutAmount and info.buyoutAmount > 0 then
      list[#list + 1] = { p = info.buyoutAmount, q = info.quantity or 1, o = (info.owners and info.owners[1]) or "?", a = info.auctionID }
    end
  end
  local min, qty = L.SummarizeListings(list)
  while #list > MAX_LISTINGS do table.remove(list) end
  record(w.id, min, qty, min and list or nil, "item")
  advance(state.token)
end

local f = CreateFrame("Frame")
for _, ev in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
    "AUCTION_HOUSE_BROWSE_FAILURE", "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
    "AUCTION_HOUSE_CLOSED" }) do
  pcall(f.RegisterEvent, f, ev)   -- an event unknown to this client must not break loading
end
f:SetScript("OnEvent", function(_, event, arg1)
  if event == "AUCTION_HOUSE_CLOSED" then
    L.Cancel("the auction house closed")
  elseif event == "AUCTION_HOUSE_BROWSE_FAILURE" then
    local w = state.waiting
    if state.active and w then fail(state.token, w) end
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    onCommodity(arg1)
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    onItemSearch(arg1)
  else
    onBrowse()
  end
end)
