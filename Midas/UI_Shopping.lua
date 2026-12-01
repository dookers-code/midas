local _, ns = ...
local UI = ns.UI
local G = ns.Groups
local Q = ns.Query

-- Shopping tab: pick a group (or type a search), pull fresh prices for those items from the open auction
-- house, then select an item to see its listings and buy. Purchases always go through Shop's confirm step.
local MAX_ITEMS = 100

local panel = { source = nil, ids = {}, sel = nil, sort = "pct", desc = false, selListing = nil, data = {} }

ns.ShoppingPanel = panel   -- exposed for the end-to-end test

local function ahKey()
  local cur = ns.IsAHOpen() and ns.CurrentAHKey()
  if cur and MidasDB.prices and MidasDB.prices[cur] then return cur end
  return cur or MidasDB.activeAH
end

local function setStatus(text) if panel.status then panel.status:SetText(text or "") end end

---------------------------------------------------------------------------
-- results (left)
---------------------------------------------------------------------------
local function buildResultRows()
  local rows = {}
  local key = ahKey()
  local db = key and MidasDB.prices and MidasDB.prices[key]
  if not db then return rows end
  for _, id in ipairs(panel.ids) do
    local rec = db[id]
    if rec then
      local mv = ns.MarketValue(rec.h) or 0
      local soldOut = (rec.q or 0) == 0
      rows[#rows + 1] = {
        id = id, name = ns.ItemName(id), m = rec.m or 0, q = rec.q or 0, mv = mv, t = rec.t or 0,
        pct = (mv > 0 and not soldOut) and (rec.m / mv) or (soldOut and 9e9 or 9e8), soldOut = soldOut,
      }
    end
  end
  local k, desc = panel.sort, panel.desc
  table.sort(rows, function(a, b)
    if a.soldOut ~= b.soldOut then return not a.soldOut end    -- sold-out items always last
    local x, y
    if k == "name" then x, y = (a.name or ""):lower(), (b.name or ""):lower() else x, y = a[k], b[k] end
    if x == y then return a.id < b.id end
    if desc then return x > y end
    return x < y
  end)
  return rows
end

