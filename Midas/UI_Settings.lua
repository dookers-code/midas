local _, ns = ...
local UI = ns.UI

local panel = {}

local function labeled(f, text, y)
  local fs = UI.Text(f, text, "GameFontNormal")
  fs:SetPoint("TOPLEFT", 16, y)
  return fs
end

UI.RegisterPanel("settings", "Settings", function(f)
  labeled(f, "Undercut amount (copper)", -20)
  panel.undercut = UI.EditBox(f, 80, 20)
  panel.undercut:SetPoint("TOPLEFT", 260, -18)
  panel.undercut:SetNumeric(true)
  local h1 = UI.Text(f, "How far below the lowest competing price to post. 0 = match it (useful if ties favour the newest listing).", "GameFontHighlightSmall")
  h1:SetPoint("TOPLEFT", 16, -42); h1:SetTextColor(0.7, 0.7, 0.7); h1:SetWidth(720)

  labeled(f, "Stale data after (hours)", -76)
  panel.stale = UI.EditBox(f, 80, 20)
  panel.stale:SetPoint("TOPLEFT", 260, -74)
  panel.stale:SetNumeric(true)
  local h2 = UI.Text(f, "Scan data older than this is shown dimmed in tooltips and the price list.", "GameFontHighlightSmall")
  h2:SetPoint("TOPLEFT", 16, -98); h2:SetTextColor(0.7, 0.7, 0.7); h2:SetWidth(720)

  labeled(f, "Price guard (%)", -132)
  panel.guard = UI.EditBox(f, 80, 20)
  panel.guard:SetPoint("TOPLEFT", 260, -130)
  panel.guard:SetNumeric(true)
  local h3 = UI.Text(f, "Shopping: if a purchase quote is this much above what the listings showed, Confirm needs Shift held. 0 = off.", "GameFontHighlightSmall")
  h3:SetPoint("TOPLEFT", 16, -154); h3:SetTextColor(0.7, 0.7, 0.7); h3:SetWidth(720)

  panel.tip = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  panel.tip:SetPoint("TOPLEFT", 12, -184)
  local tl = UI.Text(f, "Show Midas info in item tooltips", "GameFontNormal")
  tl:SetPoint("LEFT", panel.tip, "RIGHT", 4, 0)

  panel.buy = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  panel.buy:SetPoint("TOPLEFT", 12, -214)
  local bl = UI.Text(f, "Try buying from the Shopping tab (experimental)", "GameFontNormal")
  bl:SetPoint("LEFT", panel.buy, "RIGHT", 4, 0)
  local bh = UI.Text(f, "Off by default: the game currently blocks addons from purchasing and shows a warning popup each time.", "GameFontHighlightSmall")
  bh:SetPoint("TOPLEFT", 36, -240); bh:SetTextColor(0.7, 0.7, 0.7); bh:SetWidth(700)

  local save = UI.Button(f, "Save", 100, 24, function()
    ns.SetS("undercut", tonumber(panel.undercut:GetText()) or ns.defaults.undercut)
    local h = tonumber(panel.stale:GetText())
    ns.SetS("staleHours", (h and h > 0) and h or ns.defaults.staleHours)
    ns.SetS("priceGuard", tonumber(panel.guard:GetText()) or ns.defaults.priceGuard)
    ns.SetS("tooltip", panel.tip:GetChecked() and true or false)
    ns.SetS("enableBuying", panel.buy:GetChecked() and true or false)
    ns.Print("settings saved")
  end)
  save:SetPoint("TOPLEFT", 16, -272)

  -- Diagnostics: does the game accept a purchase-quote call from this button? Spends no gold (a quote is not a purchase).
  local dh = UI.Text(f, "Diagnostic: purchase quote test (spends no gold)", "GameFontNormal")
  dh:SetPoint("TOPLEFT", 330, -270)
  local il = UI.Text(f, "Item id:", "GameFontHighlightSmall"); il:SetPoint("TOPLEFT", 330, -296)
  panel.diagId = UI.EditBox(f, 70, 20); panel.diagId:SetPoint("LEFT", il, "RIGHT", 8, 0)
  panel.diagId:SetNumeric(true); panel.diagId:SetText("2447")
  local ql = UI.Text(f, "Qty:", "GameFontHighlightSmall"); ql:SetPoint("LEFT", panel.diagId, "RIGHT", 14, 0)
  panel.diagQty = UI.EditBox(f, 50, 20); panel.diagQty:SetPoint("LEFT", ql, "RIGHT", 8, 0)
  panel.diagQty:SetNumeric(true); panel.diagQty:SetText("1")
  panel.diagStatus = UI.Text(f, "Open the AH. Press 1, wait for the results, then press 2.", "GameFontHighlightSmall")
  panel.diagStatus:SetPoint("TOPLEFT", 330, -358); panel.diagStatus:SetWidth(400)
  panel.diagStatus:SetTextColor(0.75, 0.75, 0.75)

  local function diagId() return tonumber(panel.diagId:GetText()) or 2447 end
  local function diagQty() return math.max(1, tonumber(panel.diagQty:GetText()) or 1) end

  -- 1: an ordinary item search (not protected); the quote needs a current search for that item
  local b1 = UI.Button(f, "1. Search item", 130, 24, function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    local id = diagId()
    C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(id),
      { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }, true)
    panel.diagStatus:SetText("Search sent for item " .. id .. ". Now press 2.")
  end)
  b1:SetPoint("TOPLEFT", 330, -324)

  -- 2: the bare call, nothing before it, straight from the click
  local b2 = UI.Button(f, "2. Request quote", 140, 24, function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    ns.Shop.lastQuote, ns.Shop.lastUnavailable, ns.Shop.lastBlocked = nil, nil, nil
    C_AuctionHouse.StartCommoditiesPurchase(diagId(), diagQty())
    panel.diagStatus:SetText("Quote requested... waiting.")
    C_Timer.After(2.5, function()
      local S = ns.Shop
      local msg
      if S.lastQuote then
        msg = ("|cff55ff55The call WORKS from this button.|r Quote: %s total (%s each)."):format(ns.Money(S.lastQuote.total), ns.Money(S.lastQuote.unit))
        if C_AuctionHouse.CancelCommoditiesPurchase then C_AuctionHouse.CancelCommoditiesPurchase(diagId()) end
      elseif S.lastBlocked then
        msg = "|cffff5555The game BLOCKED it:|r " .. tostring(S.lastBlocked)
      elseif S.lastUnavailable then
        msg = "|cffff9900Price unavailable|r (item not searched yet, or no listings). Press 1 first, wait, then 2."
      else
        msg = "|cffff9900No reply at all.|r Not blocked, but no quote. Try pressing 1 first."
      end
      panel.diagStatus:SetText(msg)
    end)
  end)
  b2:SetPoint("LEFT", b1, "RIGHT", 8, 0)

  local reset = UI.Button(f, "Reset to defaults", 140, 24, function()
    MidasDB.settings = { pos = MidasDB.settings and MidasDB.settings.pos }
    panel.undercut:SetText(tostring(ns.S("undercut")))
    panel.stale:SetText(tostring(ns.S("staleHours")))
    panel.guard:SetText(tostring(ns.S("priceGuard")))
    panel.tip:SetChecked(ns.S("tooltip"))
    panel.buy:SetChecked(ns.S("enableBuying"))
  end)
  reset:SetPoint("LEFT", save, "RIGHT", 10, 0)
end, function()
  panel.undercut:SetText(tostring(ns.S("undercut")))
  panel.stale:SetText(tostring(ns.S("staleHours")))
  panel.guard:SetText(tostring(ns.S("priceGuard")))
  panel.tip:SetChecked(ns.S("tooltip"))
  panel.buy:SetChecked(ns.S("enableBuying"))
end)
