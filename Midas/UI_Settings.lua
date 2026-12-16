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
  local bl = UI.Text(f, "Allow buying from the Shopping tab", "GameFontNormal")
  bl:SetPoint("LEFT", panel.buy, "RIGHT", 4, 0)
  local bh = UI.Text(f, "Buying is always two clicks (Buy, then Confirm). Turn this off to hide the Buy button; Shopping then only shows what to look for in Blizzard's Buy tab.", "GameFontHighlightSmall")
  bh:SetPoint("TOPLEFT", 36, -240); bh:SetTextColor(0.7, 0.7, 0.7); bh:SetWidth(700)

  panel.icons = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  panel.icons:SetPoint("TOPLEFT", 12, -268)
  local il2 = UI.Text(f, "Show gold / silver / copper as coin icons", "GameFontNormal")
  il2:SetPoint("LEFT", panel.icons, "RIGHT", 4, 0)

  labeled(f, "Bargains: % under market", -306)
  panel.snipe = UI.EditBox(f, 50, 20)
  panel.snipe:SetPoint("TOPLEFT", 220, -304)
  panel.snipe:SetNumeric(true)
  local h4 = UI.Text(f, "After each scan, the Scan tab lists items at least this far under market value. 0 = off.", "GameFontHighlightSmall")
  h4:SetPoint("TOPLEFT", 16, -328); h4:SetTextColor(0.7, 0.7, 0.7); h4:SetWidth(300)

  local save = UI.Button(f, "Save", 100, 24, function()
    ns.SetS("undercut", tonumber(panel.undercut:GetText()) or ns.defaults.undercut)
    local h = tonumber(panel.stale:GetText())
    ns.SetS("staleHours", (h and h > 0) and h or ns.defaults.staleHours)
    ns.SetS("priceGuard", tonumber(panel.guard:GetText()) or ns.defaults.priceGuard)
    ns.SetS("tooltip", panel.tip:GetChecked() and true or false)
    ns.SetS("enableBuying", panel.buy:GetChecked() and true or false)
    ns.SetS("moneyIcons", panel.icons:GetChecked() and true or false)
    local sp = tonumber(panel.snipe:GetText())
    ns.SetS("snipePct", (sp and sp >= 0 and sp < 100) and sp or ns.defaults.snipePct)
    ns.Print("settings saved")
  end)
  save:SetPoint("TOPLEFT", 16, -370)

  -- Diagnostics: which way of calling the purchase-quote function does the game accept? A quote spends no gold.
  local dh = UI.Text(f, "Diagnostic: purchase quote test (spends no gold)", "GameFontNormal")
  dh:SetPoint("TOPLEFT", 330, -262)
  local il = UI.Text(f, "Item id:", "GameFontHighlightSmall"); il:SetPoint("TOPLEFT", 330, -288)
  panel.diagId = UI.EditBox(f, 70, 20); panel.diagId:SetPoint("LEFT", il, "RIGHT", 8, 0)
  panel.diagId:SetNumeric(true); panel.diagId:SetText("2447")
  local ql = UI.Text(f, "Qty:", "GameFontHighlightSmall"); ql:SetPoint("LEFT", panel.diagId, "RIGHT", 14, 0)
  panel.diagQty = UI.EditBox(f, 50, 20); panel.diagQty:SetPoint("LEFT", ql, "RIGHT", 8, 0)
  panel.diagQty:SetNumeric(true); panel.diagQty:SetText("1")
  panel.diagStatus = UI.Text(f, "Open the AH. Press 1, wait 2 seconds, then press each of A-D one at a time and read the result.", "GameFontHighlightSmall")
  panel.diagStatus:SetPoint("TOPLEFT", 330, -372); panel.diagStatus:SetWidth(410)
  panel.diagStatus:SetTextColor(0.75, 0.75, 0.75)

  local function diagId() return tonumber(panel.diagId:GetText()) or 2447 end
  local function diagQty() return math.max(1, tonumber(panel.diagQty:GetText()) or 1) end

  -- 1: an ordinary item search (not protected); a quote needs a current search for that item
  local b1 = UI.Button(f, "1. Search item", 130, 24, function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    local id = diagId()
    C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(id),
      { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }, true)
    panel.diagStatus:SetText("Search sent for item " .. id .. ". Wait 2 seconds, then press A, B, C or D.")
  end)
  b1:SetPoint("TOPLEFT", 330, -314)

  -- The quote call itself must be the FIRST thing each click handler does; reporting happens afterwards.
  local function report(label)
    panel.diagStatus:SetText(label .. ": quote requested... waiting.")
    C_Timer.After(2.5, function()
      local S = ns.Shop
      local msg
      if S.lastQuote then
        msg = ("|cff55ff55%s WORKS.|r Quote %s total (%s each)."):format(label, ns.Money(S.lastQuote.total), ns.Money(S.lastQuote.unit))
        if C_AuctionHouse.CancelCommoditiesPurchase then C_AuctionHouse.CancelCommoditiesPurchase(diagId()) end
      elseif S.lastBlocked then
        msg = ("|cffff5555%s BLOCKED by the game:|r %s"):format(label, tostring(S.lastBlocked))
      elseif S.lastUnavailable then
        msg = ("|cffff9900%s: price unavailable.|r The call was allowed, but the server had no quote. Press 1 first and wait."):format(label)
      else
        msg = ("|cffff9900%s: no reply at all.|r Not blocked, but no quote either. Press 1 first and wait."):format(label)
      end
      panel.diagStatus:SetText(msg)
    end)
  end
  local function reset() ns.Shop.lastQuote, ns.Shop.lastUnavailable, ns.Shop.lastBlocked = nil, nil, nil end

  -- A: an ordinary template button inside the Midas window
  local bA = UI.Button(f, "A: normal", 80, 24, function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    reset()
    C_AuctionHouse.StartCommoditiesPurchase(diagId(), diagQty())
    report("A (normal button)")
  end)
  bA:SetPoint("TOPLEFT", 330, -344)

  -- B: a bare frame button with no Blizzard template
  local bB = CreateFrame("Button", nil, f)
  bB:SetSize(80, 24)
  bB:SetPoint("LEFT", bA, "RIGHT", 6, 0)
  local bBbg = bB:CreateTexture(nil, "BACKGROUND"); bBbg:SetAllPoints(); bBbg:SetColorTexture(0.3, 0.2, 0.5, 1)
  local bBt = bB:CreateFontString(nil, "OVERLAY", "GameFontNormal"); bBt:SetPoint("CENTER"); bBt:SetText("B: bare")
  bB:SetScript("OnClick", function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    reset()
    C_AuctionHouse.StartCommoditiesPurchase(diagId(), diagQty())
    report("B (bare button)")
  end)

  -- C: a button outside the Midas window and the auction house hierarchy (parented to the screen)
  local bC = CreateFrame("Button", nil, UIParent)
  bC:SetSize(80, 24)
  bC:SetFrameStrata("FULLSCREEN_DIALOG")
  bC:SetPoint("LEFT", bB, "RIGHT", 6, 0)
  local bCbg = bC:CreateTexture(nil, "BACKGROUND"); bCbg:SetAllPoints(); bCbg:SetColorTexture(0.5, 0.3, 0.1, 1)
  local bCt = bC:CreateFontString(nil, "OVERLAY", "GameFontNormal"); bCt:SetPoint("CENTER"); bCt:SetText("C: outside")
  bC:SetScript("OnClick", function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    reset()
    C_AuctionHouse.StartCommoditiesPurchase(diagId(), diagQty())
    report("C (outside the window)")
  end)
  f:HookScript("OnShow", function() bC:Show() end)
  f:HookScript("OnHide", function() bC:Hide() end)

  -- D: same as A but passing the lowest price we last saw as a third argument
  local bD = UI.Button(f, "D: +price", 80, 24, function()
    if not ns.IsAHOpen() then panel.diagStatus:SetText("Open the auction house first."); return end
    reset()
    local id = diagId()
    local info = ns.LookupItem(id)[1]
    C_AuctionHouse.StartCommoditiesPurchase(id, diagQty(), info and info.rec.m or 1)
    report("D (with a price argument)")
  end)
  bD:SetPoint("LEFT", bC, "RIGHT", 6, 0)

  local reset = UI.Button(f, "Reset to defaults", 140, 24, function()
    MidasDB.settings = { pos = MidasDB.settings and MidasDB.settings.pos }
    panel.undercut:SetText(tostring(ns.S("undercut")))
    panel.stale:SetText(tostring(ns.S("staleHours")))
    panel.guard:SetText(tostring(ns.S("priceGuard")))
    panel.tip:SetChecked(ns.S("tooltip"))
    panel.buy:SetChecked(ns.S("enableBuying"))
    panel.icons:SetChecked(ns.S("moneyIcons"))
    panel.snipe:SetText(tostring(ns.S("snipePct")))
  end)
  reset:SetPoint("LEFT", save, "RIGHT", 10, 0)
end, function()
  panel.undercut:SetText(tostring(ns.S("undercut")))
  panel.stale:SetText(tostring(ns.S("staleHours")))
  panel.guard:SetText(tostring(ns.S("priceGuard")))
  panel.tip:SetChecked(ns.S("tooltip"))
  panel.buy:SetChecked(ns.S("enableBuying"))
  panel.icons:SetChecked(ns.S("moneyIcons"))
  panel.snipe:SetText(tostring(ns.S("snipePct")))
end)
