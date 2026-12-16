-- Run with: lua5.1 tests/test_crafts.lua   (from the repo root)
local ns = {}
local frame
_G.CreateFrame = function()
  frame = { events = {}, RegisterEvent = function(self, ev) self.events[ev] = true end,
            SetScript = function(self, _, h) self.onEvent = h end }
  return frame
end
_G.MidasDB = {}
local clock = 1700000000
_G.time = function() return clock end
_G.date = os.date
ns.Ago = function() return "just now" end
_G.UnitGUID = function(u) return u == "player" and "Player-6933-0ABC" or nil end
_G.UnitName = function() return "Goldie" end
_G.C_Item = { GetItemNameByID = function(id) return ({ [118] = "Minor Healing Potion", [2447] = "Peacebloom",
  [765] = "Silverleaf", [3371] = "Empty Vial" })[id] end }

-- timers run when the test says so, like the game running them a second later
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function runTimers() local t = timers; timers = {}; for _, fn in ipairs(t) do fn() end end

_G.Enum = { CraftingReagentType = { Basic = 0, Optional = 1, Finishing = 2 } }

-- An Alchemy window with three recipes: a potion (2 basic reagents + an optional one), an unlearned recipe,
-- and an enchant-like recipe that makes no item.
local linked = false
local base = { professionID = 171, professionName = "Alchemy", skillLevel = 60, maxSkillLevel = 150 }
local ids = { 2330, 2331, 7000 }
local infos = {
  [2330] = { recipeID = 2330, name = "Minor Healing Potion", learned = true, fn = function() end },
  [2331] = { recipeID = 2331, name = "Elixir of Lion's Strength", learned = false },
  [7000] = { recipeID = 7000, name = "Enchant Thing", learned = true },
}
local schematics = {
  [2330] = { outputItemID = 118, quantityMin = 1, quantityMax = 1, name = "Minor Healing Potion",
    reagentSlotSchematics = {
      { reagentType = 0, quantityRequired = 1, reagents = { { itemID = 2447 } } },
      { reagentType = 0, quantityRequired = 1, reagents = { { itemID = 765 } } },
      { reagentType = 1, quantityRequired = 1, reagents = { { itemID = 9999 } } },     -- optional: not a cost
      { reagentType = 0, quantityRequired = 1, reagents = { { itemID = 3371 } } },
    } },
  [2331] = { outputItemID = 2454, quantityMin = 1, quantityMax = 1,
    reagentSlotSchematics = { { reagentType = 0, quantityRequired = 2, reagents = { { itemID = 765 } } } } },
  [7000] = { quantityMin = 1, quantityMax = 1, reagentSlotSchematics = {} },
}
_G.C_TradeSkillUI = {
  GetBaseProfessionInfo = function() return base end,
  GetAllRecipeIDs = function() return ids end,
  GetRecipeInfo = function(id) return infos[id] end,
  GetRecipeSchematic = function(id, isRecraft) assert(isRecraft == false); return schematics[id] end,
  IsTradeSkillLinked = function() return linked end,
}

assert(loadfile("Midas/Crafts.lua"))("Midas", ns)
local R = ns.Crafts

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- the window's events are listened for
check("listens for TRADE_SKILL_SHOW", frame.events.TRADE_SKILL_SHOW)
check("listens for TRADE_SKILL_LIST_UPDATE", frame.events.TRADE_SKILL_LIST_UPDATE)