local function refreshResults(keepOffset)
  if not panel.rlist then return end
  panel.data = buildResultRows()
  panel.rlist:SetData(panel.data, keepOffset)
  panel.empty:SetShown(#panel.data == 0)
end

local function setSort(k)
  if panel.sort == k then
    panel.desc = not panel.desc
  else
    panel.sort = k
    panel.desc = (k == "q")   -- name / price / vs-market / age start ascending; quantity starts with the most
  end
  refreshResults()
end

---------------------------------------------------------------------------
-- listings and purchase (right)
---------------------------------------------------------------------------
local function currentListings()
  local key, id = ahKey(), panel.sel
  local ls = key and id and MidasDB.listings and MidasDB.listings[key] and MidasDB.listings[key][id]
  return ls
end

local function refreshBuy()
  if not panel.buyBtn then return end
  local st = ns.Shop.state
  local step = st.step
  local ls = currentListings()
  local canBuy = ns.IsAHOpen() and panel.sel and ls and ls.l and #ls.l > 0 and not ns.Live.IsActive()

  panel.confirmBtn:SetShown(step == "confirm")
  panel.cancelBtn:SetShown(step == "confirm" or step == "done" or step == "failed")
  panel.cancelBtn:SetText(step == "confirm" and "Cancel" or "OK")
  panel.confirmBtn:SetEnabled(step == "confirm")

  local qtyMode = ls and ls.k == "commodity"
  panel.qtyBox:SetShown(qtyMode and true or false)
  panel.qtyLabel:SetShown(qtyMode and true or false)
  panel.buyBtn:SetText(qtyMode and "Buy" or "Buy selected listing")
  panel.buyBtn:SetEnabled(canBuy and (step == "idle" or step == "done" or step == "failed") and true or false)

  if step == "quoting" then
    panel.buyText:SetText("Getting a price quote...")
  elseif step == "confirm" then
    local mvTxt = ""
    local mv = st.id and ns.LookupItem(st.id)[1] and ns.LookupItem(st.id)[1].mv
    if mv and mv > 0 and st.qty and st.qty > 0 and st.total then
      mvTxt = ("  (%d%% of market value)"):format(math.floor(st.total / (mv * st.qty) * 100 + 0.5))
    end
    panel.buyText:SetText(("%sConfirm: %d x %s for %s  (%s each)%s"):format(
      st.priceChanged and "|cffff5555Price changed!|r  " or "", st.qty or 1, st.name or "item",
      ns.Money(st.total), ns.Money(st.unit), mvTxt))
  elseif step == "buying" then
    panel.buyText:SetText("Buying...")
  elseif step == "done" then
    panel.buyText:SetText("|cff55ff55" .. (st.message or "Done.") .. "|r")
  elseif step == "failed" then
    panel.buyText:SetText("|cffff5555" .. (st.message or "Purchase failed.") .. "|r")
  else
    panel.buyText:SetText("")
  end
end

local function refreshDetail()
  if not panel.llist then return end
  local id = panel.sel
  if not id then
    panel.dtitle:SetText("Select an item")
    panel.llist:SetData({})
    panel.lempty:SetText("Pick an item on the left to see its listings.")
    panel.lempty:Show()
    return refreshBuy()
  end
  local info = ns.LookupItem(id)[1]
  local name = ns.ItemName(id) or ("item:" .. id)
  panel.dtitle:SetText(name .. (info and info.mv and info.mv > 0 and ("  |cff999999MV " .. ns.Money(info.mv) .. "|r") or ""))
  local ls = currentListings()
  if ls and ls.l and #ls.l > 0 then
    panel.lempty:Hide()
    local rows = {}
    for i, l in ipairs(ls.l) do rows[i] = l end
    panel.llist:SetData(rows, true)
    panel.dsub:SetText(("%d listings  |cff999999loaded %s|r"):format(#rows, ns.Ago(ls.t)))
  else
    panel.llist:SetData({})
    panel.dsub:SetText("")
    panel.lempty:SetText(ns.IsAHOpen() and (ns.Live.IsActive() and "Loading..." or "No listings loaded.") or "Open the auction house to load listings.")
    panel.lempty:Show()
  end
  refreshBuy()
end

local function loadListings(id)
  if not id then return end
  if not ns.IsAHOpen() then return refreshDetail() end
  if ns.Live.IsActive() then panel.pendingLoad = id; return refreshDetail() end
  panel.pendingLoad = nil
  panel.detailLoading = true   -- keeps a single-item load from taking over the status line and bar
  ns.Live.Start({ id }, "full", { quiet = true, onDone = function()
    panel.detailLoading = false
    refreshDetail()
    if panel.pendingLoad then loadListings(panel.pendingLoad) end
  end })
  refreshDetail()
end

local function selectItem(id)
  panel.sel, panel.selListing = id, nil
  if ns.Shop.state.step ~= "confirm" and ns.Shop.state.step ~= "buying" then ns.Shop.Reset() end
  refreshResults(true)
  loadListings(id)
end

---------------------------------------------------------------------------
-- searching
---------------------------------------------------------------------------
local function sourceLabel()
  if panel.source then return "Group: " .. panel.source.name end
  return "Any item (use search box)"
end

local function resolveIds()
  local key = ahKey()
  local rows = Q.Rows(key, ns.ItemName)
  local text = (panel.filterBox:GetText() or ""):match("^%s*(.-)%s*$")
  local now = time()
  local q = Q.Parse(text)
  if q.group then   -- g:name works here too
    local g = G.Get(q.group)
    q.groupSet = {}
    if g then for _, id in ipairs(G.Resolve(g, rows)) do q.groupSet[id] = true end end
  end
  local ids = {}
  if panel.source then
    local byId = {}
    for _, r in ipairs(rows) do byId[r.id] = r end
    for _, id in ipairs(G.Resolve(panel.source, rows)) do
      if text == "" then ids[#ids + 1] = id
      elseif byId[id] and Q.Match(byId[id], q, now) then ids[#ids + 1] = id end
    end
  else
    if text == "" then return nil, "Choose a group, or type a search such as  t:herb mv>5g  or  flask." end
    for _, r in ipairs(rows) do if Q.Match(r, q, now) then ids[#ids + 1] = r.id end end
  end
  return ids
end

local function doSearch()
  if ns.Live.IsActive() then return end
  if not ns.IsAHOpen() then return setStatus("Open the auction house first.") end
  local ids, msg = resolveIds()
  if not ids then return setStatus(msg) end
  if #ids == 0 then return setStatus("Nothing to search: no items match.") end
  if #ids > MAX_ITEMS then return setStatus(("%d items match; narrow it to %d or fewer (add a filter)."):format(#ids, MAX_ITEMS)) end
  panel.ids, panel.sel, panel.detailLoading = ids, nil, false
  ns.Shop.Reset()
  refreshResults()
  refreshDetail()
  ns.Live.Start(ids, "fast", { quiet = true, onDone = function(stats, cancelled)
    setStatus(cancelled and "Search cancelled." or
      ("Done: %d updated, %d sold out%s%s."):format(stats.updated, stats.soldOut,
        stats.skipped > 0 and (", " .. stats.skipped .. " skipped (names not loaded yet)") or "",
        stats.failed > 0 and (", " .. stats.failed .. " failed") or ""))
    refreshResults(true)
    if panel.pendingLoad then loadListings(panel.pendingLoad) end
    panel.searchBtn:SetText("Search")
  end })
  panel.searchBtn:SetText("Cancel")
end

local function updateControls()
  if not panel.searchBtn then return end
  local active = ns.Live.IsActive()
  panel.searchBtn:SetText(active and "Cancel" or "Search")
  panel.searchBtn:SetEnabled(active or ns.IsAHOpen())
  panel.sourceBtn:SetText(sourceLabel())
  refreshBuy()
end

---------------------------------------------------------------------------
-- panel
---------------------------------------------------------------------------
UI.RegisterPanel("shopping", "Shopping", function(f)
  -- row 1: source, filter, search
  panel.sourceBtn = UI.Button(f, "", 230, 24, function(self)
    local entries = { { text = "Any item (use search box)", value = "any" } }
    for _, g in ipairs(G.All()) do entries[#entries + 1] = { text = ("Group: %s (%d)"):format(g.name, #g.entries), value = g } end
    UI.Menu(self, entries, function(v)
      panel.source = (v ~= "any") and v or nil
      updateControls()
    end)
  end)
  panel.sourceBtn:SetPoint("TOPLEFT", 10, -10)

  local lbl = UI.Text(f, "Filter:", "GameFontNormal")
  lbl:SetPoint("LEFT", panel.sourceBtn, "RIGHT", 12, 0)
  panel.filterBox = UI.EditBox(f, 230, 20)
  panel.filterBox:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
  panel.filterBox:SetScript("OnEnterPressed", function(self) self:ClearFocus(); doSearch() end)

  panel.searchBtn = UI.Button(f, "Search", 90, 24, function()
    if ns.Live.IsActive() then ns.Live.Cancel() else doSearch() end
    updateControls()
  end)
  panel.searchBtn:SetPoint("LEFT", panel.filterBox, "RIGHT", 10, 0)

  panel.status = UI.Text(f, "", "GameFontHighlightSmall")
  panel.status:SetPoint("TOPLEFT", 14, -42)
  panel.status:SetWidth(720)
  panel.status:SetTextColor(0.8, 0.8, 0.8)
  panel.barBg = f:CreateTexture(nil, "BACKGROUND")
  panel.barBg:SetPoint("TOPLEFT", 14, -58)
  panel.barBg:SetSize(450, 6)
  panel.barBg:SetColorTexture(1, 1, 1, 0.08)
  panel.bar = CreateFrame("StatusBar", nil, f)
  panel.bar:SetPoint("TOPLEFT", 14, -58)
  panel.bar:SetSize(450, 6)
  panel.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
  panel.bar:SetStatusBarColor(0.7, 0.5, 1, 0.9)
  panel.bar:SetMinMaxValues(0, 1)
  panel.bar:Hide(); panel.barBg:Hide()

  -- results header + list (left)
  local cols = {
    { "Item", "name", 14, 160 }, { "Lowest", "m", 190, 100 }, { "Qty", "q", 294, 50 },
    { "vs market", "pct", 348, 70 }, { "Age", "t", 420, 40 },
  }
  for _, c in ipairs(cols) do
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", c[3], -72)
    b:SetSize(c[4], 18)
    local fs = UI.Text(b, c[1], "GameFontNormal")
    fs:SetPoint("LEFT")
    b:SetScript("OnClick", function() setSort(c[2]) end)
  end
  local rarea = CreateFrame("Frame", nil, f)
  rarea:SetPoint("TOPLEFT", 6, -92)
  rarea:SetPoint("BOTTOMLEFT", 6, 6)
  rarea:SetWidth(462)
  panel.rlist = UI.List(rarea, {
    rowHeight = 22, rows = 24,
    build = function(row)
      row.sel = row:CreateTexture(nil, "BACKGROUND")
      row.sel:SetAllPoints()
      row.sel:SetColorTexture(0.7, 0.5, 1, 0.2)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 6, 0)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 26, 0); row.name:SetWidth(152)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetPoint("LEFT", 184, 0); row.price:SetWidth(100)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 288, 0); row.qty:SetWidth(50)
      row.pct = UI.Text(row, "", "GameFontHighlight"); row.pct:SetPoint("LEFT", 342, 0); row.pct:SetWidth(70)
      row.age = UI.Text(row, "", "GameFontHighlightSmall"); row.age:SetPoint("LEFT", 414, 0); row.age:SetWidth(40)
      row:SetScript("OnClick", function(self) if self.itemID then selectItem(self.itemID) end end)
      row:SetScript("OnEnter", function(self)
        if self.itemID then
          GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
          GameTooltip:SetHyperlink("item:" .. self.itemID)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.itemID = d.id
      row.sel:SetShown(d.id == panel.sel)
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.id) or 134400)
      row.name:SetText((d.soldOut and "|cff777777" or "") .. (d.name or ("item:" .. d.id)))
      row.price:SetText(d.soldOut and "|cff777777-|r" or ns.Money(d.m))
      row.qty:SetText(d.soldOut and "|cff777777sold out|r" or tostring(d.q))
      if d.soldOut or d.mv <= 0 then
        row.pct:SetText("|cff777777-|r")
      else
        local p = d.m / d.mv
        local color = (p < 0.8 and "|cff55ff55") or (p > 1.1 and "|cffff6666") or "|cffffffff"
        row.pct:SetText(("%s%d%%|r"):format(color, math.floor(p * 100 + 0.5)))
      end
      row.age:SetText(ns.Ago(d.t))
    end,
  })
  panel.empty = UI.Text(f, "Pick a group (or type a filter), then press Search to pull live prices from the auction house.", "GameFontHighlight")
  panel.empty:SetPoint("TOPLEFT", 20, -110)
  panel.empty:SetWidth(420)
  panel.empty:SetTextColor(0.6, 0.6, 0.6)

  -- detail (right)
  panel.dtitle = UI.Text(f, "Select an item", "GameFontNormalLarge")
  panel.dtitle:SetPoint("TOPLEFT", 480, -74)
  panel.dtitle:SetWidth(255)
  panel.dsub = UI.Text(f, "", "GameFontHighlightSmall")
  panel.dsub:SetPoint("TOPLEFT", 480, -96)
  for _, h in ipairs({ { "Price", 480 }, { "Qty", 570 }, { "Seller", 615 } }) do
    UI.Text(f, h[1], "GameFontNormalSmall"):SetPoint("TOPLEFT", h[2], -114)
  end
  local larea = CreateFrame("Frame", nil, f)
  larea:SetPoint("TOPLEFT", 476, -130)
  larea:SetPoint("BOTTOMRIGHT", -6, 128)
  panel.llist = UI.List(larea, {
    rowHeight = 20, rows = 15,
    build = function(row)
      row.sel = row:CreateTexture(nil, "BACKGROUND")
      row.sel:SetAllPoints()
      row.sel:SetColorTexture(0.7, 0.5, 1, 0.25)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetPoint("LEFT", 4, 0); row.price:SetWidth(88)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 94, 0); row.qty:SetWidth(42)
      row.owner = UI.Text(row, "", "GameFontHighlightSmall"); row.owner:SetPoint("LEFT", 139, 0); row.owner:SetWidth(100)
      row.owner:SetTextColor(0.7, 0.7, 0.7)
      row:SetScript("OnClick", function(self)
        local ls = currentListings()
        if ls and ls.k == "item" and self.listing then
          panel.selListing = self.listing
          panel.llist:Refresh()
        end
      end)
    end,
    update = function(row, d)
      row.listing = d
      row.sel:SetShown(panel.selListing == d)
      row.price:SetText(ns.Money(d.p))
      row.qty:SetText(tostring(d.q or 1))
      row.owner:SetText(tostring(d.o or "?"))
    end,
  })
  panel.lempty = UI.Text(f, "", "GameFontHighlight")
  panel.lempty:SetPoint("TOPLEFT", 480, -136)
  panel.lempty:SetWidth(250)
  panel.lempty:SetTextColor(0.6, 0.6, 0.6)

  -- purchase controls (bottom right)
  panel.qtyLabel = UI.Text(f, "Quantity:", "GameFontNormal")
  panel.qtyLabel:SetPoint("BOTTOMLEFT", 480, 100)
  panel.qtyBox = UI.EditBox(f, 56, 20)
  panel.qtyBox:SetPoint("LEFT", panel.qtyLabel, "RIGHT", 10, 0)
  panel.qtyBox:SetNumeric(true)
  panel.qtyBox:SetText("1")
  panel.buyBtn = UI.Button(f, "Buy", 140, 24, function()
    local id = panel.sel
    local ls = currentListings()
    if not (id and ls) then return end
    local name = ns.ItemName(id) or ("item " .. id)
    local ok, err
    if ls.k == "commodity" then
      ok, err = ns.Shop.BuyCommodity(id, tonumber(panel.qtyBox:GetText()), name)   -- called directly from the click
    else
      local l = panel.selListing
      if not l then return setStatus("Click a listing to select it first.") end
      ok, err = ns.Shop.BuyAuction(l.a, l.p, id, name)
    end
    if not ok then setStatus(err) end
  end)
  panel.buyBtn:SetPoint("BOTTOMLEFT", 476, 70)
  panel.buyText = UI.Text(f, "", "GameFontHighlight")
  panel.buyText:SetPoint("BOTTOMLEFT", 480, 36)
  panel.buyText:SetWidth(255)
  panel.buyText:SetHeight(30)
  panel.buyText:SetJustifyV("TOP")
  panel.confirmBtn = UI.Button(f, "Confirm purchase", 150, 24, function() ns.Shop.Confirm() end)   -- direct from the click
  panel.confirmBtn:SetPoint("BOTTOMLEFT", 476, 8)
  panel.cancelBtn = UI.Button(f, "Cancel", 80, 24, function()
    if ns.Shop.state.step == "confirm" then ns.Shop.Cancel() else ns.Shop.Reset() end
  end)
  panel.cancelBtn:SetPoint("LEFT", panel.confirmBtn, "RIGHT", 6, 0)
  panel.confirmBtn:Hide(); panel.cancelBtn:Hide()

  -- live runner + purchase feedback
  ns.Live.OnProgress = function(frac, text, clear)
    if clear then panel.bar:Hide(); panel.barBg:Hide(); updateControls(); return end
    if panel.detailLoading then return end
    panel.barBg:Show(); panel.bar:Show(); panel.bar:SetValue(frac or 0)
    if text then setStatus(text) end
    refreshResults(true)
  end
  ns.Shop.OnChange = function(st)
    refreshBuy()
    if st.step == "done" then
      C_Timer.After(1.0, function() if panel.sel then loadListings(panel.sel) end end)   -- reload what's left
    end
  end
end, function()
  updateControls()
  refreshResults()
  refreshDetail()
end, function() updateControls() end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:SetScript("OnEvent", function() C_Timer.After(0.2, function() updateControls(); refreshDetail() end) end)
