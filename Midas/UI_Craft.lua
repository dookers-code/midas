local _, ns = ...
local UI = ns.UI
local R = ns.Crafts

-- Craft tab: this character's recorded recipes, priced from the auction house.
-- Left: a short list (profit if sold today, profit at market value, a warning mark). Right: the selected recipe
-- in detail: what to buy and the most to pay, what to sell at and the lowest to go, and any warnings.
-- All the numbers come from Crafts.R.Evaluate; recipes are recorded by opening a profession window.
local panel = { sortBy = "now", desc = true, knownOnly = true, prof = nil, data = {}, selected = nil }
ns.CraftPanel = panel   -- for the smoke test

local LIST_W = 430
local COLUMNS = {   -- key (sort), label, x, width, justify
  { "name", "Recipe", 8, 224, "LEFT" },
  { "now", "Today", 236, 84, "RIGHT" },
  { "profit", "At market", 322, 84, "RIGHT" },
  { nil, "", 408, 14, "CENTER" },
}
local MARK = { bad = "|cffff4444!|r", warn = "|cffffaa00!|r", good = "|cff3fb27f+|r" }
local WARN_COLOR = { bad = "|cffe66767", warn = "|cffffcc44", good = "|cff66ff66" }

local function myGUID() return UnitGUID and UnitGUID("player") end

local function signed(v, short)
  if v == nil then return "|cff999999?|r" end
  local m = short and ns.MoneyShort or ns.Money
  if v >= 0 then return "|cff3fb27f+" .. m(v) .. "|r" end
  return "|cffe66767-|r" .. m(-v)
end

local function itemName(id)
  return (ns.ItemName and ns.ItemName(id)) or (MidasDB.names and MidasDB.names[id]) or ("item " .. tostring(id))
end

