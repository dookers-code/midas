local _, ns = ...
local UI = ns.UI
local G = ns.Groups
local Q = ns.Query

-- Shopping tab. Pick a group (or type a filter) and press Search: every item is searched live on the open
-- auction house and ALL their listings appear on the right, best deals first. Clicking an item on the left
-- only filters that list; it never searches again. Buying always goes through Shop's two-step confirm.
local MAX_ITEMS = 100

local panel = {
  source = nil, ids = {}, selItem = nil, selListing = nil,
  sort = "pct", desc = false, startedAt = 0, listings = {}, items = {},
}
ns.ShoppingPanel = panel   -- exposed for the end-to-end test

local function ahKey()
  local cur = ns.IsAHOpen() and ns.CurrentAHKey()
  if cur then return cur end
  return MidasDB.activeAH
end

local function setStatus(text) if panel.status then panel.status:SetText(text or "") end end

-- Shopping list from the Craft tab (panel.plan, see Crafts.R.ShoppingPlan): the reagents of N crafts, how
-- many of each are needed, and the most to pay for one. Picking a group or typing a filter leaves it.
local function planItem(id) return panel.plan and id and panel.plan.items[id] end
local function stillNeeded(it) return math.max(0, it.need - (it.bought or 0)) end

-- Selecting a reagent from the list fills the quantity box with how many are still needed.
local function prefillQty(id)
  local it = planItem(id)
  if it and panel.qtyBox and stillNeeded(it) > 0 then panel.qtyBox:SetText(tostring(stillNeeded(it))) end
end

-- How a price compares with the list: "good" (at or under the usual price, and still profitable),
-- "pricey" (over the usual price but the craft still makes money), "loses" (over break-even), or nil.
local function judge(price, it)
  if not it or not (it.max or it.limit) then return nil end
  local ok = it.max or it.limit
  if it.limit then ok = math.min(ok, it.limit) end
  if price <= ok + 0.5 then return "good" end
  if it.limit and price <= it.limit + 0.5 then return "pricey" end
  return "loses"
end
local JUDGE_COLOR = { good = "|cff3fb27f", pricey = "|cffe0b44a", loses = "|cffe66767" }

-- One line of advice for paying `each` per item, or "" when it's a good price.
local function priceAdvice(each, it)
  local j = judge(each, it)
  if j == "pricey" then
    return ("\n|cffe0b44aPricier than usual (usually %s), but the craft still makes money up to %s each.|r"):format(
      ns.Money(it.max), ns.Money(it.limit))
  elseif j == "loses" then
    return ("\n|cffe66767Over %s each the craft loses money at today's sale price: buy fewer, or wait.|r"):format(
      ns.Money(it.limit or it.max))
  end
  return ""
end

-- A price coloured by judge(): green good, yellow pricier than usual but still worth it, red loses money.
local function vsMax(price, it, short)
  local m = short and ns.MoneyShort or ns.Money
  local j = judge(price, it)
  if not j then return m(price) end
  return JUDGE_COLOR[j] .. m(price) .. "|r"
end

-- Listings fetched since the current search started (older persisted ones are not shown as if they were live).
local function liveListings(id)
  local key = ahKey()
  local ls = key and MidasDB.listings and MidasDB.listings[key] and MidasDB.listings[key][id]
  if ls and ls.l and ls.t >= panel.startedAt then return ls end
  return nil
end

