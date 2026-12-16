local _, ns = ...
local UI = ns.UI

local FULL_COOLDOWN = 15 * 60   -- observed: a full scan worked 16 min after the previous one; hint only, never enforced
local MAX_ROWS = 3   -- auction houses listed (Alliance, Horde, neutral at most); bargains go below
local COLS = {  -- title, x, width
  { "Auction house", 14, 100 }, { "Last scanned at", 120, 130 }, { "Items", 255, 60 },
  { "Last full scan", 325, 110 }, { "Cooldown (est.)", 445, 125 }, { "Last quick scan", 580, 120 },
}

local panel = { rows = {} }

local function fmtDur(s)
  s = math.max(0, math.floor(s))
  return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- Bargains (#23): the newest scan's list, from MidasDB.bargains (Scanner.lua, ns.FindBargains).
local function newestBargains()
  local best
  for key, b in pairs(MidasDB.bargains or {}) do
    if not best or (b.t or 0) > (best.t or 0) then best = b; best.key = key end
  end
  return best
end

local function refreshBargains()
  if not panel.bargainList then return end
  local pct = ns.S("snipePct") or 0
  local b = newestBargains()
  local list = (b and b.list) or {}
  if pct <= 0 then
    panel.bargainInfo:SetText("|cff999999Off: set a percentage in Settings to look for them after each scan.|r")
  elseif not b then
    panel.bargainInfo:SetText(("|cff999999After each scan: items listed at least %d%% under their market value.|r"):format(pct))
  elseif #list == 0 then
    panel.bargainInfo:SetText(("|cff999999None at least %d%% under market value in the %s scan %s (%s).|r"):format(
      b.pct or pct, b.mode or "last", ns.Ago(b.t), ns.AHLabel(b.key)))
  else
    panel.bargainInfo:SetText(("%d at least %d%% under market value, %s scan %s (%s). Click one to search it."):format(
      #list, b.pct or pct, b.mode or "last", ns.Ago(b.t), ns.AHLabel(b.key)))
  end
  panel.shopAll:SetEnabled(#list > 0 and ns.ShopForItems ~= nil)
  panel.bargainList:SetData(list, true)
end

local function refresh()
  if not panel.status then return end
  local open = ns.IsAHOpen()
  if open then
    panel.ah:SetText("Auction house: |cff3fb27fopen|r   (" .. ns.AHLabel(ns.CurrentAHKey()) .. ")")
  else
    panel.ah:SetText("Auction house: |cffe66767closed|r. Open it to scan.")
  end
  panel.full:SetEnabled(open and not ns.IsScanning())
  panel.quick:SetEnabled(open and not ns.IsScanning())

  local keys = {}
  for key in pairs(MidasDB.prices or {}) do keys[#keys + 1] = key end
  table.sort(keys)
  local now = time()
  for i = 1, MAX_ROWS do
    local row, key = panel.rows[i], keys[i]
    if key then
      local n = 0
      for _ in pairs(MidasDB.prices[key]) do n = n + 1 end
      local ls = (MidasDB.lastScan and MidasDB.lastScan[key]) or {}
      row[1]:SetText(ns.AHLabel(key))
      row[2]:SetText(ls.zone or "|cff999999?|r")
      row[3]:SetText(tostring(n))
      row[4]:SetText(ls.full and ns.Ago(ls.full) or "|cff999999never|r")
      if ls.full and now - ls.full < FULL_COOLDOWN then
        row[5]:SetText("|cffff9900~" .. fmtDur(FULL_COOLDOWN - (now - ls.full)) .. " left|r")
      else
        row[5]:SetText(ls.full and "|cff3fb27fprobably ready|r" or "|cff999999-|r")
      end
      row[6]:SetText(ls.quick and ns.Ago(ls.quick) or "|cff999999never|r")
      for c = 1, #COLS do row[c]:Show() end
    else
      for c = 1, #COLS do row[c]:Hide() end
    end
  end
  panel.none:SetShown(#keys == 0)
  refreshBargains()
end

UI.RegisterPanel("scan", "Scan", function(f)
  panel.frame = f
  panel.ah = UI.Text(f, "", "GameFontHighlight")
  panel.ah:SetPoint("TOPLEFT", 14, -14)

  panel.full = UI.Primary(UI.Button(f, "Full scan", 130, 28, function() ns.StartScan() end))
  panel.full:SetPoint("TOPLEFT", 14, -44)
  panel.quick = UI.Button(f, "Quick scan", 130, 28, function() ns.StartQuickScan() end)
  panel.quick:SetPoint("LEFT", panel.full, "RIGHT", 10, 0)

  local hint = UI.Text(f, "Full: every auction, server-limited (cooldown about 15 min).  Quick: lowest price and quantity per item, much less throttled.", "GameFontHighlightSmall")
  hint:SetPoint("TOPLEFT", 14, -80)
  hint:SetWidth(720)
  hint:SetTextColor(0.7, 0.7, 0.7)

  local sh = UI.Text(f, "Status", "GameFontNormal")
  sh:SetPoint("TOPLEFT", 14, -112)
  panel.status = UI.Text(f, "Idle.", "GameFontHighlight")
  panel.status:SetPoint("TOPLEFT", 14, -132)
  panel.status:SetWidth(720)

  panel.barBg = f:CreateTexture(nil, "BACKGROUND")
  panel.barBg:SetPoint("TOPLEFT", 14, -154)
  panel.barBg:SetSize(500, 10)
  panel.barBg:SetColorTexture(1, 1, 1, 0.08)
  panel.bar = CreateFrame("StatusBar", nil, f)
  panel.bar:SetPoint("TOPLEFT", 14, -154)
  panel.bar:SetSize(500, 10)
  panel.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
  panel.bar:SetStatusBarColor(UI.C.accent[1], UI.C.accent[2], UI.C.accent[3], 0.9)
  panel.bar:SetMinMaxValues(0, 1)
  panel.bar:SetValue(0)
  panel.bar:Hide()
  panel.barBg:Hide()

  local th = UI.Text(f, "Scanned auction houses", "GameFontNormal")
  th:SetPoint("TOPLEFT", 14, -176)
  for c, col in ipairs(COLS) do
    local h = UI.Text(f, col[1], "GameFontNormalSmall")
    h:SetPoint("TOPLEFT", col[2], -200)
  end
  for i = 1, MAX_ROWS do
    panel.rows[i] = {}
    for c, col in ipairs(COLS) do
      local fs = UI.Text(f, "", "GameFontHighlight")
      fs:SetPoint("TOPLEFT", col[2], -220 - (i - 1) * 20)
      fs:SetWidth(col[3])
      panel.rows[i][c] = fs
    end
  end
  panel.none = UI.Text(f, "No scans yet.", "GameFontHighlight")
  panel.none:SetPoint("TOPLEFT", 14, -220)
  panel.none:SetTextColor(0.6, 0.6, 0.6)

  -- Bargains from the last scan: a short list, each a click away from a live search on the Shopping tab.
  -- Buying stays there, two clicks (Buy, Confirm): nothing here buys.
  local bh = UI.Text(f, "Bargains", "GameFontNormal")
  bh:SetPoint("TOPLEFT", 14, -290)
  panel.bargainInfo = UI.Text(f, "", "GameFontHighlightSmall")
  panel.bargainInfo:SetPoint("LEFT", bh, "RIGHT", 10, 0)
  panel.bargainInfo:SetWidth(470)
  panel.bargainInfo:SetJustifyH("LEFT")
  panel.bargainInfo:SetWordWrap(false)
  panel.shopAll = UI.Button(f, "Search them all", 130, 22, function()
    local b = newestBargains()
    if not (b and b.list and #b.list > 0 and ns.ShopForItems) then return end
    local ids = {}
    for i, d in ipairs(b.list) do ids[i] = d.id end
    ns.ShopForItems("Bargains", ids)
  end)
  panel.shopAll:SetPoint("TOPRIGHT", -14, -286)
  local BCOLS = { { "Item", 4 }, { "Lowest", 330 }, { "Market value", 440 }, { "Under", 560 }, { "Listed", 640 } }
  for _, c in ipairs(BCOLS) do
    local hd = UI.Text(f, c[1], "GameFontNormalSmall")
    hd:SetPoint("TOPLEFT", 14 + c[2], -314)
  end
  local holder = CreateFrame("Frame", nil, f)
  holder:SetPoint("TOPLEFT", 14, -330)
  holder:SetPoint("BOTTOMRIGHT", -14, 6)
  panel.bargainList = UI.List(holder, {
    rows = 6,   -- 6 x 20 px fit the 126 px from -330 to the bottom
    build = function(row)
      row.cols = {}
      local widths = { 320, 105, 115, 75, 70 }
      for c, col in ipairs(BCOLS) do
        local fs = UI.Text(row, "", "GameFontHighlight")
        fs:SetPoint("LEFT", col[2], 0)
        fs:SetWidth(widths[c])
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(false)
        row.cols[c] = fs
      end
      row:SetScript("OnClick", function(self)
        if self.itemID and ns.ShopForItems then
          ns.ShopForItems(ns.ItemName and ns.ItemName(self.itemID) or ("item " .. self.itemID), { self.itemID })
        end
      end)
      row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.itemID = d.id
      row.cols[1]:SetText((ns.ItemName and ns.ItemName(d.id)) or ("item " .. d.id))
      row.cols[2]:SetText(ns.MoneyShort(d.p))
      row.cols[3]:SetText(ns.MoneyShort(d.mv))
      row.cols[4]:SetText(("|cff3fb27f-%d%%|r"):format(math.floor(d.off * 100 + 0.5)))
      row.cols[5]:SetText(ns.FmtNum(d.q))
    end,
  })
end, refresh, refresh)

-- progress: frac 0..1 draws the bar, nil shows an indeterminate scan as text only
ns.OnProgress = function(frac, text, clear)
  if not panel.bar then return end
  if clear then panel.bar:Hide(); panel.barBg:Hide(); return end
  if text then panel.status:SetText(text) end
  panel.barBg:Show()
  panel.bar:Show()
  panel.bar:SetValue(frac or 0)
end

-- live status line fed by the scanner's log
ns.OnLog = function(msg)
  if panel.status then panel.status:SetText(msg) end
  if panel.frame and panel.frame:IsShown() then refresh() end
end
local prevDone = ns.OnScanDone
ns.OnScanDone = function(...)
  if prevDone then prevDone(...) end
  if panel.frame and panel.frame:IsShown() then refresh() end
  if ns.OnPricesChanged then ns.OnPricesChanged() end
end

-- button state follows the AH opening and closing
local f = CreateFrame("Frame")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent", function() C_Timer.After(0.1, refresh) end)
