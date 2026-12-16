-- Run with: lua5.1 tests/test_depth.lua   (from the repo root)
-- What buying several costs (#22): ns.DepthOf, ns.BuyEach, a full scan recording MidasDB.depth, and the tooltip.
local ns = {}
local frames = {}
_G.CreateFrame = function()
  local f = { scripts = {} }
  f.RegisterEvent = function() end
  f.SetScript = function(self, n, fn) self.scripts[n] = fn end
  f.HookScript = function() end
  frames[#frames + 1] = f
  return f
end
local clock = 1700000000
_G.time = function() return clock end
_G.date = function() return "12:00:00 " end
_G.MidasDB = {}
_G.Enum = {}
_G.GameTooltip = { HookScript = function() end }
_G.ItemRefTooltip = { HookScript = function() end }
_G.IsShiftKeyDown = function() return false end
_G.C_Item = { GetItemCount = function() return 0 end }
-- Timers run when the test says so, like frames passing in the game.
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function runTimers()
  local n = 0
  while #timers > 0 and n < 10000 do
    local fn = table.remove(timers, 1)
    fn(); n = n + 1
  end
  return n
end
_G.UnitFactionGroup = function() return "Alliance" end
_G.GetRealmName = function() return "" end
_G.UnitGUID = function(u) return u == "player" and "Player-6933-00161842" or nil end
_G.GetRealZoneText = function() return "Ironforge" end
_G.C_GameRules = { GetActiveGameMode = function() return 1 end }   -- the "1" in the AH key

-- The auction house: a list of { itemID, count, buyout } auctions.
local auctions = {}
_G.C_AuctionHouse = {
  ReplicateItems = function() end,
  GetNumReplicateItems = function() return #auctions end,
  GetReplicateItemInfo = function(i)
    local a = auctions[i + 1]   -- the game counts from 0
    return "name", nil, a[2], nil, nil, nil, nil, 0, nil, a[3], nil, nil, nil, nil, nil, nil, a[1]
  end,
}

local function load(path) assert(loadfile(path))("Midas", ns) end
load("Midas/Settings.lua"); load("Midas/Prices.lua")
ns.Print = function() end
ns.Money = function(c) return ("%dc"):format(math.floor(c + 0.5)) end
load("Midas/Scanner.lua")
local scanFrame = frames[#frames]
load("Midas/Tooltip.lua")

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end
local function same(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do if a[i] ~= b[i] then return false end end
  return true
end

-- DepthOf ------------------------------------------------------------------------------------------------
-- 3 at 10c, 10 at 12c, 200 at 50c, given in no particular order.
local d = ns.DepthOf({ 50, 10, 12 }, { 200, 3, 10 })
-- 1: 10c. 5: 3x10 + 2x12 = 54 -> 10.8 -> 11. 20: 30 + 120 + 7x50 = 500 -> 25. 100: 30 + 120 + 87x50 = 4500 -> 45.
check("DepthOf: cheapest first, averaged and rounded", same(d, { 10, 11, 25, 45 }))
check("DepthOf: 0 where the AH can't fill the amount", same(ns.DepthOf({ 10, 12 }, { 3, 4 }), { 10, 11, 0, 0 }))
check("DepthOf: one big auction fills every amount", same(ns.DepthOf({ 7 }, { 500 }), { 7, 7, 7, 7 }))
check("DepthOf: nothing listed", same(ns.DepthOf({}, {}), { 0, 0, 0, 0 }))
check("DepthOf: other amounts", same(ns.DepthOf({ 10, 20 }, { 1, 1 }, { 1, 2 }), { 10, 15 }))

-- BuyEach: a fresh live ladder first, else the last full scan ---------------------------------------------
local key = "6933|1|Alliance"
MidasDB.depth = { [key] = { t = clock - 600, items = { [2447] = { 5, 6, 9, 14 } } } }
local each, low, src = ns.BuyEach(key, 2447, 20)
check("BuyEach: from the scan", each == 9 and low == 5 and src == "scan")
check("BuyEach: amounts the scan doesn't record", ns.BuyEach(key, 2447, 30) == nil)
MidasDB.listings = { [key] = { [2447] = { t = clock - 60, l = { { p = 4, q = 10 }, { p = 8, q = 30 } } } } }
each, low, src = ns.BuyEach(key, 2447, 20)
check("BuyEach: a live search within the hour wins", each == 6 and low == 4 and src == "live")
each, low, src = ns.BuyEach(key, 2447, 100)
check("BuyEach: the live ladder is too short for 100, so the scan", each == 14 and src == "scan")
MidasDB.listings[key][2447].t = clock - 2 * 3600
each, low, src = ns.BuyEach(key, 2447, 20)
check("BuyEach: a live search two hours old loses to the scan", each == 9 and src == "scan")
check("BuyEach: an unknown item", ns.BuyEach(key, 999, 20) == nil)
MidasDB.listings = nil

-- A full scan records the depth ---------------------------------------------------------------------------
MidasDB.depth = nil
auctions = {}
for _ = 1, 30 do auctions[#auctions + 1] = { 2447, 5, 50 } end   -- 150 Peacebloom at 10c each
auctions[#auctions + 1] = { 2447, 2, 10 }                       -- 2 at 5c
auctions[#auctions + 1] = { 3355, 1, 900 }                      -- a single Wild Steelbloom: too few for depth
for _ = 1, 5000 do auctions[#auctions + 1] = { 4000 + #auctions % 900, 2, 200 } end   -- 900 items with 10+ each: several chunks
scanFrame.scripts.OnEvent(scanFrame, "AUCTION_HOUSE_SHOW")
ns.StartScan()
timers = {}   -- the "still waiting" timers
scanFrame.scripts.OnEvent(scanFrame, "REPLICATE_ITEM_LIST_UPDATE")
local ran = runTimers()
local dp = MidasDB.depth and MidasDB.depth[key]
check("scan: the depth is saved under the AH key", dp ~= nil and dp.t == clock)
-- 2 at 5c, then 10c: 5 -> (10 + 30) / 5 = 8; 20 -> (10 + 180) / 20 = 9.5 -> 10; 100 -> (10 + 980) / 100 = 9.9 -> 10
check("scan: Peacebloom's depth", dp and same(dp.items[2447], { 5, 8, 10, 10 }))
check("scan: no depth for an item with fewer than 5", dp and dp.items[3355] == nil)
check("scan: the scan itself is saved too", MidasDB.prices and MidasDB.prices[key] and MidasDB.prices[key][2447].m == 5)
-- 1 (the settle delay) + 3 more chunks of auctions + 2 more of depth (900 items, 400 a frame); the first chunk
-- of each pass runs at once, not on a timer
check("scan: worked out over several frames", ran == 6)
check("scan: the per-auction lists aren't kept", MidasDB.scans and MidasDB.scans[1].items[2447][4] == nil)

-- A failure while working out depth keeps the scan --------------------------------------------------------
local realDepthOf = ns.DepthOf
ns.DepthOf = function() error("boom") end
MidasDB.depth, MidasDB.prices, MidasDB.scans, MidasDB.lastFullScan = nil, nil, nil, nil
ns.StartScan()
timers = {}
scanFrame.scripts.OnEvent(scanFrame, "REPLICATE_ITEM_LIST_UPDATE")
runTimers()
check("depth failure: no depth", MidasDB.depth == nil)
check("depth failure: the scan is still saved", MidasDB.prices and MidasDB.prices[key] and MidasDB.prices[key][2447] ~= nil)
ns.DepthOf = realDepthOf

-- Tooltip lines -------------------------------------------------------------------------------------------
local function render(id)
  local lines = {}
  local tip = {
    AddLine = function(_, t) lines[#lines + 1] = t end,
    AddDoubleLine = function(_, l, r) lines[#lines + 1] = l .. " | " .. r end,
    Show = function() end,
  }
  ns.AddTooltipLines(tip, id)
  return table.concat(lines, "\n")
end
MidasDB.prices = { [key] = { [2447] = { m = 5, q = 152, t = clock, h = { 5 } } } }
MidasDB.depth = { [key] = { t = clock, items = { [2447] = { 5, 8, 10, 10 } } } }
local text = render(2447)
check("tooltip: buying 20, +100% over the lowest", text:find("Buying 20|r | 10c each  |cffff9933+100%|r", 1, true) ~= nil)
check("tooltip: buying 100", text:find("Buying 100|r | 10c each", 1, true) ~= nil)
MidasDB.depth[key].items[2447] = { 5, 5, 5, 0 }
text = render(2447)
check("tooltip: no line when 20 cost the same as the lowest", not text:find("Buying 20", 1, true))
check("tooltip: no line when the AH can't fill 100", not text:find("Buying 100", 1, true))
MidasDB.depth = nil
check("tooltip: no depth, no lines", not render(2447):find("Buying", 1, true))
MidasDB.depth = { [key] = { t = clock - 3 * 86400, items = { [2447] = { 5, 8, 10, 10 } } } }
check("tooltip: an old scan's line is grey", render(2447):find("|cff999999  Buying 20", 1, true) ~= nil)

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
