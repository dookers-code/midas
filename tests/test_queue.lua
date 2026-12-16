-- Run with: lua5.1 tests/test_queue.lua   (from the repo root)
local ns = {}
local frames = {}
_G.CreateFrame = function()
  local f = { events = {}, RegisterEvent = function(self, ev) self.events[ev] = true end,
              SetScript = function(self, _, h) self.onEvent = h end }
  frames[#frames + 1] = f
  return f
end
_G.MidasDB = {}
local clock = 1700000000
_G.time = function() return clock end
_G.date = os.date
_G.UnitGUID = function(u) return u == "player" and "me" or nil end
ns.Money = function(c) return ("%dc"):format(math.floor(c + 0.5)) end
ns.Ago = function() return "just now" end
ns.MarketValue = function(h) if not h or #h == 0 then return nil end local s = 0 for _, v in ipairs(h) do s = s + v end return s / #h end

assert(loadfile("Midas/Crafts.lua"))("Midas", ns)
assert(loadfile("Midas/Queue.lua"))("Midas", ns)
local Q = ns.Queue
local queueFrame = frames[#frames]

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- prices: herbs 1 (usual 50, lowest 40), 2 (30), vial 3 (20, also at a vendor for 4), products 100 (500), 200 (90)
local db = {
  [1] = { m = 40, h = { 50 }, q = 100, t = clock }, [2] = { m = 30, h = { 30 }, q = 100, t = clock },
  [3] = { m = 20, h = { 20 }, q = 100, t = clock },
  [100] = { m = 500, h = { 500 }, q = 10, t = clock }, [200] = { m = 90, h = { 90 }, q = 10, t = clock },
}
MidasDB.vendor = { [3] = { p = 4, s = 5, t = clock } }
MidasDB.recipes = { me = { name = "Goldie", profs = { Alchemy = { list = {
  [7001] = { n = "Elixir", out = 100, qmin = 1, qmax = 1, learned = true, r = { { id = 1, q = 2 }, { id = 2, q = 2 }, { id = 3, q = 1 } } },
  [7002] = { n = "Potion", out = 200, qmin = 1, qmax = 1, learned = true, r = { { id = 1, q = 1 }, { id = 3, q = 1 } } },
} } } } }
local changes = 0
ns.OnQueueChanged = function() changes = changes + 1 end

-- adding
Q.Add(7001, "Alchemy", 3)
Q.Add(7002, "Alchemy", 2)
Q.Add(7001, "Alchemy", 2)
local list = Q.List()
check("a recipe queued twice is one entry with both counts", #list == 2 and list[1].n == 5 and list[2].n == 2)
check("the queue is kept per character", MidasDB.queue.me == list)
check("counting crafts", Q.Count() == 7)
check("the window is told about each change", changes == 3)
check("nonsense counts mean 1", Q.Add(7002, "Alchemy", "x").n == 3)
Q.Set(2, 2)

-- the summary: Elixir x5 needs 10 herb 1, 10 herb 2, 5 vials; Potion x2 needs 2 herb 1, 2 vials
-- in bags: 4 of herb 1, 20 of herb 2 (more than needed), no vials
local bags = { [1] = 4, [2] = 20 }
local s = Q.Summary("me", db, nil, function(id) return bags[id] or 0 end, clock)
check("one entry per queued recipe", #s.entries == 2 and s.entries[1].e.name == "Elixir" and s.entries[2].n == 2)
local r = {}
for _, x in ipairs(s.reagents) do r[x.id] = x end
check("reagents added up across recipes", r[1].need == 12 and r[2].need == 10 and r[3].need == 7)
check("what's in your bags comes off", r[1].have == 4 and r[1].buy == 8)
check("having more than needed means buying none", r[2].buy == 0)
check("reagents in first-seen order", s.reagents[1].id == 1 and s.reagents[2].id == 2 and s.reagents[3].id == 3)
check("today's price per reagent (lowest 40 for herb 1) and the vendor price for vials",
  r[1].today == 40 and r[3].today == 4 and r[3].vendor == 4)
-- buy: 8 x 40 + 0 + 7 x 4 = 348; all: 12 x 40 + 10 x 30 + 7 x 4 = 808
check("cost of what's left to buy, at today's prices", s.buyCost == 348)
check("cost of every reagent for everything", s.allCost == 808)
-- sale: 5 x 500 x 0.95 + 2 x 90 x 0.95 = 2375 + 171 = 2546
check("what it all sells for after the AH cut", s.sale == 2546)
check("profit for the whole queue", s.profit == 2546 - 808)
check("a reagent in two recipes gets the lower break-even of the two", r[1].limit and r[1].limit <= 190)

-- the shopping list holds only what's missing
local plan = s.plan
check("shopping list: only reagents still to buy", plan and table.concat(plan.ids, ",") == "1,3")
check("with how many to buy, the usual price and the break-even", plan.items[1].need == 8 and plan.items[1].max == 50
  and plan.items[1].limit == r[1].limit)
check("vendor reagents stay vendor buys", plan.items[3].vendor == 4)
bags = { [1] = 50, [2] = 50, [3] = 50 }
check("everything in your bags already: no shopping list", Q.Summary("me", db, nil, function(id) return bags[id] end, clock).plan == nil)

-- a reagent with no price anywhere: costs unknown, but the queue still lists it
MidasDB.recipes.me.profs.Alchemy.list[7003] = { n = "Odd", out = 100, learned = true, r = { { id = 999, q = 1 } } }
Q.Add(7003, "Alchemy", 1)
s = Q.Summary("me", db, nil, function() return 0 end, clock)
check("an unpriced reagent makes the totals unknown", s.buyCost == nil and s.allCost == nil and s.profit == nil)
check("but it's still listed to buy", s.plan and s.plan.items[999] and s.plan.items[999].need == 1)
Q.Set(3, 0)
check("setting a count to 0 removes the entry", #Q.List() == 2)

-- a queued recipe whose record disappeared is shown, not dropped
Q.Add(9999, "Gone", 1)
s = Q.Summary("me", db, nil, function() return 0 end, clock)
check("a recipe that isn't recorded any more is flagged", s.entries[3].missingRecipe == true)
Q.Set(3, 0)

-- crafting counts down: UNIT_SPELLCAST_SUCCEEDED("player", castGUID, spellID)
check("listens for finished casts", queueFrame.events.UNIT_SPELLCAST_SUCCEEDED)
queueFrame.onEvent(queueFrame, "UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 7002)
check("crafting one takes one off", Q.List()[2].n == 1)
queueFrame.onEvent(queueFrame, "UNIT_SPELLCAST_SUCCEEDED", "target", "Cast-2", 7002)
check("someone else's cast doesn't count", Q.List()[2].n == 1)
queueFrame.onEvent(queueFrame, "UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-3", 12345)
check("other spells don't count", Q.Count() == 6)
queueFrame.onEvent(queueFrame, "UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-4", 7002)
check("the last one removes the entry", #Q.List() == 1 and Q.List()[1].id == 7001)
check("and the log says so", MidasDB.queueLog[#MidasDB.queueLog]:find("removed", 1, true) ~= nil)

Q.Clear()
check("clear empties the queue", #Q.List() == 0 and Q.Count() == 0)
check("an empty queue: no entries, no sale, no plan", (function()
  local e = Q.Summary("me", db, nil, function() return 0 end, clock)
  return #e.entries == 0 and e.sale == nil and e.plan == nil
end)())

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