-- a burst of events reads the window once, a moment later
frame.onEvent(frame, "TRADE_SKILL_SHOW")
frame.onEvent(frame, "TRADE_SKILL_LIST_UPDATE")
frame.onEvent(frame, "TRADE_SKILL_LIST_UPDATE")
check("nothing read until the events stop", MidasDB.recipes == nil)
check("a burst schedules one read", #timers == 1)
runTimers()

local char = MidasDB.recipes and MidasDB.recipes["Player-6933-0ABC"]
check("saved under the character's GUID with its name", char and char.name == "Goldie")
local prof = char and char.profs.Alchemy
check("profession saved by name with skill", prof and prof.skill == 60 and prof.max == 150 and prof.id == 171)
check("all three recipes, with the count", prof and prof.n == 3)
local potion = prof and prof.list[2330]
check("recipe name and output", potion and potion.n == "Minor Healing Potion" and potion.out == 118)
check("output quantity", potion and potion.qmin == 1 and potion.qmax == 1)
check("basic reagents with quantities, in order", potion and #potion.r == 3 and potion.r[1].id == 2447
  and potion.r[2].id == 765 and potion.r[3].id == 3371 and potion.r[1].q == 1)
check("optional reagent left out of the cost and counted", potion and potion.skipped == 1)
check("known recipe marked learned", potion and potion.learned == true)
check("unknown recipe is not marked learned", prof and prof.list[2331].learned == nil and prof.list[2331].r[1].q == 2)
check("a recipe that makes no item is kept without an output", prof and prof.list[7000] and prof.list[7000].out == nil)
check("reagent and output names go into the name cache", MidasDB.names[2447] == "Peacebloom" and MidasDB.names[118] == "Minor Healing Potion")

-- the probe keeps raw answers for a few recipes that have reagents
local probe = MidasDB.probe.craft.Alchemy
check("probe keeps the raw profession info", probe.base.professionName == "Alchemy" and probe.recipes == 3)
check("probe samples only recipes with reagents", #probe.samples == 2)
check("raw copies turn functions into their type name", probe.samples[1].info.fn == "function")
check("raw schematic keeps nested reagents", probe.samples[1].schematic.reagentSlotSchematics[1].reagents[1].itemID == 2447)

-- someone else's profession (a link) is never saved as yours
MidasDB.recipes = nil
linked = true
frame.onEvent(frame, "TRADE_SKILL_SHOW"); runTimers()
check("a linked profession is not recorded", MidasDB.recipes == nil)
check("and the log says why", MidasDB.craftLog[#MidasDB.craftLog]:find("not your own", 1, true) ~= nil)
linked = false

-- the window can report no recipes while it is still loading; nothing is overwritten then
ids = {}
frame.onEvent(frame, "TRADE_SKILL_SHOW"); runTimers()
check("an empty list is not saved", MidasDB.recipes == nil)
ids = { 2330, 2331, 7000 }

-- older schematics without reagentType: `required` decides
_G.Enum = {}
local rec = R.ReadRecipe(1, { name = "Old" }, { outputItemID = 5, reagentSlotSchematics = {
  { required = true, quantityRequired = 3, reagents = { { itemID = 1 } } },
  { required = false, quantityRequired = 1, reagents = { { itemID = 2 } } } } })
check("without reagentType, required slots are reagents and optional ones skipped", #rec.r == 1 and rec.r[1].q == 3 and rec.skipped == 1)
check("no schematic: no recipe", R.ReadRecipe(1, {}, nil) == nil)

-- a client without the modern profession API records nothing and says so
_G.C_TradeSkillUI = nil
check("no C_TradeSkillUI: nothing read", R.Record() == nil and MidasDB.craftLog[#MidasDB.craftLog]:find("no C_TradeSkillUI", 1, true))

-- /midas craft
MidasDB.recipes = { g = { name = "Goldie", profs = { Alchemy = { skill = 60, max = 150, n = 2, t = clock,
  list = { [1] = { learned = true }, [2] = {} } } } } }
local lines = R.Lines()
check("/midas craft summarises each profession", lines[1] == "Goldie, Alchemy (60/150): 2 recipes, 1 known, recorded just now")
MidasDB.recipes = nil
check("/midas craft with nothing recorded says what to do", R.Lines()[1]:find("open a profession window", 1, true) ~= nil)

-- Profit --------------------------------------------------------------------------------------------------
ns.Money = function(c) return ("%dc"):format(math.floor(c + 0.5)) end
ns.MarketValue = function(h)          -- the real one is tested in test_prices.lua; an average is enough here
  if not h or #h == 0 then return nil end
  local s = 0; for _, v in ipairs(h) do s = s + v end; return s / #h
end
local db = {
  [2447] = { m = 40, h = { 50 }, q = 900, t = clock },     -- Peacebloom: market 50c
  [765]  = { m = 30, h = {}, q = 500, t = clock },         -- Silverleaf: no history, so its lowest (30c) counts
  [3371] = { m = 20, h = { 20 }, q = 100, t = clock },     -- Empty Vial
  [118]  = { m = 200, h = { 200 }, q = 40, t = clock - 7200 },  -- Minor Healing Potion: 2s
  [1000] = { m = 50, h = { 50 }, q = 5, t = clock },       -- a cheap product
}
local potion = { n = "Minor Healing Potion", out = 118, qmin = 1, qmax = 1, learned = true,
  r = { { id = 2447, q = 1 }, { id = 765, q = 2 }, { id = 3371, q = 1 } } }
local e = R.Evaluate(potion, db)
check("cost = sum of reagent values x amounts (50 + 2x30 + 20 = 130)", e.cost == 130)
check("sale = product value minus the 5% AH cut (200 x 0.95 = 190)", e.sale == 190)
check("profit and margin", e.profit == 60 and math.abs(e.margin - 60 / 130) < 1e-9)
check("tooltip parts list each reagent with its price", #e.parts == 3 and e.parts[2].id == 765 and e.parts[2].each == 30)
check("product's listed count and scan time come along", e.listed == 40 and e.seen == clock - 7200)

local multi = { out = 1000, qmin = 2, qmax = 4, r = { { id = 3371, q = 1 } } }
check("several made per craft: the average amount counts (3 x 50 x 0.95 = 142.5)", R.Evaluate(multi, db).sale == 142.5)

local unpriced = { out = 118, r = { { id = 2447, q = 1 }, { id = 4242, q = 1 } } }
e = R.Evaluate(unpriced, db)
check("a reagent with no price: no profit, and it is named", e.profit == nil and e.missing[1] == 4242 and e.cost == 50)
e = R.Evaluate({ out = 4243, r = { { id = 2447, q = 1 } } }, db)
check("a product with no price: no sale, no profit", e.sale == nil and e.profit == nil)
check("no price database at all: nothing priced", R.Evaluate(potion, nil).profit == nil)

-- rows for one character, filtered and sorted
MidasDB.recipes = { me = { name = "Goldie", profs = {
  Alchemy = { list = {
    [1] = potion,                                                                  -- +60
    [2] = { n = "Loser", out = 1000, learned = true, r = { { id = 2447, q = 2 } } },  -- 47.5 - 100 = -52.5
    [3] = { n = "Unknown recipe", out = 118, r = { { id = 2447, q = 1 } } },       -- not learned
    [4] = { n = "Enchant", learned = true, r = { { id = 2447, q = 1 } } },          -- makes no item
    [5] = unpriced,                                                                 -- no profit
  } },
  Cooking = { list = { [9] = { n = "Snack", out = 1000, learned = true, r = { { id = 3371, q = 1 } } } } },  -- 27.5
} } }
unpriced.n, unpriced.learned = "Mystery", true
local rows = R.Sort(R.Rows("me", db), "profit", true)
local names = {}
for i, r in ipairs(rows) do names[i] = r.name end
check("known recipes only, best profit first, unpriced last",
  table.concat(names, ",") == "Minor Healing Potion,Snack,Loser,Mystery")
check("recipes that make no item are left out", not table.concat(names, ","):find("Enchant", 1, true))
check("rows carry their profession", rows[2].prof == "Cooking")
rows = R.Rows("me", db, { knownOnly = false, prof = "Alchemy" })
check("all recipes of one profession when asked", #rows == 4)
rows = R.Sort(R.Rows("me", db), "profit", false)
check("ascending still puts unpriced last", rows[1].name == "Loser" and rows[#rows].name == "Mystery")
rows = R.Sort(R.Rows("me", db), "name", false)
check("sort by name", rows[1].name == "Loser" and rows[4].name == "Snack")
check("a character with nothing recorded has no rows", #R.Rows("nobody", db) == 0)

-- Buying and selling guidance --------------------------------------------------------------------------------
-- potion at usual prices: reagents 130 (50 + 2x30 + 20), product 200 -> at market 190 - 130 = 60
-- today: Peacebloom's lowest is 40 (usually 50), the others at their usual price -> reagents today 120
e = R.Evaluate(potion, db)
check("reagents today use each one's lowest listing (40 + 60 + 20 = 120)", e.costToday == 120 and e.cost == 130)
check("each part says what it costs today and from where", e.parts[1].today == 40 and e.parts[1].todayFrom == "lowest")
check("sell at the lowest listing when it's at market; profit today uses today's reagents (190 - 120 = 70)",
  e.sellAt == 200 and e.now == 70 and e.profit == 60)
check("break-even floor = today's reagents / (amount x 0.95)", math.abs(e.floor - 120 / 0.95) < 1e-9)
check("reagent budget = what the sale brings in", e.budget == 190)
check("nothing unusual: no warnings, no flag", #e.warn == 0 and e.flag == nil)

-- the product's lowest listing is under market: sell there, and profit now is lower than at market
db[118].m = 160
e = R.Evaluate(potion, db)
check("undercut market: sell at the lowest (160), not at market", e.sellAt == 160)
check("profit today uses the realistic prices (160 x 0.95 - 120 = 32)", math.abs(e.now - 32) < 1e-9 and e.profit == 60)
check("a lowest 20% under market isn't called dumping", e.flag == nil)
db[118].m = 200

-- a fresh listing ladder (Shopping's live search) prices today more truly than the single lowest listing:
-- 2 Silverleaf from listings 25c x1 and 40c x5 = 65c, so 32.5c each, not the 30c "lowest" (and not usual)
local ladders = { [765] = { t = clock - 600, l = { { p = 25, q = 1 }, { p = 40, q = 5 } } } }
ns.Shop = { LadderCost = function(l, q)
  local cost, left = 0, q
  for _, x in ipairs(l) do local take = math.min(left, x.q); cost = cost + take * x.p; left = left - take end
  if left > 0 then return nil end
  return cost
end }
e = R.Evaluate(potion, db, clock, ladders)
check("a fresh ladder prices today by walking up the listings", e.parts[2].today == 32.5 and e.parts[2].todayFrom == "ladder")
check("and today's reagent total uses it (40 + 65 + 20 = 125)", e.costToday == 125)
ladders[765].t = clock - 2 * 3600
e = R.Evaluate(potion, db, clock, ladders)
check("a ladder older than an hour is ignored", e.parts[2].today == 30 and e.parts[2].todayFrom == "lowest")
ladders[765] = { t = clock, l = { { p = 25, q = 1 } } }
e = R.Evaluate(potion, db, clock, ladders)
check("a ladder too short for the amount needed falls back to the lowest", e.parts[2].todayFrom == "lowest")
check("Rows passes the listings through", R.Rows("me", db, { listings = { [765] = { t = clock,
  l = { { p = 1, q = 9 } } } } })[1] ~= nil)
ns.Shop = nil

-- dumped far below market and below break-even: both warnings, worst first
db[118].m = 100
e = R.Evaluate(potion, db)
check("dumped: a warning about a lowest far under market", (function()
  for _, w in ipairs(e.warn) do if w.text:find("far under market", 1, true) then return true end end end)())
check("under break-even: 'selling now loses money' comes first in the detail", e.warn[1].level == "bad"
  and e.warn[1].text:find("Selling now loses money", 1, true) ~= nil)
check("the list mark shows the dumping warning, not 'loses money'", e.flag == "warn")
check("and profit now is negative", e.now < 0)
db[118].m = 125    -- under the 126.3 break-even (120 / 0.95), but not dumped (over 60% of market)
e = R.Evaluate(potion, db)
check("only 'loses money': explained in the detail, no mark in the list", e.warn[1].kind == "loses" and e.flag == nil)
db[118].m = 200

-- a product listed above market is sold at market, never above
db[118].m = 300
check("lowest above market: sell at market", R.Evaluate(potion, db).sellAt == 200)
db[118].m = 200

-- reagents: expensive right now vs cheap right now (only when the gap is worth 1 silver or more per craft)
db[2447].m = 70    -- market 50: 40% over, but only 20 copper more
e = R.Evaluate(potion, db)
check("a copper-sized swing isn't worth a note", e.parts[1].tag == nil and e.flag == nil)
db[2447].h, db[2447].m = { 5000 }, 7000    -- market 50s, lowest 70s: 20 silver more
e = R.Evaluate(potion, db)
local function hasWarning(text)
  for _, w in ipairs(e.warn) do if w.text:find(text, 1, true) then return true end end
  return false
end
check("a reagent listed well over market is tagged pricey and warned about",
  e.parts[1].tag == "pricey" and e.flag == "warn" and hasWarning("costs more than usual"))
db[2447].m = 3000  -- market 50s, lowest 30s
e = R.Evaluate(potion, db)
check("a reagent listed well under market is tagged cheap, a good-news note", e.parts[1].tag == "cheap" and e.flag == "good")
check("each part keeps its lowest listing for the buy list", e.parts[1].low == 3000 and e.parts[1].each == 5000)
db[2447].h, db[2447].m = { 50 }, 40

-- old prices
db[118].t = clock - 3 * 86400
e = R.Evaluate(potion, db, clock)
check("prices older than a day: a warning to scan again", e.flag == "warn" and e.warn[1].text:find("scan again", 1, true) ~= nil)
db[118].t = clock - 7200

-- missing prices are the worst kind of warning
e = R.Evaluate(unpriced, db)
check("a reagent without a price: a 'bad' warning naming it", e.flag == "bad" and e.warn[1].text:find("item 4242", 1, true) ~= nil)
check("no floor or profit now without every reagent's price", e.floor == nil and e.now == nil)

-- a shopping list for the Shopping tab
e = R.Evaluate(potion, db)
e.name, e.id = "Minor Healing Potion", 1
local plan = R.ShoppingPlan(e, 3)
check("shopping list title and crafts", plan.title == "3x Minor Healing Potion" and plan.crafts == 3)
check("reagents in recipe order", table.concat(plan.ids, ",") == "2447,765,3371")
check("need = amount per craft x crafts", plan.items[2447].need == 3 and plan.items[765].need == 6)
check("pay at most = the reagent's market value", plan.items[2447].max == 50 and plan.items[765].max == 30)
check("nothing bought yet", plan.items[3371].bought == 0)
local twice = R.ShoppingPlan({ name = "X", parts = { { id = 1, q = 2, each = 5 }, { id = 1, q = 1, each = 5 } } }, 2)
check("a reagent in two slots becomes one line", #twice.ids == 1 and twice.items[1].need == 6)
check("nonsense crafts count means 1", R.ShoppingPlan(e, "abc").crafts == 1 and R.ShoppingPlan(e, 0).crafts == 1)
local np = R.ShoppingPlan({ name = "Y", parts = { { id = 9, q = 1 } } }, 1)
check("a reagent without a price has no max", np.items[9].max == nil)

-- break-even per reagent: budget 190 (sold at 200, minus 5%), reagents cost 130 at their usual prices
--   Peacebloom x1 (usually 50): 190 - (130 - 50) = 110      Silverleaf x2 (usually 30): (190 - (130 - 60)) / 2 = 60
check("break-even for a reagent needed once", plan.items[2447].limit == 110)
check("break-even per item for a reagent needed twice", plan.items[765].limit == 60)
check("break-even doesn't change with the number of crafts", R.ShoppingPlan(e, 1).items[2447].limit == 110)
local losing = R.ShoppingPlan({ name = "L", parts = { { id = 1, q = 1, each = 100 } }, cost = 100, budget = 40, missing = {} }, 1)
check("a recipe that loses money even at usual prices: break-even below the usual price", losing.items[1].limit == 40)
local hopeless = R.ShoppingPlan({ name = "H", parts = { { id = 1, q = 1, each = 100 }, { id = 2, q = 1, each = 100 } },
  cost = 200, budget = 50, missing = {} }, 1)
check("break-even never goes below zero", hopeless.items[1].limit == 0)
check("no sale price: no break-even", np.items[9].limit == nil)

-- vendor prices (Vendor.lua): a merchant's price wins when it's cheaper than the auction house
MidasDB.vendor = { [3371] = { p = 4, s = 5, t = clock } }    -- Empty Vial: 5 for 20c at a vendor, AH 20c each
e = R.Evaluate(potion, db)
check("a reagent cheaper at a vendor is costed at the vendor price", e.parts[3].each == 4 and e.parts[3].source == "vendor")
check("and the recipe cost drops (50 + 60 + 4 = 114)", e.cost == 114)
check("a vendor part keeps no AH lowest, so it gets no cheap/pricey tag", e.parts[3].low == nil and e.parts[3].tag == nil)
plan = R.ShoppingPlan(e, 2)
check("the shopping list marks it as a vendor buy", plan.items[3371].vendor == 4 and plan.items[3371].need == 2)
check("AH reagents are not vendor buys", plan.items[2447].vendor == nil)
MidasDB.vendor = { [3371] = { p = 100, s = 1, t = clock } }  -- dearer at the vendor than on the AH (20c)
e = R.Evaluate(potion, db)
check("a vendor dearer than the AH is ignored for the cost", e.parts[3].each == 20 and e.parts[3].source == nil and e.parts[3].vendor == 100)
MidasDB.vendor = { [4242] = { p = 7, s = 1, t = clock } }    -- no AH price at all, but a vendor sells it
e = R.Evaluate(unpriced, db)
check("a reagent only a vendor sells is no longer unpriced", #e.missing == 0 and e.parts[2].each == 7 and e.profit ~= nil)
MidasDB.vendor = nil

-- the Post tab asks: do I craft this item, and what did one cost to make?
local savedRecipes = MidasDB.recipes
MidasDB.recipes = { me = { name = "Goldie", profs = { Alchemy = { list = {
  [1] = potion,                                                                           -- makes 118, known
  [2] = { n = "Unknown way", out = 118, r = { { id = 3371, q = 1 } } },                   -- cheaper, not known
  [3] = { n = "Batch", out = 1000, qmin = 2, qmax = 4, learned = true, r = { { id = 3371, q = 3 } } },
} } } } }
local fp = R.ForProduct("me", 118, db, nil, clock)
check("finds the recipe that makes the item, preferring a known one", fp and fp.name == "Minor Healing Potion")
check("cost per item today and usually", fp.eachToday == 120 and fp.eachUsual == 130)
check("break-even per item comes along", math.abs(fp.floor - 120 / 0.95) < 1e-9)
local batch = R.ForProduct("me", 1000, db, nil, clock)
check("several made per craft: cost per item divides by the average made (3 x 20 / 3 = 20)", batch.eachToday == 20)
check("an item this character doesn't craft: nil", R.ForProduct("me", 2447, db) == nil)
check("another character: nil", R.ForProduct("nobody", 118, db) == nil)
MidasDB.recipes = savedRecipes

-- sorting by profit now
rows = R.Sort(R.Rows("me", db), "now", true)
check("sort by profit now", rows[1].name == "Minor Healing Potion" and rows[#rows].name == "Mystery")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
