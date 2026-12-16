local _, ns = ...
local UI = ns.UI
local Q = ns.Queue

-- The crafting queue window: a small movable window of its own (not a tab), so it can stay open next to the
-- profession window while you craft. Top: what's queued (- / + / x). Middle: every reagent added up, what's in
-- your bags, what's left to buy and today's price. Bottom: totals and Shop for missing.
-- Open it from the Craft tab (Queue button) or with /midas queue.
local W, H = 470, 500
local win = { }
ns.QueueWindow = win   -- for the smoke test

local function itemName(id)
  return (ns.ItemName and ns.ItemName(id)) or (MidasDB.names and MidasDB.names[id]) or ("item " .. tostring(id))
end

local function signed(v, short)
  if v == nil then return "|cff999999?|r" end
  local m = short and ns.MoneyShort or ns.Money
  if v >= 0 then return "|cff3fb27f+" .. m(v) .. "|r" end
  return "|cffe66767-|r" .. m(-v)
end

local function summary()
  local R = ns.Crafts
  local key, db = R.PriceDB()
  local listings = key and MidasDB.listings and MidasDB.listings[key]
  return Q.Summary(UnitGUID and UnitGUID("player"), db, listings)
end

function win.Refresh()
  if not (win.frame and win.frame:IsShown()) then return end
  local s = summary()
  win.data = s
  win.entries:SetData(s.entries, true)
  win.reagents:SetData(s.reagents, true)
  win.empty:SetShown(#s.entries == 0)

  local toBuy = 0
  for _, r in ipairs(s.reagents) do if r.buy > 0 then toBuy = toBuy + 1 end end
  win.totals:SetText(table.concat({
    ("Still to buy (%d reagents)"):format(toBuy), "Every reagent, today", "Sells for (after the AH cut)", "Profit",
  }, "\n"))
  win.totalsR:SetText(table.concat({
    s.buyCost and ns.Money(s.buyCost) or "|cff999999?|r",
    s.allCost and ns.Money(s.allCost) or "|cff999999?|r",
    s.sale and ns.Money(s.sale) or "|cff999999?|r",
    signed(s.profit),
  }, "\n"))
  win.shop:SetEnabled(s.plan ~= nil)
  win.clear:SetEnabled(#s.entries > 0)
  win.title:SetText(("Crafting queue  |cff999999%d crafts|r"):format(Q.Count()))
end
ns.OnQueueChanged = function()
  win.Refresh()
  if ns.CraftPanel and ns.CraftPanel.queueBtn then
    ns.CraftPanel.queueBtn:SetText(("Queue (%d)"):format(Q.Count()))
  end
end

local function build()
  local f = UI.Box(UIParent, "MidasQueueFrame", "bg", 0.98)
  f:SetSize(W, H)
  f:SetPoint("CENTER", 420, 0)
  f:SetFrameStrata("HIGH")
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:SetScript("OnShow", function() win.Refresh() end)
  win.frame = f

  win.title = UI.Text(f, "Crafting queue", "GameFontNormalLarge")
  win.title:SetPoint("TOPLEFT", 14, -12)
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", 2, 2)
  close:SetScript("OnClick", function() f:Hide() end)

  -- queued recipes
  local qa = CreateFrame("Frame", nil, f)
  qa:SetPoint("TOPLEFT", 8, -40)
  qa:SetPoint("TOPRIGHT", -8, -40)
  qa:SetHeight(6 * 22)
  win.entries = UI.List(qa, {
    rowHeight = 22, rows = 6,
    build = function(row)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 6, 0); row.name:SetWidth(200)
      row.name:SetWordWrap(false)
      row.minus = UI.Button(row, "-", 22, 18, function()
        local i = row.index   -- the row this button sits on (captured, not looked up)
        if i then Q.Set(i, Q.List()[i].n - 1) end
      end)
      row.minus:SetPoint("LEFT", 210, 0)
      row.count = UI.Text(row, "", "GameFontHighlight"); row.count:SetPoint("LEFT", 236, 0); row.count:SetWidth(36)
      row.count:SetJustifyH("CENTER")
      row.plus = UI.Button(row, "+", 22, 18, function()
        local i = row.index   -- the row this button sits on (captured, not looked up)
        if i then Q.Set(i, Q.List()[i].n + 1) end
      end)
      row.plus:SetPoint("LEFT", 274, 0)
      row.profit = UI.Text(row, "", "GameFontHighlightSmall"); row.profit:SetPoint("LEFT", 302, 0); row.profit:SetWidth(110)
      row.profit:SetJustifyH("RIGHT")
      row.remove = UI.Button(row, "x", 22, 18, function()
        local i = row.index   -- the row this button sits on (captured, not looked up)
        if i then Q.Set(i, 0) end
      end)
      row.remove:SetPoint("RIGHT", -4, 0)
    end,
    update = function(row, d, index)
      row.index = index
      if d.missingRecipe then
        row.name:SetText("|cff999999recipe " .. tostring(d.it.id) .. " (open its profession window)|r")
        row.profit:SetText("")
      else
        row.name:SetText(d.e.name)
        -- profit today for all of this entry's crafts
        row.profit:SetText(d.e.now and signed(d.e.now * d.n, true) or "|cff999999?|r")
      end
      row.count:SetText(tostring(d.n))
    end,
  })
  win.empty = UI.Text(f, "Nothing queued. On the Craft tab, pick a recipe, set Crafts and press Queue.", "GameFontHighlightSmall")
  win.empty:SetPoint("TOPLEFT", 16, -48)
  win.empty:SetWidth(W - 32)
  win.empty:SetTextColor(0.6, 0.6, 0.6)

  -- reagents, added up
  local hy = -40 - 6 * 22 - 10
  local heads = { { "Reagent", 14 }, { "Need", 214 }, { "Have", 262 }, { "Buy", 310 }, { "Today, each", 352 } }
  for _, h in ipairs(heads) do UI.Text(f, h[1], "GameFontNormal"):SetPoint("TOPLEFT", h[2], hy) end
  local ra = CreateFrame("Frame", nil, f)
  ra:SetPoint("TOPLEFT", 8, hy - 20)
  ra:SetPoint("TOPRIGHT", -8, hy - 20)
  ra:SetHeight(9 * 20)
  win.reagents = UI.List(ra, {
    rowHeight = 20, rows = 9,
    build = function(row)
      row.name = UI.Text(row, "", "GameFontHighlight"); row.name:SetPoint("LEFT", 6, 0); row.name:SetWidth(196)
      row.name:SetWordWrap(false)
      row.need = UI.Text(row, "", "GameFontHighlight"); row.need:SetPoint("LEFT", 206, 0); row.need:SetWidth(40)
      row.have = UI.Text(row, "", "GameFontHighlight"); row.have:SetPoint("LEFT", 254, 0); row.have:SetWidth(40)
      row.buy = UI.Text(row, "", "GameFontHighlight"); row.buy:SetPoint("LEFT", 302, 0); row.buy:SetWidth(40)
      row.price = UI.Text(row, "", "GameFontHighlight"); row.price:SetPoint("RIGHT", -6, 0); row.price:SetWidth(100)
      row.price:SetJustifyH("RIGHT")
      row:SetScript("OnEnter", function(self)
        if self.data then
          GameTooltip:SetOwner(self, "ANCHOR_LEFT")
          GameTooltip:SetHyperlink("item:" .. self.data.id)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.data = d
      row.name:SetText(itemName(d.id) .. (d.vendor and "  |cff88ccffvendor|r" or ""))
      row.need:SetText(tostring(d.need))
      row.have:SetText((d.have >= d.need and "|cff3fb27f" or "") .. d.have .. (d.have >= d.need and "|r" or ""))
      row.buy:SetText(d.buy > 0 and ("|cffe0b44a" .. d.buy .. "|r") or "|cff3fb27f-|r")
      if d.today then
        local over = d.usual and d.today > d.usual + 0.5
        row.price:SetText((over and "|cffffaa00" or "|cff3fb27f") .. ns.MoneyShort(d.today) .. "|r")
      else
        row.price:SetText("|cffe66767no price|r")
      end
    end,
  })

  -- totals and buttons
  win.totals = UI.Text(f, "", "GameFontHighlight")
  win.totals:SetPoint("BOTTOMLEFT", 16, 46)
  win.totals:SetSpacing(4)
  win.totalsR = UI.Text(f, "", "GameFontHighlight")
  win.totalsR:SetPoint("BOTTOMRIGHT", -16, 46)
  win.totalsR:SetJustifyH("RIGHT")
  win.totalsR:SetSpacing(4)
  win.shop = UI.Button(f, "Shop for missing", 150, 24, function()
    local s = win.data or summary()
    if s.plan and ns.ShopForPlan then
      if ns.UI.Frame and not (ns.UI.Frame() and ns.UI.Frame():IsShown()) then ns.UI.Toggle() end
      ns.ShopForPlan(s.plan)
    end
  end)
  win.shop:SetPoint("BOTTOMRIGHT", -12, 12)
  win.clear = UI.Button(f, "Clear", 80, 24, function() Q.Clear() end)
  win.clear:SetPoint("BOTTOMLEFT", 12, 12)
  f:Hide()
end

function win.Toggle()
  if not win.frame then build() end
  if win.frame:IsShown() then win.frame:Hide() else win.frame:Show() end
end

function win.Show()
  if not win.frame then build() end
  win.frame:Show()
  win.Refresh()
end

-- keep it current: bags change as you craft and buy, prices change after scans
local ev = CreateFrame("Frame")
pcall(ev.RegisterEvent, ev, "BAG_UPDATE_DELAYED")
ev:SetScript("OnEvent", function() win.Refresh() end)
local previousPricesChanged = ns.OnPricesChanged
ns.OnPricesChanged = function(...)
  if previousPricesChanged then previousPricesChanged(...) end
  win.Refresh()
end
