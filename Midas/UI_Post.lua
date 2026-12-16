local _, ns = ...
local UI = ns.UI
local G = ns.Groups
local P = ns.Post

-- Post tab: pick an item from your bags, see the competition, set quantity / price / duration, and post.
-- Warnings (below vendor price, far below market, ...) show live and also in a confirmation before posting.
-- The post itself is a protected call: it is the FIRST thing the click handlers do (see Post.Submit).
local panel = {
  stacks = {}, view = {}, sel = nil, kind = nil, qty = 1, price = nil, filter = "",
  durIdx = nil, checkedAt = 0, detectedAt = 0,
}
ns.PostPanel = panel   -- exposed for the end-to-end test

local function ahKey()
  local cur = ns.IsAHOpen() and ns.CurrentAHKey()
  return cur or MidasDB.activeAH
end

local function setStatus(text) if panel.status then panel.status:SetText(text or "") end end

local function bagCount(itemID)
  local n = 0
  for _, st in ipairs(G.BagStacks()) do if st.id == itemID then n = n + st.count end end
  return n
end

---------------------------------------------------------------------------
-- facts about the selected item
---------------------------------------------------------------------------
local function liveListings(id)
  local key = ahKey()
  local ls = key and MidasDB.listings and MidasDB.listings[key] and MidasDB.listings[key][id]
  if ls and ls.l and #ls.l > 0 and ls.t >= panel.checkedAt then return ls end
  return nil
end

-- vendor price, market value and cheapest competing price (live if we checked, else from the last scan)
local function facts()
  local st = panel.sel
  if not st then return {} end
  local info = ns.LookupItem(st.id)[1]
  local f = { vendor = P.VendorPrice(st.id), mv = info and info.mv or 0 }
  local ls = liveListings(st.id)
  if ls then
    f.lowest, f.live, f.age = ls.l[1].p, true, ls.t
  elseif info and info.rec and (info.rec.q or 0) > 0 then
    f.lowest, f.live, f.age = info.rec.m, false, info.rec.t
  end
  -- do you craft this? then what one costs to make, and the price you can't go under (Crafts.R.ForProduct)
  if ns.Crafts and ns.Crafts.ForProduct and UnitGUID then
    local key = ahKey()
    f.craft = ns.Crafts.ForProduct(UnitGUID("player"), st.id, key and MidasDB.prices and MidasDB.prices[key],
      key and MidasDB.listings and MidasDB.listings[key])
  end
  return f
end

