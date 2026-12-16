-- Run with: lua5.1 tests/test_prices.lua   (from the repo root)
local ns = {}
_G.CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end
_G.UnitGUID = function() return nil end
_G.MidasDB = {}
local clock = 1700000000
_G.time = function() return clock end
assert(loadfile("Midas/Prices.lua"))("Midas", ns)

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end
local H = 3600
local T0 = 1700000000
local function upd(t, price) clock = t; ns.UpdatePrices("ah", { [1] = { price, 100, 3 } }, t) end
local function rec() return MidasDB.prices.ah[1] end

-- timestamps follow the samples
upd(T0, 100)
check("first sample is timestamped", rec().h[1] == 100 and rec().ht[1] == T0)
upd(T0 + 1 * H, 105)
check("a rescan within 6h refreshes the latest sample and keeps its time", #rec().h == 1 and rec().h[1] == 105 and rec().ht[1] == T0)
upd(T0 + 7 * H, 120)
check("after 6h a new sample is added with its own time", #rec().h == 2 and rec().h[2] == 120 and rec().ht[2] == T0 + 7 * H)

-- trend
clock = T0 + 8 * H
local pct, past, cur, days = ns.Trend(rec(), 7)
check("trend: latest 120 vs 105 earlier = +14.3%", pct and math.abs(pct - (120 / 105 - 1) * 100) < 0.01 and past == 105 and cur == 120)
check("trend: span reported in days", days and math.abs(days - 7 / 24) < 0.01)
-- too little history
MidasDB.prices.ah[2] = { m = 5, q = 1, t = T0, st = T0, h = { 5 }, ht = { T0 } }
check("trend: one sample = no trend", ns.Trend(MidasDB.prices.ah[2]) == nil)
MidasDB.prices.ah[3] = { m = 6, q = 1, t = T0, st = T0 + 2 * H, h = { 5, 6 }, ht = { T0, T0 + 2 * H } }
clock = T0 + 3 * H
check("trend: samples under 6h apart = no trend yet", ns.Trend(MidasDB.prices.ah[3]) == nil)

-- the window
clock = T0 + 20 * 86400
MidasDB.prices.ah[4] = { m = 200, q = 1, t = clock, st = clock, h = { 100, 150, 200 }, ht = { clock - 10 * 86400, clock - 3 * 86400, clock } }
local p7, past7 = ns.Trend(MidasDB.prices.ah[4], 7)
check("trend 7d ignores samples older than 7 days (uses the 3-day-old 150)", past7 == 150 and math.abs(p7 - (200 / 150 - 1) * 100) < 0.01)
local p14, past14 = ns.Trend(MidasDB.prices.ah[4], 14)
check("trend 14d reaches back to the 10-day-old 100 (+100%)", past14 == 100 and math.abs(p14 - 100) < 0.01)
check("trend: nothing inside a short window", ns.Trend(MidasDB.prices.ah[4], 1) == nil)

-- legacy records (saved before timestamps existed)
clock = T0 + 100 * H
MidasDB.prices.ah[5] = { m = 120, q = 50, t = clock - 2 * H, st = clock - 2 * H, h = { 100, 110, 120 } }   -- no ht
check("legacy record has no trend yet", ns.Trend(MidasDB.prices.ah[5]) == nil)
local legacyTime = MidasDB.prices.ah[5].st
clock = legacyTime + 24 * H
ns.UpdatePrices("ah", { [5] = { 150, 60, 4 } }, clock)
local lr = MidasDB.prices.ah[5]
check("legacy: newest old sample gets its known time, older ones stay unknown", lr.ht[3] == legacyTime and lr.ht[1] == nil and lr.ht[2] == nil)
check("legacy: the new sample is timestamped", lr.h[4] == 150 and lr.ht[4] == clock)
local lp, lpast = ns.Trend(lr, 7)
check("legacy: a trend appears after the next day's scan (120 -> 150 = +25%)", lpast == 120 and lp and math.abs(lp - 25) < 0.01)

-- trimming keeps the timestamps aligned with the samples
for i = 1, 20 do ns.UpdatePrices("ah", { [9] = { 100 + i, 1, 1 } }, T0 + 200 * H + i * 7 * H) end
local tr = MidasDB.prices.ah[9]
check("history is capped at 14 samples", #tr.h == 14)
check("timestamps stay aligned after trimming (last sample = last time)", tr.h[14] == 120 and tr.ht[14] == T0 + 200 * H + 20 * 7 * H)
check("timestamps stay aligned after trimming (first kept sample)", tr.h[1] == 107 and tr.ht[1] == T0 + 200 * H + 7 * 7 * H)

-- number formatting
check("FmtNum thousands separators", ns.FmtNum(5416) == "5,416" and ns.FmtNum(999) == "999" and ns.FmtNum(1234567) == "1,234,567" and ns.FmtNum(0) == "0" and ns.FmtNum(100) == "100")

-- market over the last 3 days vs the last 7 (Shopping's item list)
local D = 86400
local rec = { h = { 100, 100, 100, 80, 80, 80 }, ht = { 1 * D, 2 * D, 3 * D, 6 * D, 7 * D, 8 * D } }
local v3, n3 = ns.MarketOver(rec, 3)
local v7, n7 = ns.MarketOver(rec, 7)
check("MarketOver: 3 days before the newest sample", v3 == 80 and n3 == 3)
check("MarketOver: 7 days (the edge counts: all 6)", n7 == 6 and v7 == 90)
local pct, s3, s7 = ns.MarketCompare(rec)
check("MarketCompare: 80 vs 90 = about -11%", pct and math.abs(pct - (80 / 90 - 1) * 100) < 0.01 and s3 == 80 and s7 == 90)
check("MarketCompare: nothing older than 3 days, nothing to compare",
  ns.MarketCompare({ h = { 50, 60 }, ht = { 7 * D, 8 * D } }) == nil)
check("MarketCompare: no times", ns.MarketCompare({ h = { 50, 60 } }) == nil and ns.MarketCompare(nil) == nil)
check("MarketOver: an untimed sample doesn't count", select(2, ns.MarketOver({ h = { 1, 2, 3 }, ht = { [2] = D, [3] = 2 * D } }, 7)) == 2)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
