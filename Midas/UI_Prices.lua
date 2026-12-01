local _, ns = ...
local UI = ns.UI

-- Item names are not available until the client has loaded the item, so we cache them in
-- MidasDB.names and trickle load requests in the background (makes search by name work).
function ns.ItemName(id)
  MidasDB.names = MidasDB.names or {}
  local n = MidasDB.names[id]
  if n then return n end
  local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
  if name then MidasDB.names[id] = name; return name end
  return nil
end

local panel = { ahKey = nil, sort = "mv", desc = true, search = "" }
local dirty = false

local function ahKeys()
  local keys = {}
  for key in pairs(MidasDB.prices or {}) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

local function build()
  local rows = {}
  local key = panel.ahKey
  local db = key and MidasDB.prices and MidasDB.prices[key]
  if not db then return rows end
  local q = panel.search:lower()
  local qid = tonumber(q)
  for id, rec in pairs(db) do
    local name = ns.ItemName(id)
    local keep = true
    if q ~= "" then
      keep = (qid and id == qid) or (name and name:lower():find(q, 1, true)) and true or false
    end
    if keep then
      rows[#rows + 1] = { id = id, name = name, mv = ns.MarketValue(rec.h) or 0, m = rec.m or 0, q = rec.q or 0, t = rec.t or 0 }
    end
  end
  local k, desc = panel.sort, panel.desc
  table.sort(rows, function(a, b)
    local x, y = a[k], b[k]
    if k == "name" then x, y = (a.name or ""):lower(), (b.name or ""):lower() end
    if x == y then return a.id < b.id end
    if desc then return x > y end
    return x < y
  end)
  return rows
end

local function refresh(keepOffset)
  if not panel.list then return end
  panel.data = build()
  panel.list:SetData(panel.data, keepOffset)
  panel.count:SetText(("%d items"):format(#panel.data))
  panel.ahBtn:SetText(panel.ahKey and ns.AHLabel(panel.ahKey) or "no data")
end

local function setSort(k)
  if panel.sort == k then panel.desc = not panel.desc else panel.sort, panel.desc = k, (k ~= "name") end
  refresh()
end

UI.RegisterPanel("prices", "Prices", function(f)
  -- toolbar
  panel.ahBtn = UI.Button(f, "", 110, 22, function()
    local keys = ahKeys()
    if #keys == 0 then return end
    local idx = 1
    for i, k in ipairs(keys) do if k == panel.ahKey then idx = i end end
    panel.ahKey = keys[(idx % #keys) + 1]
    refresh()
  end)
  panel.ahBtn:SetPoint("TOPLEFT", 10, -10)

  local lbl = UI.Text(f, "Search:", "GameFontNormal")
  lbl:SetPoint("LEFT", panel.ahBtn, "RIGHT", 16, 0)
  panel.searchBox = UI.EditBox(f, 220, 20)
  panel.searchBox:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
  panel.searchBox:SetScript("OnTextChanged", function(self)
    panel.search = self:GetText() or ""
    refresh()
  end)
  panel.count = UI.Text(f, "", "GameFontHighlightSmall")
  panel.count:SetPoint("TOPRIGHT", -16, -14)

  -- clickable column headers
  local cols = {
    { "Item", "name", 14, 330 }, { "Market value", "mv", 350, 100 }, { "Lowest", "m", 455, 100 },
    { "Qty", "q", 560, 60 }, { "Scanned", "t", 625, 90 },
  }
  for _, c in ipairs(cols) do
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", c[3], -42)
    b:SetSize(c[4], 18)
    local fs = UI.Text(b, c[1], "GameFontNormal")
    fs:SetPoint("LEFT")
    b:SetScript("OnClick", function() setSort(c[2]) end)
  end

  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -62)
  area:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.list = UI.List(area, {
    rowHeight = 20, rows = 28,
    build = function(row)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 8, 0)
      row.name = UI.Text(row, "", "GameFontHighlight")
      row.name:SetPoint("LEFT", 30, 0)
      row.name:SetWidth(310)
      row.mv = UI.Text(row, "", "GameFontHighlight"); row.mv:SetPoint("LEFT", 344, 0); row.mv:SetWidth(100)
      row.min = UI.Text(row, "", "GameFontHighlight"); row.min:SetPoint("LEFT", 449, 0); row.min:SetWidth(100)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 554, 0); row.qty:SetWidth(60)
      row.age = UI.Text(row, "", "GameFontHighlightSmall"); row.age:SetPoint("LEFT", 619, 0); row.age:SetWidth(90)
      row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.itemID = d.id
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.id) or 134400)
      row.name:SetText(d.name or ("item:" .. d.id))
      row.mv:SetText(ns.Money(d.mv))
      row.min:SetText(ns.Money(d.m))
      row.qty:SetText(tostring(d.q))
      local stale = (time() - d.t) > ns.S("staleHours") * 3600
      row.age:SetText((stale and "|cff999999" or "") .. ns.Ago(d.t))
    end,
  })
end, function()
  local keys = ahKeys()
  if not panel.ahKey or not (MidasDB.prices and MidasDB.prices[panel.ahKey]) then
    local cur = ns.IsAHOpen() and ns.CurrentAHKey()
    panel.ahKey = (cur and MidasDB.prices and MidasDB.prices[cur] and cur) or MidasDB.activeAH or keys[1]
  end
  refresh()
end)

-- trickle item data requests so names fill in and become searchable
local loader = CreateFrame("Frame")
local acc = 0
loader:SetScript("OnUpdate", function(_, dt)
  acc = acc + dt
  if acc < 0.5 then return end
  acc = 0
  if not panel.list or not panel.ahKey then return end
  local f = UI.panels.prices and UI.panels.prices.frame
  if not (f and f:IsShown()) then return end
  local db = MidasDB.prices and MidasDB.prices[panel.ahKey]
  if not db then return end
  local requested = 0
  local id
  for _ = 1, 400 do
    id = next(db, panel.loadIter)
    panel.loadIter = id
    if not id then break end
    if not ns.ItemName(id) and C_Item.RequestLoadItemDataByID then
      C_Item.RequestLoadItemDataByID(id)
      requested = requested + 1
      if requested >= 40 then break end
    end
  end
end)

loader:RegisterEvent("GET_ITEM_INFO_RECEIVED")
loader:SetScript("OnEvent", function(_, event, id, success)
  if event ~= "GET_ITEM_INFO_RECEIVED" or not id then return end
  local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
  if name then
    MidasDB.names = MidasDB.names or {}
    MidasDB.names[id] = name
    dirty = true
  end
end)

-- re-sort at most every 2 seconds while names stream in, and after scans
local flush = CreateFrame("Frame")
local facc = 0
flush:SetScript("OnUpdate", function(_, dt)
  facc = facc + dt
  if facc < 2 then return end
  facc = 0
  local f = UI.panels.prices and UI.panels.prices.frame
  if dirty and f and f:IsShown() then dirty = false; refresh(true) end
end)

ns.OnPricesChanged = function()
  local f = UI.panels.prices and UI.panels.prices.frame
  if f and f:IsShown() then refresh(true) end
end
