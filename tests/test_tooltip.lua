-- Run with: lua5.1 tests/test_tooltip.lua   (from the repo root)
local ns = {}
local frames = {}
_G.CreateFrame = function()
  local f = {}
  f.RegisterEvent = function() end
  f.SetScript = function(self, n, fn) self.scripts = self.scripts or {}; self.scripts[n] = fn end
  f.HookScript = function() end
  frames[#frames + 1] = f
  return f
end
_G.time = function() return 1700000000 end
_G.MidasDB = {}
_G.Enum = {}
_G.GameTooltip = { HookScript = function() end, shown = false, refreshed = 0 }
_G.ItemRefTooltip = { HookScript = function() end }
local shift, count = false, 5
_G.IsShiftKeyDown = function() return shift end
_G.C_Item = { GetItemCount = function() return count end }

local function load(path) assert(loadfile(path))("Midas", ns) end
load("Midas/Settings.lua"); load("Midas/Prices.lua")
local realFmtNum, realAgo = ns.FmtNum, ns.Ago
ns.Money = function(c) return ("%dc"):format(math.floor(c + 0.5)) end   -- plain text keeps the assertions readable
ns.Post = { VendorPrice = function(id) return id == 2447 and 2 or 0 end }
load("Midas/Tooltip.lua")
local modFrame = frames[#frames]

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

local now = time()
local function setData(rec) MidasDB.prices = { ["6933|1|Alliance"] = { [2447] = rec } } end
setData({ m = 5, q = 5416, t = now - 7200, h = { 5 } })
MidasDB.listings = { ["6933|1|Alliance"] = { [2447] = { t = now, k = "commodity", l = { { p = 5, q = 200, o = "Alice" } } } } }

local function render()
  local lines = {}
  local tip = {
    AddLine = function(_, t) lines[#lines + 1] = t end,
    AddDoubleLine = function(_, l, r) lines[#lines + 1] = l .. " | " .. r end,
    Show = function() end,
  }
  ns.AddTooltipLines(tip, 2447)
  return table.concat(lines, "\n"), #lines
end

-- content and wording
local text = render()
check("labelled AH price (not 'Alliance MV')", text:find("AH price|r | 5c", 1, true) ~= nil and not text:find("MV", 1, true))
check("lowest listing on its own line", text:find("  Lowest | 5c", 1, true) ~= nil)
check("quantity and scan age are on a separate grey line", text:find("5,416 listed, scanned 2h ago", 1, true) ~= nil)
check("live listings and sellers are not in the tooltip any more", not text:find("Live listings", 1, true) and not text:find("Alice", 1, true) and not text:find("x200", 1, true))
check("no trend yet: says it is collecting data", text:find("Trend | |cff999999collecting data", 1, true) ~= nil)

-- two AHs: the label names the AH
MidasDB.prices = { ["6933|1|Alliance"] = { [2447] = { m = 5, q = 10, t = now, h = { 5 } } },
                   ["6933|1|Neutral"] = { [2447] = { m = 4, q = 20, t = now - 100, h = { 4 } } } }
text = render()
check("with several AHs each price is labelled with its AH", text:find("AH price (Alliance)|r | 5c", 1, true) ~= nil and text:find("AH price (Neutral)|r | 4c", 1, true) ~= nil)
setData({ m = 5, q = 5416, t = now - 7200, h = { 5 } })

-- trend line
local day = 86400
setData({ m = 15, q = 100, t = now, st = now, h = { 10, 12, 15 }, ht = { now - 3 * day, now - 1 * day, now } })
text = render()
check("trend shows the window, the change and the earlier price (+50%, was 10c)", text:find("Trend (3d) | |cff55ff55+50%", 1, true) ~= nil and text:find("(was 10c)", 1, true) ~= nil)
setData({ m = 6, q = 100, t = now, st = now, h = { 10, 8, 6 }, ht = { now - 3 * day, now - 1 * day, now } })
check("a falling price is shown in red", render():find("|cffff6666-40%", 1, true) ~= nil)
setData({ m = 10, q = 100, t = now, st = now, h = { 10, 10 }, ht = { now - 2 * day, now } })
check("an unchanged price reads 'steady'", render():find("steady", 1, true) ~= nil)
setData({ m = 5, q = 5416, t = now - 7200, h = { 5 } })

-- Shift: ONE line swaps text, so the tooltip never changes height
shift = false
local textNo, nNo = render()
shift = true
local textYes, nYes = render()
check("no layout shift: same number of lines with and without Shift", nNo == nYes)
check("without Shift the hint is shown", textNo:find("Hold Shift: value of all 5 in bags", 1, true) ~= nil)
check("with Shift the same line shows the total (5 x 5c = 25c)", textYes:find("All 5 in bags|r | 25c", 1, true) ~= nil and not textYes:find("Hold Shift", 1, true))
count = 12
check("total follows the count (12 x 5c = 60c)", render():find("All 12 in bags|r | 60c", 1, true) ~= nil)
count = 1
local _, n1 = render(); shift = false; local _, n1b = render()
check("one item carried: no bag line in either state (and no shift)", n1 == n1b and not render():find("bags", 1, true))
count = 0
check("nothing carried: no bag line", not render():find("bags", 1, true))
shift = true; count = 5
MidasDB.prices = { ["6933|1|Alliance"] = { [2447] = { m = 5, q = 10, t = now, h = { 5 } } },
                   ["6933|1|Neutral"] = { [2447] = { m = 4, q = 20, t = now - 100, h = { 4 } } } }
check("with several AHs the total uses the most recently scanned AH and says which", render():find("All 5 in bags|r |cff999999(Alliance)|r | 25c", 1, true) ~= nil)
setData({ m = 5, q = 5416, t = now - 7200, h = { 5 } })
MidasDB.prices["6933|1|Alliance"][2447].h = { 0 }
shift = false

-- pressing Shift while a tooltip is open redraws it, but only an item tooltip that has our Shift line
shift = false; count = 5
setData({ m = 5, q = 5416, t = now - 7200, h = { 5 } })
GameTooltip.AddLine = function() end
GameTooltip.AddDoubleLine = function() end
GameTooltip.Show = function() end
local showing = "item:2447"          -- what the tooltip shows: an item link, or nil for a unit
GameTooltip.GetItem = function() if showing then return "Peacebloom", showing end end
GameTooltip.IsShown = function() return true end
GameTooltip.RefreshData = function() GameTooltip.refreshed = GameTooltip.refreshed + 1 end
local function press(key) modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", key or "LSHIFT", 1) end

-- the bug: hovering a unit after an item. Redrawing a unit tooltip from addon code trips the client's
-- secret values, so it must never happen.
ns.AddTooltipLines(GameTooltip, 2447)       -- an item tooltip with the Shift line (5 carried)
showing = nil                                -- ...then the tooltip moves on to a player or NPC
press()
check("unit tooltip after an item: Shift does not redraw it", GameTooltip.refreshed == 0)
showing = "item:2447"
press()
check("and once it moved on, the old item is forgotten", GameTooltip.refreshed == 0)

-- an item tooltip without the Shift line (only one carried) has nothing to swap
count = 1
ns.AddTooltipLines(GameTooltip, 2447)
press()
check("no Shift line: no redraw", GameTooltip.refreshed == 0)

-- a different item than the one that got the Shift line
count = 5
ns.AddTooltipLines(GameTooltip, 2447)
showing = "item:785"
press()
check("a different item now showing: no redraw", GameTooltip.refreshed == 0)

ns.AddTooltipLines(GameTooltip, 2447)
showing = "item:2447"
press()
check("Shift press refreshes an open tooltip", GameTooltip.refreshed == 1)
modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", "RSHIFT", 0)
check("Shift release refreshes it again", GameTooltip.refreshed == 2)
modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", "LCTRL", 1)
check("other modifier keys are ignored", GameTooltip.refreshed == 2)
GameTooltip.IsShown = function() return false end
modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", "LSHIFT", 1)
check("no tooltip showing: nothing to refresh", GameTooltip.refreshed == 2)
-- older tooltips without RefreshData fall back to re-setting the link
GameTooltip.IsShown = function() return true end
GameTooltip.RefreshData = nil
local relinked
GameTooltip.GetItem = function() return "Peacebloom", "item:2447" end
GameTooltip.SetHyperlink = function(_, link) relinked = link end
modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", "LSHIFT", 1)
check("fallback re-sets the item link", relinked == "item:2447")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
