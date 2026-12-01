local _, ns = ...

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
  -- listings from the last full-mode live search, if recent
  local shown = false
  for _, r in ipairs(rows) do
    local ls = MidasDB.listings and MidasDB.listings[r.key] and MidasDB.listings[r.key][itemID]
    if ls and ls.l and #ls.l > 0 and (time() - ls.t) <= ns.S("staleHours") * 3600 then
      if not shown then tooltip:AddLine(" "); shown = true end
      tooltip:AddLine(("|cffb388ffLive listings|r (%s, %s)"):format(r.label, ns.Ago(ls.t)))
      for i = 1, math.min(#ls.l, 5) do
        local l = ls.l[i]
        tooltip:AddDoubleLine(("  %s x%d"):format(ns.Money(l.p), l.q or 1), "|cff999999" .. tostring(l.o or "?") .. "|r")
      end
    end
  end
  tooltip:Show()  -- resize to fit the new lines
end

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
