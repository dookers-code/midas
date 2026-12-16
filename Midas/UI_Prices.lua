local _, ns = ...
local UI = ns.UI
local Q = ns.Query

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

local panel = { ahKey = nil, sort = "mv", desc = true, search = "", classID = nil, subID = nil, all = {} }
local dirty = false

local function ahKeys()
  local keys = {}
  for key in pairs(MidasDB.prices or {}) do keys[#keys + 1] = key end
  table.sort(keys)
  return keys
end

-- All rows for the current AH (unfiltered); filters are applied on top of this.
local function loadAll()
  local rows = {}
  local db = panel.ahKey and MidasDB.prices and MidasDB.prices[panel.ahKey]
  if not db then return rows end
  for id, rec in pairs(db) do
    rows[#rows + 1] = {
      id = id, name = ns.ItemName(id), ci = Q.ItemClass(id),
      mv = ns.MarketValue(rec.h, rec.ht) or 0, m = rec.m or 0, q = rec.q or 0, t = rec.t or 0,
    }
  end
  return rows
end

local function applyFilters(all)
  local q = Q.Parse(panel.search)
  if q.group then   -- g:name restricts to the items a group covers (no such group = no matches)
    local g = ns.Groups.Get(q.group)
    q.groupSet = {}
    if g then for _, id in ipairs(ns.Groups.Resolve(g, all)) do q.groupSet[id] = true end end
  end
  local now = time()
  local out, unnamed = {}, 0
  for _, r in ipairs(all) do
    if not r.name then r.name = ns.ItemName(r.id) end
    if not r.name then unnamed = unnamed + 1 end
    local keep = true
    if panel.classID and r.ci.c ~= panel.classID then keep = false end
    if keep and panel.subID and r.ci.s ~= panel.subID then keep = false end
    if keep and not Q.Match(r, q, now) then keep = false end
    if keep then out[#out + 1] = r end
  end
  local k, desc = panel.sort, panel.desc
  table.sort(out, function(a, b)
    local x, y
    if k == "name" then x, y = (a.name or ""):lower(), (b.name or ""):lower()
    elseif k == "type" then x, y = a.ci.sn:lower(), b.ci.sn:lower()
    else x, y = a[k], b[k] end
    if x == y then return a.id < b.id end
    if desc then return x > y end
    return x < y
  end)
  return out, unnamed
end

local function updateButtons()
  local ci
  if panel.classID then
    for _, r in ipairs(panel.all) do if r.ci.c == panel.classID then ci = r.ci; break end end
  end
  panel.catBtn:SetText("Category: " .. (ci and ci.cn or "All"))
  local sname = "All"
  if panel.subID then
    for _, r in ipairs(panel.all) do
      if r.ci.c == panel.classID and r.ci.s == panel.subID then sname = r.ci.sn; break end
    end
  end
  panel.subBtn:SetText("Type: " .. sname)
  panel.subBtn:SetEnabled(panel.classID ~= nil)
  panel.ahBtn:SetText(panel.ahKey and ns.AHLabel(panel.ahKey) or "no data")
end

local function refresh(keepOffset, reload)
  if not panel.list then return end
  if reload or not panel.all then panel.all = loadAll() end
  local rows, unnamed = applyFilters(panel.all)
  panel.data = rows
  panel.list:SetData(rows, keepOffset)
  local txt = ("%d of %d items"):format(#rows, #panel.all)
  if unnamed > 0 then txt = txt .. ("  |cff999999(%d names still loading)|r"):format(unnamed) end
  panel.count:SetText(txt)
  updateButtons()
end

local function setSort(k)
  if panel.sort == k then panel.desc = not panel.desc else panel.sort, panel.desc = k, (k ~= "name" and k ~= "type") end
  refresh()
end

-- category menu entries come from what is actually in this AH's data, with counts
local function categoryEntries()
  local counts, names = {}, {}
  for _, r in ipairs(panel.all) do
    counts[r.ci.c] = (counts[r.ci.c] or 0) + 1
    names[r.ci.c] = r.ci.cn
  end
  local list = {}
  for c, n in pairs(counts) do list[#list + 1] = { value = c, name = names[c], n = n } end
  table.sort(list, function(a, b) return a.name < b.name end)
  local entries = { { text = ("All categories (%d)"):format(#panel.all), value = "all" } }
  for _, e in ipairs(list) do entries[#entries + 1] = { text = ("%s (%d)"):format(e.name, e.n), value = e.value } end
  return entries
end

local function subEntries()
  local counts, names = {}, {}
  for _, r in ipairs(panel.all) do
    if r.ci.c == panel.classID then
      counts[r.ci.s] = (counts[r.ci.s] or 0) + 1
      names[r.ci.s] = r.ci.sn
    end
  end
  local list = {}
  for s, n in pairs(counts) do list[#list + 1] = { value = s, name = names[s], n = n } end
  table.sort(list, function(a, b) return a.name < b.name end)
  local entries = { { text = "All types", value = "all" } }
  for _, e in ipairs(list) do entries[#entries + 1] = { text = ("%s (%d)"):format(e.name, e.n), value = e.value } end
  return entries
end

-- The active filters (dropdowns + search box) written as one query string, for saving to a group.
local function currentQueryText()
  local parts = {}
  local cname, sname
  for _, r in ipairs(panel.all) do
    if panel.classID and r.ci.c == panel.classID then cname = r.ci.cn end
    if panel.subID and r.ci.c == panel.classID and r.ci.s == panel.subID then sname = r.ci.sn end
  end
  if cname then parts[#parts + 1] = "c:" .. cname:lower():gsub(" ", "_") end
  if sname then parts[#parts + 1] = "s:" .. sname:lower():gsub(" ", "_") end
  if panel.search ~= "" then parts[#parts + 1] = panel.search end
  return table.concat(parts, " ")
end

local function clearFilters()
  panel.classID, panel.subID, panel.search = nil, nil, ""
  panel.searchBox:SetText("")
  refresh()
end

UI.RegisterPanel("prices", "Prices", function(f)
  -- row 1: AH, category, type, clear, count
  panel.ahBtn = UI.Button(f, "", 100, 22, function()
    local keys = ahKeys()
    if #keys == 0 then return end
    local idx = 1
    for i, k in ipairs(keys) do if k == panel.ahKey then idx = i end end
    panel.ahKey = keys[(idx % #keys) + 1]
    panel.classID, panel.subID = nil, nil
    refresh(false, true)
  end)
  panel.ahBtn:SetPoint("TOPLEFT", 10, -10)

  panel.catBtn = UI.Button(f, "Category: All", 150, 22, function(self)
    UI.Menu(self, categoryEntries(), function(v)
      panel.classID = (v ~= "all") and v or nil
      panel.subID = nil
      refresh()
    end)
  end)
  panel.catBtn:SetPoint("LEFT", panel.ahBtn, "RIGHT", 8, 0)

  panel.subBtn = UI.Button(f, "Type: All", 150, 22, function(self)
    if not panel.classID then return end
    UI.Menu(self, subEntries(), function(v)
      panel.subID = (v ~= "all") and v or nil
      refresh()
    end)
  end)
  panel.subBtn:SetPoint("LEFT", panel.catBtn, "RIGHT", 8, 0)

  local clear = UI.Button(f, "Clear", 60, 22, clearFilters)
  clear:SetPoint("LEFT", panel.subBtn, "RIGHT", 8, 0)

  local addBtn = UI.Button(f, "Add to group", 110, 22, function(self)
    local ids = {}
    for _, r in ipairs(panel.data or {}) do ids[#ids + 1] = r.id end
    if #ids == 0 then return ns.Print("No items match the current filters.") end
    ns.GroupMenu(self, ids, currentQueryText())
  end)
  addBtn:SetPoint("LEFT", clear, "RIGHT", 8, 0)

  panel.count = UI.Text(f, "", "GameFontHighlightSmall")
  panel.count:SetPoint("TOPRIGHT", -16, -46)
  panel.count:SetWidth(240)   -- clear of the 430 px search box to its left
  panel.count:SetJustifyH("RIGHT")

  -- row 2: search box + syntax hint
  local lbl = UI.Text(f, "Search:", "GameFontNormal")
  lbl:SetPoint("TOPLEFT", 14, -42)
  panel.searchBox = UI.EditBox(f, 430, 20)
  panel.searchBox:SetPoint("LEFT", lbl, "RIGHT", 10, 0)
  panel.searchBox:SetScript("OnTextChanged", function(self)
    panel.search = self:GetText() or ""
    refresh()
  end)
  local hint = UI.Text(f, "words match the name   mv>5g  min<50s  qty>100  age<2d  t:herb  g:mygroup   (g/s/c = gold/silver/copper)", "GameFontHighlightSmall")
  hint:SetPoint("TOPLEFT", 14, -66)
  hint:SetTextColor(0.6, 0.6, 0.6)

  -- clickable column headers
  local cols = {
    { "Item", "name", 14, 250 }, { "Type", "type", 278, 100 }, { "Market value", "mv", 384, 100 },
    { "Lowest", "m", 488, 100 }, { "Qty", "q", 592, 55 }, { "Scanned", "t", 650, 85 },
  }
  for _, c in ipairs(cols) do
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", c[3], -86)
    b:SetSize(c[4], 18)
    local fs = UI.Text(b, c[1], "GameFontNormal")
    fs:SetPoint("LEFT")
    b:SetScript("OnClick", function() setSort(c[2]) end)
  end

  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -106)
  area:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.list = UI.List(area, {
    rowHeight = 20, rows = 28,
    build = function(row)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(16, 16)
      row.icon:SetPoint("LEFT", 8, 0)
      row.name = UI.Text(row, "", "GameFontHighlight")
      row.name:SetPoint("LEFT", 30, 0)
      row.name:SetWidth(240)
      row.name:SetWordWrap(false)
      row.type = UI.Text(row, "", "GameFontHighlightSmall"); row.type:SetPoint("LEFT", 272, 0); row.type:SetWidth(100)
      row.type:SetWordWrap(false)
      row.type:SetTextColor(0.7, 0.7, 0.7)
      row.mv = UI.Text(row, "", "GameFontHighlight"); row.mv:SetWordWrap(false); row.mv:SetPoint("LEFT", 378, 0); row.mv:SetWidth(100)
      row.min = UI.Text(row, "", "GameFontHighlight"); row.min:SetWordWrap(false); row.min:SetPoint("LEFT", 482, 0); row.min:SetWidth(100)
      row.qty = UI.Text(row, "", "GameFontHighlight"); row.qty:SetPoint("LEFT", 586, 0); row.qty:SetWidth(55)
      row.age = UI.Text(row, "", "GameFontHighlightSmall"); row.age:SetPoint("LEFT", 644, 0); row.age:SetWidth(85)
      row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. self.itemID)
        GameTooltip:Show()
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
      row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
      row:SetScript("OnClick", function(self, button)
        if button == "RightButton" and self.itemID then ns.GroupMenu(self, { self.itemID }, nil) end
      end)
    end,
    update = function(row, d)
      row.itemID = d.id
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.id) or 134400)
      row.name:SetText(d.name or ("item:" .. d.id))
      row.type:SetText(d.ci.sn)
      row.mv:SetText(ns.MoneyShort(d.mv))
      row.min:SetText(ns.MoneyShort(d.m))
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
    panel.classID, panel.subID = nil, nil
  end
  refresh(false, true)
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
loader:SetScript("OnEvent", function(_, event, id)
  if event ~= "GET_ITEM_INFO_RECEIVED" or not id then return end
  local name = C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
  if name then
    MidasDB.names = MidasDB.names or {}
    MidasDB.names[id] = name
    dirty = true
  end
end)

-- re-filter at most every 2 seconds while names stream in, and after scans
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
  if f and f:IsShown() then refresh(true, true) end
end
