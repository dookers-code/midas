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
