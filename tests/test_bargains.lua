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
    return "name", nil, a[2], a[4], nil, nil, nil, 0, nil, a[3], nil, nil, nil, nil, nil, nil, a[1]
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

-- Steady market, crashed market (#23 in game: Craftsman's Writs)
local D = 86400
local tdb = {
  -- steady at 20s for two weeks: one listing at 1s is a bargain
  [30] = { h = { 2000, 2100, 1900, 2000, 2050, 1950 }, ht = { 1 * D, 3 * D, 5 * D, 8 * D, 10 * D, 12 * D } },
  -- 70s for a week, then the crash: 45c lately. 40c is no bargain, the market moved
  [31] = { h = { 7712, 7375, 7232, 6015, 4698, 7097, 5500, 8999, 195, 1500, 1000, 45, 45, 40 },
           ht = { 1 * D, 2 * D, 2.3 * D, 4 * D, 5 * D, 6 * D, 7 * D, 9 * D, 13 * D, 15 * D, 15.2 * D, 16 * D, 16.3 * D, 17 * D } },
  -- steady, but the last three were cheap: 1s now isn't half of "lately"
  [32] = { h = { 2000, 2000, 2000, 2000, 150, 140, 160 }, ht = { 8 * D, 9 * D, 10 * D, 11 * D, 12 * D, 13 * D, 14 * D } },
  -- old samples only (a month ago) and one this week: the newest 3 count
  [33] = { h = { 2000, 2000, 2000, 2000 }, ht = { 1 * D, 2 * D, 3 * D, 30 * D } },
  -- only the "lately" rule decides: market ~16s, lately 11s (not a crash), 8s is half the market but not of lately
  [34] = { h = { 2000, 2000, 2000, 2000, 1100, 1100, 1100 }, ht = { 8 * D, 9 * D, 10 * D, 11 * D, 12 * D, 13 * D, 14 * D } },
  -- only the crash rule decides: market 20s (the 3s samples are outliers), lately 3s, 1s is a third of lately
  [35] = { h = { 2000, 2000, 2000, 2000, 2000, 300, 300, 300 }, ht = { 7 * D, 8 * D, 9 * D, 10 * D, 11 * D, 12 * D, 13 * D, 14 * D } },
}
local tb = ns.FindBargains({ [30] = { 100, 1, 1 }, [31] = { 40, 28, 1 }, [32] = { 100, 3, 1 }, [33] = { 100, 1, 1 },
  [34] = { 800, 1, 1 }, [35] = { 100, 1, 1 } }, tdb, 50)
local found = {}
for _, e in ipairs(tb) do found[e.id] = e end
check("steady market: a cheap listing is a bargain", found[30] ~= nil and found[30].lately == 2000)
check("crashed market: not a bargain", found[31] == nil)
check("cheap lately: not a bargain", found[32] == nil)
check("old samples, newest 3 used: still a bargain", found[33] ~= nil)
check("half the market but not half of lately: not a bargain", found[34] == nil)
check("lately under half the market (a crash): not a bargain, however cheap", found[35] == nil)

-- Grey items (quality 0) are vendor junk, never bargains
local steady = { h = { 2000, 2000, 2000 }, ht = { 10 * D, 11 * D, 12 * D } }
MidasDB.quality = { [40] = 0, [41] = 1 }
local infoCalls = 0
_G.C_Item = { GetItemInfo = function(id)
  infoCalls = infoCalls + 1
  if id == 43 then return "Junk", "link", 0 end   -- not in MidasDB.quality yet: the item cache knows
end }
local qb = ns.FindBargains({ [40] = { 100, 1, 1 }, [41] = { 100, 1, 1 }, [42] = { 100, 1, 1 }, [43] = { 100, 1, 1 } },
  { [40] = steady, [41] = steady, [42] = steady, [43] = steady }, 50)
local qf = {}
for _, e in ipairs(qb) do qf[e.id] = true end
check("grey: not a bargain", not qf[40])
check("white: a bargain", qf[41])
check("quality unknown: still listed", qf[42])
check("grey from the item cache: not a bargain, and remembered", not qf[43] and MidasDB.quality[43] == 0)
infoCalls = 0
ns.FindBargains({ [43] = { 100, 1, 1 } }, { [43] = steady }, 50)
check("a remembered quality isn't asked again", infoCalls == 0)
_G.C_Item = nil
MidasDB.quality = nil
check("market value from the last week (days 5-12: 1975)", found[30] and math.abs(found[30].mv - 1975) < 1e-9)

-- A full scan records them, against the market value from before the scan --------------------------------
local key = "6933|1|Alliance"
-- Market value 10s from three samples. A new sample of 4s 99c would pull it to about 8s 75c, and 4s 99c is not
-- half of that: so the check must use the value from *before* this scan's sample goes in.
MidasDB.prices = { [key] = { [2447] = { m = 1000, q = 50, t = clock - 86400, h = { 1000, 900, 1100 } } } }
auctions = { { 2447, 5, 2495, 1 }, { 2447, 20, 20000, 1 } }   -- 5 at 4s 99c each: just over 50% under (white)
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
check("scan: item quality recorded", MidasDB.quality and MidasDB.quality[2447] == 1)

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
