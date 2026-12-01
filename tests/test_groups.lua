-- Run with: lua5.1 tests/test_groups.lua   (from the repo root)
local ns = {}
_G.MidasDB = { names = { [10] = "Peacebloom", [11] = "Silverleaf", [20] = "Flask of Titans" } }
_G.time = os.time
_G.CreateFrame = function() return { RegisterEvent = function() end, SetScript = function() end } end
_G.UnitGUID = function() return nil end
C_Item = { GetItemInfoInstant = function(id)
  local t = { [10] = { "Trade Goods", "Herb", 7, 9 }, [11] = { "Trade Goods", "Herb", 7, 9 }, [20] = { "Consumable", "Flask", 0, 3 }, [30] = { "Trade Goods", "Cloth", 7, 5 } }
  local r = t[id]; if not r then return nil end
  return id, r[1], r[2], "", 0, r[3], r[4]
end }
local function load(path) assert(loadfile(path))("Midas", ns) end
load("Midas/Search.lua"); load("Midas/Prices.lua"); load("Midas/Groups.lua")
local G, Q = ns.Groups, ns.Query

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

local now = 1000000
MidasDB.prices = { ["ah"] = {
  [10] = { m = 50000, q = 300, t = now, h = { 50000 } },
  [11] = { m = 150000, q = 40, t = now, h = { 150000 } },
  [20] = { m = 1200000, q = 12, t = now, h = { 1200000 } },
  [30] = { m = 100, q = 9000, t = now, h = { 100 } },
} }
local rows = Q.Rows("ah", function(id) return MidasDB.names[id] end)
check("rows built", #rows == 4)

-- create / unique / delete / rename
local herbs = G.Create("Herbs")
check("create", herbs and herbs.name == "Herbs")
check("empty name rejected", select(1, G.Create("  ")) == nil)
check("duplicate rejected (case-insensitive)", select(1, G.Create("herbs")) == nil)
local flasks = G.Create("Flasks")
check("groups sorted by name", G.All()[1].name == "Flasks" and G.All()[2].name == "Herbs")
check("get case-insensitive", G.Get("HERBS") == herbs)
check("rename", G.Rename(flasks, "Alchemy") and flasks.name == "Alchemy" and G.All()[1].name == "Alchemy")
check("rename collision", select(1, G.Rename(flasks, "Herbs")) == false)
check("delete", G.Delete(flasks) and G.Get("Alchemy") == nil)

-- items
check("add items dedupes", G.AddItems(herbs, { 10, 11, 10 }) == 2 and G.AddItems(herbs, { 11, 12 }) == 1)
check("remove entry", G.RemoveEntry(herbs, 3) and #herbs.entries == 2)

-- saved searches
check("add query", G.AddQuery(herbs, "c:trade_goods s:cloth") and not G.AddQuery(herbs, "c:trade_goods s:cloth") and not G.AddQuery(herbs, " "))
local ids = G.Resolve(herbs, rows, now)
local set = {} for _, id in ipairs(ids) do set[id] = true end
check("resolve = items + query matches, no dupes", set[10] and set[11] and set[30] and not set[20] and #ids == 3)
check("underscore class match", G.CountMatches("c:trade_goods", rows, now) == 3)
check("t: matches category or type", G.CountMatches("t:flask", rows, now) == 1 and G.CountMatches("t:trade", rows, now) == 3)
check("count matches with filter", G.CountMatches("s:herb mv>10g", rows, now) == 1 and G.CountMatches("t:herb mv>10g", rows, now) == 1 and G.CountMatches("c:herb", rows, now) == 0)

-- g: filter token
local pg = Q.Parse("g:my_group mv>5g peace")
check("g: token parsed with underscores", pg.group == "my group" and #pg.terms == 1 and #pg.filters == 1)
local gset = { [10] = true }
local qg = Q.Parse("g:herbs")
qg.groupSet = gset
check("g: restricts to group set", Q.Match(rows[1].id == 10 and rows[1] or rows[2], qg, now) == true)
check("g: excludes others", Q.Match({ id = 11, name = "x", mv = 0, m = 0, q = 0, t = now, ci = Q.ItemClass(11) }, qg, now) == false)

-- pasted names
local pid, nf = G.ParseNames("Peacebloom\n20, item:11; [Flask of Titans]\nNotAnItem\n\n  silverleaf  ")
local ps = {} for _, id in ipairs(pid) do ps[id] = true end
check("parse names/ids/links", ps[10] and ps[20] and ps[11] and #pid == 3)
check("not found reported", #nf == 1 and nf[1] == "NotAnItem")

-- bags
C_Container = {
  GetContainerNumSlots = function(bag) return bag <= 1 and 2 or 0 end,
  GetContainerItemInfo = function(bag, slot)
    if bag == 0 and slot == 1 then return { itemID = 10, isBound = false } end
    if bag == 0 and slot == 2 then return { itemID = 99, isBound = true } end
    if bag == 1 and slot == 1 then return { itemID = 10, isBound = false } end
    return nil
  end,
}
local bag = G.BagItems()
check("bags: unique, skips bound and empty", #bag == 1 and bag[1] == 10)
C_Container.GetContainerItemInfo = function(bag, slot)
  if bag == 0 and slot == 1 then return { itemID = 10, isBound = false, stackCount = 5 } end
  if bag == 0 and slot == 2 then return { itemID = 99, isBound = true, stackCount = 1 } end
  if bag == 1 and slot == 1 then return { itemID = 10, isBound = false, stackCount = 15 } end
  if bag == 1 and slot == 2 then return { itemID = 11, isBound = false } end
  return nil
end
local stacks = G.BagStacks()
check("bag stacks: totals per item, skips bound", #stacks == 2 and stacks[1].id == 10 and stacks[1].count == 20 and stacks[2].id == 11 and stacks[2].count == 1)
check("bag stacks: first location recorded", stacks[1].bag == 0 and stacks[1].slot == 1 and stacks[1].stack == 5 and stacks[2].bag == 1 and stacks[2].slot == 2)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
