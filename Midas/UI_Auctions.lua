local _, ns = ...
local UI = ns.UI

-- Your own auctions with undercut status, and a Cancel button per row.
-- Cancelling needs a real click each time (hardware-event protected), so there is no "cancel all".
local panel = { data = {} }

local function listOwned()
  local out = {}
  if not (C_AuctionHouse and C_AuctionHouse.GetOwnedAuctions) then return out end
  local owned = C_AuctionHouse.GetOwnedAuctions() or {}
  local key = ns.IsAHOpen() and ns.CurrentAHKey() or MidasDB.activeAH
  local db = key and MidasDB.prices and MidasDB.prices[key]
  for _, a in ipairs(owned) do
    local id = a.itemKey and a.itemKey.itemID
    local mine = a.buyoutAmount or 0
    local rec = db and id and db[id]
    local status, order
    if a.status and a.status ~= 0 then
      status, order = "|cff999999sold|r", 3
    elseif not rec then
      status, order = "|cff999999no price data|r", 2
    elseif rec.m < mine then
      status, order = ("|cffff5555undercut by %s|r"):format(ns.Money(mine - rec.m)), 0
    else
      status, order = "|cff55ff55lowest|r", 1
    end
    out[#out + 1] = {
      auctionID = a.auctionID, id = id, link = a.itemLink, qty = a.quantity or 1,
      price = mine, market = rec and rec.m, status = status, order = order,
      left = a.timeLeftSeconds or a.timeLeft,
    }
  end
  table.sort(out, function(x, y)
    if x.order ~= y.order then return x.order < y.order end
    return (x.id or 0) < (y.id or 0)
  end)
  return out
end

local function refresh()
  if not panel.list then return end
  panel.data = listOwned()
  panel.list:SetData(panel.data, true)
  local under = 0
  for _, d in ipairs(panel.data) do if d.order == 0 then under = under + 1 end end
  panel.summary:SetText(("%d auctions, %d undercut"):format(#panel.data, under))
  panel.info:SetShown(not ns.IsAHOpen())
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
  panel.summary = UI.Text(f, "", "GameFontHighlight")
  panel.summary:SetPoint("LEFT", panel.refreshBtn, "RIGHT", 16, 0)
  panel.info = UI.Text(f, "Open the auction house to load and cancel your auctions.", "GameFontHighlightSmall")
  panel.info:SetPoint("TOPRIGHT", -16, -14)
  panel.info:SetTextColor(1, 0.6, 0)

  local heads = { { "Item", 14 }, { "Qty", 300 }, { "Your price", 350 }, { "Lowest seen", 450 }, { "Status", 550 } }
  for _, h in ipairs(heads) do
    local fs = UI.Text(f, h[1], "GameFontNormal")
    fs:SetPoint("TOPLEFT", h[2], -42)
  end

  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -62)
  area:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.list = UI.List(area, {
    rowHeight = 22, rows = 26,
    build = function(row)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 8, 0); row.name:SetWidth(280)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 294, 0); row.qty:SetWidth(46)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetWordWrap(false); row.price:SetPoint("LEFT", 344, 0); row.price:SetWidth(100)
      row.market = UI.Text(row, "", "GameFontHighlight"); row.market:SetWordWrap(false); row.market:SetPoint("LEFT", 444, 0); row.market:SetWidth(100)
      row.status = UI.Text(row, "", "GameFontHighlight"); row.status:SetPoint("LEFT", 544, 0); row.status:SetWidth(120)
      row.cancel = UI.Button(row, "Cancel", 60, 18, function(self)
        local r = self:GetParent()
        if r.auctionID and ns.IsAHOpen() then C_AuctionHouse.CancelAuction(r.auctionID) end
      end)
      row.cancel:SetPoint("RIGHT", -6, 0)
    end,
    update = function(row, d)
      row.auctionID = d.auctionID
      row.name:SetText(d.link or ns.ItemName(d.id or 0) or ("item:" .. tostring(d.id)))
      row.qty:SetText(tostring(d.qty))
      row.price:SetText(ns.Money(d.price))
      row.market:SetText(d.market and ns.Money(d.market) or "?")
      row.status:SetText(d.status)
      row.cancel:SetEnabled(d.order ~= 3 and ns.IsAHOpen())
    end,
  })
end, function() query(); refresh() end)

local f = CreateFrame("Frame")
f:RegisterEvent("OWNED_AUCTIONS_UPDATED")
f:RegisterEvent("AUCTION_CANCELED")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent", function(_, event)
  local p = UI.panels.auctions
  local visible = p and p.frame and p.frame:IsShown()
  if event == "AUCTION_CANCELED" then
    C_Timer.After(0.5, function() if visible then query() end end)
  elseif event == "AUCTION_HOUSE_SHOW" then
    C_Timer.After(0.5, function() if p and p.frame and p.frame:IsShown() then query() end end)
  elseif visible then
    refresh()
  end
end)
