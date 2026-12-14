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

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
