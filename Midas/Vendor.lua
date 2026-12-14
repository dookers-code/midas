local _, ns = ...

-- Vendor prices (crafting step 2). While a merchant window is open, every item it sells for gold is saved with
-- its price per item, so recipes can cost reagents like vials and thread at the vendor's price when that's
-- cheaper than the auction house.
--
--   MidasDB.vendor[itemID] = { p = copper per item, s = how many one purchase gives, t = when seen,
--                              lim = true for limited stock }
-- If two merchants sell the same item, the cheaper price is kept.
-- MidasDB.probe.merchant keeps which merchant API this client has and the raw answers for 3 items, so the field
-- names can be checked (CLAUDE.md: build from probes of this client). Nothing here is a protected call.
local V = {}
ns.Vendor = V

V.SAMPLES = 3

-- Item i of the open merchant: { id, price (for one purchase), stack, available, currency } or nil.
-- Newer clients have C_MerchantFrame.GetItemInfo(i) returning a table; older ones GetMerchantItemInfo(i)
-- returning values. The item ID comes from GetMerchantItemID, or failing that from the item link.
function V.ReadItem(i)
  local info
  if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
    local ok, t = pcall(C_MerchantFrame.GetItemInfo, i)
    if ok and type(t) == "table" then
      info = { price = t.price, stack = t.stackCount, available = t.numAvailable,
               currency = t.hasExtendedCost, raw = t }
    end
  end
  if not info and GetMerchantItemInfo then
    local ok, _, _, price, quantity, numAvailable, _, _, extendedCost = pcall(GetMerchantItemInfo, i)
    if ok then
      info = { price = price, stack = quantity, available = numAvailable, currency = extendedCost,
               raw = { price = price, quantity = quantity, numAvailable = numAvailable, extendedCost = extendedCost } }
    end
  end
  if not info then return nil end
  local id
  if GetMerchantItemID then
    local ok, v = pcall(GetMerchantItemID, i)
    if ok then id = v end
  end
  if not id and GetMerchantItemLink then
    local ok, link = pcall(GetMerchantItemLink, i)
    if ok and type(link) == "string" then id = tonumber(link:match("item:(%d+)")) end
  end
  info.id = id
  return info
end

-- Read the whole open merchant into MidasDB.vendor. Returns how many prices were saved.
function V.Record(now)
  now = now or time()
  local n = 0
  local count = 0
  if GetMerchantNumItems then
    local ok, v = pcall(GetMerchantNumItems)
    if ok and type(v) == "number" then count = v end
  end
  MidasDB.vendor = MidasDB.vendor or {}
  local probe = { t = now, items = count, samples = {},
    api = (C_MerchantFrame and C_MerchantFrame.GetItemInfo) and "C_MerchantFrame.GetItemInfo"
      or (GetMerchantItemInfo and "GetMerchantItemInfo") or "none" }
  for i = 1, count do
    local it = V.ReadItem(i)
    if it and #probe.samples < V.SAMPLES then
      probe.samples[#probe.samples + 1] = { index = i, id = it.id, raw = it.raw }
    end
    -- only items bought with gold: not for currencies or tokens, and not free
    if it and it.id and type(it.price) == "number" and it.price > 0 and not it.currency then
      local stack = (type(it.stack) == "number" and it.stack > 0) and it.stack or 1
      local each = it.price / stack
      local old = MidasDB.vendor[it.id]
      if not old or each <= old.p or now - (old.t or 0) > 30 * 86400 then
        MidasDB.vendor[it.id] = { p = each, s = stack, t = now,
          lim = (type(it.available) == "number" and it.available >= 0) or nil }
      else
        old.t = now   -- still sold here at the price we know (or dearer)
      end
      n = n + 1
    end
  end
  MidasDB.probe = MidasDB.probe or {}
  MidasDB.probe.merchant = probe
  if n > 0 and ns.OnCraftsChanged then pcall(ns.OnCraftsChanged) end   -- recipe costs may have dropped
  return n
end

-- The vendor's price for one item, or nil.
function V.Price(id)
  local v = MidasDB.vendor and id and MidasDB.vendor[id]
  return v and v.p or nil
end

-- Events: the merchant fills in over a few updates; read once they stop.
local pending = false
local function later()
  if pending then return end
  pending = true
  local function run() pending = false; pcall(V.Record) end
  if C_Timer and C_Timer.After then C_Timer.After(0.5, run) else run() end
end
V.handlers = { MERCHANT_SHOW = later, MERCHANT_UPDATE = later }

local f = CreateFrame("Frame")
for ev in pairs(V.handlers) do pcall(f.RegisterEvent, f, ev) end
f:SetScript("OnEvent", function(_, ev) local h = V.handlers[ev]; if h then h() end end)