---------------------------------------------------------------------------
-- data for the two lists
---------------------------------------------------------------------------
-- The right pane shows one item's listings at a time: the one picked on the left, else the first.
-- (An "All items" view merged and re-sorted every item's listings on each search step, which got slow.)
local function ensureSelection()
  for _, id in ipairs(panel.ids) do
    if id == panel.selItem then return end
  end
  panel.selItem = panel.ids[1]
end

local function buildListingRows()
  local rows = {}
  for _, id in ipairs(panel.ids) do
    if panel.selItem == id then
      local ls = liveListings(id)
      if ls then
        local name = ns.ItemName(id)
        local info = ns.LookupItem(id)[1]
        local mv = info and info.mv or 0
        for _, l in ipairs(ls.l) do
          rows[#rows + 1] = {
            id = id, name = name, p = l.p, q = l.q or 1, o = l.o, a = l.a, kind = ls.k,
            mv = mv, pct = (mv > 0) and (l.p / mv) or 9e8,
          }
        end
      end
    end
  end
  local k, desc = panel.sort, panel.desc
  table.sort(rows, function(a, b)
    local x, y
    if k == "name" then x, y = (a.name or ""):lower(), (b.name or ""):lower() else x, y = a[k], b[k] end
    if x == y then
      if a.p ~= b.p then return a.p < b.p end
      return a.id < b.id
    end
    if desc then return x > y end
    return x < y
  end)
  return rows
end

-- The item's market over the last 3 days against the last 7 (Prices: ns.MarketCompare), coloured like the
-- desktop app: up red, down green (cheaper lately is good for a buyer). Returns pct text, then a longer line.
local function marketCompare(id)
  local key = ahKey()
  local rec = key and MidasDB.prices and MidasDB.prices[key] and MidasDB.prices[key][id]
  local pct, short, long = ns.MarketCompare(rec)
  if not pct then return "", "" end
  local r = math.floor(pct + 0.5)
  local color = (r >= 1 and "|cffe66767") or (r <= -1 and "|cff3fb27f") or "|cff8d8c84"
  local tag = ("%s%s%d%%|r"):format(color, r > 0 and "+" or "", r)
  return tag, ("|cff8d8c84market 3 days|r %s  |cff8d8c847 days|r %s  %s"):format(ns.MoneyShort(short), ns.MoneyShort(long), tag)
end

local function buildItemRows()
  local rows = {}
  local key = ahKey()
  local db = key and MidasDB.prices and MidasDB.prices[key]
  for _, id in ipairs(panel.ids) do
    local ls = liveListings(id)
    local rec = db and db[id]
    rows[#rows + 1] = {
      id = id, name = ns.ItemName(id),
      searched = ls ~= nil or (rec and (rec.q or 0) == 0 and (rec.t or 0) >= panel.startedAt) or false,
      lowest = ls and ls.l[1] and ls.l[1].p or nil, count = ls and #ls.l or 0,
      trend = (marketCompare(id)),
    }
  end
  return rows
end

local function refreshLists(keepOffset)
  if not panel.llist then return end
  ensureSelection()
  panel.listings = buildListingRows()
  panel.items = buildItemRows()
  panel.llist:SetData(panel.listings, keepOffset)
  panel.ilist:SetData(panel.items, true)
  panel.empty:SetShown(#panel.ids == 0)
  panel.noListings:SetShown(#panel.ids > 0 and #panel.listings == 0)
  -- "no listings" is only true if the server answered; a search that got no answer says so instead
  local sel = panel.selItem
  local noAnswer = sel and panel.failed and panel.failed[sel]
  local pending = sel and ns.Live.IsActive() and not liveListings(sel)
  panel.noListings:SetText(noAnswer and "The server didn't answer for this item (it was busy). Press Search again."
    or pending and "Searching for this item..." or "No listings for this item: sold out.")
end

local function setSort(k)
  if panel.sort == k then
    panel.desc = not panel.desc
  else
    panel.sort = k
    panel.desc = (k == "q")
  end
  refreshLists()
end

---------------------------------------------------------------------------
-- buying
---------------------------------------------------------------------------
local function selectedItemId()
  if panel.selListing then return panel.selListing.id end
  return panel.selItem
end

local function refreshBuy()
  if not panel.buyBtn then return end
  local st = ns.Shop.state
  local step = st.step
  local id = selectedItemId()
  local ls = id and liveListings(id)
  local isCommodity = ls and ls.k == "commodity"
  local buying = ns.S("enableBuying")

  -- header: what is selected
  local it = planItem(id)
  if id then
    local name = ns.ItemName(id) or ("item:" .. id)
    local l = panel.selListing
    if l then
      panel.sel:SetText(("|cffe0b44a%s|r  %s x%d from %s"):format(name, vsMax(l.p, it), l.q or 1, tostring(l.o or "?")))
    else
      local _, line = marketCompare(id)
      panel.sel:SetText(("|cffe0b44a%s|r  %s"):format(name, line ~= "" and line or "|cff999999click a listing to select it|r"))
    end
  else
    panel.sel:SetText("|cff999999Click a listing, or an item on the left.|r")
  end

  -- second line: the shopping list's numbers for this reagent, or what to buy from a vendor instead
  local planText = ""
  if it then
    planText = ("Need %d more   usually %s%s"):format(stillNeeded(it), it.max and ns.Money(it.max) or "?",
      it.limit and ("   profitable up to " .. ns.Money(it.limit)) or "")
  elseif panel.plan then
    local v = {}
    for _, vid in ipairs(panel.plan.ids) do
      local vit = panel.plan.items[vid]
      if vit.vendor then
        v[#v + 1] = ("%dx %s (%s each)"):format(vit.need, ns.ItemName(vid) or ("item " .. vid), ns.Money(vit.vendor))
      end
    end
    if #v > 0 then planText = "|cff88ccffFrom a vendor:|r " .. table.concat(v, ", ") end
  end
  panel.planLine:SetText(planText)

  if not buying then
    -- Buying is switched off in Settings: just say where to buy it.
    panel.confirmBtn:Hide(); panel.cancelBtn:Hide()
    panel.qtyBox:Hide(); panel.qtyLabel:Hide(); panel.buyBtn:Hide()
    panel.gotoBtn:SetShown(id ~= nil)
    if id then
      local name = ns.ItemName(id) or ("item:" .. id)
      local qtyHint = ""
      local l = panel.selListing
      if l then qtyHint = ("  Look for the %s listing."):format(ns.Money(l.p)) end
      panel.buyText:SetText(("|cffaaaaaaBuy in Blizzard's Buy tab: search |r|cffffffff%s|r|cffaaaaaa.%s|r"):format(name, qtyHint))
    else
      panel.buyText:SetText("|cffaaaaaaBuying from Midas is turned off in Settings. Find deals here, then buy in Blizzard's Buy tab.|r")
    end
    return
  end

  panel.gotoBtn:Hide()
  local canBuy = ns.IsAHOpen() and ls and #ls.l > 0 and not ns.Live.IsActive()
  if canBuy and not isCommodity and not panel.selListing then canBuy = false end   -- single auctions need a chosen row

  panel.confirmBtn:SetShown(step == "confirm")
  panel.cancelBtn:SetShown(step == "confirm" or step == "done" or step == "failed")
  panel.cancelBtn:SetText(step == "confirm" and "Cancel" or "OK")
  panel.qtyBox:SetShown(isCommodity and true or false)
  panel.qtyLabel:SetShown(isCommodity and true or false)
  panel.buyBtn:SetShown(true)
  panel.buyBtn:SetText(isCommodity and "Buy" or "Buy this listing")
  panel.buyBtn:SetEnabled((canBuy and (step == "idle" or step == "done" or step == "failed")) and true or false)

  if step == "quoting" then
    panel.buyText:SetText("Getting a price quote...")
  elseif step == "confirm" then
    local info = st.id and ns.LookupItem(st.id)[1]
    local mv = info and info.mv
    local mvTxt = ""
    if mv and mv > 0 and st.qty and st.qty > 0 and st.total then
      mvTxt = ("  (%d%% of market)"):format(math.floor(st.total / (mv * st.qty) * 100 + 0.5))
    end
    local head = ("%sConfirm: %d x %s for %s%s"):format(
      st.priceChanged and "|cffe66767Price changed!|r  " or "", st.qty or 1, st.name or "item", ns.Money(st.total), mvTxt)
    if st.warn then
      head = head .. ("\n|cffff9900%d%% above the listings you saw. Hold Shift and click Confirm to buy anyway.|r"):format(math.floor(st.over + 0.5))
    elseif st.notice then
      head = head .. "\n|cffff9900" .. st.notice .. "|r"
    end
    local pit = planItem(st.id)
    if pit and st.total and st.qty and st.qty > 0 then
      head = head .. priceAdvice(st.total / st.qty, pit)   -- the quote, judged against this recipe's prices
    end
    panel.buyText:SetText(head)
    panel.confirmBtn:SetText(st.warn and "Confirm (hold Shift)" or "Confirm purchase")
  elseif step == "buying" then
    panel.buyText:SetText("Buying..." .. (st.notice and ("\n|cffff9900" .. st.notice .. "|r") or ""))
  elseif step == "done" then
    -- count it against the shopping list, once per purchase (Shop replaces its state table contents each step)
    local pit = planItem(st.id)
    if pit and not st.countedForPlan then
      st.countedForPlan = true
      pit.bought = (pit.bought or 0) + (st.qty or 1)
      refreshLists(true)
    end
    panel.buyText:SetText("|cff3fb27f" .. (st.message or "Done.") .. "|r" ..
      (pit and ("  |cffaaaaaa%d more needed.|r"):format(stillNeeded(pit)) or ""))
  elseif step == "failed" then
    panel.buyText:SetText("|cffe66767" .. (st.message or "Purchase failed.") .. "|r")
  elseif it and isCommodity and ls then
    -- what the quantity in the box costs right now, against the list's max
    local qty = tonumber(panel.qtyBox:GetText())
    local cost = qty and qty >= 1 and ns.Shop.LadderCost(ls.l, math.floor(qty))
    if cost then
      local each = cost / math.floor(qty)
      panel.buyText:SetText(("%d now costs %s (%s each)%s"):format(math.floor(qty), ns.Money(cost), vsMax(each, it),
        priceAdvice(each, it)))
    else
      panel.buyText:SetText("")
    end
  else
    panel.buyText:SetText("")
  end
end

---------------------------------------------------------------------------
-- searching
---------------------------------------------------------------------------
local function sourceLabel()
  if panel.source then return "Group: " .. panel.source.name end
  if panel.plan then return "Recipe: " .. panel.plan.title end
  return "Any item (use filter)"
end

local function resolveIds()
  local key = ahKey()
  local rows = Q.Rows(key, ns.ItemName)
  local text = (panel.filterBox:GetText() or ""):match("^%s*(.-)%s*$")
  if panel.plan and not panel.source and text == "" then
    local ids = {}   -- reagents a vendor sells cheaper aren't searched on the auction house
    for _, id in ipairs(panel.plan.ids) do
      if not panel.plan.items[id].vendor then ids[#ids + 1] = id end
    end
    return ids
  end
  local now = time()
  local q = Q.Parse(text)
  if q.group then   -- g:name works in the filter too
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
    if text == "" then return nil, "Choose a group, or type a filter such as  t:herb mv>5g  or  flask." end
    for _, r in ipairs(rows) do if Q.Match(r, q, now) then ids[#ids + 1] = r.id end end
  end
  return ids
end

local function updateControls()
  if not panel.searchBtn then return end
  local active = ns.Live.IsActive()
  panel.searchBtn:SetText(active and "Cancel" or "Search")
  panel.searchBtn:SetEnabled(active or ns.IsAHOpen())
  panel.sourceBtn:SetText(sourceLabel())
  refreshBuy()
end

local function doSearch()
  if ns.Live.IsActive() then return end
  if not ns.IsAHOpen() then return setStatus("Open the auction house first.") end
  local ids, msg = resolveIds()
  if not ids then return setStatus(msg) end
  if #ids == 0 then return setStatus("Nothing to search: no items match.") end
  if #ids > MAX_ITEMS then return setStatus(("%d items match; narrow it to %d or fewer (add a filter)."):format(#ids, MAX_ITEMS)) end
  panel.ids, panel.selItem, panel.selListing, panel.detailLoading = ids, nil, nil, false
  ns.Shop.Remember(panel.filterBox:GetText())
  panel.startedAt = time()
  ns.Shop.Reset()
  refreshLists()
  panel.failed = {}
  ns.Live.Start(ids, "full", { quiet = true, retry = true, onDone = function(stats, cancelled)
    local names = {}
    for _, id in ipairs(stats.failedIds or {}) do
      panel.failed[id] = true
      names[#names + 1] = ns.ItemName(id) or ("item " .. id)
    end
    setStatus(cancelled and "Search cancelled." or
      ("Done: %d items with listings, %d sold out%s."):format(stats.updated, stats.soldOut,
        #names > 0 and ("; |cffff7744no answer for %s (the server was busy): press Search again|r"):format(
          table.concat(names, ", ")) or ""))
    refreshLists(true)
    updateControls()
  end })
  updateControls()
end

-- Re-fetch one item (used after a purchase so the list shows what is left).
local function reloadItem(id)
  if not id or not ns.IsAHOpen() or ns.Live.IsActive() then return end
  panel.detailLoading = true
  ns.Live.Start({ id }, "full", { quiet = true, onDone = function()
    panel.detailLoading = false
    refreshLists(true)
    refreshBuy()
  end })
end

---------------------------------------------------------------------------
-- panel
---------------------------------------------------------------------------
UI.RegisterPanel("shopping", "Shopping", function(f)
  panel.sourceBtn = UI.Button(f, "", 230, 24, function(self)
    local entries = { { text = "Any item (use filter)", value = "any" } }
    for _, g in ipairs(G.All()) do entries[#entries + 1] = { text = ("Group: %s (%d)"):format(g.name, #g.entries), value = g } end
    UI.Menu(self, entries, function(v)
      panel.source = (v ~= "any") and v or nil
      panel.plan = nil   -- choosing a source leaves the Craft tab's shopping list
      -- list the group's items straight away, with their 3-day vs 7-day market, before any search
      local ids = panel.source and resolveIds()
      if ids and #ids > 0 and #ids <= MAX_ITEMS and not ns.Live.IsActive() then
        panel.ids, panel.selItem, panel.selListing = ids, nil, nil
        panel.startedAt = time()   -- older listings aren't shown as live
        refreshLists()
        setStatus(("%s: %d items. Press Search for live listings."):format(panel.source.name, #ids))
      end
      updateControls()
    end)
  end)
  panel.sourceBtn:SetPoint("TOPLEFT", 10, -10)

  local lbl = UI.Text(f, "Filter:", "GameFontNormal")
  lbl:SetPoint("LEFT", panel.sourceBtn, "RIGHT", 12, 0)
  panel.filterBox = UI.EditBox(f, 230, 20)
  panel.filterBox:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
  panel.filterBox:SetScript("OnEnterPressed", function(self) UI.HideMenu(); self:ClearFocus(); doSearch() end)
  -- recent filters as suggestions: while typing, and when clicking into an empty box; pick one to search it
  local function suggest(box)
    local list = ns.Shop.Recent(box:GetText())
    if #list == 0 then return UI.HideMenu() end
    local entries = {}
    for i, h in ipairs(list) do entries[i] = { text = h, value = h } end
    UI.Menu(box, entries, function(v)
      box:SetText(v)
      box:ClearFocus()
      doSearch()
    end)
  end
  panel.filterBox:SetScript("OnTextChanged", function(self, userInput) if userInput then suggest(self) end end)
  panel.filterBox:HookScript("OnEditFocusGained", function(self) if (self:GetText() or "") == "" then suggest(self) end end)
  panel.filterBox:HookScript("OnEscapePressed", function() UI.HideMenu() end)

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
  panel.bar:SetStatusBarColor(UI.C.accent[1], UI.C.accent[2], UI.C.accent[3], 0.9)
  panel.bar:SetMinMaxValues(0, 1)
  panel.bar:Hide(); panel.barBg:Hide()

  -- left: items (click = filter the listings, no new search)
  UI.Text(f, "Items", "GameFontNormal"):SetPoint("TOPLEFT", 14, -72)
  local th = UI.Text(f, "3d/7d", "GameFontDisableSmall")   -- over the rows' market 3 days vs 7 days
  th:SetPoint("TOPLEFT", 122, -76); th:SetWidth(32); th:SetJustifyH("RIGHT")
  local iarea = CreateFrame("Frame", nil, f)
  iarea:SetPoint("TOPLEFT", 6, -92)
  iarea:SetPoint("BOTTOMLEFT", 6, 6)
  iarea:SetWidth(240)
  panel.ilist = UI.List(iarea, {
    rowHeight = 22, rows = 24,
    build = function(row)
      row.bg = row:CreateTexture(nil, "BACKGROUND")
      row.bg:SetAllPoints()
      row.bg:SetColorTexture(unpack(UI.SELECTED))
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 6, 0)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 26, 0); row.name:SetWidth(90); row.name:SetWordWrap(false)
      row.trend = UI.Text(row, "", "GameFontHighlightSmall"); row.trend:SetPoint("LEFT", 116, 0); row.trend:SetWidth(32)
      row.trend:SetJustifyH("RIGHT"); row.trend:SetWordWrap(false)   -- market 3 days vs 7 days
      row.info = UI.Text(row, "", "GameFontHighlightSmall"); row.info:SetWordWrap(false); row.info:SetPoint("RIGHT", -2, 0); row.info:SetWidth(74)
      row.info:SetJustifyH("RIGHT")
      row:SetScript("OnClick", function(self)
        local d = self.data
        if not d then return end
        panel.selItem = d.id
        panel.selListing = nil
        -- not searched yet: move it to the front of the running search
        if ns.Live.IsActive() and not liveListings(d.id) then ns.Live.Prioritize(d.id) end
        prefillQty(panel.selItem)
        refreshLists(false)
        refreshBuy()
      end)
    end,
    update = function(row, d)
      row.data = d
      do
        row.bg:SetShown(panel.selItem == d.id)
        row.trend:SetText(d.trend or "")
        row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.id) or 134400)
        local it = planItem(d.id)
        local prefix = ""
        if it then
          local left = stillNeeded(it)
          prefix = left > 0 and ("|cffe0b44a%dx|r "):format(left) or "|cff3fb27fdone|r "
        end
        row.name:SetText((d.searched and d.count == 0 and "|cff777777" or "") .. prefix .. (d.name or ("item:" .. d.id)))
        if d.count > 0 then row.info:SetText(vsMax(d.lowest, it, true))
        elseif d.searched then row.info:SetText("|cff777777sold out|r")
        elseif panel.failed and panel.failed[d.id] then row.info:SetText("|cffff7744no answer|r")
        else row.info:SetText("|cff777777-|r") end
      end
    end,
  })

  -- right: every listing
  local cols = {
    -- one item at a time (its name is above the buy area), so no Item column
    { "Price", "p", 252, 96 }, { "Qty", "q", 352, 56 },
    { "vs market", "pct", 412, 76 }, { "Seller", nil, 492, 200 },
  }
  for _, c in ipairs(cols) do
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", c[3], -72)
    b:SetSize(c[4], 18)
    local fs = UI.Text(b, c[1], "GameFontNormal")
    fs:SetPoint("LEFT")
    if c[2] then b:SetScript("OnClick", function() setSort(c[2]) end) end
  end
  local larea = CreateFrame("Frame", nil, f)
  larea:SetPoint("TOPLEFT", 248, -92)
  larea:SetPoint("BOTTOMRIGHT", -6, 150)   -- room below for the buy area (fixed rows, see below)
  panel.llist = UI.List(larea, {
    rowHeight = 20, rows = 26,
    build = function(row)
      row.bg = row:CreateTexture(nil, "BACKGROUND")
      row.bg:SetAllPoints()
      row.bg:SetColorTexture(unpack(UI.SELECTED))
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetWordWrap(false); row.price:SetPoint("LEFT", 4, 0); row.price:SetWidth(96)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 104, 0); row.qty:SetWidth(56)
      row.pct = UI.Text(row, "", "GameFontHighlight"); row.pct:SetPoint("LEFT", 164, 0); row.pct:SetWidth(76)
      row.owner = UI.Text(row, "", "GameFontHighlightSmall"); row.owner:SetPoint("LEFT", 244, 0); row.owner:SetWidth(200)
      row.owner:SetWordWrap(false)
      row.owner:SetTextColor(0.7, 0.7, 0.7)
      row:SetScript("OnClick", function(self)
        if self.listing then
          panel.selListing = self.listing
          prefillQty(self.listing.id)
          panel.llist:Refresh()
          refreshBuy()
        end
      end)
      row:SetScript("OnEnter", function(self)
        if self.listing then
          GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
          GameTooltip:SetHyperlink("item:" .. self.listing.id)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.listing = d
      row.bg:SetShown(panel.selListing == d)
      row.price:SetText(vsMax(d.p, planItem(d.id), true))
      row.qty:SetText(tostring(d.q))
      if d.mv > 0 then
        local p = d.p / d.mv
        local color = (p < 0.8 and "|cff3fb27f") or (p > 1.1 and "|cffe66767") or "|cffffffff"
        row.pct:SetText(("%s%d%%|r"):format(color, math.floor(p * 100 + 0.5)))
      else
        row.pct:SetText("|cff777777-|r")
      end
      row.owner:SetText(tostring(d.o or "?"))
    end,
  })
  panel.empty = UI.Text(f, "Pick a group (or type a filter) and press Search. Every listing for those items shows here, best deals first.", "GameFontHighlight")
  panel.empty:SetPoint("TOPLEFT", 260, -110)
  panel.empty:SetWidth(450)
  panel.empty:SetTextColor(0.6, 0.6, 0.6)
  panel.noListings = UI.Text(f, "No listings found for these items.", "GameFontHighlight")
  panel.noListings:SetPoint("TOPLEFT", 260, -110)
  panel.noListings:SetTextColor(0.6, 0.6, 0.6)

  -- buy bar (bottom right)
  panel.sel = UI.Text(f, "", "GameFontHighlight")
  panel.sel:SetPoint("BOTTOMLEFT", 252, 130)
  panel.sel:SetWidth(480)
  panel.sel:SetWordWrap(false)   -- one line each: wrapped text with coin icons ran into the rows below
  panel.planLine = UI.Text(f, "", "GameFontHighlightSmall")   -- shopping list: need, usual price, break-even
  panel.planLine:SetPoint("BOTTOMLEFT", 252, 112)
  panel.planLine:SetWidth(480)
  panel.planLine:SetWordWrap(false)
  panel.qtyLabel = UI.Text(f, "Quantity:", "GameFontNormal")
  panel.qtyLabel:SetPoint("BOTTOMLEFT", 252, 86)
  panel.qtyBox = UI.EditBox(f, 56, 20)
  panel.qtyBox:SetPoint("LEFT", panel.qtyLabel, "RIGHT", 10, 0)
  panel.qtyBox:SetNumeric(true)
  panel.qtyBox:SetText("1")
  panel.qtyBox:SetScript("OnTextChanged", function() refreshBuy() end)   -- keeps "N now costs ..." current
  panel.buyBtn = UI.Button(f, "Buy", 150, 24, function()
    if not ns.S("enableBuying") then return end
    local id = selectedItemId()
    local ls = id and liveListings(id)
    if not ls then return end
    local name = ns.ItemName(id) or ("item " .. id)
    local ok, err
    if ls.k == "commodity" then
      local qty = tonumber(panel.qtyBox:GetText())
      local expected = qty and qty >= 1 and ns.Shop.LadderCost(ls.l, math.floor(qty)) or nil   -- for the price guard
      ok, err = ns.Shop.BuyCommodity(id, qty, name, expected)   -- called straight from the click
    else
      local l = panel.selListing
      if not l then return setStatus("Click a listing to select it first.") end
      ok, err = ns.Shop.BuyAuction(l.a, l.p, id, name)
    end
    if not ok then setStatus(err) end
  end)
  UI.Primary(panel.buyBtn)
  panel.buyBtn:SetPoint("BOTTOMLEFT", 380, 82)
  panel.buyText = UI.Text(f, "", "GameFontHighlightSmall")
  -- grows DOWN from under the quantity row to just above the Confirm buttons (it used to grow up over them)
  panel.buyText:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 252, 76)
  panel.buyText:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 30)
  panel.buyText:SetJustifyV("TOP")
  panel.confirmBtn = UI.Button(f, "Confirm purchase", 150, 24, function()
    if ns.S("enableBuying") then ns.Shop.Confirm(IsShiftKeyDown()) end
  end)   -- straight from the click
  UI.Primary(panel.confirmBtn)
  panel.confirmBtn:SetPoint("BOTTOMLEFT", 248, 4)
  panel.cancelBtn = UI.Button(f, "Cancel", 80, 24, function()
    if ns.Shop.state.step == "confirm" then ns.Shop.Cancel() else ns.Shop.Reset() end
  end)
  panel.cancelBtn:SetPoint("LEFT", panel.confirmBtn, "RIGHT", 6, 0)
  panel.confirmBtn:Hide(); panel.cancelBtn:Hide()
  panel.gotoBtn = UI.Button(f, "Close Midas view", 150, 24, function()
    -- hand over to Blizzard's own UI; the user then clicks its Buy tab and searches for the item
    if ns.UI.docked then ns.UI.Undock(true) else ns.UI.Toggle() end
  end)
  panel.gotoBtn:SetPoint("BOTTOMLEFT", 248, 4)
  panel.gotoBtn:Hide()

  ns.Live.OnProgress = function(frac, text, clear)
    if clear then panel.bar:Hide(); panel.barBg:Hide(); updateControls(); return end
    if panel.detailLoading then return end
    panel.barBg:Show(); panel.bar:Show(); panel.bar:SetValue(frac or 0)
    if text then setStatus(text) end
    refreshLists(true)
  end
  ns.Shop.OnChange = function(st)
    refreshBuy()
    if st.step == "done" or st.step == "failed" then
      -- show what is left after a purchase, or the true current listings after a failed one
      C_Timer.After(1.0, function() reloadItem(st.id) end)
    end
  end
end, function()
  updateControls()
  refreshLists()
end, function() updateControls() end)

-- Open this tab with a shopping list from the Craft tab (Crafts.R.ShoppingPlan) and, if the auction house is
-- open, search its reagents straight away. Buying still goes through the usual Buy -> Confirm clicks.
function ns.ShopForPlan(plan)
  if not plan or #plan.ids == 0 then return end
  panel.plan, panel.source = plan, nil
  UI.Select("shopping")
  if not panel.filterBox then return end
  panel.filterBox:SetText("")
  if #resolveIds() == 0 then   -- every reagent is cheapest at a vendor
    panel.ids, panel.selItem, panel.selListing = {}, nil, nil
    refreshLists()
    setStatus(("Everything for %s is cheapest at a vendor: see below."):format(plan.title))
  elseif ns.IsAHOpen() and not ns.Live.IsActive() then
    doSearch()
    setStatus(("Shopping for %s: green prices are at or under your max."):format(plan.title))
  else
    panel.ids, panel.selItem, panel.selListing = resolveIds(), nil, nil
    refreshLists()
    setStatus(("Shopping list for %s ready: open the auction house and press Search."):format(plan.title))
  end
  updateControls()
end

-- Open this tab on a short list of items (the Scan tab's bargains): a group of just those items, searched live
-- straight away when the auction house is open. Buying is the usual Buy -> Confirm.
function ns.ShopForItems(title, ids)
  if not ids or #ids == 0 then return end
  local entries = {}
  for i, id in ipairs(ids) do entries[i] = { type = "item", id = id } end
  panel.plan, panel.source = nil, { name = title, entries = entries }
  UI.Select("shopping")
  if not panel.filterBox then return end
  panel.filterBox:SetText("")
  if ns.IsAHOpen() and not ns.Live.IsActive() then
    doSearch()
  else
    panel.ids, panel.selItem, panel.selListing = ids, nil, nil
    refreshLists()
    setStatus(ns.IsAHOpen() and ("%s: another search is still running; press Search when it's done."):format(title)
      or ("%s: open the auction house and press Search."):format(title))
  end
  updateControls()
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:SetScript("OnEvent", function() C_Timer.After(0.2, function() updateControls() end) end)
