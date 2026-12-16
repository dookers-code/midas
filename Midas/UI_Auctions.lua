local _, ns = ...
local UI = ns.UI

-- Your own auctions with undercut status, and a Cancel button per row.
-- Cancelling needs a real click each time (hardware-event protected), so there is no "cancel all".
local panel = { data = {} }
ns.AuctionsPanel = panel   -- for the smoke test
local refreshReposts

-- Advice per auction (Post.RepostAdvice): what to do first goes at the top.
local ORDER = { repost = 0, wait = 1, leave = 2, unknown = 3, lowest = 4, sold = 5 }
local COLOR = { repost = "|cffff7744", wait = "|cffe0b44a", leave = "|cffaaaaaa", unknown = "|cff999999",
  lowest = "|cff3fb27f", sold = "|cff999999" }

local function listOwned()
  local out = {}
  if not (C_AuctionHouse and C_AuctionHouse.GetOwnedAuctions) then return out end
  local owned = C_AuctionHouse.GetOwnedAuctions() or {}
  local key = ns.IsAHOpen() and ns.CurrentAHKey() or MidasDB.activeAH
  local db = key and MidasDB.prices and MidasDB.prices[key]
  local listings = key and MidasDB.listings and MidasDB.listings[key]
  local P = ns.Post
  local dur = P.durations[ns.S("postDuration") or 3] or P.durations[#P.durations]
  local guid = UnitGUID and UnitGUID("player")
  for _, a in ipairs(owned) do
    local id = a.itemKey and a.itemKey.itemID
    -- buyoutAmount is per item while a commodity auction is up, but the total of the sale once sold (seen in game)
    local mine = a.buyoutAmount or 0
    local qty = a.quantity or 1
    local rec = db and id and db[id]
    local sold = a.status ~= nil and a.status ~= 0
    -- what reposting this many would cost (only commodities can be priced without the item in your bags)
    local deposit
    if not sold and id and C_AuctionHouse.CalculateCommodityDeposit then
      local ok, d = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, dur.value, qty)
      if ok and type(d) == "number" then deposit = d end
    end
    local craft = (not sold and id and ns.Crafts and ns.Crafts.ForProduct) and ns.Crafts.ForProduct(guid, id, db, listings)
    local advice = P.RepostAdvice({
      sold = sold, mine = mine, qty = qty,
      lowest = rec and (rec.q or 0) > 0 and rec.m or nil, mv = rec and ns.MarketValue(rec.h, rec.ht),
      deposit = deposit, floor = craft and craft.floor, undercut = ns.S("undercut"),
    })
    out[#out + 1] = {
      auctionID = a.auctionID, id = id, link = a.itemLink, qty = qty,
      price = mine, market = rec and rec.m, advice = advice, order = ORDER[advice.verdict] or 9,
      left = a.timeLeftSeconds or a.timeLeft,
    }
  end
  table.sort(out, function(x, y)
    if x.order ~= y.order then return x.order < y.order end
    return (x.id or 0) < (y.id or 0)
  end)
  return out
end

-- The "to repost" line: what you cancelled, and whether it is back in your bags yet (cancelled auctions
-- come back by mail). "Repost next" opens the Post tab on the first one that is in the bags.
local function bagCounts()
  local n = {}
  for _, st in ipairs(ns.Groups.BagStacks()) do n[st.id] = (n[st.id] or 0) + st.count end
  return n
end

function refreshReposts()
  if not panel.repostText then return end
  local R = ns.Reposts
  R.Prune()
  local counts = bagCounts()
  local list = R.Status(function(id) return counts[id] end)
  panel.reposts = list
  if #list == 0 then
    panel.repostText:SetText("|cff999999Nothing waiting to be reposted. Cancel an auction to reprice it, then repost it from here.|r")
    panel.repostBtn:SetEnabled(false)
    return
  end
  local parts = {}
  for _, e in ipairs(list) do
    parts[#parts + 1] = ("%s x%d %s"):format(ns.ItemName(e.id) or ("item:" .. e.id), e.qty,
      e.have > 0 and "|cff3fb27f(in bags)|r" or "|cff999999(in the mailbox)|r")
  end
  panel.repostText:SetText("|cffff7744To repost:|r " .. table.concat(parts, ",  "))
  panel.repostBtn:SetEnabled(list[1].have > 0 and ns.IsAHOpen())
end

