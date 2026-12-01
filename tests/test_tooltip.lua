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
ns.Money = function(c) return ("%dc"):format(math.floor(c + 0.5)) end   -- plain text keeps the assertions readable
ns.Post = { VendorPrice = function(id) return id == 2447 and 2 or 0 end }
load("Midas/Tooltip.lua")
local modFrame = frames[#frames]

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

local now = time()
MidasDB.prices = { ["6933|1|Alliance"] = { [2447] = { m = 5, q = 100, t = now, h = { 5 } } } }
MidasDB.listings = { ["6933|1|Alliance"] = { [2447] = { t = now, k = "commodity", l = {
  { p = 5, q = 200, o = "Alice" }, { p = 6, q = 50, o = "Bob" } } } } }

local function render()
  local lines = {}
  local tip = {
    AddLine = function(_, t) lines[#lines + 1] = t end,
    AddDoubleLine = function(_, l, r) lines[#lines + 1] = l .. " | " .. r end,
    Show = function() end,
  }
  ns.AddTooltipLines(tip, 2447)
  return table.concat(lines, "\n")
end

-- no seller names anywhere
local text = render()
check("tooltip shows the market value line", text:find("Alliance|r  MV | 5", 1, true) ~= nil or text:find("MV", 1, true) ~= nil)
check("live listings show price and quantity", text:find("5c x200", 1, true) ~= nil and text:find("6c x50", 1, true) ~= nil)
check("seller names are not shown", not text:find("Alice", 1, true) and not text:find("Bob", 1, true))

-- Shift: the value of everything in the bags
check("without Shift a hint is shown for stacks", text:find("Hold Shift: value of all 5 in your bags", 1, true) ~= nil)
check("without Shift no totals are shown", not text:find("All 5 in your bags", 1, true))
shift = true
text = render()
check("with Shift the total market value of all carried is shown (5 x 5c = 25c)", text:find("All 5 in your bags", 1, true) ~= nil and text:find("market | 25c", 1, true) ~= nil)
check("with Shift the vendor total is shown (5 x 2c = 10c)", text:find("Vendor | 10c", 1, true) ~= nil)
check("with Shift the hint is gone", not text:find("Hold Shift", 1, true))
count = 12
text = render()
check("total follows the count (12 x 5c = 60c)", text:find("market | 60c", 1, true) ~= nil)
count = 0
text = render()
check("nothing carried: no bag section at all", not text:find("in your bags", 1, true) and not text:find("Hold Shift", 1, true))
count = 1; shift = false
text = render()
check("a single item carried: no hint (nothing to multiply)", not text:find("Hold Shift", 1, true))
shift = true
check("a single item with Shift still shows its value", render():find("All 1 in your bags", 1, true) ~= nil)

-- pressing Shift while a tooltip is open redraws it
shift = false; count = 5
GameTooltip.IsShown = function() return true end
GameTooltip.RefreshData = function() GameTooltip.refreshed = GameTooltip.refreshed + 1 end
modFrame.scripts.OnEvent(modFrame, "MODIFIER_STATE_CHANGED", "LSHIFT", 1)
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
