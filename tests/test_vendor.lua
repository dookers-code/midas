-- Run with: lua5.1 tests/test_vendor.lua   (from the repo root)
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
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function runTimers() local t = timers; timers = {}; for _, fn in ipairs(t) do fn() end end

-- A merchant: Crystal Vial 5 for 22s, Empty Vial 1 for 20c, a token bought with currency, a free item,
-- a limited-stock pattern, and a slot whose item ID only comes from its link.
local goods = {
  { id = 8925, price = 2200, stackCount = 5, numAvailable = -1 },
  { id = 3371, price = 20, stackCount = 1, numAvailable = -1 },
  { id = 5000, price = 0, stackCount = 1, numAvailable = -1, hasExtendedCost = true },
  { id = 5001, price = 0, stackCount = 1, numAvailable = -1 },
  { id = 6000, price = 5000, stackCount = 1, numAvailable = 2 },
  { linkOnly = 7000, price = 300, stackCount = 1, numAvailable = -1 },
}
_G.GetMerchantNumItems = function() return #goods end
_G.C_MerchantFrame = { GetItemInfo = function(i) local g = goods[i]; return g and {
  price = g.price, stackCount = g.stackCount, numAvailable = g.numAvailable, hasExtendedCost = g.hasExtendedCost, name = "x" } end }
_G.GetMerchantItemID = function(i) return goods[i] and goods[i].id end
_G.GetMerchantItemLink = function(i) local g = goods[i]; return g and g.linkOnly and ("|Hitem:" .. g.linkOnly .. ":::|h[x]|h") end

assert(loadfile("Midas/Vendor.lua"))("Midas", ns)
local V = ns.Vendor
local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

check("listens for MERCHANT_SHOW", frame.events.MERCHANT_SHOW and frame.events.MERCHANT_UPDATE)
local changed = 0
ns.OnCraftsChanged = function() changed = changed + 1 end
frame.onEvent(frame, "MERCHANT_SHOW"); frame.onEvent(frame, "MERCHANT_UPDATE")
check("a burst of merchant events reads once, a moment later", MidasDB.vendor == nil and #timers == 1)
runTimers()

local v = MidasDB.vendor
check("price per item for a multi-item purchase (5 for 22s = 4s 40c each)", v[8925] and v[8925].p == 440 and v[8925].s == 5)
check("single items keep their price", v[3371].p == 20)
check("items bought with a currency are not gold prices", v[5000] == nil)
check("free items are skipped", v[5001] == nil)
check("limited stock is marked", v[6000].lim == true and v[3371].lim == nil)
check("an item ID from the link when GetMerchantItemID has none", v[7000] and v[7000].p == 300)
check("the Craft tab is told prices changed", changed == 1)
check("V.Price looks one up", V.Price(8925) == 440 and V.Price(1) == nil)
check("probe names the API and keeps raw samples", MidasDB.probe.merchant.api == "C_MerchantFrame.GetItemInfo"
  and #MidasDB.probe.merchant.samples == 3 and MidasDB.probe.merchant.samples[1].raw.stackCount == 5)

-- another merchant sells it dearer: the cheaper price stays; cheaper: it replaces
goods[1].price = 3000
clock = clock + 60
V.Record()
check("a dearer merchant doesn't replace a cheaper price", v[8925].p == 440 and v[8925].t == clock)
goods[1].price = 2000
V.Record()
check("a cheaper merchant replaces it", v[8925].p == 400)
-- a price over 30 days old is replaced even by a dearer one (prices change)
goods[1].price = 3000
clock = clock + 31 * 86400
v[8925].t = clock - 31 * 86400
V.Record()
check("a month-old price is replaced", v[8925].p == 600)

-- older clients: GetMerchantItemInfo returns values instead of a table
_G.C_MerchantFrame = nil
_G.GetMerchantItemInfo = function(i)
  local g = goods[i]
  return "x", 0, g.price, g.stackCount, g.numAvailable, true, true, g.hasExtendedCost or false
end
MidasDB.vendor = nil
V.Record()
check("the older merchant API works too", MidasDB.vendor[3371].p == 20 and MidasDB.vendor[5000] == nil)
check("and the probe says which API it used", MidasDB.probe.merchant.api == "GetMerchantItemInfo")

-- no merchant API at all: nothing recorded, nothing breaks
_G.GetMerchantItemInfo, _G.GetMerchantNumItems = nil, nil
MidasDB.vendor = nil
check("no merchant API: records nothing", V.Record() == 0)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
