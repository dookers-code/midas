-- Run with: lua5.1 tests/test_search.lua   (from the repo root)
-- Stubs the bits of the WoW API that Search.lua / Prices.lua touch, then checks the query language.
local ns = {}
C_Item = { GetItemInfoInstant = function(id)
  local t = {
    [1] = { "Trade Goods", "Herb", 7, 9 },
    [2] = { "Consumable", "Flask", 0, 3 },
    [3] = { "Recipe", "Alchemy", 9, 6 },
  }
  local r = t[id]
  if not r then return nil end
  return id, r[1], r[2], "", 0, r[3], r[4]
end }

local function load(path) local f = assert(loadfile(path)); f("Midas", ns) end
load("Midas/Search.lua")
local Q = ns.Query

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

local now = 1000000
local function row(id, name, mv, m, q, ageSec)
  return { id = id, name = name, mv = mv, m = m, q = q, t = now - ageSec, ci = Q.ItemClass(id) }
end
local peacebloom = row(1, "Peacebloom", 50000, 48000, 300, 3600)        -- 5g, 4.8g, 300 qty, 1h old
local flask = row(2, "Flask of Titans", 1200000, 1100000, 12, 86400 * 3) -- 120g, 110g, 12, 3d old
local recipe = row(3, "Recipe: Elixir of Giants", 300000, 290000, 2, 60)

local function m(r, text) return Q.Match(r, Q.Parse(text), now) end

check("class info", peacebloom.ci.cn == "Trade Goods" and peacebloom.ci.sn == "Herb" and peacebloom.ci.c == 7 and peacebloom.ci.s == 9)
check("unknown item class", Q.ItemClass(999).cn == "Unknown")
check("empty query matches all", m(flask, ""))
check("name word", m(flask, "flask") and not m(peacebloom, "flask"))
check("name case-insensitive", m(flask, "TITANS"))
check("all words must match", m(recipe, "recipe giants") and not m(recipe, "recipe titans"))
check("id by number", m(flask, "2") and not m(flask, "3"))
check("mv > gold", m(flask, "mv>100g") and not m(peacebloom, "mv>100g"))
check("mv < gold", m(peacebloom, "mv<10g") and not m(flask, "mv<10g"))
check("mv with silver", m(peacebloom, "mv>=50s") and m(peacebloom, "mv>49s"))
check("decimal gold", m(peacebloom, "mv>4.9g") and not m(peacebloom, "mv>5.1g"))
check("min alias lowest", m(flask, "min>100g") and m(flask, "lowest>100g"))
check("qty", m(peacebloom, "qty>100") and not m(flask, "qty>100") and m(flask, "qty<=12"))
check("age hours default", m(peacebloom, "age<2") and not m(flask, "age<2"))
check("age days", m(flask, "age>2d") and not m(flask, "age>4d"))
check("age minutes", m(recipe, "age<5m"))
check("class substring", m(peacebloom, "c:trade") and not m(flask, "c:trade"))
check("class long form", m(peacebloom, "class:herb") == false and m(flask, "class:consum"))
check("sub substring", m(flask, "s:flask") and m(peacebloom, "s:herb") and not m(peacebloom, "s:flask"))
check("combined", m(flask, "c:consumable s:flask mv>5g qty>10") and not m(flask, "c:consumable s:flask mv>5g qty>50"))
check("combined with name", m(peacebloom, "peace c:trade mv<10g"))
check("equals", m(flask, "qty=12") and m(flask, "qty==12") and not m(flask, "qty=13"))
check("bad value falls back to name word", not m(flask, "mv>abc"))
check("unnamed row excluded by name term", not Q.Match({ id = 5, name = nil, mv = 1, m = 1, q = 1, t = now, ci = Q.ItemClass(5) }, Q.Parse("flask"), now))
check("unnamed row still matches numeric filter", Q.Match({ id = 5, name = nil, mv = 100000, m = 1, q = 1, t = now, ci = Q.ItemClass(5) }, Q.Parse("mv>5g"), now))

-- market value (Prices.lua)
_G.MidasDB = {}
_G.CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end
_G.UnitGUID = function() return nil end
load("Midas/Prices.lua")
check("MV nil for empty", ns.MarketValue({}) == nil)
check("MV plain average under 3 samples", ns.MarketValue({ 100, 200 }) == 150)
check("MV drops outliers", math.abs(ns.MarketValue({ 100, 102, 98, 101, 5000, 2 }) - 100.25) < 0.01)
-- the last week only, counted back from the newest sample (the same cases are in test_portal.py and prices.rs)
local D = 86400
local crashH = { 7712, 7375, 7232, 6015, 4698, 7097, 5500, 8999, 195, 1500, 1000, 45, 45, 40 }
local crashT = { 1 * D, 2 * D, 2.3 * D, 4 * D, 5 * D, 6 * D, 7 * D, 9 * D, 13 * D, 15 * D, 15.2 * D, 16 * D, 16.3 * D, 17 * D }
check("recent: only the 7 days before the newest sample", #ns.RecentSamples(crashH, crashT) == 6)
check("MV of a crashed item follows the last week (195), not the old 70s", ns.MarketValue(crashH, crashT) == 195)
check("MV without times: every sample, as before", math.abs(ns.MarketValue(crashH) - ns.MarketValue(crashH, nil)) < 1e-9
  and ns.MarketValue(crashH) > 5000)
local sparse = ns.RecentSamples({ 10, 20, 30, 40 }, { 1 * D, 2 * D, 3 * D, 30 * D })
check("fewer than 3 in the week: the newest 3", #sparse == 3 and sparse[1] == 20 and sparse[3] == 40)
local holes = ns.RecentSamples({ 10, 20, 30, 40 }, { [4] = 30 * D })
check("a sample without a time counts as old", #holes == 3 and holes[1] == 20)
check("untouched when every sample is recent", #ns.RecentSamples({ 1, 2, 3 }, { D, 2 * D, 3 * D }) == 3)
check("the edge of the window counts", #ns.RecentSamples({ 1, 2, 3, 4 }, { 0, 7 * D, 8 * D, 14 * D }) == 3)
check("Money format (letters when the setting is off/unavailable)", ns.Money(123456) == "12|cffffd100g|r 34|cffc0c0c0s|r 56|cffeda55fc|r")
ns.S = function(k) return k == "moneyIcons" end
check("Money format with icons", ns.Money(123456) == "12|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t 34|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t 56|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t")
check("Money icons: no gold shows silver and copper only", ns.Money(3456) == "34|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t 56|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t")
check("Money icons: small amount is copper only", ns.Money(7) == "7|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t")
ns.S = nil
check("Money small", ns.Money(45) == "45|cffeda55fc|r")
check("MoneyShort: no copper from 1g up", ns.MoneyShort(112449) == "11|cffffd100g|r 24|cffc0c0c0s|r")
check("MoneyShort: rounds to the nearest silver", ns.MoneyShort(112450) == "11|cffffd100g|r 25|cffc0c0c0s|r")
check("MoneyShort: no 0s", ns.MoneyShort(97000022) == "9700|cffffd100g|r")
check("MoneyShort: 99s 99c rounds up to the gold", ns.MoneyShort(199999) == "20|cffffd100g|r")
check("MoneyShort: exact under 1g", ns.MoneyShort(1275) == "12|cffc0c0c0s|r 75|cffeda55fc|r")
check("MoneyShort: nil", ns.MoneyShort(nil) == "?")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
