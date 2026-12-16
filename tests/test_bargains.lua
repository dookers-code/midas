-- Run with: lua5.1 tests/test_bargains.lua   (from the repo root)
-- Bargains (#23): ns.FindBargains, and a scan that records them against the market value from before it.
local ns = {}
local frames = {}
_G.CreateFrame = function()
  local f = { scripts = {} }
  f.RegisterEvent = function() end
  f.SetScript = function(self, n, fn) self.scripts[n] = fn end
  frames[#frames + 1] = f
  return f
end
local clock = 1700000000
_G.time = function() return clock end
_G.date = function() return "12:00:00 " end
_G.GetTime = function() return clock end
_G.MidasDB = {}
_G.Enum = {}
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function runTimers() while #timers > 0 do table.remove(timers, 1)() end end
_G.UnitFactionGroup = function() return "Alliance" end
_G.GetRealmName = function() return "" end
_G.UnitGUID = function(u) return u == "player" and "Player-6933-00161842" or nil end
_G.GetRealZoneText = function() return "Ironforge" end
_G.C_GameRules = { GetActiveGameMode = function() return 1 end }
local auctions = {}
_G.C_AuctionHouse = {
  ReplicateItems = function() end,
  GetNumReplicateItems = function() return #auctions end,
  GetReplicateItemInfo = function(i)
    local a = auctions[i + 1]
    return "name", nil, a[2], nil, nil, nil, nil, 0, nil, a[3], nil, nil, nil, nil, nil, nil, a[1]
  end,
}

local function load(path) assert(loadfile(path))("Midas", ns) end
load("Midas/Settings.lua"); load("Midas/Prices.lua")
local printed = {}
ns.Print = function(msg) printed[#printed + 1] = msg end
load("Midas/Scanner.lua")
local scanFrame = frames[#frames]

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- FindBargains --------------------------------------------------------------------------------------------
local db = {
  [1] = { m = 1000, h = { 1000, 1000, 1000 } },   -- market value 10s
  [2] = { m = 1000, h = { 1000, 1000, 1000 } },
  [3] = { m = 1000, h = { 1000, 1000 } },         -- only two samples: market value not trusted yet
  [4] = { m = 50, h = { 50, 50, 50 } },           -- worth 50c: not worth the trip
  [5] = { m = 1000, h = { 1000, 1000, 1000 } },
}
local items = { [1] = { 400, 3, 1 }, [2] = { 500, 10, 2 }, [3] = { 100, 1, 1 }, [4] = { 5, 1, 1 }, [5] = { 501, 9, 1 },
  [6] = { 1, 1, 1 } }   -- item 6 has no history at all
local b = ns.FindBargains(items, db, 50)
check("half price or less: items 1 and 2", #b == 2)
check("deepest discount first", b[1] and b[1].id == 1 and b[2].id == 2)
check("fields: price, market value, quantity, share under", b[1].p == 400 and b[1].mv == 1000 and b[1].q == 3
  and math.abs(b[1].off - 0.6) < 1e-9)
check("50% exactly counts", b[2] and b[2].p == 500)
check("off: pct 0", #ns.FindBargains(items, db, 0) == 0)
check("no price DB yet", #ns.FindBargains(items, nil, 50) == 0)
check("a stricter setting", #ns.FindBargains(items, db, 55) == 1)
local many, mdb = {}, {}
for id = 1, 80 do many[id] = { 100, 1, 1 }; mdb[id] = { h = { 1000, 1000, 1000 } } end
check("at most 50 kept", #ns.FindBargains(many, mdb, 50) == ns.BARGAIN_MAX)

-- A full scan records them, against the market value from before the scan --------------------------------
local key = "6933|1|Alliance"
-- Market value 10s from three samples. A new sample of 4s 99c would pull it to about 8s 75c, and 4s 99c is not
-- half of that: so the check must use the value from *before* this scan's sample goes in.
MidasDB.prices = { [key] = { [2447] = { m = 1000, q = 50, t = clock - 86400, h = { 1000, 900, 1100 } } } }
auctions = { { 2447, 5, 2495 }, { 2447, 20, 20000 } }   -- 5 at 4s 99c each: just over 50% under
scanFrame.scripts.OnEvent(scanFrame, "AUCTION_HOUSE_SHOW")
ns.StartScan()
timers = {}
scanFrame.scripts.OnEvent(scanFrame, "REPLICATE_ITEM_LIST_UPDATE")
runTimers()
local saved = MidasDB.bargains and MidasDB.bargains[key]
check("scan: bargains saved under the AH key", saved and saved.t == clock and saved.mode == "full" and saved.pct == 50)
check("scan: the cheap Peacebloom is one", saved and #saved.list == 1 and saved.list[1].id == 2447 and saved.list[1].p == 499)
check("scan: compared with the market value before this scan", saved and saved.list[1].mv == 1000)
check("scan: said so in chat", (function()
  for _, m in ipairs(printed) do if m:find("1 bargain at least 50%", 1, true) then return true end end
end)())
check("scan: prices still updated", MidasDB.prices[key][2447].m == 499)

-- A failure while looking for bargains keeps the scan -------------------------------------------------------
local real = ns.FindBargains
ns.FindBargains = function() error("boom") end
MidasDB.bargains = nil
MidasDB.prices[key][2447].m = 1000
ns.StartScan()
timers = {}
scanFrame.scripts.OnEvent(scanFrame, "REPLICATE_ITEM_LIST_UPDATE")
runTimers()
check("failure: no bargains", MidasDB.bargains == nil)
check("failure: the scan still updated prices", MidasDB.prices[key][2447].m == 499)
ns.FindBargains = real

-- Off in Settings ------------------------------------------------------------------------------------------
MidasDB.settings = { snipePct = 0 }
ns.StartScan()
timers = {}
scanFrame.scripts.OnEvent(scanFrame, "REPLICATE_ITEM_LIST_UPDATE")
runTimers()
check("off: nothing recorded", MidasDB.bargains == nil)

print(("%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