local function repostNext()
  local e = panel.reposts and panel.reposts[1]
  if not (e and e.have > 0) then return end
  UI.Select("post")
  if not (ns.PostPanel.SelectItem and ns.PostPanel.SelectItem(e.id)) then
    ns.Print(("%s isn't in your bags yet: take it from the mailbox first."):format(ns.ItemName(e.id) or "That item"))
  end
end

-- The items of your auctions still up, once each: what Check prices searches.
local function itemsUp()
  local ids, seen = {}, {}
  for _, d in ipairs(panel.data) do
    if d.id and d.advice.verdict ~= "sold" and not seen[d.id] then
      seen[d.id] = true
      ids[#ids + 1] = d.id
    end
  end
  return ids
end

local function updateCheck()
  if not panel.checkBtn then return end
  local running = ns.Live.IsActive()
  if panel.checking and running then return end   -- the button shows the progress
  panel.checkBtn:SetText(panel.checking and running and "Stop" or "Check prices")
  panel.checkBtn:SetEnabled((panel.checking or (ns.IsAHOpen() and not running and not ns.IsScanning()
    and #itemsUp() > 0)) and true or false)
end

local function refresh()
  if not panel.list then return end
  panel.data = listOwned()
  panel.list:SetData(panel.data, true)
  local n = {}
  for _, d in ipairs(panel.data) do n[d.advice.verdict] = (n[d.advice.verdict] or 0) + 1 end
  panel.summary:SetText(("%d auctions:  |cffff7744%d to repost|r,  |cffe0b44a%d waiting|r,  %d fine,  %d sold   |cff8d8c84prices %s|r"):format(
    #panel.data, n.repost or 0, n.wait or 0, (n.leave or 0) + (n.lowest or 0), n.sold or 0,
    panel.checkedAt and ("checked " .. ns.Ago(panel.checkedAt)) or "from the last scan"))
  panel.info:SetShown(not ns.IsAHOpen())
  refreshReposts()
  updateCheck()
end

-- Check prices: a live search of just the items you have up, so the advice uses the listings as they are
-- now, without a full scan. The lowest it finds includes your own auctions (yours cheapest = "lowest").
local function checkPrices()
  if panel.checking then ns.Live.Cancel("stopped"); return end
  local ids = itemsUp()
  if #ids == 0 or ns.Live.IsActive() then return end
  panel.checking = true
  panel.checkBtn:SetText("Checking...")
  ns.Live.Start(ids, "full", { quiet = true, retry = true,
    onProgress = function(frac)
      if panel.checking then panel.checkBtn:SetText(("Checking %d%%"):format(math.floor((frac or 0) * 100 + 0.5))) end
    end,
    onDone = function(stats, cancelled)
      panel.checking = false
      if not cancelled then panel.checkedAt = time() end
      if stats and (stats.failed or 0) > 0 then
        ns.Print(("Check prices: no answer for %d item(s) (the server was busy); their advice uses the last scan."):format(stats.failed))
      end
      refresh()
    end })
  if not ns.Live.IsActive() then panel.checking = false end   -- refused (a scan running, AH closed)
  updateCheck()
end

local function query()
  if not ns.IsAHOpen() then return refresh() end
  if C_AuctionHouse.QueryOwnedAuctions then
    C_AuctionHouse.QueryOwnedAuctions({})
  else
    ns.Print("this client has no C_AuctionHouse.QueryOwnedAuctions")
  end
end

UI.RegisterPanel("auctions", "My auctions", function(f)
  panel.refreshBtn = UI.Button(f, "Refresh", 90, 22, query)
  panel.refreshBtn:SetPoint("TOPLEFT", 10, -10)
  panel.checkBtn = UI.Primary(UI.Button(f, "Check prices", 110, 22, checkPrices))
  panel.checkBtn:SetPoint("LEFT", panel.refreshBtn, "RIGHT", 6, 0)
  panel.summary = UI.Text(f, "", "GameFontHighlight")
  panel.summary:SetPoint("LEFT", panel.checkBtn, "RIGHT", 14, 0)
  panel.summary:SetWidth(520)
  panel.summary:SetWordWrap(false)
  panel.info = UI.Text(f, "Open the auction house to load and cancel your auctions.", "GameFontHighlightSmall")
  panel.info:SetPoint("TOPRIGHT", -16, -14)
  panel.info:SetTextColor(1, 0.6, 0)

  panel.repostBtn = UI.Button(f, "Repost next", 90, 20, repostNext)
  panel.repostBtn:SetPoint("TOPLEFT", 10, -38)
  panel.repostText = UI.Text(f, "", "GameFontHighlightSmall")
  panel.repostText:SetPoint("LEFT", panel.repostBtn, "RIGHT", 12, 0)
  panel.repostText:SetWidth(640)
  panel.repostText:SetWordWrap(false)

  local heads = { { "Item", 14 }, { "Qty", 236 }, { "Your price", 284 }, { "Lowest now", 386 }, { "Advice  (hover for why)", 488 } }
  for _, h in ipairs(heads) do
    local fs = UI.Text(f, h[1], "GameFontNormal")
    fs:SetPoint("TOPLEFT", h[2], -66)
  end

  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -86)
  area:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.list = UI.List(area, {
    rowHeight = 22, rows = 25,
    build = function(row)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 8, 0); row.name:SetWidth(218)
      row.name:SetWordWrap(false)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 230, 0); row.qty:SetWidth(44)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetWordWrap(false); row.price:SetPoint("LEFT", 278, 0); row.price:SetWidth(100)
      row.market = UI.Text(row, "", "GameFontHighlight"); row.market:SetWordWrap(false); row.market:SetPoint("LEFT", 380, 0); row.market:SetWidth(100)
      row.status = UI.Text(row, "", "GameFontHighlight"); row.status:SetPoint("LEFT", 482, 0); row.status:SetWidth(170)
      row.status:SetWordWrap(false)
      row.cancel = UI.Button(row, "Cancel", 60, 18, function()
        if row.auctionID and ns.IsAHOpen() then C_AuctionHouse.CancelAuction(row.auctionID) end   -- protected: first
        -- after the call: remember it for reposting once the game confirms the cancel
        local d = row.data
        if d and row.auctionID then
          ns.Reposts.Clicked(row.auctionID, { id = d.id, qty = d.qty, price = d.advice and d.advice.price })
        end
      end)
      row.cancel:SetPoint("RIGHT", -6, 0)
      -- hover: the reasoning behind the advice
      row:SetScript("OnEnter", function(self)
        local d = self.data
        if not d then return end
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
        GameTooltip:AddLine(ns.ItemName(d.id or 0) or "Auction", 1, 0.82, 0)
        GameTooltip:AddLine(d.advice.text, 1, 1, 1, true)
        GameTooltip:Show()
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.data = d
      row.auctionID = d.auctionID
      row.name:SetText(d.link or ns.ItemName(d.id or 0) or ("item:" .. tostring(d.id)))
      row.qty:SetText(tostring(d.qty))
      row.price:SetText(d.advice.verdict == "sold" and "|cff999999sold|r" or ns.MoneyShort(d.price))
      row.market:SetText(d.market and ns.MoneyShort(d.market) or "?")
      row.status:SetText((COLOR[d.advice.verdict] or "") .. d.advice.short .. "|r")
      row.cancel:SetEnabled(d.advice.verdict ~= "sold" and ns.IsAHOpen())
    end,
  })
end, function() query(); refresh() end)

local f = CreateFrame("Frame")
f:RegisterEvent("OWNED_AUCTIONS_UPDATED")
f:RegisterEvent("AUCTION_CANCELED")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
pcall(f.RegisterEvent, f, "BAG_UPDATE_DELAYED")   -- an item back from the mailbox can be reposted
f:SetScript("OnEvent", function(_, event, arg1)
  local p = UI.panels.auctions
  local visible = p and p.frame and p.frame:IsShown()
  if event == "OWNED_AUCTIONS_UPDATED" and C_AuctionHouse.GetOwnedAuctions then
    -- a clicked cancel whose auction is gone from your list went through
    local owned = {}
    for _, a in ipairs(C_AuctionHouse.GetOwnedAuctions() or {}) do if a.auctionID then owned[a.auctionID] = true end end
    ns.Reposts.Reconcile(owned)
  end
  if event == "AUCTION_CANCELED" then
    if type(arg1) == "number" then ns.Reposts.Confirm(arg1) end
    C_Timer.After(0.5, function() if visible then query() end end)
  elseif event == "BAG_UPDATE_DELAYED" then
    if visible then refreshReposts() end
  elseif event == "AUCTION_HOUSE_SHOW" then
    C_Timer.After(0.5, function() if p and p.frame and p.frame:IsShown() then query() end end)
  elseif visible then
    refresh()
  end
end)
