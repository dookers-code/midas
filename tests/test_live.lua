-- Run with: lua5.1 tests/test_live.lua   (from the repo root)
-- Simulates the live search runner with a fake clock and a fake auction house.
local ns = {}
local clock, timers = 0, {}
_G.GetTime = function() return clock end
_G.time = function() return 1700000000 + math.floor(clock) end
_G.C_Timer = { After = function(delay, fn) timers[#timers + 1] = { at = clock + delay, fn = fn } end }
local function pump(untilTime)
  while true do
    local idx, best
    for i, t in ipairs(timers) do if not best or t.at < best.at then idx, best = i, t end end
    if not best or best.at > untilTime then break end
    table.remove(timers, idx)
    clock = best.at
    best.fn()
  end
  clock = untilTime
end

local frames = {}
_G.CreateFrame = function()
  local f = { events = {} }
  f.RegisterEvent = function(self, ev) self.events[ev] = true end
  f.SetScript = function(self, name, fn) self.scripts = self.scripts or {}; self.scripts[name] = fn end
  frames[#frames + 1] = f
  return f
end
_G.UnitGUID = function() return nil end
_G.date = os.date
_G.MidasDB = { names = { [1] = "Peacebloom", [2] = "Silverleaf", [4] = "Mageroyal" } }
_G.Enum = { AuctionHouseSortOrder = { Price = 0 }, AuctionHouseFilter = { ExactMatch = 5 } }

local printed = {}
ns.Print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
ns.Progress = function() end
ns.IsAHOpen = function() return true end
ns.IsScanning = function() return false end
ns.Context = function() return {} end
ns.RealmKey = function() return "ah1" end
ns.ItemName = function(id) return MidasDB.names[id] end

local function load(path) assert(loadfile(path))("Midas", ns) end
load("Midas/Prices.lua")
load("Midas/LiveSearch.lua")
local L = ns.Live
local liveFrame = frames[#frames]
local function fire(event, arg) liveFrame.scripts.OnEvent(liveFrame, event, arg) end

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- pure helpers
local mn, q = L.SummarizeBrowse({
  { itemKey = { itemID = 1 }, minPrice = 500, totalQuantity = 10 },
  { itemKey = { itemID = 1 }, minPrice = 300, totalQuantity = 5 },
  { itemKey = { itemID = 2 }, minPrice = 1, totalQuantity = 1 },
}, 1)
check("browse summary min/qty", mn == 300 and q == 15)
check("browse summary none", L.SummarizeBrowse({}, 1) == nil)
local m2, q2 = L.SummarizeListings({ { p = 700, q = 3 }, { p = 650, q = 2 }, { p = 0, q = 9 } })
check("listing summary", m2 == 650 and q2 == 14)

-- fake AH
local browseResults, hasFull = {}, true
local commodityListings = {}
local sentQueries = {}
C_AuctionHouse = {
  IsThrottledMessageSystemReady = function() return true end,
  SendBrowseQuery = function(query)
    sentQueries[#sentQueries + 1] = query.searchString
    C_Timer.After(0.2, function()
      browseResults = {}
      if query.searchString == "Peacebloom" then browseResults = { { itemKey = { itemID = 1 }, minPrice = 480, totalQuantity = 321 } } end
      fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    end)
  end,
  GetBrowseResults = function() return browseResults end,
  HasFullBrowseResults = function() return hasFull end,
  MakeItemKey = function(id) return { itemID = id } end,
  SendSearchQuery = function(key)
    sentQueries[#sentQueries + 1] = "search:" .. key.itemID
    if key.itemID == 4 then return end   -- never answers: exercises the timeout
    C_Timer.After(0.3, function() fire("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end)
  end,
  GetNumCommoditySearchResults = function(id) return #(commodityListings[id] or {}) end,
  GetCommoditySearchResultInfo = function(id, i) return commodityListings[id][i] end,
  GetCommoditySearchResultsQuantity = function(id) return 999 end,
}

-- FAST mode: 1 found, 2 no listings, 3 has no cached name, 4 (no name either)
MidasDB.prices = { ah1 = { [2] = { m = 100, q = 5, t = 1700000000, h = { 100 } } } }
L.Start({ 1, 2, 3 }, "fast")
check("active after start", L.IsActive())
pump(30)
check("fast: finished", not L.IsActive())
check("fast: found item stored", MidasDB.prices.ah1[1] and MidasDB.prices.ah1[1].m == 480 and MidasDB.prices.ah1[1].q == 321)
check("fast: no browse match leaves stored data alone (not marked sold out)", MidasDB.prices.ah1[2].m == 100 and MidasDB.prices.ah1[2].q == 5)
check("fast: unnamed item skipped, not queried", #sentQueries == 2 and sentQueries[1] == "Peacebloom" and sentQueries[2] == "Silverleaf")
local last = printed[#printed]
check("fast: summary line", last:find("1 updated, 0 sold out, 1 skipped", 1, true) and last:find("1 failed", 1, true))
local snap = MidasDB.scans and MidasDB.scans[#MidasDB.scans]
check("fast: scan snapshot saved for ingest", snap and snap.mode == "live-fast" and snap.items[1][1] == 480)

-- FULL mode commodity: listings captured; item 4 never answers -> failed by timeout
sentQueries, printed = {}, {}
commodityListings[1] = {
  { unitPrice = 470, quantity = 20, ownerName = "Alice" },
  { unitPrice = 480, quantity = 50, owners = { "Bob" } },
}
L.Start({ 1, 4 }, "full")
pump(clock + 60)
check("full: finished", not L.IsActive())
check("full: price from first listing, total qty from API", MidasDB.prices.ah1[1].m == 470 and MidasDB.prices.ah1[1].q == 999)
local ls = MidasDB.listings and MidasDB.listings.ah1 and MidasDB.listings.ah1[1]
check("full: listings stored with owners", ls and #ls.l == 2 and ls.l[1].o == "Alice" and ls.l[2].o == "Bob" and ls.l[2].p == 480)
check("full: timeout counted as failed", printed[#printed]:find("1 updated, 0 sold out, 0 skipped", 1, true) and printed[#printed]:find("1 failed", 1, true))

-- cancel mid-run and AH close
sentQueries, printed = {}, {}
L.Start({ 1, 2 }, "fast")
check("cancel: active", L.IsActive())
L.Cancel("test")
check("cancel: inactive and stale timers ignored", not L.IsActive())
pump(clock + 60)
check("cancel: no further queries after cancel", #sentQueries <= 1)

-- failures are logged, handed to the caller, and retried once with opts.retry
check("failures are logged with the item and the reason", MidasDB.liveLog and
  MidasDB.liveLog[#MidasDB.liveLog]:find("item 4", 1, true) and MidasDB.liveLog[#MidasDB.liveLog]:find("no answer within", 1, true))

local flaky = { [2] = 1 }       -- item 2 ignores its first search, then answers
commodityListings[2] = { { unitPrice = 900, quantity = 7, ownerName = "Dan" } }
local origSend = C_AuctionHouse.SendSearchQuery
C_AuctionHouse.SendSearchQuery = function(key)
  if flaky[key.itemID] and flaky[key.itemID] > 0 then
    flaky[key.itemID] = flaky[key.itemID] - 1
    sentQueries[#sentQueries + 1] = "search:" .. key.itemID
    return
  end
  return origSend(key)
end
sentQueries, printed = {}, {}
local done
local ids = { 2, 4 }
L.Start(ids, "full", { quiet = true, retry = true, onDone = function(s) done = s end })
pump(clock + 120)
check("retry: a flaky item answers the second time", MidasDB.listings.ah1[2] and MidasDB.listings.ah1[2].l[1].p == 900)
check("retry: each failed item was asked exactly twice", table.concat(sentQueries, ",") == "search:2,search:4,search:2,search:4")
check("retry: only the item that failed twice counts as failed", done and done.failed == 1 and done.updated == 1)
check("retry: the caller is told which item failed", done and #done.failedIds == 1 and done.failedIds[1] == 4)
check("retry: the caller's list is not changed", #ids == 2)

flaky[2] = 1
sentQueries = {}
L.Start({ 2 }, "full", { quiet = true, onDone = function(s) done = s end })
pump(clock + 60)
check("without opts.retry nothing is asked twice", #sentQueries == 1 and done.failed == 1)
C_AuctionHouse.SendSearchQuery = origSend

-- a throttle that never clears: the item fails after the wait, with that reason in the log
local ready = C_AuctionHouse.IsThrottledMessageSystemReady
C_AuctionHouse.IsThrottledMessageSystemReady = function() return false end
L.Start({ 1 }, "full", { quiet = true, onDone = function(s) done = s end })
pump(clock + 120)
check("throttled too long: failed, and the log says so", done.failed == 1 and
  MidasDB.liveLog[#MidasDB.liveLog]:find("throttle stayed busy", 1, true) ~= nil)
C_AuctionHouse.IsThrottledMessageSystemReady = ready

-- busy / guards
L.Start({ 1 }, "fast")
local before = #printed
L.Start({ 2 }, "fast")
check("second start refused while active", printed[#printed]:find("already running", 1, true) and L.IsActive())
L.Cancel()

-- Prioritize: a clicked item still waiting in the queue is searched next; the one in flight finishes first
sentQueries = {}
commodityListings[5], commodityListings[6], commodityListings[7] = {}, {}, {}
L.Start({ 1, 5, 6, 7 }, "full", { quiet = true })
check("prioritize: an item further down moves up", L.Prioritize(7) == true)
check("prioritize: unknown item", L.Prioritize(99) == false)
check("prioritize: the item being searched now isn't moved", L.Prioritize(1) == false)
pump(clock + 60)
check("prioritize: order 1, 7, 5, 6", table.concat(sentQueries, ",") == "search:1,search:7,search:5,search:6")
check("prioritize: nothing running", L.Prioritize(5) == false)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