local function duration()
  return P.durations[panel.durIdx or 3] or P.durations[#P.durations]
end

local function deposit()
  local st = panel.sel
  if not st or not panel.qty then return nil end
  local dur = duration().value
  local ok, d
  if panel.kind == "commodity" and C_AuctionHouse.CalculateCommodityDeposit then
    ok, d = pcall(C_AuctionHouse.CalculateCommodityDeposit, st.id, dur, panel.qty)
  elseif C_AuctionHouse.CalculateItemDeposit and ItemLocation and ItemLocation.CreateFromBagAndSlot then
    ok, d = pcall(function() return C_AuctionHouse.CalculateItemDeposit(ItemLocation:CreateFromBagAndSlot(st.bag, st.slot), dur, panel.qty) end)
  end
  return (ok and type(d) == "number") and d or nil
end

local function currentWarnings(f, dep)
  if not panel.sel or not panel.price then return {} end
  local w = P.Warnings({
    unit = panel.price, qty = panel.qty or 1, vendor = f.vendor, mv = f.mv, lowest = f.lowest,
    cut = P.AHCut(ahKey()), deposit = dep, lowPct = ns.S("postLowPct"),
  })
  local c = f.craft
  if c and c.floor and panel.price < c.floor - 0.5 then
    table.insert(w, 1, ("Under what it costs you to craft: you need at least %s each to break even after the "
      .. "AH cut, so every sale at this price loses money."):format(ns.Money(c.floor)))
  end
  return w
end

---------------------------------------------------------------------------
-- refreshing the form
---------------------------------------------------------------------------
local function readBoxes()
  panel.qty = math.floor(tonumber(panel.qtyBox:GetText()) or 0)
  if panel.qty < 1 then panel.qty = nil end
  panel.price = P.ParseMoney(panel.priceBox:GetText())
end

-- Fill the cost block's rows; rows beyond the given lines are emptied.
local function setCalc(labels, values)
  for i, row in ipairs(panel.calcRows or {}) do
    row.l:SetText(labels[i] or "")
    row.r:SetText(values[i] or "")
  end
end

-- The cost block as text (labels, amounts), one line per row: for the smoke test.
function panel.CalcText()
  local l, r = {}, {}
  for i, row in ipairs(panel.calcRows or {}) do l[i], r[i] = row.l:GetText() or "", row.r:GetText() or "" end
  return table.concat(l, "\n"), table.concat(r, "\n")
end

local function refreshForm()
  if not panel.title then return end
  local st = panel.sel
  local busy = P.Busy()
  if not st then
    panel.title:SetText("Select an item from your bags")
    panel.info:SetText("")
    panel.craftInfo:SetText("")
    panel.repostInfo:SetText("")
    setCalc({}, {}); panel.calcNote:SetText("")
    panel.warn:SetText("")
    panel.postBtn:SetEnabled(false)
    panel.clist:SetData({})
    panel.checkBtn:SetEnabled(false)
    return
  end
  local f = facts()
  local name = ns.ItemName(st.id) or ("item:" .. st.id)
  local rep = ns.Reposts and ns.Reposts.Find(st.id)
  panel.title:SetText(("%s  |cff8d8c84x%d in bags|r"):format(name, st.count))
  panel.repostInfo:SetText(rep and ("To repost: %d%s"):format(rep.qty, rep.price and (", advised " .. ns.Money(rep.price)) or "") or "")
  -- one line of facts, short amounts (the cost block below and the price box are exact)
  local parts = {}
  parts[#parts + 1] = f.mv > 0 and ("Market " .. ns.MoneyShort(f.mv)) or "|cff8d8c84No market data|r"
  if f.lowest then
    parts[#parts + 1] = ("Lowest %s |cff8d8c84(%s, %s)|r"):format(ns.MoneyShort(f.lowest), f.live and "live" or "last scan", ns.Ago(f.age))
  else
    parts[#parts + 1] = "|cff8d8c84No listings known|r"
  end
  parts[#parts + 1] = f.vendor > 0 and ("Vendor " .. ns.MoneyShort(f.vendor)) or "|cff8d8c84No vendor price|r"
  panel.info:SetText(table.concat(parts, "    "))
  local c = f.craft
  if c and c.eachToday then
    local usual = (c.eachUsual and math.abs(c.eachUsual - c.eachToday) >= 1)
      and ("  |cff999999(usually %s)|r"):format(ns.Money(c.eachUsual)) or ""
    -- break-even first: it's what matters when picking a price, and the line is cut at 470 px if it's long
    panel.craftInfo:SetText(("|cffe0b44aBreak-even %s|r   |cff88ccffcrafted%s:|r %s each today%s"):format(
      ns.Money(c.floor), c.recipe.learned and "" or " (recipe not known)", ns.Money(c.eachToday), usual))
  elseif c then
    panel.craftInfo:SetText(("|cff88ccffYou craft this|r (%s): |cff999999some reagents have no price yet|r"):format(c.prof))
  else
    panel.craftInfo:SetText("")
  end

  -- competition list
  local ls = liveListings(st.id)
  panel.clist:SetData(ls and ls.l or {}, true)
  panel.noComp:SetShown(not ls)

  -- cost lines
  readBoxes()
  local dep = deposit()
  local labels, values, note = {}, {}, ""
  if panel.qty and panel.price then
    local total = panel.qty * panel.price
    local cutPct = math.floor(P.AHCut(ahKey()) * 100 + 0.5)
    local net = total * (1 - P.AHCut(ahKey())) - (dep or 0)
    labels[1], values[1] = "Total if all sell", ns.Money(total)
    labels[2], values[2] = "Deposit", dep and ns.Money(dep) or "|cff999999?|r"
    labels[3], values[3] = ("After %d%% cut"):format(cutPct), ns.Money(math.max(0, net))
    if f.craft and f.craft.eachToday then   -- what's left once the cost of crafting them is taken off
      local profit = net - panel.qty * f.craft.eachToday
      labels[4] = "Craft profit"   -- short: the label column is 110 px
      values[4] = profit >= 0 and ("|cff3fb27f" .. ns.Money(profit) .. "|r") or ("|cffe66767-|r" .. ns.Money(-profit))
    end
    if panel.kind == "item" then note = "Single item: buyout only (bid = buyout, no bidding)" end
  elseif not panel.price then
    note = "Enter a price, e.g. 12g 5s or 750c"
  end
  setCalc(labels, values)
  panel.calcNote:SetText(note)

  local warns = currentWarnings(f, dep)
  panel.warns = warns
  panel.spec = nil
  if panel.sel and panel.qty and panel.price and panel.kind then
    panel.spec = {
      kind = panel.kind, bag = panel.sel.bag, slot = panel.sel.slot, itemID = panel.sel.id,
      name = ns.ItemName(panel.sel.id) or ("item " .. panel.sel.id),
      qty = panel.qty, unit = panel.price, duration = duration().value,
      before = bagCount(panel.sel.id), countFn = bagCount, ready = panel.ahReady, deposit = dep,
      loc = (ItemLocation and ItemLocation.CreateFromBagAndSlot) and ItemLocation:CreateFromBagAndSlot(panel.sel.bag, panel.sel.slot) or nil,
    }
  end
  if panel.sellable == false then
    panel.warn:SetText("|cffe66767The game says this item can't be posted: " .. (panel.sellReason or "it cannot be sold at the auction house.") .. "|r")
  elseif #warns > 0 then
    local lines = {}
    for i, w in ipairs(warns) do lines[i] = "|cffff9900! " .. w .. "|r" end
    panel.warn:SetText(table.concat(lines, "\n"))
  else
    panel.warn:SetText("")
  end

  for i, b in ipairs(panel.durBtns) do
    b:SetText(P.durations[i].label)
    UI.Choose(b, i == (panel.durIdx or 3))
  end
  panel.postBtn:SetEnabled((ns.IsAHOpen() and panel.qty and panel.price and not busy and panel.kind
    and panel.sellable ~= false and panel.ahReady ~= false) and true or false)
  panel.checkBtn:SetEnabled((ns.IsAHOpen() and not ns.Live.IsActive()) and true or false)
end

local function applySuggestion()
  local f = facts()
  local price = P.SuggestPrice(f.lowest, f.mv, ns.S("undercut"))
  panel.priceBox:SetText(price and P.FormatPlain(price) or "")
end

---------------------------------------------------------------------------
-- bag list
---------------------------------------------------------------------------
local function loadBags()
  if not panel.blist then return end
  local stacks = G.BagStacks()
  for _, st in ipairs(stacks) do
    st.name = ns.ItemName(st.id) or (C_Item.GetItemNameByID and C_Item.GetItemNameByID(st.id)) or ("item:" .. st.id)
  end
  -- items you cancelled to repost come first
  for _, st in ipairs(stacks) do st.repost = ns.Reposts and ns.Reposts.Find(st.id) and true or false end
  table.sort(stacks, function(a, b)
    if a.repost ~= b.repost then return a.repost end
    return a.name:lower() < b.name:lower()
  end)
  panel.stacks = stacks
  local filter = (panel.filter or ""):lower()
  local view = {}
  for _, st in ipairs(stacks) do
    if filter == "" or st.name:lower():find(filter, 1, true) then view[#view + 1] = st end
  end
  panel.view = view
  panel.blist:SetData(view, true)
  -- keep the selection pointing at a live stack (counts and slots change after posting)
  if panel.sel then
    local still
    for _, st in ipairs(stacks) do if st.id == panel.sel.id then still = st end end
    panel.sel = still
    if not still then panel.kind = nil end
  end
  panel.bagEmpty:SetShown(#view == 0)
  refreshForm()
end

local function checkPrices()
  local st = panel.sel
  if not st or not ns.IsAHOpen() or ns.Live.IsActive() then return end
  panel.checkedAt = time()
  setStatus("Checking current listings...")
  ns.Live.Start({ st.id }, "full", { quiet = true, onDone = function()
    if panel.sel and panel.sel.id == st.id then
      applySuggestion()
      setStatus(("Checked %s."):format(ns.Ago(time())))
      refreshForm()
    end
  end })
end

local function selectStack(st)
  panel.sel = st
  local kindSource
  panel.kind, kindSource = P.Kind(st.bag, st.slot, st.id)
  panel.kindSource = kindSource
  panel.sellable, panel.sellReason = P.CheckSellable(st.bag, st.slot)
  panel.qty = (panel.kind == "commodity") and st.count or math.min(st.stack or 1, st.count)
  -- an item you cancelled to repost: the cancelled amount, at the price advised then (the live check
  -- below replaces it with today's suggestion once fresh listings arrive)
  local rep = ns.Reposts and ns.Reposts.Find(st.id)
  if rep and panel.kind == "commodity" then panel.qty = math.min(rep.qty, st.count) end
  panel.qtyBox:SetText(tostring(panel.qty))
  panel.checkedAt = 0
  P.Reset()
  applySuggestion()
  if rep and rep.price then panel.priceBox:SetText(P.FormatPlain(rep.price)) end
  panel.blist:Refresh()
  refreshForm()
  checkPrices()
end

-- Open an item from the bags by ID (My auctions' "Repost next"). False if it isn't in the bags.
function panel.SelectItem(id)
  loadBags()
  for _, st in ipairs(panel.stacks) do
    if st.id == id then selectStack(st); return true end
  end
  return false
end

---------------------------------------------------------------------------
-- posting
---------------------------------------------------------------------------
-- Click handler for Post. Everything it needs (spec, warnings) was computed in refreshForm while you were
-- editing, so the click itself does no game queries before the protected call.
local function onPostClick()
  local spec, warns = panel.spec, panel.warns or {}
  if not spec then return end
  if #warns > 0 then
    -- the accept button's click makes the protected call as its first action
    UI.Confirm({ title = "Check this price before posting", lines = warns, accept = "Post anyway" }, function()
      local ok, err = P.Submit(spec)   -- still the first thing the click does; messages come after
      if not ok and err then setStatus(err) end
    end)
    return
  end
  local ok, err = P.Submit(spec)   -- the protected call
  if not ok and err then setStatus(err) end
end

---------------------------------------------------------------------------
-- panel
---------------------------------------------------------------------------
UI.RegisterPanel("post", "Post", function(f)
  -- left: bag items
  UI.Text(f, "Your bags", "GameFontNormal"):SetPoint("TOPLEFT", 14, -12)
  local search = UI.EditBox(f, 84, 20)   -- ends before Refresh (x 186); the box's border sticks out ~5 px
  search:SetPoint("TOPLEFT", 92, -10)
  search:SetScript("OnTextChanged", function(self) panel.filter = self:GetText() or ""; loadBags() end)
  local reload = UI.Button(f, "Refresh", 60, 20, function() loadBags() end)
  reload:SetPoint("TOPRIGHT", f, "TOPLEFT", 246, -10)

  local barea = CreateFrame("Frame", nil, f)
  barea:SetPoint("TOPLEFT", 6, -38)
  barea:SetPoint("BOTTOMLEFT", 6, 6)
  barea:SetWidth(240)
  panel.blist = UI.List(barea, {
    rowHeight = 22, rows = 24,
    build = function(row)
      row.bg = row:CreateTexture(nil, "BACKGROUND")
      row.bg:SetAllPoints()
      row.bg:SetColorTexture(unpack(UI.SELECTED))
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 6, 0)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 26, 0); row.name:SetWidth(166)
      row.name:SetWordWrap(false)   -- long names end in "..." instead of running into the next row
      row.count = UI.Text(row, "", "GameFontHighlightSmall"); row.count:SetPoint("RIGHT", -2, 0); row.count:SetWidth(30)
      row.count:SetJustifyH("RIGHT")
      row:SetScript("OnClick", function(self) if self.stack then selectStack(self.stack) end end)
      row:SetScript("OnEnter", function(self)
        if self.stack then
          GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
          GameTooltip:SetHyperlink("item:" .. self.stack.id)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, st)
      row.stack = st
      row.bg:SetShown(panel.sel and panel.sel.id == st.id)
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(st.id) or 134400)
      row.name:SetText(st.repost and ("|cffff7744" .. st.name .. "|r") or st.name)   -- orange: waiting to be reposted
      row.count:SetText("x" .. st.count)
    end,
  })
  panel.bagEmpty = UI.Text(f, "No tradable items in your bags.", "GameFontHighlight")
  panel.bagEmpty:SetPoint("TOPLEFT", 20, -60)
  panel.bagEmpty:SetTextColor(0.6, 0.6, 0.6)

  -- right: header, one line each (cut with "..." rather than wrapped into the next)
  local function headerLine(template, y)
    local t = UI.Text(f, "", template)
    t:SetPoint("TOPLEFT", 258, y)
    t:SetWidth(480)
    t:SetWordWrap(false)
    return t
  end
  panel.title = headerLine("GameFontNormalLarge", -10)
  panel.title:SetText("Select an item from your bags")
  panel.info = headerLine("GameFontHighlightSmall", -36)      -- market, lowest, vendor
  panel.craftInfo = headerLine("GameFontHighlightSmall", -52) -- when you craft the item
  panel.repostInfo = headerLine("GameFontHighlightSmall", -68) -- when it's waiting to be reposted
  panel.repostInfo:SetTextColor(1, 0.47, 0.27)

  -- middle column: the competition
  UI.Text(f, "Cheapest listings now", "GameFontNormal"):SetPoint("TOPLEFT", 258, -90)
  panel.checkBtn = UI.Button(f, "Check prices", 100, 20, function() checkPrices() end)
  panel.checkBtn:SetPoint("TOPLEFT", 400, -88)
  local carea = CreateFrame("Frame", nil, f)
  carea:SetPoint("TOPLEFT", 254, -112)
  carea:SetSize(236, 200)
  panel.clist = UI.List(carea, {
    rowHeight = 20, rows = 10,
    build = function(row)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetWordWrap(false); row.price:SetPoint("LEFT", 4, 0); row.price:SetWidth(100)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 108, 0); row.qty:SetWidth(50)
      row.owner = UI.Text(row, "", "GameFontHighlightSmall"); row.owner:SetPoint("LEFT", 160, 0); row.owner:SetWidth(70)
      row.owner:SetWordWrap(false)   -- long seller names are cut, not wrapped onto a second line
      row.owner:SetTextColor(0.7, 0.7, 0.7)
      row:SetScript("OnClick", function(self)   -- click a listing to price just under it
        if self.listing and panel.sel then
          local p = P.SuggestPrice(self.listing.p, nil, ns.S("undercut"))
          panel.priceBox:SetText(p and P.FormatPlain(p) or "")
        end
      end)
    end,
    update = function(row, l)
      row.listing = l
      row.price:SetText(ns.MoneyShort(l.p))
      row.qty:SetText("x" .. tostring(l.q or 1))
      row.owner:SetText(tostring(l.o or "?"))
    end,
  })
  panel.noComp = UI.Text(f, "Press Check prices (AH must be open).", "GameFontHighlightSmall")
  panel.noComp:SetPoint("TOPLEFT", 262, -118)
  panel.noComp:SetTextColor(0.6, 0.6, 0.6)

  -- right column: the form
  local fx = 504
  UI.Text(f, "Quantity", "GameFontNormal"):SetPoint("TOPLEFT", fx, -90)
  panel.qtyBox = UI.EditBox(f, 60, 20)
  panel.qtyBox:SetPoint("TOPLEFT", fx + 70, -88)
  panel.qtyBox:SetNumeric(true)
  panel.qtyBox:SetScript("OnTextChanged", function() refreshForm() end)
  local allBtn = UI.Button(f, "All", 40, 20, function()
    if panel.sel and panel.kind == "commodity" then panel.qtyBox:SetText(tostring(panel.sel.count)) end
  end)
  allBtn:SetPoint("LEFT", panel.qtyBox, "RIGHT", 8, 0)

  UI.Text(f, "Price each", "GameFontNormal"):SetPoint("TOPLEFT", fx, -120)
  panel.priceBox = UI.EditBox(f, 110, 20)
  panel.priceBox:SetPoint("TOPLEFT", fx + 70, -118)
  panel.priceBox:SetScript("OnTextChanged", function() refreshForm() end)

  local function preset(text, x, fn)
    local b = UI.Button(f, text, 70, 20, fn)
    b:SetPoint("TOPLEFT", fx + x, -146)
    return b
  end
  preset("Undercut", 0, function()
    local fc = facts()
    local p = P.SuggestPrice(fc.lowest, fc.mv, ns.S("undercut"))
    if p then panel.priceBox:SetText(P.FormatPlain(p)) end
  end)
  preset("Match", 74, function()
    local fc = facts()
    if fc.lowest then panel.priceBox:SetText(P.FormatPlain(fc.lowest)) end
  end)
  preset("Market", 148, function()
    local fc = facts()
    if fc.mv and fc.mv > 0 then panel.priceBox:SetText(P.FormatPlain(fc.mv)) end
  end)

  UI.Text(f, "Duration", "GameFontNormal"):SetPoint("TOPLEFT", fx, -176)
  panel.durBtns = {}
  for i = 1, 3 do
    local b = UI.Button(f, P.durations[i].label, 70, 20, function()
      panel.durIdx = i
      ns.SetS("postDuration", i)
      refreshForm()
    end)
    b:SetPoint("TOPLEFT", fx + (i - 1) * 74, -196)
    panel.durBtns[i] = b
  end

  -- cost lines: labels on the left, amounts right-aligned so the coin icons line up
  -- One label + one amount per row. (A single multi-line text per column only showed its first line in game
  -- once there were four lines with coin icons.)
  panel.calcRows = {}
  for i = 1, 4 do
    local y = -230 - (i - 1) * 20
    local l = UI.Text(f, "", "GameFontHighlight")
    l:SetPoint("TOPLEFT", fx, y)
    l:SetWidth(110)
    l:SetWordWrap(false)
    local r = UI.Text(f, "", "GameFontHighlight")
    r:SetPoint("TOPLEFT", fx + 110, y)
    r:SetWidth(130)
    r:SetJustifyH("RIGHT")
    r:SetWordWrap(false)
    panel.calcRows[i] = { l = l, r = r }
  end
  panel.calcNote = UI.Text(f, "", "GameFontHighlightSmall")
  panel.calcNote:SetPoint("TOPLEFT", fx, -312)   -- under the 4th cost row (Craft profit)
  panel.calcNote:SetWidth(240)
  panel.calcNote:SetTextColor(0.6, 0.6, 0.6)
  panel.warn = UI.Text(f, "", "GameFontHighlightSmall")
  panel.warn:SetPoint("TOPLEFT", 258, -330)
  panel.warn:SetWidth(470)
  panel.warn:SetSpacing(4)

  panel.postBtn = UI.Primary(UI.Button(f, "Post", 150, 28, onPostClick))
  panel.postBtn:SetPoint("BOTTOMRIGHT", -14, 38)
  panel.status = UI.Text(f, "", "GameFontHighlight")
  panel.status:SetPoint("BOTTOMLEFT", 258, 10)
  panel.status:SetWidth(470)

  P.OnChange = function(st)
    if st.step == "posting" then
      setStatus("Posting...")
    elseif st.step == "done" then
      setStatus("|cff3fb27f" .. (st.message or "Posted.") .. "|r")
      if ns.Reposts and st.itemID then ns.Reposts.Posted(st.itemID, st.qty) end
      C_Timer.After(0.6, function()
        loadBags()
        if C_AuctionHouse.QueryOwnedAuctions and ns.IsAHOpen() then C_AuctionHouse.QueryOwnedAuctions({}) end
        if ns.OnGroupsChanged then ns.OnGroupsChanged() end
      end)
    elseif st.step == "failed" then
      setStatus("|cffe66767" .. (st.message or "Post failed.") .. "|r")
    end
    refreshForm()
  end
  panel.durIdx = ns.S("postDuration")

  -- track whether the AH will accept a new request, so the click never has to ask
  local tick, acc = CreateFrame("Frame", nil, f), 0
  tick:SetScript("OnUpdate", function(_, dt)
    acc = acc + dt
    if acc < 0.25 then return end
    acc = 0
    local ready = true
    if ns.IsAHOpen() and C_AuctionHouse.IsThrottledMessageSystemReady then ready = C_AuctionHouse.IsThrottledMessageSystemReady() and true or false end
    if ready ~= panel.ahReady then panel.ahReady = ready; refreshForm() end
  end)
end, function()
  if not P.durationsKnown and C_AuctionHouse.CalculateCommodityDeposit then
    P.DetectDurations(C_AuctionHouse.CalculateCommodityDeposit)
  end
  panel.durIdx = panel.durIdx or ns.S("postDuration")
  loadBags()
end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")

pcall(ev.RegisterEvent, ev, "BAG_UPDATE_DELAYED")
ev:SetScript("OnEvent", function(_, event)
  local p = UI.panels.post
  if not (p and p.frame and p.frame:IsShown()) then return end
  if event == "BAG_UPDATE_DELAYED" then loadBags() else C_Timer.After(0.2, refreshForm) end
end)
