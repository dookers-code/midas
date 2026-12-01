local _, ns = ...

-- How many of the item the player carries (bags only).
local function bagCount(itemID)
  if C_Item and C_Item.GetItemCount then
    local ok, n = pcall(C_Item.GetItemCount, itemID)
    if ok and type(n) == "number" then return n end
  end
  return 0
end

local function addLines(tooltip, itemID)
  if not ns.S("tooltip") or not itemID or not MidasDB.prices then return end
  local rows = ns.LookupItem(itemID)
  if #rows == 0 then return end
  tooltip:AddLine(" ")
  tooltip:AddLine("|cffffd100Midas|r")
  for _, r in ipairs(rows) do
    local rec = r.rec
    local stale = (time() - rec.t) > ns.S("staleHours") * 3600
    tooltip:AddDoubleLine(
      ("%s%s|r  MV"):format(stale and "|cff999999" or "|cffffffff", r.label),
      ns.Money(r.mv))
    tooltip:AddDoubleLine(
      ("|cff999999  min / qty / scanned|r"),
      ("%s  |cff999999/ %s / %s|r"):format(ns.Money(rec.m), tostring(rec.q), ns.Ago(rec.t)))
  end

  -- everything you carry: hold Shift for its total value
  local count = bagCount(itemID)
  if count > 0 then
    if IsShiftKeyDown() then
      tooltip:AddLine(" ")
      tooltip:AddLine(("|cffffd100All %d in your bags|r"):format(count))
      for _, r in ipairs(rows) do
        if r.mv and r.mv > 0 then
          tooltip:AddDoubleLine(("  %s market"):format(r.label), ns.Money(r.mv * count))
        end
      end
      local vendor = ns.Post and ns.Post.VendorPrice and ns.Post.VendorPrice(itemID) or 0
      if vendor > 0 then tooltip:AddDoubleLine("  Vendor", ns.Money(vendor * count)) end
    elseif count > 1 then
      tooltip:AddLine(("|cff999999Hold Shift: value of all %d in your bags|r"):format(count))
    end
  end

  -- listings from the last full-mode live search, if recent (price and quantity only)
  local shown = false
  for _, r in ipairs(rows) do
    local ls = MidasDB.listings and MidasDB.listings[r.key] and MidasDB.listings[r.key][itemID]
    if ls and ls.l and #ls.l > 0 and (time() - ls.t) <= ns.S("staleHours") * 3600 then
      if not shown then tooltip:AddLine(" "); shown = true end
      tooltip:AddLine(("|cffb388ffLive listings|r (%s, %s)"):format(r.label, ns.Ago(ls.t)))
      for i = 1, math.min(#ls.l, 5) do
        local l = ls.l[i]
        tooltip:AddLine(("  %s x%d"):format(ns.Money(l.p), l.q or 1))
      end
    end
  end
  tooltip:Show()  -- resize to fit the new lines
end
ns.AddTooltipLines = addLines   -- exposed for the tests

if TooltipDataProcessor and Enum.TooltipDataType and Enum.TooltipDataType.Item then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if data and data.id then addLines(tooltip, data.id) end
  end)
else
  -- older tooltip API fallback
  local function hook(tooltip)
    tooltip:HookScript("OnTooltipSetItem", function(t)
      local _, link = t:GetItem()
      local id = link and tonumber(link:match("item:(%d+)"))
      addLines(t, id)
    end)
  end
  hook(GameTooltip); hook(ItemRefTooltip)
end

-- A tooltip does not redraw when Shift is pressed while it is already showing, so do it ourselves.
local mod = CreateFrame("Frame")
pcall(mod.RegisterEvent, mod, "MODIFIER_STATE_CHANGED")
mod:SetScript("OnEvent", function(_, _, key)
  if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
  local tip = GameTooltip
  if not (tip and tip.IsShown and tip:IsShown()) then return end
  if tip.RefreshData then
    pcall(tip.RefreshData, tip)
  elseif tip.GetItem then
    local _, link = tip:GetItem()
    if link then pcall(tip.SetHyperlink, tip, link) end
  end
end)