-- The detail pane: label/value lines plus a wrapped block for the warnings. A line with a third value (the
-- reagents' usual price) shows it in a middle column, and its label gets narrower to make room.
local VALUE_W, MIDDLE_W = 96, 84
local function setLines(lines)
  local d = panel.detail
  for i, row in ipairs(d.rows) do
    local line = lines[i]
    local middle = line and line[3]
    row.l:ClearAllPoints()
    row.l:SetPoint("TOPLEFT", 12, row.y)
    row.l:SetPoint("RIGHT", d, "RIGHT", -(12 + VALUE_W + (middle and MIDDLE_W or 0) + 4), 0)
    row.l:SetText(line and line[1] or "")
    row.m:SetText(middle or "")
    row.r:SetText(line and line[2] or "")
  end
end

local function showDetail(e)
  local d = panel.detail
  if d.shop then d.shop:SetEnabled(e ~= nil and #e.parts > 0) end
  if not e then
    d.title:SetText("")
    d.sub:SetText("Pick a recipe on the left.")
    d.warn:SetText("")
    setLines({})
    return
  end
  d.title:SetText(e.name)
  d.sub:SetText(e.prof .. (e.recipe.learned and "" or "  |cffe66767not known yet|r"))

  local H = "|cffe0b44a"
  -- each reagent at TODAY's price (right; green at or under its usual price, orange over), its usual price in
  -- the middle column when it differs, "vendor" when a merchant sells it cheaper
  local lines = { { H .. "Buy|r  |cff999999each|r", "|cff8d8c84today|r", "|cff8d8c84usually|r" } }
  for _, p in ipairs(e.parts) do
    local middle = ""
    if p.source == "vendor" then middle = "|cff88ccffvendor|r"
    elseif p.each and p.today and math.abs(p.today - p.each) >= 1 then
      middle = "|cff8d8c84" .. ns.MoneyShort(p.each) .. "|r"
    end
    local right = "|cffe66767no price|r"
    if p.today then
      right = ((p.each and p.today > p.each + 0.5) and "|cffffaa00" or "|cff3fb27f") .. ns.Money(p.today) .. "|r"
    end
    lines[#lines + 1] = { ("%dx %s"):format(p.q, itemName(p.id)), right, middle }
  end
  lines[#lines + 1] = { "|cffaaaaaaAll reagents today|r", e.costToday and ns.Money(e.costToday) or "|cff999999?|r" }
  if e.costToday and math.abs(e.costToday - e.cost) >= 1 then
    lines[#lines + 1] = { "|cffaaaaaa...at usual prices|r", ns.Money(e.cost) }
  end
  if e.budget then   -- spend more than this on one craft's reagents and it loses money at today's sale price
    lines[#lines + 1] = { "|cffaaaaaaBreak-even (most to spend)|r", ns.Money(e.budget) }
  end
  lines[#lines + 1] = { "" }

  local per = (e.amount and e.amount ~= 1) and (" |cff999999(%g per craft)|r"):format(e.amount) or ""
  lines[#lines + 1] = { H .. "Sell|r" .. per }
  lines[#lines + 1] = { "Sell at", e.sellAt and ns.Money(e.sellAt) or "|cff999999?|r" }
  lines[#lines + 1] = { "Don't go below", e.floor and ns.Money(e.floor) or "|cff999999?|r" }
  lines[#lines + 1] = { "|cffaaaaaaMarket value|r", e.value and ns.Money(e.value) or "|cff999999?|r" }
  if e.listed then
    lines[#lines + 1] = { ("|cff999999%s listed, scanned %s|r"):format(ns.FmtNum(e.listed), e.seen and ns.Ago(e.seen) or "?") }
  end
  lines[#lines + 1] = { "" }
  lines[#lines + 1] = { H .. "Profit per craft|r" }
  lines[#lines + 1] = { "Selling today", signed(e.now) }
  lines[#lines + 1] = { "|cffaaaaaaAt market value|r", signed(e.profit) }
  setLines(lines)
  -- the warnings start right under the last line, so they get all the room that's left
  d.warn:ClearAllPoints()
  d.warn:SetPoint("TOPLEFT", 12, -50 - math.min(#lines, #d.rows) * 16 - 6)
  d.warn:SetPoint("BOTTOMRIGHT", -12, 40)

  local w = {}
  for _, x in ipairs(e.warn) do w[#w + 1] = WARN_COLOR[x.level] .. x.text .. "|r" end
  d.warn:SetText(#w > 0 and table.concat(w, "\n\n") or "|cff999999Nothing unusual about these prices.|r")
end

local function refresh()
  if not panel.list then return end
  local key, db = R.PriceDB()
  local listings = key and MidasDB.listings and MidasDB.listings[key]   -- fresh ladders price "today"
  local rows = R.Rows(myGUID(), db, { knownOnly = panel.knownOnly, prof = panel.prof, listings = listings })
  R.Sort(rows, panel.sortBy, panel.desc)
  panel.data = rows

  -- keep the selected recipe if it's still listed, otherwise select the first
  local sel
  for _, r in ipairs(rows) do if r.id == panel.selected then sel = r end end
  sel = sel or rows[1]
  panel.selected = sel and sel.id
  panel.list:SetData(rows, true)
  showDetail(sel)

  local good = 0
  for _, r in ipairs(rows) do if r.now and r.now > 0 then good = good + 1 end end
  local char = MidasDB.recipes and MidasDB.recipes[myGUID() or ""]
  if not char then
    panel.summary:SetText("|cffff9900No recipes recorded yet: open a profession window.|r")
  else
    -- when the prices were last updated: the newest scan of this AH, so it's clear how fresh the numbers are
    local last = key and MidasDB.lastScan and MidasDB.lastScan[key]
    local newest = last and math.max(last.full or 0, last.quick or 0) or 0
    panel.summary:SetText(("%d recipes, |cff3fb27f%d profitable today|r   |cff8d8c84prices scanned %s|r"):format(
      #rows, good, newest > 0 and ns.Ago(newest) or "never"))
  end
  panel.profBtn:SetText((panel.prof or "All professions") .. " v")
  for _, h in ipairs(panel.heads) do
    local arrow = (h.key and h.key == panel.sortBy) and (panel.desc and " v" or " ^") or ""
    h.text:SetText(h.label .. arrow)
  end
end
-- When the numbers are recalculated: opening the tab, the Refresh button, and whenever they could have
-- changed while it's open: a profession window recorded recipes, a merchant was read (vendor prices), or a
-- scan / live search updated prices (ns.OnPricesChanged is shared with the Prices tab, so it's chained).
ns.OnCraftsChanged = function()
  local p = UI.panels.craft
  if p and p.frame and p.frame:IsShown() then refresh() end
end
local previousPricesChanged = ns.OnPricesChanged
ns.OnPricesChanged = function(...)
  if previousPricesChanged then previousPricesChanged(...) end
  ns.OnCraftsChanged()
end

local function pickProfession(anchor)
  local entries = { { text = "All professions", value = false } }
  local char = MidasDB.recipes and MidasDB.recipes[myGUID() or ""]
  local names = {}
  for name in pairs(char and char.profs or {}) do names[#names + 1] = name end
  table.sort(names)
  for _, n in ipairs(names) do entries[#entries + 1] = { text = n, value = n } end
  UI.Menu(anchor, entries, function(v) panel.prof = v or nil; refresh() end)
end

UI.RegisterPanel("craft", "Craft", function(f)
  -- top bar
  panel.profBtn = UI.Button(f, "All professions v", 150, 22, function(self) pickProfession(self) end)
  panel.profBtn:SetPoint("TOPLEFT", 10, -10)
  panel.known = UI.Check(f)
  panel.known:SetPoint("LEFT", panel.profBtn, "RIGHT", 12, 0)
  panel.known:SetChecked(true)
  panel.known:SetScript("OnClick", function(self) panel.knownOnly = self:GetChecked() and true or false; refresh() end)
  local kl = UI.Text(f, "Known only", "GameFontNormal")
  kl:SetPoint("LEFT", panel.known, "RIGHT", 2, 0)
  -- no Refresh button: the tab recalculates whenever its numbers could have changed (ns.OnCraftsChanged)
  panel.queueBtn = UI.Button(f, "Queue (0)", 90, 22, function()
    if ns.QueueWindow then ns.QueueWindow.Toggle() end
  end)
  panel.queueBtn:SetPoint("TOPRIGHT", -10, -10)
  if ns.Queue then panel.queueBtn:SetText(("Queue (%d)"):format(ns.Queue.Count())) end
  panel.summary = UI.Text(f, "", "GameFontHighlightSmall")
  panel.summary:SetPoint("LEFT", kl, "RIGHT", 20, 0)
  panel.summary:SetPoint("RIGHT", panel.queueBtn, "LEFT", -10, 0)
  panel.summary:SetWordWrap(false)

  -- list headers: click to sort, click again to flip
  panel.heads = {}
  for _, c in ipairs(COLUMNS) do
    local key, label, x, w, justify = c[1], c[2], c[3], c[4], c[5]
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", x, -42)
    b:SetSize(w, 18)
    b.text = UI.Text(b, label, "GameFontNormal")
    b.text:SetAllPoints()
    b.text:SetJustifyH(justify)
    if key then
      b:SetScript("OnClick", function()
        if panel.sortBy == key then panel.desc = not panel.desc
        else panel.sortBy = key; panel.desc = key ~= "name" end
        refresh()
      end)
    end
    panel.heads[#panel.heads + 1] = { key = key, label = label, text = b.text }
  end

  -- the list
  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -62)
  area:SetPoint("BOTTOMLEFT", 6, 6)
  area:SetWidth(LIST_W)
  panel.list = UI.List(area, {
    rowHeight = 20, rows = 26,
    build = function(row)
      row.sel = row:CreateTexture(nil, "BACKGROUND")
      row.sel:SetAllPoints()
      row.sel:SetColorTexture(unpack(UI.SELECTED))
      row.cells = {}
      for i, c in ipairs(COLUMNS) do
        local fs = UI.Text(row, "", "GameFontHighlight")
        fs:SetPoint("LEFT", c[3] - 6, 0)
        fs:SetWidth(c[4])
        fs:SetJustifyH(c[5])
        fs:SetWordWrap(false)
        row.cells[i] = fs
      end
      row:SetScript("OnClick", function(self)
        if self.data then panel.selected = self.data.id; panel.list:Refresh(); showDetail(self.data) end
      end)
      row:SetScript("OnEnter", function(self)   -- the product's own tooltip (with Midas's price lines)
        if self.data and self.data.recipe.out then
          GameTooltip:SetOwner(self, "ANCHOR_LEFT")
          GameTooltip:SetHyperlink("item:" .. self.data.recipe.out)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.data = d
      row.sel:SetShown(d.id == panel.selected)
      row.cells[1]:SetText((d.recipe.learned and "" or "|cff999999") .. d.name)
      row.cells[2]:SetText(signed(d.now, true))
      row.cells[3]:SetText(signed(d.profit, true))
      row.cells[4]:SetText(d.flag and MARK[d.flag] or "")
    end,
  })

  -- the detail pane
  local det = UI.Box(f, nil, "bg")
  det:SetPoint("TOPLEFT", LIST_W + 14, -40)
  det:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.detail = det
  det.title = UI.Text(det, "", "GameFontNormalLarge")
  det.title:SetPoint("TOPLEFT", 12, -10)
  det.title:SetPoint("RIGHT", det, "RIGHT", -12, 0)
  det.title:SetWordWrap(false)
  det.sub = UI.Text(det, "", "GameFontHighlightSmall")
  det.sub:SetPoint("TOPLEFT", det.title, "BOTTOMLEFT", 0, -4)
  det.sub:SetTextColor(0.7, 0.7, 0.7)
  det.rows = {}
  for i = 1, 18 do
    local y = -50 - (i - 1) * 16
    local l = UI.Text(det, "", "GameFontHighlightSmall")
    l:SetPoint("TOPLEFT", 12, y)
    l:SetPoint("RIGHT", det, "RIGHT", -(12 + VALUE_W + 4), 0)
    l:SetWordWrap(false)
    local m = UI.Text(det, "", "GameFontHighlightSmall")   -- the reagents' usual price
    m:SetPoint("TOPRIGHT", -(12 + VALUE_W), y)
    m:SetWidth(MIDDLE_W)
    m:SetJustifyH("RIGHT")
    m:SetWordWrap(false)
    local r = UI.Text(det, "", "GameFontHighlightSmall")
    r:SetPoint("TOPRIGHT", -12, y)
    r:SetWidth(VALUE_W)
    r:SetJustifyH("RIGHT")
    r:SetWordWrap(false)
    det.rows[i] = { l = l, m = m, r = r, y = y }
  end
  det.warn = UI.Text(det, "", "GameFontHighlightSmall")
  det.warn:SetPoint("TOPLEFT", 12, -50 - 18 * 16 - 6)
  det.warn:SetPoint("BOTTOMRIGHT", -12, 40)
  det.warn:SetJustifyV("TOP")
  det.warn:SetWordWrap(true)

  -- "Crafts: [3]  [Shop for reagents]": opens the Shopping tab with what N crafts need and the most to pay
  local cl = UI.Text(det, "Crafts:", "GameFontNormal")
  cl:SetPoint("BOTTOMLEFT", 12, 14)
  det.crafts = UI.EditBox(det, 40, 20)
  det.crafts:SetPoint("LEFT", cl, "RIGHT", 8, 0)
  det.crafts:SetNumeric(true)
  det.crafts:SetText("1")
  local function selected()
    for _, r in ipairs(panel.data) do if r.id == panel.selected then return r end end
  end
  det.shop = UI.Button(det, "Shop for reagents", 130, 22, function()
    local sel = selected()
    if not sel or not ns.ShopForPlan then return end
    ns.ShopForPlan(R.ShoppingPlan(sel, det.crafts:GetText()))
  end)
  det.shop:SetPoint("BOTTOMRIGHT", -10, 10)
  -- add N crafts of this recipe to the crafting queue (its own window: Queue button at the top)
  det.queue = UI.Button(det, "Queue", 62, 22, function()
    local sel = selected()
    if not sel or not ns.Queue then return end
    ns.Queue.Add(sel.id, sel.prof, det.crafts:GetText())
    if ns.QueueWindow then ns.QueueWindow.Show() end
  end)
  det.queue:SetPoint("RIGHT", det.shop, "LEFT", -6, 0)
end, refresh)
