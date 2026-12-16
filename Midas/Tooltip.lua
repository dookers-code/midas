local _, ns = ...

-- How many of the item the player carries (bags only).
local function bagCount(itemID)
  if C_Item and C_Item.GetItemCount then
    local ok, n = pcall(C_Item.GetItemCount, itemID)
    if ok and type(n) == "number" then return n end
  end
  return 0
end

-- "Trend (7d)  +12%  (was 11g 33s)". Rising prices are green, falling red.
local function trendLine(rec)
  local pct, past, _, days = ns.Trend(rec, 7)
  if not pct then return "  Trend", "|cff999999collecting data|r" end
  local label
  if days >= 1 then label = ("  Trend (%dd)"):format(math.floor(days + 0.5))
  else label = ("  Trend (%dh)"):format(math.max(1, math.floor(days * 24 + 0.5))) end
  local change
  if pct >= 0.5 then change = ("|cff55ff55+%d%%|r"):format(math.floor(pct + 0.5))
  elseif pct <= -0.5 then change = ("|cffff6666-%d%%|r"):format(math.floor(-pct + 0.5))
  else change = "|cffffffffsteady|r" end
  return label, change .. "  |cff999999(was " .. ns.Money(past) .. ")|r"
end

-- "Buying 20   13s 2c each  +18%": what the cheapest 20 cost each, against the single lowest from the same look
-- at the AH (a live search within the hour, or the last full scan). nil when Midas doesn't know, or when it
-- costs the same as the lowest (a deep market: the line would only repeat "Lowest").
local BUY_AMOUNTS = { 20, 100 }
local function buyLine(key, itemID, n)
  if not ns.BuyEach then return nil end
  local each, low, src, t = ns.BuyEach(key, itemID, n)
  if not each then return nil end
  local over = (low and low > 0) and (each / low - 1) * 100 or 0
  if over < 0.5 then return nil end
  local stale = (time() - (t or 0)) > ns.S("staleHours") * 3600
  local label = ("%s  Buying %d|r"):format(stale and "|cff999999" or "|cffffffff", n)
  return label, ("%s each  |cffff9933+%d%%|r%s"):format(ns.Money(each), math.floor(over + 0.5),
    src == "live" and " |cff999999live|r" or "")
end

-- Which item each tooltip last got a Shift line for (weak keys: tooltips are never freed, but tidy anyway).
-- The Shift refresh below only redraws a tooltip that still shows that item.
local shiftItem = setmetatable({}, { __mode = "k" })

-- Layout note: the number of lines must not depend on the Shift key, or the tooltip jumps when it is pressed.
local function addLines(tooltip, itemID)
  shiftItem[tooltip] = nil
  if not ns.S("tooltip") or not itemID or not MidasDB.prices then return end
  local rows = ns.LookupItem(itemID)
  if #rows == 0 then return end
  local multi = #rows > 1
  tooltip:AddLine(" ")
  tooltip:AddLine("|cffffd100Midas|r")
  for _, r in ipairs(rows) do
    local rec = r.rec
    local stale = (time() - rec.t) > ns.S("staleHours") * 3600
    local label = multi and ("AH price (" .. r.label .. ")") or "AH price"
    tooltip:AddDoubleLine((stale and "|cff999999" or "|cffffffff") .. label .. "|r", ns.Money(r.mv))
    tooltip:AddDoubleLine("  Lowest", ns.Money(rec.m))
    local tl, tr = trendLine(rec)
    tooltip:AddDoubleLine(tl, tr)
    tooltip:AddLine(("|cff999999  %s listed, scanned %s|r"):format(ns.FmtNum(rec.q or 0), ns.Ago(rec.t)))
    for _, n in ipairs(BUY_AMOUNTS) do
      local bl, br = buyLine(r.key, itemID, n)
      if bl then tooltip:AddDoubleLine(bl, br) end
    end
  end

  -- everything you carry: one line that swaps its text when Shift is held (same height either way)
  local count = bagCount(itemID)
  if count > 1 then
    shiftItem[tooltip] = itemID
    local r = rows[1]
    if IsShiftKeyDown() then
      local total = (r.mv and r.mv > 0) and ns.Money(r.mv * count) or "|cff999999no price yet|r"
      tooltip:AddDoubleLine(("|cffffd100All %d in bags|r%s"):format(count, multi and (" |cff999999(" .. r.label .. ")|r") or ""), total)
    else
      tooltip:AddLine(("|cff999999Hold Shift: value of all %d in bags|r"):format(count))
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

-- The item ID a tooltip shows right now, or nil (a unit, a spell, nothing...).
local function shownItemID(tip)
  if not tip.GetItem then return nil end
  local ok, _, link = pcall(tip.GetItem, tip)
  if not ok or type(link) ~= "string" then return nil end
  return tonumber(link:match("item:(%d+)"))
end

-- A tooltip does not redraw when Shift is pressed while it is already showing, so do it ourselves, but
-- ONLY for an item tooltip that has our Shift line. Redrawing anything else from addon code is unsafe in the
-- current client: unit tooltips carry "secret values", and a redraw started by an addon makes Blizzard's own
-- tooltip code fail on them (hundreds of UnitPlayerControlled errors in BugGrabber, one per Shift press).
local mod = CreateFrame("Frame")
pcall(mod.RegisterEvent, mod, "MODIFIER_STATE_CHANGED")
mod:SetScript("OnEvent", function(_, _, key)
  if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
  local tip = GameTooltip
  if not (tip and tip.IsShown and tip:IsShown()) then return end
  local wanted = shiftItem[tip]
  if not wanted then return end
  if shownItemID(tip) ~= wanted then shiftItem[tip] = nil; return end   -- it moved on to a unit, spell...
  if tip.RefreshData then
    pcall(tip.RefreshData, tip)
  elseif tip.GetItem then
    local _, link = tip:GetItem()
    if link then pcall(tip.SetHyperlink, tip, link) end
  end
end)
